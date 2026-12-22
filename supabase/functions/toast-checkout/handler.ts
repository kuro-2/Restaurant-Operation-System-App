// toast-checkout: money taken up front, paid on the hosted checkout page (contract: checkout_contract.ts).
//
//   POST { action: "create", session_ref }   (app)   opens the checkout page for an order / deposit and
//                                                   returns its address; the app opens it.
//   POST { action: "verify", session_ref }   (app)   asks the provider, server to server, whether it was
//                                                   paid; only then is the order sent to the kitchen and
//                                                   Toast, or the reservation booked on OpenTable.
//   POST { action: "refund", refund_id, session_ref }   (database, x-internal-token)
//                                                   reads the refund with checkout_refund_request(refund_id),
//                                                   refunds it through refund_path and reports with
//                                                   checkout_refund_result(refund_id, ok, reference, error).
//                                                   ok=false ⇒ the database makes it a manual refund for staff.
//   POST ?action=webhook                     (provider) signed notification; re-checked with the status
//                                                   endpoint, or trusted as signed when that is down.
//
// Rules: amounts come from the database, never the app. A "paid" verdict must carry the amount (a tip
// added on the page is allowed).
//
// Tip semantics (F1, one meaning everywhere): checkout_confirm's p_verification carries
//   amount_cents   = what was charged EXCLUDING the tip, compared as-is with the session amount
//                    (clamped to the session amount when the guest paid more, e.g. a surcharge;
//                    overpaid_cents says by how much). The database must NOT subtract the tip again.
//   tip_cents      = the tip added on the page (0 when none), separately.
//   total_cents    = the amount as the provider reported it; charged_cents = everything the card was
//                    charged (amount + tip + any surcharge).
// The database records amount + tip on the payment intent / late amount, and a refund of a paid order
// includes the tip; paidCents() below caps a refund at charged_cents.
//
// A payment that arrives after the session closed (expired, cancelled,
// failed) is still reported to the database, which decides (reinstate or refund), and staff are alerted.
// Create and refund are POSTs: never retried blindly (http.ts); an unanswered create is found again by
// our reference before a second one is opened.
import {
  checkAmount,
  createPath,
  createRequest,
  parseCreate,
  parseRefund,
  parseStatus,
  refundPath,
  refundReference,
  refundRequest,
  type SessionRow,
  statusPath,
  statusPathByRef,
  type Verdict,
  webhookReference,
} from "../_shared/checkout_contract.ts";
import { isUncertain } from "../_shared/http.ts";
import {
  bool,
  type Credentials,
  cors,
  credentials,
  eq,
  errText,
  isInternal,
  isUuid,
  json,
  maybeCredentials,
  report,
  rpc,
  selectRows,
  str,
} from "../_shared/platform.ts";
import { toastError, toastFetch, uncertainStatus } from "../_shared/toast.ts";
import { MAX_PAYLOAD_BYTES, verifyToastWebhook } from "../_shared/toast_signature.ts";

export type Row = SessionRow & {
  id: string;
  brand_id: string;
  store_id: string;
  mode: string;
  status: string;
  checkout_url: string | null;
  guest_session_id: string | null;
  verification?: Record<string, unknown> | null;
  late_amount_cents?: number | null;
};

const FINAL = ["PAID", "FAILED", "CANCELLED", "EXPIRED"];
const CLOSED_UNPAID = ["FAILED", "CANCELLED", "EXPIRED"];
/** How long after a session closed we still ask the provider whether it was paid late. */
const LATE_WINDOW_MS = 48 * 3600_000;
/** A page is not opened for a session with less than this left. */
const MIN_LIFETIME_MS = 90_000;

const SORRY = "Payments are having trouble right now. Please try again in a moment.";

async function session(ref: string): Promise<Row | null> {
  const rows = await selectRows<Row>("payment_checkout_sessions", `session_ref=${eq(ref)}&select=*`);
  return rows[0] ?? null;
}

/**
 * Checkout credentials. Client id/secret fall back to the TOAST connection's. Host: settings.checkout_host
 * when set (the checkout may live on its own host), otherwise the TOAST host rules (toast.ts, by mode).
 */
