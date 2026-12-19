// toast-checkout: payments through Toast's hosted checkout.
//
//   POST { action: "create", session_ref }   (app)   opens a Toast checkout for an order / deposit and
//                                                   returns the page address; the app opens it.
//   POST { action: "verify", session_ref }   (app)   asks Toast, server to server, whether it was paid;
//                                                   only then is the order sent to the kitchen and Toast,
//                                                   or the reservation booked.
//   POST ?action=webhook&brand=<slug>        (Toast) signed notification; re-checked with Toast.
//
// The session reference (cs_…) is unguessable and is the only thing the app sends. Amounts come from the
// database, never from the app. The field names of Toast's contract are configurable (checkout_contract.ts).
import { createRequest, parseCreate, parseStatus, type SessionRow, statusPath } from "../_shared/checkout_contract.ts";
import { type Credentials, cors, credentials, json, report, rpc, str } from "../_shared/platform.ts";
import { toastError, toastFetch } from "../_shared/toast.ts";
import { verifyToastWebhook } from "../_shared/toast_signature.ts";

type Row = SessionRow & {
  id: string;
  brand_id: string;
  store_id: string;
  mode: string;
  status: string;
  provider_session_id: string | null;
  checkout_url: string | null;
  guest_session_id: string | null;
};

async function session(ref: string): Promise<Row | null> {
  const url = `${Deno.env.get("SUPABASE_URL")}/rest/v1/payment_checkout_sessions?session_ref=eq.${encodeURIComponent(ref)}&select=*`;
  const key = Deno.env.get("SUPABASE_SERVICE_ROLE_KEY")!;
  const r = await fetch(url, { headers: { apikey: key, authorization: `Bearer ${key}` } });
  const rows = await r.json();
  return Array.isArray(rows) && rows.length ? rows[0] as Row : null;
}

/** Checkout credentials; falls back to the Toast connection's client id/secret when the checkout has none. */
async function checkoutCreds(row: Row): Promise<Credentials> {
  const c = await credentials(row.brand_id, row.store_id, "TOAST_CHECKOUT");
  if (!c.secrets.client_id) {
    try {
      const t = await credentials(row.brand_id, row.store_id, "TOAST");
      c.secrets = { ...t.secrets, ...c.secrets };
      c.connection!.settings = { api_host: t.connection!.settings.api_host, ...c.connection!.settings };
    } catch { /* reported below */ }
  }
  const s = c.connection!.settings;
  if (s.checkout_host) c.connection!.settings = { ...s, api_host: s.checkout_host };
  return c;
}

async function verify(row: Row, c: Credentials) {
  const s = c.connection!.settings;
  const r = await toastFetch(c, statusPath(s, row.provider_session_id ?? "", row.session_ref));
  if (r.status === 404) return { state: "PENDING" as const, note: "Toast does not know this checkout yet." };
  if (r.status !== 200) throw new Error(`Toast answered ${r.status}: ${toastError(r.body)}`);
  const v = parseStatus(s, r.body);
  if (v.reference && v.reference !== row.session_ref) throw new Error("Toast returned a different checkout.");
  if (v.state === "PENDING") return { state: v.state };
  const out = await rpc("checkout_confirm", {
    p_session_ref: row.session_ref,
    p_paid: v.state === "PAID",
    p_verification: {
      verified_by: "toast_status_api",
      verified_at: new Date().toISOString(),
      toast_status: v.raw_status,
      amount_cents: v.amount_cents,
      payment_id: v.payment_id,
      card: v.card,
    },
    p_reason: v.state === "PAID" ? null : (v.reason ?? "Payment was not completed."),
  });
  return { state: v.state, checkout: out };
}

