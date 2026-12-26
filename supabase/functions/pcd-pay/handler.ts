// pcd-pay: plugs PCD's orders and table deposits into the payment service. This is the only file that
// knows both sides, and it uses the service exactly like any other app would: an access key and a signing
// secret, entered in PCD Kitchen → Connections → Card payments, through _shared/pay_client.ts.
//
//   POST { action: "create", session_ref }   (app)      opens the payment page
//   POST { action: "verify", session_ref }   (app, database)  asks the service where the payment stands
//   POST { action: "cancel", session_ref }   (app, database)  closes the page if nobody has paid
//   POST { action: "refund", refund_id }     (database, x-internal-token)
//   POST ?action=update                      (payment service, signed)
//
// Rules
//   • Amounts come from the database, never the app. Our session_ref is the payment's reference and the
//     refund row's id is the refund's reference, so a repeat can't charge or refund twice.
//   • checkout_confirm decides what a paid / unpaid answer means for the order or the booking; it is safe to
//     call twice. Money that lands after the service closed a payment is sent back by the service itself,
//     so here such a payment is simply "not paid".
//   • Before an order is charged, Toast is asked for its own total (settings.price_check).
import { PayClient, PayError, type Payment, readUpdate } from "../_shared/pay_client.ts";
import {
  bool,
  type Credentials,
  cors,
  credentials,
  env,
  eq,
  errText,
  isInternal,
  isUuid,
  json,
  maybeCredentials,
  num,
  report,
  rpc,
  selectRows,
  str,
} from "../_shared/platform.ts";
import { toastError, toastFetch } from "../_shared/toast.ts";
import { type OrderRow, prepareToastOrder } from "../_shared/toast_order.ts";

export type Row = {
  id: string;
  session_ref: string;
  brand_id: string;
  store_id: string;
  provider: string;
  purpose: string;
  order_id: string | null;
  reservation_id: string | null;
  amount_cents: number;
  currency: string | null;
  mode: string;
  status: string;
  checkout_url: string | null;
  provider_session_id: string | null;
  provider_payment_id: string | null;
  expires_at: string;
};
type Order = OrderRow & { discount_cents?: number; delivery_fee_cents?: number; service_fee_cents?: number; guest_email?: string | null };

const SORRY = "Payments are having trouble right now. Please try again in a moment.";
const NOT_HERE = "Card payment isn't available at this restaurant right now.";
/** The service needs a payment to stay open for at least a minute. */
const MIN_LIFETIME_MS = 75_000;

async function session(ref: unknown): Promise<Row | null> {
  if (typeof ref !== "string" || !/^cs_[0-9a-f]{32}$/.test(ref)) return null;
  const [row] = await selectRows<Row>("payment_checkout_sessions", `session_ref=${eq(ref)}&select=*`);
  return row?.provider === "PAYMENTS" ? row : null;
}

/** The connection for a location. A location's own row only switches it on or off; keys and settings it lacks come from the brand's row. */
async function connection(brandId: string, storeId: string): Promise<Credentials> {
  const c = await credentials(brandId, storeId, "PAYMENTS");
  if (c.connection!.store_id) {
    const all = await maybeCredentials(brandId, null, "PAYMENTS");
    if (all) {
      c.secrets = { ...all.secrets, ...c.secrets };
      c.connection!.settings = { ...all.connection!.settings, ...c.connection!.settings };
    }
  }
  return c;
}

class SetupError extends Error {}

function client(c: Credentials, mode: string): PayClient {
  const key = str(c.secrets.access_key).trim();
  if (!key) throw new SetupError("Add the access key in Connections → Card payments.");
  // test money for Sandbox, real money for Live, never the other way round
  const want = mode === "PRODUCTION" ? "pay_live_" : "pay_test_";
  if (!key.startsWith(want)) throw new SetupError(`${mode === "PRODUCTION" ? "Live" : "Sandbox"} needs an access key that starts with ${want}`);
  return new PayClient(str(c.connection!.settings.pay_url) || `${env("SUPABASE_URL")}/functions/v1/pay`, key);
}

/** The restaurant's name at the payment service: settings.restaurants[store id], or settings.restaurant. */
function restaurantOf(c: Credentials, storeId: string): string {
  const s = c.connection!.settings;
  const slug = str((s.restaurants as Record<string, unknown> | undefined)?.[storeId]) || str(s.restaurant);
  if (!slug) throw new SetupError("Fill in this restaurant's payment name in Connections → Card payments.");
  return slug.trim();
}