export async function checkoutCreds(row: Pick<Row, "brand_id" | "store_id">): Promise<Credentials> {
  const c = await credentials(row.brand_id, row.store_id, "TOAST_CHECKOUT");
  const t = await maybeCredentials(row.brand_id, row.store_id, "TOAST");
  const s = c.connection!.settings;
  if (t) {
    c.secrets = { ...t.secrets, ...c.secrets };
    const ts = t.connection!.settings;
    const hostKeys = ["api_host", "sandbox_host", "production_host", "api_host_override"];
    const inherited = Object.fromEntries(hostKeys.filter((k) => ts[k] !== undefined && s[k] === undefined).map((k) => [k, ts[k]]));
    c.connection!.settings = { ...inherited, ...s };
  }
  const host = str(c.connection!.settings.checkout_host);
  if (host) c.connection!.settings = { ...c.connection!.settings, api_host: host, api_host_override: true };
  return c;
}

/** Hand a verdict to the database. Returns what the database now says about the session. */
async function confirm(row: Row, c: Credentials, v: Verdict, source: string): Promise<{ state: string; checkout?: unknown; note?: string }> {
  const s = c.connection!.settings;
  if (v.state === "PENDING") return { state: "PENDING" };
  const late = CLOSED_UNPAID.includes(row.status);
  let paid = v.state === "PAID";
  let reason: string | null = paid ? null : (v.reason ?? "Payment was not completed.");
  const check = paid ? checkAmount(s, v, row.amount_cents) : null;
  if (check && !check.ok && check.reason === "missing") {
    // the provider said "paid" without saying how much: not accepted; staff told to fix the contract
    await report(row.brand_id, row.store_id, "TOAST_CHECKOUT", "CHECKOUT_VERIFY", false,
      `Checkout ${row.session_ref} reported paid without an amount. Set amount_field in Integrations → Toast checkout.`, { session_ref: row.session_ref });
    return { state: "PENDING", note: "amount missing" };
  }
  const verification: Record<string, unknown> = {
    verified_by: source,
    verified_at: new Date().toISOString(),
    toast_status: v.raw_status,
    amount_cents: check?.ok ? check.amount_cents : v.amount_cents,
    total_cents: v.total_cents,
    tip_cents: v.tip_cents ?? 0,
    charged_cents: v.charged_cents,
    overpaid_cents: check?.ok ? check.overpaid_cents : undefined,
    payment_id: v.payment_id,
    card: v.card,
    late: late || undefined,
  };
  if (check && !check.ok) {
    paid = true; // money was taken: the database decides (it fails the order and must refund)
    reason = "Paid amount does not match the order total.";
    await report(row.brand_id, row.store_id, "TOAST_CHECKOUT", "CHECKOUT_AMOUNT_MISMATCH", false,
      `Checkout ${row.session_ref}: paid ${v.amount_cents} cents, expected ${row.amount_cents}. A refund is needed.`,
      { session_ref: row.session_ref, paid_cents: v.amount_cents, expected_cents: row.amount_cents });
  }
  const out = await rpc<Record<string, unknown>>("checkout_confirm", {
    p_session_ref: row.session_ref,
    p_paid: paid,
    p_verification: verification,
    p_reason: reason,
  });
  if (late && v.state === "PAID") {
    const nowStatus = str(out?.status);
    await report(row.brand_id, row.store_id, "TOAST_CHECKOUT", "CHECKOUT_LATE_PAYMENT", false,
      `A guest paid checkout ${row.session_ref} after it had ${row.status.toLowerCase()}` +
        (CLOSED_UNPAID.includes(nowStatus) ? ". Nothing was delivered yet: honour it or refund it." : "."),
      { session_ref: row.session_ref, previous_status: row.status, status_now: nowStatus || null, payment_id: v.payment_id });
  }
  return { state: v.state, checkout: out };
}

/** Ask the provider for the session's status, then confirm. */
async function verify(row: Row, c: Credentials) {
  const s = c.connection!.settings;
  const r = await toastFetch(c, statusPath(s, row.provider_session_id ?? "", row.session_ref));
  if (r.status === 404) return { state: "PENDING", note: "The provider does not know this checkout yet." };
  if (r.status !== 200) throw new Error(`Checkout status answered ${r.status}: ${toastError(r.body)}`);
  const v = parseStatus(s, r.body);
  if (v.reference && v.reference !== row.session_ref) throw new Error("The provider returned a different checkout.");
  return await confirm(row, c, v, "status_api");
}