Deno.serve(async (req) => {
  if (req.method === "OPTIONS") return new Response(null, { headers: cors });
  if (req.method !== "POST") return json(405, { error: "POST only" });
  const url = new URL(req.url);

  // ---- Toast → us ---------------------------------------------------------------------------------
  if (url.searchParams.get("action") === "webhook") {
    const raw = new Uint8Array(await req.arrayBuffer());
    let body: Record<string, unknown> = {};
    try {
      body = JSON.parse(new TextDecoder().decode(raw));
    } catch {
      return json(400, { error: "bad json" });
    }
    const ref = str(body.externalReference) || str((body.metadata as Record<string, unknown>)?.session_ref) || str(body.reference);
    const row = ref ? await session(ref) : null;
    if (!row) return json(200, { ok: true, ignored: "unknown checkout" }); // nothing to do; don't make Toast retry
    const c = await checkoutCreds(row);
    const secret = c.secrets.webhook_secret;
    if (!secret) return json(503, { error: "Webhook secret not set" });
    const v = await verifyToastWebhook({
      secret,
      body: raw,
      signatureHeader: req.headers.get("toast-signature"),
      timestampHeader: req.headers.get("toast-timestamp"),
    });
    if (!v.ok) return json(v.status, { error: v.reason });
    try {
      // Re-check with Toast rather than trusting the notification body.
      const res = await verify(row, c);
      return json(200, { ok: true, state: res.state });
    } catch (e) {
      // Status endpoint unavailable: fall back to the signed body.
      const p = parseStatus(c.connection!.settings, body);
      if (p.state !== "PENDING") {
        await rpc("checkout_confirm", {
          p_session_ref: row.session_ref,
          p_paid: p.state === "PAID",
          p_verification: { verified_by: "signed_webhook", amount_cents: p.amount_cents, payment_id: p.payment_id, card: p.card },
          p_reason: p.state === "PAID" ? null : (p.reason ?? "Payment was not completed."),
        });
      }
      return json(200, { ok: true, state: p.state, note: String(e) });
    }
  }

  // ---- app → us -----------------------------------------------------------------------------------
  const { action, session_ref } = await req.json().catch(() => ({}));
  if (typeof session_ref !== "string" || !/^cs_[0-9a-f]{32}$/.test(session_ref)) return json(400, { error: "Unknown checkout." });
  const row = await session(session_ref);
  if (!row) return json(404, { error: "Unknown checkout." });
  if (row.mode === "SIMULATED") return json(400, { error: "This checkout is simulated; it is completed in the app." });

  try {
    const c = await checkoutCreds(row);
    if (action === "create") {
      if (row.status === "OPEN" && row.checkout_url) return json(200, { ok: true, checkout_url: row.checkout_url });
      if (row.status !== "CREATED") return json(409, { error: "This checkout is finished." });
      let extra: { orderNumber?: number; guestEmail?: string } = {};
      if (row.order_id) {
        const o = await rpc<Record<string, unknown>>("toast_order_payload", { p_order_id: row.order_id }).catch(() => null);
        const cust = ((o?.checks as Record<string, unknown>[] | undefined)?.[0]?.customer ?? {}) as Record<string, unknown>;
        extra = { guestEmail: str(cust.email) || undefined };
      }
      const s = c.connection!.settings;
      const guid = str(s.restaurant_guid) || c.store?.toast_restaurant_guid || "";
      const r = await toastFetch(c, str(s.create_path, "/checkout/v1/sessions"), {
        method: "POST",
        body: JSON.stringify(createRequest(s, row, guid, extra)),
        headers: { "Toast-Idempotency-Key": row.session_ref },
      });
      if (r.status < 200 || r.status >= 300) throw new Error(`Toast answered ${r.status}: ${toastError(r.body)}`);
      const page = parseCreate(s, r.body);
      const out = await rpc("checkout_set_page", { p_session_ref: row.session_ref, p_url: page.url, p_provider_session_id: page.id || null });
      return json(200, { ok: true, checkout_url: page.url, checkout: out });
    }
    if (action === "verify") {
      if (["PAID", "FAILED", "CANCELLED", "EXPIRED"].includes(row.status)) {
        return json(200, { ok: true, state: row.status, checkout: await rpc("checkout_status", { p_session_ref: row.session_ref }) });
      }
      const res = await verify(row, c);
      return json(200, { ok: true, ...res });
    }
    return json(400, { error: "Unknown action." });
  } catch (e) {
    const msg = e instanceof Error ? e.message : String(e);
    await report(row.brand_id, row.store_id, "TOAST_CHECKOUT", action === "create" ? "CHECKOUT_CREATE" : "CHECKOUT_VERIFY", false, msg, {
      session_ref: row.session_ref,
    });
    return json(502, { error: "Payments are having trouble right now. Please try again in a moment." });
  }
});