// ---- the service's answer → our database ---------------------------------------------------------------
/** What checkout_confirm should be told, or null while the guest can still pay. */
export function verdict(p: Payment): { paid: boolean; reason: string | null; verification: Record<string, unknown> } | null {
  if (p.status === "waiting") return null;
  const base = { payment_id: p.payment_id, pay_status: p.status, verified_by: "payment_service", verified_at: new Date().toISOString() };
  if (p.status === "paid") {
    const amount = p.paid_amount ?? undefined;
    return { paid: true, reason: null, verification: { ...base, amount_cents: amount, total_cents: amount, tip_cents: 0, card: p.card ?? undefined } };
  }
  const cancelled = p.status === "expired" && /^cancelled/i.test(p.reason ?? "");
  return {
    paid: false,
    reason: cancelled ? "CANCELLED" : p.status === "expired" ? "EXPIRED" : p.status === "refunded" ? "The payment was refunded." : (p.reason || "The payment did not go through."),
    // closed: the page is already shut, so the database doesn't ask us to shut it
    verification: { ...base, closed: true, late: p.late || undefined },
  };
}

async function apply(row: Row, p: Payment): Promise<Record<string, unknown>> {
  // the payment must be the one we asked for
  if (p.reference !== row.session_ref) throw new Error("The payment service returned a different payment.");
  const v = verdict(p);
  if (!v) return { state: "PENDING" };
  const checkout = await rpc<Record<string, unknown>>("checkout_confirm", {
    p_session_ref: row.session_ref,
    p_paid: v.paid,
    p_verification: v.verification,
    p_reason: v.reason,
  });
  return { state: v.paid ? "PAID" : "CLOSED", checkout };
}

/** Refunds the service tells us about. Ours carry the refund row's id; others were made outside PCD Kitchen. */
async function applyRefunds(row: Row, p: Payment) {
  for (const r of p.refunds ?? []) {
    if (r.status === "pending" || !isUuid(r.reference)) continue;
    await rpc("checkout_refund_result", { p_refund_id: r.reference, p_ok: r.status === "succeeded", p_reference: r.refund_id, p_error: r.error ?? null });
  }
  const outside = (p.refunds ?? []).filter((r) => r.status === "succeeded" && (r.source === "admin" || r.source === "provider"));
  if (outside.length && row.status === "PAID") {
    const cents = outside.reduce((n, r) => n + r.amount, 0);
    await report(row.brand_id, row.store_id, "PAYMENTS", "REFUND_OUTSIDE", false,
      `$${(cents / 100).toFixed(2)} of checkout ${row.session_ref} was refunded outside PCD Kitchen. Void or refund the order in Toast too, and don't refund it again here.`,
      { session_ref: row.session_ref, payment_id: p.payment_id });
  }
}

// ---- Toast's own total, before the card is charged -------------------------------------------------------
/** Toast's check total against ours: food after discounts plus tax. Tip and our delivery / service fee are not on Toast's check. */
export function comparePrices(priced: unknown, o: Order): { toast: number; ours: number; ok: boolean } | null {
  const checks = (priced as { checks?: { totalAmount?: number }[] } | null)?.checks;
  if (!Array.isArray(checks) || !checks.length || checks.some((c) => typeof c.totalAmount !== "number")) return null;
  const toast = Math.round(checks.reduce((n, c) => n + c.totalAmount!, 0) * 100);
  const ours = o.total_cents - num(o.tip_cents) - num(o.delivery_fee_cents) - num(o.service_fee_cents);
  return { toast, ours, ok: Math.abs(toast - ours) <= 2 }; // up to two cents of tax rounding
}

async function toastAgrees(row: Row, o: Order, settings: Record<string, unknown>): Promise<boolean> {
  if (bool(settings.price_check) === false) return true;
  const note = (ok: boolean, text: string) => report(row.brand_id, row.store_id, "PAYMENTS", "PRICE_CHECK", ok, text, { order_id: o.id, session_ref: row.session_ref });
  try {
    const t = await maybeCredentials(row.brand_id, row.store_id, "TOAST");
    if (!t || !["SANDBOX", "PRODUCTION"].includes(t.connection!.mode)) return true;
    const payload = await rpc<Record<string, unknown>>("toast_order_payload", { p_order_id: o.id });
    const prep = prepareToastOrder({ payload, order: o, toastSettings: t.connection!.settings });
    if (!prep.ok) {
      await note(false, `Order #${o.order_number}: Toast's price couldn't be checked. ${prep.problems.join(" ")}`);
      return true; // a missing link is fixed on the order itself (Retry in PCD Kitchen)
    }
    const body = { ...prep.body, checks: (prep.body.checks as Record<string, unknown>[]).map(({ payments: _p, ...c }) => c) };
    const r = await toastFetch(t, "/orders/v2/prices", { method: "POST", body: JSON.stringify(body) }, { providerDedupes: true }); // only calculates
    const d = r.status === 200 ? comparePrices(r.body, o) : null;
    if (!d) {
      await note(false, `Order #${o.order_number}: Toast didn't give a price (${r.status}${r.status === 200 ? "" : `: ${toastError(r.body)}`}), so it wasn't compared.`);
      return true;
    }
    if (!d.ok) {
      await note(false, `Order #${o.order_number} was not charged: Toast says $${(d.toast / 100).toFixed(2)}, the app says $${(d.ours / 100).toFixed(2)} (before tip and delivery). Read the menu from Toast again and check the tax rate.`);
    }
    return d.ok;
  } catch (e) {
    await note(false, `Order #${o.order_number}: Toast's price couldn't be checked (${errText(e)}).`);
    return true;
  }
}