async function webhook(req: Request): Promise<Response> {
  const declared = Number(req.headers.get("content-length") ?? "0");
  if (declared > MAX_PAYLOAD_BYTES) return json(413, { error: "Payload exceeds 2MB limit" });
  const raw = new Uint8Array(await req.arrayBuffer());
  if (raw.byteLength > MAX_PAYLOAD_BYTES) return json(413, { error: "Payload exceeds 2MB limit" });
  let body: Record<string, unknown> = {};
  try {
    body = JSON.parse(new TextDecoder().decode(raw));
  } catch {
    return json(400, { error: "bad json" });
  }
  const ref = webhookReference({}, body);
  if (!/^cs_[0-9a-f]{32}$/.test(ref)) return json(200, { ok: true, ignored: "unknown checkout" });
  const row = await session(ref);
  if (!row || row.mode === "SIMULATED") return json(200, { ok: true, ignored: "unknown checkout" }); // don't make the sender retry
  const c = await checkoutCreds(row);
  const configuredRef = webhookReference(c.connection!.settings, body);
  if (configuredRef && configuredRef !== row.session_ref) return json(400, { error: "reference mismatch" });
  const secret = c.secrets.webhook_secret;
  if (!secret) return json(503, { error: "Webhook secret not set" });
  const sig = await verifyToastWebhook({
    secret,
    body: raw,
    signatureHeader: req.headers.get("toast-signature"),
    timestampHeader: req.headers.get("toast-timestamp"),
  });
  if (!sig.ok) return json(sig.status, { error: sig.reason });
  if (row.status === "PAID") return json(200, { ok: true, state: "PAID" });
  try {
    const res = await verify(row, c); // re-check with the provider rather than trusting the body
    return json(200, { ok: true, state: res.state });
  } catch (e) {
    // status endpoint unavailable: the body is signed, so it is trusted for the verdict
    const v = parseStatus(c.connection!.settings, body);
    if (v.reference && v.reference !== row.session_ref) return json(400, { error: "reference mismatch" });
    const res = await confirm(row, c, v, "signed_webhook");
    return json(200, { ok: true, state: res.state, note: errText(e) });
  }
}

async function create(row: Row, c: Credentials): Promise<Response> {
  if (row.status === "OPEN" && row.checkout_url) return json(200, { ok: true, checkout_url: row.checkout_url });
  if (row.status !== "CREATED") return json(409, { error: "This checkout is finished." });
  if (Date.parse(row.expires_at) - Date.now() < MIN_LIFETIME_MS) {
    return json(409, { error: "This checkout timed out. Please start again." });
  }
  const s = c.connection!.settings;

  // A create whose answer was lost earlier: find the page by our reference instead of opening a second one.
  const byRef = (bool(s.lookup_before_create) ?? true) ? statusPathByRef(s, row.session_ref) : null;
  if (byRef) {
    const found = await toastFetch(c, byRef).catch(() => null);
    if (found?.status === 200) {
      try {
        const page = parseCreate(s, found.body);
        const out = await rpc("checkout_set_page", { p_session_ref: row.session_ref, p_url: page.url, p_provider_session_id: page.id || null });
        return json(200, { ok: true, checkout_url: page.url, checkout: out, reused: true });
      } catch { /* no page address in the status answer: create one */ }
    }
  }

  let extra: { orderNumber?: number; guestEmail?: string } = {};
  if (row.order_id) {
    const [o] = await selectRows<{ order_number: number | null; guest_email: string | null }>(
      "orders",
      `id=${eq(row.order_id)}&select=order_number,guest_email`,
    ).catch(() => []);
    extra = { orderNumber: o?.order_number ?? undefined, guestEmail: o?.guest_email || undefined };
  }
  const guid = c.store?.toast_restaurant_guid || (c.connection!.store_id ? str(s.restaurant_guid) : "");
  let r;
  try {
    r = await toastFetch(c, createPath(s), {
      method: "POST",
      body: JSON.stringify(createRequest(s, row, guid, extra)),
      headers: { "Idempotency-Key": row.session_ref },
    }, { providerDedupes: s.create_dedupes === true });
  } catch (e) {
    if (isUncertain(e)) throw new Error(`Checkout create unanswered (${errText(e)}); the next try looks it up first.`);
    throw e;
  }
  if (uncertainStatus(r.status)) throw new Error(`Checkout create answered ${r.status}; the next try looks it up first.`);
  if (r.status < 200 || r.status >= 300) throw new Error(`Checkout create answered ${r.status}: ${toastError(r.body)}`);
  const page = parseCreate(s, r.body);
  const out = await rpc("checkout_set_page", { p_session_ref: row.session_ref, p_url: page.url, p_provider_session_id: page.id || null });
  return json(200, { ok: true, checkout_url: page.url, checkout: out });
}

