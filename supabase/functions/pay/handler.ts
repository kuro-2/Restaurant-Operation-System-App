// pay: the payment service. Any app's server can use it; it knows nothing about orders, food or Toast.
//
//   For apps (Authorization: Bearer <access key>)
//     POST /pay                    take a payment → { payment_id, pay_url, status: "waiting" }
//     GET  /pay/{payment_id}       waiting | paid | failed | expired | refunded
//     POST /pay/{payment_id}/cancel   close the page if it isn't paid yet
//     POST /pay/{payment_id}/refund   { reference, amount? }
//   Every change is also sent to the app's own server, signed (pay-signature), until it answers 2xx (for up to three days).
//
//   For Stripe      POST /pay/webhook   signed events from the connected accounts
//   For our team    POST /pay/admin     the payments admin page (Supabase login + pay.staff)
//   For owners      POST /pay/owner     opens Stripe's form from the link our team made
//   For the database POST /pay/tick     every minute (x-internal-token)
//
// Rules
//   • The amount comes from the app's server and the account from our own table, never from a browser.
//   • An event only says "look again": the state always comes from asking Stripe itself.
//   • Real and test money never mix: the app's access key decides which, and each has its own Stripe key.
//   • Every Stripe write has an idempotency key made from our own row, so a repeat can't charge or refund twice.
//   • Money that lands after the payment was closed, or for the wrong amount, goes straight back.
import { httpFetch } from "../_shared/http.ts";
import { clientIp, env, errText, isInternal, rpc, RpcError } from "../_shared/platform.ts";
import { RateLimiter } from "../_shared/rate_limit.ts";
import { compact, hasKey, hmacHex, NotConfigured, stripe, StripeError, verifySignature } from "../_shared/stripe.ts";

type Obj = Record<string, unknown>;
export type Row = {
  id: string;
  ref: string;
  app_id: string;
  live: boolean;
  reference: string;
  amount_cents: number;
  currency: string;
  fee_cents: number;
  description: string | null;
  customer_email: string | null;
  return_url: string;
  cancel_url: string;
  status: string;
  provider_account_id: string;
  provider_session_id: string | null;
  provider_payment_id: string | null;
  pay_url: string | null;
  auto_refund: string | null;
  expires_at: string;
  provider_expires_at: string;
  checked_at: string | null;
  created_at: string;
};
type Found = Obj & { _row: Row; _merchant?: { name: string } };

const cors = {
  "access-control-allow-origin": "*",
  "access-control-allow-headers": "authorization, apikey, content-type, x-client-info",
  "access-control-allow-methods": "GET, POST, OPTIONS",
};
const json = (status: number, body: unknown) =>
  new Response(JSON.stringify(body), { status, headers: { "content-type": "application/json", "cache-control": "no-store", ...cors } });
const fail = (status: number, code: string, error: string) => json(status, { error, code });
/** What an app sees: our internal fields are taken off. */
const shown = (p: Obj) => Object.fromEntries(Object.entries(p).filter(([k]) => !k.startsWith("_")));

const STATUS: Record<string, number> = {
  bad_request: 400,
  unknown_app: 401,
  unknown_restaurant: 404,
  unknown_payment: 404,
  unknown_refund: 404,
  reference_used: 409,
  restaurant_not_ready: 409,
  not_paid: 409,
  already_refunded: 409,
  too_much: 409,
};
/** Database errors are written "code: message for people". */
function problem(e: unknown): Response {
  if (e instanceof RpcError) {
    const m = /^\w+: ([a-z_]+): ([\s\S]*)$/.exec(e.message);
    if (m && STATUS[m[1]]) return fail(STATUS[m[1]], m[1], m[2]);
  }
  if (e instanceof NotConfigured) {
    console.error("pay", e.message);
    return fail(503, "not_set_up", "Card payments aren't set up yet.");
  }
  console.error("pay", e instanceof StripeError ? `${e.message} (${e.code ?? e.status}, ${e.requestId ?? "-"})` : errText(e));
  return fail(502, "try_again", "Payments are having trouble right now. Please try again in a moment.");
}

/** Do work after the answer has gone out, when the platform allows it. */
async function after(work: Promise<unknown>) {
  const safe = work.catch((e) => console.error("pay after", errText(e)));
  const rt = (globalThis as { EdgeRuntime?: { waitUntil?: (p: Promise<unknown>) => void } }).EdgeRuntime;
  if (rt?.waitUntil) rt.waitUntil(safe);
  else await safe;
}