// ---- actions -------------------------------------------------------------------------------------------
async function create(row: Row, c: Credentials): Promise<Response> {
  if (row.status === "OPEN" && row.checkout_url) return json(200, { ok: true, checkout_url: row.checkout_url });
  if (row.status !== "CREATED") return json(409, { error: "This checkout is finished." });
  if (Date.parse(row.expires_at) - Date.now() < MIN_LIFETIME_MS) return json(409, { error: "This checkout timed out. Please start again." });
  const pay = client(c, row.mode);
  const restaurant = restaurantOf(c, row.store_id);
  const s = c.connection!.settings;

  let o: Order | undefined;
  if (row.order_id) {
    [o] = await selectRows<Order>("orders",
      `id=${eq(row.order_id)}&select=id,external_id,order_number,fulfillment_mode,total_cents,tip_cents,delivery_fee_cents,service_fee_cents,guest_email`);
    if (o && !(await toastAgrees(row, o, s))) {
      await rpc("checkout_confirm", { p_session_ref: row.session_ref, p_paid: false, p_verification: { closed: true }, p_reason: "A price changed at the restaurant. Nothing was charged." });
      return json(409, { error: "A price changed at the restaurant, so nothing was charged. Please call the restaurant to order." });
    }
  }
  const store = c.store?.name ?? "the restaurant";
  const back = str(s.return_url) || `${env("PAY_PAGES_URL") || "https://kuro-2.github.io/Restaurant-Operation-System-App/payments"}/return.html`;
  const p = await pay.take({
    restaurant,
    amount: row.amount_cents,
    currency: (row.currency || "USD").toLowerCase(),
    reference: row.session_ref,
    return_url: back,
    description: row.purpose === "RESERVATION_DEPOSIT" ? `Table deposit · ${store}` : `Order ${o?.order_number ? `#${o.order_number} ` : ""}· ${store}`,
    email: o?.guest_email || undefined,
    expires_at: new Date(row.expires_at).toISOString(),
    metadata: { purpose: row.purpose },
  });
  if (p.status !== "waiting" || !p.pay_url) return json(200, { ok: true, ...await apply(row, p) });
  const checkout = await rpc("checkout_set_page", { p_session_ref: row.session_ref, p_url: p.pay_url, p_provider_session_id: p.payment_id });
  return json(200, { ok: true, checkout_url: p.pay_url, checkout });
}

async function check(row: Row, c: Credentials, close: boolean): Promise<Response> {
  const pay = client(c, row.mode);
  const id = row.provider_session_id;
  if (!id) return json(200, { ok: true, state: row.status }); // no page yet: the database closes it by itself
  return json(200, { ok: true, ...await apply(row, close ? await pay.cancel(id) : await pay.status(id)) });
}

type RefundRequest = { refund_id: string; brand_id: string; store_id: string; amount_cents: number; method: string; status: string; session_ref: string | null };