/** What checkout_refund_request(p_refund_id) returns (migration 20261222000100). */
export type RefundRequest = {
  refund_id: string;
  brand_id: string;
  store_id: string;
  amount_cents: number;
  currency?: string | null;
  method: string; // TOAST_API | MANUAL | SIMULATED | GIFT_CARD | DEMO
  status: string; // psp_refund_status: PENDING | SUCCEEDED | ...
  session_ref: string | null;
  provider_session_id: string | null;
  provider_payment_id: string | null;
  refund_path: string | null;
};

/** Most the guest paid on a session (the page may have added a tip; a late payment has its own amount). */
export function paidCents(row: Row): number {
  const v = (row.verification ?? {}) as Record<string, unknown>;
  const n = (x: unknown) => (typeof x === "number" && Number.isFinite(x) ? x : 0);
  return Math.max(
    row.amount_cents,
    n(v.charged_cents),
    n(v.total_cents),
    n(v.amount_cents) + n(v.overpaid_cents) + n(v.tip_cents),
    n(row.late_amount_cents),
  );
}

/** Tell the database how a refund went: checkout_refund_result(p_refund_id, p_ok, p_reference, p_error). */
async function refundResult(refundId: string, ok: boolean, reference: string | null, error: string | null) {
  return await rpc("checkout_refund_result", { p_refund_id: refundId, p_ok: ok, p_reference: reference, p_error: error });
}

/**
 * Refund one order_refunds_and_disputes row through the checkout contract. Everything (amount, session,
 * provider ids) comes from the database via checkout_refund_request; the result goes back through
 * checkout_refund_result. ok=false makes the database turn it into a MANUAL refund for staff.
 */
export async function refund(refundId: string, sessionRefHint: string | null): Promise<Response> {
  const d = await rpc<RefundRequest>("checkout_refund_request", { p_refund_id: refundId });
  if (!d?.refund_id) return json(404, { ok: false, error: "Refund not found." });
  if (sessionRefHint && d.session_ref && sessionRefHint !== d.session_ref) {
    return json(400, { ok: false, error: "The refund belongs to another checkout." });
  }
  if (d.status !== "PENDING" || d.method !== "TOAST_API") {
    // settled already (simulator, staff, an earlier call) or not ours to send
    return json(200, { ok: true, skipped: `refund is ${String(d.status).toLowerCase()} (${String(d.method).toLowerCase()})` });
  }
  const fail = async (error: string, extra: Record<string, unknown> = {}) => {
    await refundResult(refundId, false, null, error);
    return json(200, { ok: false, state: "FAILED", error, ...extra });
  };
  const amount = Number(d.amount_cents);
  if (!Number.isInteger(amount) || amount <= 0) return await fail("The refund amount is not whole cents above 0.");
  if (!d.session_ref) return await fail("No paid Toast checkout was found for this refund.");
  const row = await session(d.session_ref);
  if (!row) return await fail("The checkout for this refund was not found.");
  if (row.mode === "SIMULATED") return await fail("This checkout was simulated; settle the refund in the app.");
  if (amount > paidCents(row)) return await fail("The refund is larger than what was paid on this checkout.");

  const c = await checkoutCreds(row);
  const s = c.connection!.settings;
  const target = {
    ...row,
    provider_session_id: d.provider_session_id ?? row.provider_session_id,
    provider_payment_id: d.provider_payment_id ?? row.provider_payment_id,
  };
  const ref = refundReference(refundId);
  let res;
  try {
    res = await toastFetch(c, refundPath({ ...s, refund_path: str(d.refund_path) || s.refund_path }, target), {
      method: "POST",
      body: JSON.stringify(refundRequest(target, amount, "Refund", ref, d.currency || "USD")),
      headers: { "Idempotency-Key": ref },
    }, { providerDedupes: s.refund_dedupes === true });
  } catch (e) {
    return await fail(
      isUncertain(e)
        ? `Toast did not answer the refund (${errText(e)}). Check the payment in Toast before refunding it by hand.`
        : errText(e),
      { uncertain: isUncertain(e), refund_ref: ref },
    );
  }
  if (uncertainStatus(res.status)) {
    return await fail(`Toast answered the refund with ${res.status}. Check the payment in Toast before refunding it by hand.`, {
      uncertain: true,
      refund_ref: ref,
    });
  }
  const v = parseRefund(s, res.status, res.body);
  if (v.state === "FAILED") return await fail(v.reason ?? "Toast did not refund it.", { refund_ref: ref, raw_status: v.raw_status });
  // REFUNDED, or accepted and still processing at Toast (PENDING): the request went through
  const reference = v.refund_id || ref;
  const out = await refundResult(refundId, true, reference, null);
  return json(200, { ok: true, state: v.state, refund_id: v.refund_id, reference, amount_cents: amount, refund: out });
}