// ---- Stripe ⇄ our rows -------------------------------------------------------------------------------
const secs = (iso: string) => Math.floor(Date.parse(iso) / 1000);

export function goodUrl(v: unknown): v is string {
  if (typeof v !== "string" || v.length > 1000) return false;
  try {
    const u = new URL(v);
    if (u.username || u.password) return false;
    return u.protocol === "https:" || (u.protocol === "http:" && (u.hostname === "localhost" || u.hostname === "127.0.0.1"));
  } catch {
    return false;
  }
}
function withId(url: string, ref: string, result: string): string {
  const u = new URL(url);
  u.searchParams.set("payment_id", ref);
  u.searchParams.set("payment", result);
  return u.href;
}

// ---- the look of the card page: each app sets its own on the payments page ------------------------------
const CORNERS: Record<string, string> = { pill: "pill", rounded: "rounded", square: "rectangular" };
const FONTS = ["default", "inter", "lato", "lora", "montserrat", "nunito", "open_sans", "raleway", "roboto", "source_sans_pro"];

/** The parts of a look we understand; anything else is left out. */
export function cleanLook(v: unknown): Obj {
  const o = (v && typeof v === "object" ? v : {}) as Obj, out: Obj = {};
  for (const k of ["background", "button"]) if (/^#[0-9a-f]{6}$/i.test(String(o[k] ?? ""))) out[k] = o[k];
  if (Object.hasOwn(CORNERS, String(o.corners))) out.corners = o.corners;
  if (FONTS.includes(String(o.font))) out.font = o.font;
  // a logo takes the place of the restaurant's name; an icon (square) sits beside it
  for (const k of ["logo", "icon"]) if (goodUrl(o[k]) && String(o[k]).startsWith("https://")) out[k] = o[k];
  return out;
}
/** A look in Stripe's words, or nothing when the app has none. */
export function branding(v: unknown): Obj | undefined {
  const l = cleanLook(v);
  if (!Object.keys(l).length) return undefined;
  return {
    background_color: l.background,
    button_color: l.button,
    border_style: CORNERS[String(l.corners)],
    font_family: l.font,
    logo: l.logo ? { type: "url", url: l.logo } : undefined,
    icon: l.icon ? { type: "url", url: l.icon } : undefined,
  };
}

async function openPage(p: Found): Promise<Obj> {
  const x = p._row;
  const look = branding(await rpc<Obj | null>("pay_app_look", { p_app_id: x.app_id }).catch(() => null));
  const open = (branding_settings?: Obj) => stripe<{ id: string; url: string }>("POST", "/v1/checkout/sessions", {
    mode: "payment",
    allowed_payment_method_types: ["card"], // cards, Apple Pay and Google Pay: the answer is known at once
    line_items: [{ quantity: 1, price_data: { currency: x.currency, unit_amount: x.amount_cents, product_data: { name: x.description || `Payment to ${p._merchant?.name ?? "the restaurant"}` } } }],
    client_reference_id: x.ref,
    metadata: { payment_ref: x.ref },
    payment_intent_data: { description: x.description, metadata: { payment_ref: x.ref, reference: x.reference }, application_fee_amount: x.fee_cents > 0 ? x.fee_cents : undefined },
    customer_email: x.customer_email,
    success_url: withId(x.return_url, x.ref, "done"),
    cancel_url: withId(x.cancel_url, x.ref, "left"),
    expires_at: secs(x.provider_expires_at),
    branding_settings,
  }, { live: x.live, account: x.provider_account_id, idempotencyKey: `page:${x.ref}${branding_settings ? ":look" : ""}` });
  let s: { id: string; url: string };
  try {
    s = await open(look);
  } catch (e) {
    // a look Stripe doesn't accept (a logo it can't load, say) must never stop a payment. A StripeError is a
    // definite no, so nothing was opened and asking again without the look can't open two pages.
    if (!look || !(e instanceof StripeError)) throw e;
    console.error("pay look refused", e.message, e.requestId);
    s = await open();
  }
  if (!s.id || !/^https:\/\//.test(s.url ?? "")) throw new Error("Stripe sent no payment page.");
  return await rpc<Obj>("pay_page", { p_ref: x.ref, p_session_id: s.id, p_url: s.url });
}

/** Stripe's Checkout Session → our state. Pure, so it can be tested on its own. */
export function readSession(s: Obj): Obj {
  const pi = (s.payment_intent && typeof s.payment_intent === "object" ? s.payment_intent : {}) as Obj;
  const ch = (pi.latest_charge && typeof pi.latest_charge === "object" ? pi.latest_charge : {}) as Obj;
  const card = ((ch.payment_method_details as Obj | undefined)?.card ?? null) as Obj | null;
  if (s.status === "complete" && s.payment_status === "paid") {
    const brand = card ? String(card.brand ?? "card") : "";
    const nice = brand ? brand[0].toUpperCase() + brand.slice(1) : "";
    return {
      state: "paid",
      amount: s.amount_total,
      currency: s.currency,
      payment_id: typeof s.payment_intent === "string" ? s.payment_intent : pi.id,
      card: card ? { brand: nice, last4: card.last4, label: `${nice} ···· ${card.last4}` } : null,
    };
  }
  if (s.status === "expired") return { state: "expired" };
  return { state: "open" };
}

/** Ask Stripe where a payment stands and write it down. `close`: end the page if nobody has paid. */
export async function refresh(p: Found, close: string | null = null): Promise<Found> {
  const x = p._row;
  if (!x.provider_session_id) {
    // the page was never opened, or its answer was lost. With the same key Stripe hands back that page.
    if (!close) return p;
    if (x.pay_url === null && Date.now() < Date.parse(x.created_at) + 4 * 60_000 && Date.now() < Date.parse(x.expires_at)) {
      try {
        await openPage(p);
        return await refresh(await rpc<Found>("pay_find", { p_app_id: null, p_ref: x.ref }), close);
      } catch (e) {
        if (!(e instanceof StripeError)) throw e; // refused for good: there is no page
      }
    }
    return await rpc<Found>("pay_settle", { p_ref: x.ref, p: { state: "expired", reason: close } });
  }
  const where = { live: x.live, account: x.provider_account_id };
  const look = async () => readSession(await stripe("GET", `/v1/checkout/sessions/${x.provider_session_id}`, { expand: ["payment_intent.latest_charge"] }, where));
  let now = await look();
  if (now.state === "open" && close) {
    try {
      await stripe("POST", `/v1/checkout/sessions/${x.provider_session_id}/expire`, {}, { ...where, idempotencyKey: `close:${x.ref}` });
      now = { state: "expired" };
    } catch (e) {
      if (!(e instanceof StripeError)) throw e;
      now = await look(); // paid or ended in the meantime
    }
  }
  if (now.state === "expired") now.reason = close ?? "The payment page timed out.";
  const out = await rpc<Found>("pay_settle", { p_ref: x.ref, p: now });
  if (out._row.auto_refund && out._row.status !== "refunded") await giveBack(out);
  return out;
}

const refundStatus = (s: unknown) => (s === "succeeded" ? "succeeded" : s === "failed" || s === "canceled" ? "failed" : "pending");

type RefundRow = { id: string; ref: string; amount_cents: number; status: string; reference: string };
/** Send one of our refund rows to Stripe. Same row, same key: Stripe can only do it once. */
async function sendRefund(r: RefundRow, x: Row): Promise<Obj> {
  try {
    const s = await stripe<Obj>("POST", "/v1/refunds", {
      payment_intent: x.provider_payment_id,
      amount: r.amount_cents,
      metadata: { refund_ref: r.ref, payment_ref: x.ref },
      refund_application_fee: x.fee_cents > 0 ? true : undefined,
    }, { live: x.live, account: x.provider_account_id, idempotencyKey: `refund:${r.ref}` });
    const st = refundStatus(s.status);
    return await rpc<Obj>("pay_refund_result", { p_refund_id: r.id, p_status: st, p_provider_refund_id: s.id, p_error: st === "failed" ? String(s.failure_reason ?? "Stripe could not refund it.") : null });
  } catch (e) {
    if (e instanceof StripeError) return await rpc<Obj>("pay_refund_result", { p_refund_id: r.id, p_status: "failed", p_provider_refund_id: null, p_error: e.message });
    // no clear answer: it stays pending and the minute job asks again with the same key
    return await rpc<Obj>("pay_refund_result", { p_refund_id: r.id, p_status: "pending", p_provider_refund_id: null, p_error: errText(e) });
  }
}

async function refund(appId: string | null, ref: string, b: Obj, source: string, by: string | null): Promise<Obj> {
  const amount = b.amount === undefined || b.amount === null ? null : Number(b.amount);
  if (amount !== null && (!Number.isInteger(amount) || amount <= 0)) throw new RpcError("pay: bad_request: amount must be a whole number of cents.", null, 400);
  const d = await rpc<{ refund: RefundRow & { error: string | null }; payment: Row }>("pay_refund_start", {
    p_app_id: appId,
    p_ref: ref,
    p_amount: amount,
    p_reference: String(b.reference ?? ""),
    p_reason: typeof b.reason === "string" ? b.reason : null,
    p_source: source,
    p_by: by,
  });
  if (d.refund.status === "pending") return await sendRefund(d.refund, d.payment);
  const p = await rpc<Found>("pay_find", { p_app_id: null, p_ref: ref });
  return { refund_id: d.refund.ref, reference: d.refund.reference, amount: d.refund.amount_cents, status: d.refund.status, error: d.refund.error, payment: shown(p) };
}

const giveBack = (p: Found) => refund(null, p._row.ref, { reference: "auto", reason: p._row.auto_refund === "LATE" ? "Paid after it was closed" : "Wrong amount" }, "AUTO", "system");

async function syncRefunds(p: Found) {
  const x = p._row;
  const l = await stripe<{ data?: Obj[] }>("GET", "/v1/refunds", { payment_intent: x.provider_payment_id, limit: 100 }, { live: x.live, account: x.provider_account_id });
  await rpc("pay_refund_sync", {
    p_ref: x.ref,
    p_refunds: (l.data ?? []).map((r) => ({
      id: r.id,
      amount: r.amount,
      status: refundStatus(r.status),
      refund_ref: (r.metadata as Obj | null)?.refund_ref ?? null,
      error: r.failure_reason ?? null,
    })),
  });
}

// ---- merchants (connected accounts) ------------------------------------------------------------------
export function readAccount(a: Obj): Obj {
  const q = (a.requirements ?? {}) as Obj;
  const due = [...new Set([...((q.past_due as string[]) ?? []), ...((q.currently_due as string[]) ?? [])])];
  return { details_submitted: a.details_submitted === true, charges_enabled: a.charges_enabled === true, payouts_enabled: a.payouts_enabled === true, requirements: due, disabled_reason: q.disabled_reason ?? null, currency: a.default_currency ?? null };
}
// Accounts are made with /v2; Stripe answers /v1/accounts/{id} and sends account.updated for them all the same.
async function syncAccount(accountId: string, live: boolean) {
  const a = await stripe<Obj>("GET", `/v1/accounts/${accountId}`, {}, { live });
  return await rpc<Obj | null>("pay_merchant_sync", { p_account_id: accountId, p: readAccount(a) });
}

/**
 * The account a restaurant is paid through: its own full Stripe Dashboard, it pays Stripe's fee, and
 * Stripe (not us) carries the loss if it can't pay back a refund or dispute. Who pays can't be changed later.
 * Guests pay the restaurant directly, so it only needs to take cards ("merchant"), not receive transfers.
 * Stripe no longer lets new platforms make accounts with /v1: this is the body of POST /v2/core/accounts.
 */
export function accountRequest(m: Obj, p: Obj): Obj {
  const t = (k: string) => (typeof p[k] === "string" && (p[k] as string).trim() ? (p[k] as string).trim() : undefined);
  const descriptor = t("statement_name")?.replace(/[<>\\'"*]/g, "").slice(0, 22);
  const kind = t("business_type"), company = kind !== "individual";
  const ein = t("tax_id")?.replace(/\D/g, "");
  const digits = t("phone")?.replace(/\D/g, "").replace(/^1(?=\d{10}$)/, "");
  const phone = digits?.length === 10 ? `+1${digits}` : t("phone");
  return compact({
    display_name: m.name,
    contact_email: m.owner_email,
    contact_phone: phone,
    dashboard: "full",
    identity: {
      country: "US",
      entity_type: kind,
      business_details: company ? { registered_name: t("legal_name"), id_numbers: ein ? [{ type: "us_ein", value: ein }] : undefined } : undefined,
    },
    configuration: {
      merchant: {
        capabilities: { card_payments: { requested: true } },
        mcc: "5812",
        support: { email: t("support_email"), phone },
        statement_descriptor: descriptor && descriptor.length >= 5 ? { descriptor } : undefined,
      },
    },
    defaults: {
      currency: "usd",
      responsibilities: { fees_collector: "stripe", losses_collector: "stripe" },
      profile: { business_url: t("website"), doing_business_as: m.name },
    },
    metadata: { restaurant: m.slug, merchant_id: m.id },
  }) as Obj;
}

// ---- updates to the apps -----------------------------------------------------------------------------
type Update = { id: string; type: string; created_at: string; url: string | null; secret: string | null; payment: Obj };
export async function sendUpdates(): Promise<number> {
  const list = await rpc<Update[]>("pay_updates_claim", { p_limit: 20 });
  await Promise.all(list.map(async (u) => {
    let ok = false, error: string | null = null;
    try {
      if (!u.url || !u.secret) throw new Error("No address for updates.");
      const raw = JSON.stringify({ id: u.id, type: u.type, created_at: u.created_at, payment: u.payment });
      const t = Math.floor(Date.now() / 1000);
      const r = await httpFetch(u.url, {
        method: "POST",
        headers: { "content-type": "application/json", "pay-signature": `t=${t},v1=${await hmacHex(u.secret, `${t}.${raw}`)}` },
        body: raw,
        redirect: "manual",
      }, { timeoutMs: 10000, maxAttempts: 1 });
      ok = r.status >= 200 && r.status < 300;
      if (!ok) error = `The app answered ${r.status}.`;
      await r.body?.cancel().catch(() => {});
    } catch (e) {
      error = errText(e);
    }
    await rpc("pay_update_result", { p_id: u.id, p_ok: ok, p_error: error });
  }));
  return list.length;
}

// ---- routes ------------------------------------------------------------------------------------------
async function takePayment(app: { id: string }, b: Obj): Promise<Response> {
  for (const k of ["return_url", "cancel_url"]) {
    if ((k === "return_url" || b[k]) && !goodUrl(b[k])) return fail(400, "bad_request", `${k} must be a full https:// address.`);
  }
  const p = await rpc<Found>("pay_start", { p_app_id: app.id, p: b });
  if (p.status !== "waiting" || p.pay_url) return json(200, shown(p));
  try {
    return json(p._new ? 201 : 200, shown(await openPage(p)));
  } catch (e) {
    if (e instanceof StripeError) {
      // refused for good: this payment can never be paid
      console.error("pay page refused", e.message, e.requestId);
      await rpc("pay_settle", { p_ref: p._row.ref, p: { state: "failed", reason: "The payment page could not be opened." } });
      await after(syncAccount(p._row.provider_account_id, p._row.live));
      return fail(502, "page_refused", "Card payments aren't available at this restaurant right now.");
    }
    throw e;
  }
}

async function forApp(req: Request, path: string[]): Promise<Response> {
  const key = (req.headers.get("authorization") ?? "").replace(/^Bearer\s+/i, "").trim();
  const app = /^pay_(test|live)_[0-9a-f]{48}$/.test(key) ? await rpc<{ id: string; live: boolean } | null>("pay_app_by_key", { p_key: key }) : null;
  if (!app) return fail(401, "unknown_app", "The access key is missing or wrong.");
  const [ref, action] = path;
  const body = async () => (await req.json().catch(() => ({}))) as Obj;
  if (!ref) return req.method === "POST" ? await takePayment(app, await body()) : fail(405, "bad_request", "Use POST to take a payment.");

  const p = /^pay_[0-9a-f]{32}$/.test(ref) ? await rpc<Found | null>("pay_find", { p_app_id: app.id, p_ref: ref }) : null;
  if (!p?._row) return fail(404, "unknown_payment", "Payment not found.");
  if (req.method === "GET" && !action) {
    // waiting: ask Stripe, at most every 2 seconds. It's closed the moment its own time is up.
    if (p.status === "waiting" && !(p._row.checked_at && Date.now() - Date.parse(p._row.checked_at) < 2000)) {
      const over = Date.parse(p._row.expires_at) <= Date.now();
      return json(200, shown(await refresh(p, over ? "The payment page timed out." : null)));
    }
    return json(200, shown(p));
  }
  if (req.method === "POST" && action === "cancel") return json(200, shown(p.status === "waiting" ? await refresh(p, "Cancelled.") : p));
  if (req.method === "POST" && action === "refund") return json(200, await refund(app.id, ref, await body(), "APP", null));
  return fail(404, "bad_request", "Unknown address.");
}

export async function webhook(req: Request): Promise<Response> {
  const raw = await req.text();
  if (raw.length > 1_000_000) return fail(413, "bad_request", "Too large.");
  const sig = req.headers.get("stripe-signature");
  let live: boolean | null = null;
  if (await verifySignature(sig, raw, (env("STRIPE_LIVE_WEBHOOK_SECRET") ?? "").trim())) live = true;
  else if (await verifySignature(sig, raw, (env("STRIPE_TEST_WEBHOOK_SECRET") ?? "").trim())) live = false;
  if (live === null) return fail(400, "bad_signature", "The signature doesn't match.");
  const ev = JSON.parse(raw) as { id: string; type: string; livemode?: boolean; account?: string; data?: { object?: Obj } };
  const o = ev.data?.object ?? {};
  // our own account's events, or the other environment's, are not ours to handle here
  if ((ev.livemode ?? live) !== live || !ev.account) return json(200, { ok: true, ignored: true });
  if (!(await rpc<boolean>("pay_event_start", { p_event_id: ev.id, p_type: ev.type, p_account_id: ev.account, p_live: live }))) return json(200, { ok: true, repeat: true });
  try {
    const find = (session: unknown, intent: unknown) =>
      rpc<Found | null>("pay_find_by_provider", { p_account_id: ev.account, p_session_id: session ?? null, p_payment_id: intent ?? null });
    if (ev.type.startsWith("checkout.session.")) {
      let p = await find(o.id, null);
      const ref = String((o.metadata as Obj | null)?.payment_ref ?? "");
      if (!p?._row && /^pay_[0-9a-f]{32}$/.test(ref)) {
        // Stripe was faster than our own write of the page: match by our reference, on the same account
        p = await rpc<Found | null>("pay_find", { p_app_id: null, p_ref: ref });
        if (p?._row && p._row.provider_account_id !== ev.account) p = null;
        if (p?._row && !p._row.provider_session_id) {
          await rpc("pay_page", { p_ref: ref, p_session_id: o.id, p_url: o.url ?? null });
          p = await rpc<Found>("pay_find", { p_app_id: null, p_ref: ref });
        }
      }
      if (p?._row && p._row.live === live) await refresh(p);
    } else if (ev.type.startsWith("refund.") || ev.type === "charge.refunded") {
      const p = await find(null, o.payment_intent);
      if (p?._row) await syncRefunds(p);
    } else if (ev.type.startsWith("charge.dispute.")) {
      const p = await find(null, o.payment_intent);
      if (p?._row) {
        const due = (o.evidence_details as Obj | null)?.due_by;
        await rpc("pay_dispute", { p_ref: p._row.ref, p_dispute: { id: o.id, status: o.status, reason: o.reason, amount: o.amount, due_by: typeof due === "number" ? new Date(due * 1000).toISOString() : null } });
      }
    } else if (ev.type === "account.updated") await syncAccount(ev.account, live);
    await rpc("pay_event_done", { p_event_id: ev.id, p_error: null });
  } catch (e) {
    await rpc("pay_event_done", { p_event_id: ev.id, p_error: errText(e) }).catch(() => {});
    console.error("pay webhook", ev.type, errText(e));
    return fail(500, "try_again", "Not handled yet."); // Stripe sends it again
  }
  await after(sendUpdates());
  return json(200, { ok: true });
}

async function tick(): Promise<Response> {
  const due = await rpc<{ expired: string[]; auto_refunds: string[]; refunds: { id: string; ref: string }[] }>("pay_due", {});
  const get = (ref: string) => rpc<Found>("pay_find", { p_app_id: null, p_ref: ref });
  let problems = 0;
  const each = async <T>(list: T[], f: (x: T) => Promise<unknown>) => {
    for (const x of list) {
      try {
        await f(x);
      } catch (e) {
        problems++;
        console.error("pay tick", errText(e));
      }
    }
  };
  await Promise.all([
    each(due.expired, async (r) => refresh(await get(r), "The payment page timed out.")),
    each(due.auto_refunds, async (r) => giveBack(await get(r))),
    each(due.refunds, async ({ ref }) => {
      const p = await get(ref);
      await syncRefunds(p); // Stripe may have it already
      const again = await get(ref);
      for (const r of (again.refunds as { reference: string; status: string; amount: number }[])) {
        if (r.status === "pending") await refund(null, ref, { reference: r.reference }, "APP", null);
      }
    }),
  ]);
  const updates = await sendUpdates();
  return json(200, { ok: true, expired: due.expired.length, auto_refunds: due.auto_refunds.length, refunds: due.refunds.length, updates, problems });
}

const limiter = new RateLimiter();
async function owner(req: Request): Promise<Response> {
  if (!limiter.hit(`owner:${clientIp(req)}`, { limit: 20, windowMs: 60_000 }).ok) return fail(429, "try_again", "Too many tries. Wait a minute.");
  const b = await req.json().catch(() => ({})) as Obj;
  const token = String(b.token ?? "");
  if (!/^[0-9a-f]{64}$/.test(token)) return fail(404, "link_ended", "This link has ended. Ask us for a new one.");
  const d = await rpc<Obj>("pay_owner_open", { p_token: token, p_email: typeof b.email === "string" ? b.email : null });
  if (!d.ok) return fail(403, "link_ended", String(d.error));
  if (d.need_email) return json(200, { restaurant: d.restaurant, need_email: true });
  const m = await syncAccount(String(d.account_id), d.live === true);
  if (b.action !== "open") return json(200, { restaurant: d.restaurant, state: m?.state ?? d.state });
  return json(200, { url: await formLink(String(d.account_id), d.live === true, token), state: m?.state });
}

const pages = () => (env("PAY_PAGES_URL") || "https://kuro-2.github.io/Restaurant-Operation-System-App/payments").replace(/\/+$/, "");
async function formLink(account: string, live: boolean, token: string): Promise<string> {
  const l = await stripe<{ url: string }>("POST", "/v2/core/account_links", {
    account,
    use_case: {
      type: "account_onboarding",
      account_onboarding: {
        // ?back=1: the owner has been through the form. A finished form ends our link, so the page must know
        // that an ended link means "done" here, not "wrong link".
        return_url: `${pages()}/owner.html?back=1#${token}`,
        refresh_url: `${pages()}/owner.html#${token}`,
        collection_options: { fields: "eventually_due" },
      },
    },
  }, { live, idempotencyKey: `form:${account}:${crypto.randomUUID()}` });
  return l.url;
}

/** The signed-in person, if they are on our team. */
async function staff(req: Request): Promise<{ email: string } | null> {
  const token = (req.headers.get("authorization") ?? "").replace(/^Bearer\s+/i, "");
  if (token.split(".").length !== 3) return null;
  const r = await globalThis.fetch(`${env("SUPABASE_URL")}/auth/v1/user`, { headers: { authorization: `Bearer ${token}`, apikey: env("SUPABASE_SERVICE_ROLE_KEY") ?? "" } });
  const u = r.ok ? await r.json().catch(() => null) as { id?: string } | null : null;
  return u?.id ? await rpc<{ email: string } | null>("pay_staff", { p_user_id: u.id }) : null;
}

async function admin(req: Request): Promise<Response> {
  const me = await staff(req);
  if (!me?.email) return fail(403, "not_on_team", "This login isn't on the payments team.");
  const b = await req.json().catch(() => ({})) as Obj;
  const live = b.live === true;
  const id = String(b.id ?? "");
  const merchant = async () => {
    const m = await rpc<Obj | null>("pay_merchant", { p_id: id });
    if (!m?.id || m.live !== live) throw new RpcError("pay: bad_request: Restaurant not found.", null, 400);
    return m;
  };
  try {
    switch (b.action) {
      case "home":
        return json(200, {
          me: me.email,
          ...await rpc<Obj>("pay_admin_home", { p_live: live }),
          looks: await rpc<Obj>("pay_admin_app_looks", { p_live: live }),
          setup: { stripe_key: hasKey(live), webhook_secret: /^whsec_/.test((env(live ? "STRIPE_LIVE_WEBHOOK_SECRET" : "STRIPE_TEST_WEBHOOK_SECRET") ?? "").trim()) },
        });
      case "payments":
        return json(200, { payments: await rpc("pay_admin_payments", { p_live: live, p_merchant_id: b.merchant_id || null, p_search: String(b.search ?? "").trim() || null, p_before: b.before || null }) });
      case "merchant_add": {
        hasKey(live) || (() => { throw new NotConfigured("no key"); })();
        const m = await rpc<Obj>("pay_admin_merchant_add", { p_actor: me.email, p_live: live, p: b });
        return json(200, { merchant: await createAccount(m, b, live) });
      }
      case "merchant_account": { // the account could not be made the first time
        const m = await merchant();
        return json(200, { merchant: m.provider_account_id ? m : await createAccount(m, b, live) });
      }
      case "merchant_check": {
        const m = await merchant();
        return json(200, { merchant: m.provider_account_id ? await syncAccount(String(m.provider_account_id), live) : m });
      }
      case "merchant_save": {
        const m = await merchant();
        if (b.accepting === true && m.provider_account_id) await syncAccount(String(m.provider_account_id), live);
        const p = Object.fromEntries(["accepting", "name", "owner_name", "owner_email", "fee_percent", "fee_fixed_cents"].filter((k) => b[k] !== undefined).map((k) => [k, b[k]]));
        return json(200, { merchant: await rpc("pay_admin_merchant_save", { p_actor: me.email, p_id: id, p }) });
      }
      case "owner_link": {
        await merchant();
        const token = [...crypto.getRandomValues(new Uint8Array(32))].map((x) => x.toString(16).padStart(2, "0")).join("");
        const hash = [...new Uint8Array(await crypto.subtle.digest("SHA-256", new TextEncoder().encode(token)))].map((x) => x.toString(16).padStart(2, "0")).join("");
        const m = await rpc("pay_admin_owner_link", { p_actor: me.email, p_id: id, p_token_hash: hash });
        return json(200, { merchant: m, url: `${pages()}/owner.html#${token}` });
      }
      case "refund": {
        const p = await rpc<Found | null>("pay_find", { p_app_id: null, p_ref: String(b.payment_id ?? "") });
        if (!p?._row || p._row.live !== live) return fail(404, "unknown_payment", "Payment not found.");
        const r = await refund(null, p._row.ref, { amount: b.amount, reference: `admin:${b.request_id}`, reason: b.reason }, "ADMIN", me.email);
        await rpc("pay_log", { p_actor: me.email, p_action: "refund", p_target: p._row.ref, p_detail: { amount: r.amount, status: r.status } });
        await after(sendUpdates());
        return json(200, r);
      }
      case "payment_check": {
        const p = await rpc<Found | null>("pay_find", { p_app_id: null, p_ref: String(b.payment_id ?? "") });
        if (!p?._row || p._row.live !== live) return fail(404, "unknown_payment", "Payment not found.");
        if (p._row.provider_payment_id) await syncRefunds(p);
        else await refresh(p);
        await after(sendUpdates());
        return json(200, { payment: shown(await rpc<Found>("pay_find", { p_app_id: null, p_ref: p._row.ref })) });
      }
      case "app_save": {
        const p = Object.fromEntries(["id", "name", "update_url", "active", "new_key", "merchants"].filter((k) => b[k] !== undefined).map((k) => [k, b[k]]));
        if (p.update_url && !(goodUrl(p.update_url) && String(p.update_url).startsWith("https://"))) return fail(400, "bad_request", "The address for updates must start with https://");
        return json(200, await rpc("pay_admin_app_save", { p_actor: me.email, p_live: live, p }));
      }
      case "app_look":
        return json(200, { look: await rpc("pay_admin_app_look", { p_actor: me.email, p_live: live, p_id: id, p_look: cleanLook(b.look) }) });
      case "demo_setup":
        return json(200, await rpc("pay_admin_demo_setup", { p_actor: me.email }));
    }
    return fail(400, "bad_request", "Unknown action.");
  } catch (e) {
    // our own team may see Stripe's words
    if (e instanceof StripeError) return fail(502, "stripe", `Stripe said: ${e.message}`);
    if (e instanceof NotConfigured) return fail(503, "not_set_up", `Add the ${live ? "live" : "test"} Stripe key in Supabase → Edge Functions → Secrets first.`);
    if (e instanceof RpcError && !/: [a-z_]+: /.test(e.message)) return fail(400, "bad_request", e.message.replace(/^\w+: /, ""));
    return problem(e);
  }
}

async function createAccount(m: Obj, p: Obj, live: boolean): Promise<unknown> {
  const a = await stripe<{ id: string }>("POST", "/v2/core/accounts", accountRequest(m, p), { live, idempotencyKey: `account:${m.id}:${(await hmacHex(String(m.id), JSON.stringify(accountRequest(m, p)))).slice(0, 12)}` });
  await rpc("pay_merchant_account", { p_id: m.id, p_account_id: a.id });
  return await syncAccount(a.id, live);
}

export async function handler(req: Request): Promise<Response> {
  if (req.method === "OPTIONS") return new Response(null, { headers: cors });
  // …/functions/v1/pay/x or /pay/x → ["x"]
  const parts = new URL(req.url).pathname.split("/").filter(Boolean);
  const path = parts.slice(parts.indexOf("pay") + 1);
  try {
    switch (path[0]) {
      case "webhook":
        return req.method === "POST" ? await webhook(req) : fail(405, "bad_request", "POST only");
      case "tick":
        return req.method === "POST" && await isInternal(req) ? await tick() : fail(401, "unknown_app", "Not allowed.");
      case "admin":
        return req.method === "POST" ? await admin(req) : fail(405, "bad_request", "POST only");
      case "owner":
        return req.method === "POST" ? await owner(req) : fail(405, "bad_request", "POST only");
    }
    const res = await forApp(req, path);
    if (res.ok) await after(sendUpdates());
    return res;
  } catch (e) {
    return problem(e);
  }
}