export async function refund(refundId: string): Promise<Response> {
  const d = await rpc<RefundRequest>("checkout_refund_request", { p_refund_id: refundId });
  if (d.method !== "PAY_API" || d.status !== "PENDING") return json(200, { ok: true, skipped: "Nothing to do." });
  const result = (ok: boolean, reference: string | null, error: string | null) =>
    rpc("checkout_refund_result", { p_refund_id: refundId, p_ok: ok, p_reference: reference, p_error: error });
  const row = await session(d.session_ref);
  const id = row?.provider_payment_id || row?.provider_session_id;
  if (!row || !id) {
    await result(false, null, "No card payment was found for this refund.");
    return json(200, { ok: false, state: "FAILED" });
  }
  try {
    const r = await client(await connection(row.brand_id, row.store_id), row.mode).refund(id, { reference: refundId, amount: d.amount_cents });
    if (r.status === "pending") return json(200, { ok: true, state: "PENDING" }); // a signed update follows
    await result(r.status === "succeeded", r.refund_id, r.error ?? null);
    return json(200, { ok: r.status === "succeeded", state: r.status.toUpperCase() });
  } catch (e) {
    if (e instanceof PayError && [400, 404, 409].includes(e.status)) {
      await result(false, null, e.message); // a definite no: staff see it under Payments
      return json(200, { ok: false, state: "FAILED", error: e.message });
    }
    // no clear answer: it stays pending and the minute job asks again (same reference, so never twice)
    await report(row.brand_id, row.store_id, "PAYMENTS", "REFUND", false, `Refund not answered yet, trying again: ${errText(e)}`, { refund_id: refundId });
    return json(200, { ok: true, state: "PENDING", error: errText(e) });
  }
}

async function update(req: Request): Promise<Response> {
  const raw = await req.text();
  if (raw.length > 200_000) return json(413, { error: "Too large" });
  let ref: unknown;
  try {
    ref = JSON.parse(raw)?.payment?.reference;
  } catch {
    return json(400, { error: "bad json" });
  }
  const row = await session(ref);
  if (!row) return json(200, { ok: true, ignored: "unknown checkout" });
  const c = await connection(row.brand_id, row.store_id);
  const secret = str(c.secrets.signing_secret).trim();
  if (!secret) return json(503, { error: "The signing secret isn't set." });
  const u = await readUpdate(raw, req.headers.get("pay-signature"), secret);
  if (!u) return json(401, { error: "The signature doesn't match." });
  if ((u.payment.mode === "live") !== (row.mode === "PRODUCTION")) return json(400, { error: "Wrong mode." });
  const res = await apply(row, u.payment);
  await applyRefunds(row, u.payment);
  if (u.type === "payment.disputed") {
    const end = str(u.payment.dispute?.status);
    const kept = ["won", "warning_closed", "prevented"].includes(end);
    const text = kept
      ? `The dispute on checkout ${row.session_ref} is closed and the restaurant keeps the money.`
      : end === "lost"
      ? `The dispute on checkout ${row.session_ref} was lost. The guest keeps the money.`
      : `A guest disputes the payment on checkout ${row.session_ref} with their bank. The payments team answers it in Stripe.`;
    await report(row.brand_id, row.store_id, "PAYMENTS", "DISPUTE", kept, text, { session_ref: row.session_ref, payment_id: u.payment.payment_id });
  }
  return json(200, { ok: true, state: res.state });
}

export async function handler(req: Request): Promise<Response> {
  if (req.method === "OPTIONS") return new Response(null, { headers: cors });
  if (req.method !== "POST") return json(405, { error: "POST only" });
  if (new URL(req.url).searchParams.get("action") === "update") {
    try {
      return await update(req);
    } catch (e) {
      console.error("pcd-pay update", errText(e));
      return json(500, { error: "Not handled yet." }); // the service sends it again
    }
  }
  const b = await req.json().catch(() => ({})) as Record<string, unknown>;
  if (b.action === "refund") {
    if (!(await isInternal(req))) return json(401, { error: "Not allowed" });
    if (!isUuid(b.refund_id)) return json(400, { error: "refund_id is required." });
    try {
      return await refund(b.refund_id as string);
    } catch (e) {
      console.error("pcd-pay refund", errText(e));
      return json(200, { ok: false, error: errText(e) }); // still pending: asked again
    }
  }
  const row = await session(b.session_ref);
  if (!row) return json(404, { error: "Unknown checkout." });
  if (row.mode === "SIMULATED") return json(400, { error: "This checkout is simulated; it is completed in the app." });
  try {
    const c = await connection(row.brand_id, row.store_id);
    if (b.action === "create") return await create(row, c);
    if (b.action === "verify") return await check(row, c, false);
    if (b.action === "cancel") return await check(row, c, true);
    return json(400, { error: "Unknown action." });
  } catch (e) {
    await report(row.brand_id, row.store_id, "PAYMENTS", b.action === "create" ? "CHECKOUT_CREATE" : "CHECKOUT_VERIFY", false, errText(e), { session_ref: row.session_ref });
    const off = e instanceof SetupError || (e instanceof PayError && ["restaurant_not_ready", "unknown_restaurant", "unknown_app", "page_refused", "not_set_up"].includes(e.code));
    return json(off ? 409 : 502, { error: off ? NOT_HERE : e instanceof PayError && e.status === 400 ? e.message : SORRY });
  }
}