export async function handler(req: Request): Promise<Response> {
  if (req.method === "OPTIONS") return new Response(null, { headers: cors });
  if (req.method !== "POST") return json(405, { error: "POST only" });
  const url = new URL(req.url);
  if (url.searchParams.get("action") === "webhook") return webhook(req);

  const body = await req.json().catch(() => ({})) as Record<string, unknown>;
  const { action, session_ref } = body as { action?: string; session_ref?: string };

  if (action === "refund") {
    // { action: "refund", refund_id, session_ref } from the database (app.refund_create), internal only
    if (!(await isInternal(req))) return json(401, { error: "Not allowed" });
    const refundId = body.refund_id;
    if (!isUuid(refundId)) return json(400, { error: "refund_id is required." });
    const hint = typeof session_ref === "string" && /^cs_[0-9a-f]{32}$/.test(session_ref) ? session_ref : null;
    try {
      return await refund(refundId, hint);
    } catch (e) {
      const msg = errText(e);
      try {
        await refundResult(refundId, false, null, msg);
      } catch (e2) {
        console.error("checkout_refund_result failed", e2);
      }
      return json(200, { ok: false, error: msg });
    }
  }

  if (typeof session_ref !== "string" || !/^cs_[0-9a-f]{32}$/.test(session_ref)) return json(400, { error: "Unknown checkout." });
  const row = await session(session_ref);
  if (!row) return json(404, { error: "Unknown checkout." });

  if (row.mode === "SIMULATED") return json(400, { error: "This checkout is simulated; it is completed in the app." });

  try {
    const c = await checkoutCreds(row);
    if (action === "create") return await create(row, c);
    if (action === "verify") {
      const closedAt = Date.parse(row.expires_at);
      const askLate = CLOSED_UNPAID.includes(row.status) && Date.now() - closedAt < LATE_WINDOW_MS;
      if (FINAL.includes(row.status) && !askLate) {
        return json(200, { ok: true, state: row.status, checkout: await rpc("checkout_status", { p_session_ref: row.session_ref }) });
      }
      const res = await verify(row, c);
      if (askLate && res.state !== "PAID") {
        return json(200, { ok: true, state: row.status, checkout: await rpc("checkout_status", { p_session_ref: row.session_ref }) });
      }
      return json(200, { ok: true, ...res });
    }
    return json(400, { error: "Unknown action." });
  } catch (e) {
    await report(row.brand_id, row.store_id, "TOAST_CHECKOUT", action === "create" ? "CHECKOUT_CREATE" : "CHECKOUT_VERIFY", false, errText(e), {
      session_ref: row.session_ref,
    });
    return json(502, { error: SORRY });
  }
}
