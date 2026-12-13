// Toast Loyalty partner endpoint (Toast calls US during checkout at the POS).
// POST /functions/v1/toast-loyalty?brand=<brand_slug>
// Supports the 7 transaction types: LOYALTY_SEARCH, LOYALTY_INQUIRE, LOYALTY_VALIDATE,
// LOYALTY_REDEEM, LOYALTY_ACCRUE, LOYALTY_REVERSE, LOYALTY_SIGNUP (+ TRANSFER velocity guard).
// Unknown identifiers answer HTTP 404 { errorCode: "ERROR_ACCOUNT_INVALID" } as Toast requires.
//
// Auth: Toast signs loyalty requests with the same HMAC scheme as webhooks.
//   TOAST_LOYALTY_SECRET – shared secret (falls back to TOAST_WEBHOOK_SECRET)
import { verifyToastWebhook } from "../_shared/toast_signature.ts";

const json = (status: number, body: unknown) =>
  new Response(JSON.stringify(body), { status, headers: { "content-type": "application/json" } });

Deno.serve(async (req) => {
  if (req.method !== "POST") return json(405, { error: "POST only" });
  const secret = Deno.env.get("TOAST_LOYALTY_SECRET") ?? Deno.env.get("TOAST_WEBHOOK_SECRET");
  if (!secret) return json(503, { error: "Loyalty secret not configured" });

  const body = new Uint8Array(await req.arrayBuffer());
  const verdict = await verifyToastWebhook({
    secret,
    body,
    signatureHeader: req.headers.get("toast-signature"),
    timestampHeader: req.headers.get("toast-timestamp"),
  });
  if (!verdict.ok) return json(verdict.status, { errorCode: "ERROR_UNAUTHORIZED", message: verdict.reason });

  let request: Record<string, unknown>;
  try {
    request = JSON.parse(new TextDecoder().decode(body));
  } catch {
    return json(400, { errorCode: "ERROR_INVALID_REQUEST" });
  }

  const supabaseUrl = Deno.env.get("SUPABASE_URL")!;
  const serviceKey = Deno.env.get("SUPABASE_SERVICE_ROLE_KEY")!;
  const headers = { apikey: serviceKey, authorization: `Bearer ${serviceKey}`, "content-type": "application/json" };
  const slug = new URL(req.url).searchParams.get("brand") ?? "pips";

  const brandRes = await fetch(`${supabaseUrl}/rest/v1/rpc/brand_by_slug`, {
    method: "POST", headers, body: JSON.stringify({ p_slug: slug }),
  });
  const brand = await brandRes.json();
  if (!brand?.id) return json(404, { errorCode: "ERROR_ACCOUNT_INVALID" });

  const r = await fetch(`${supabaseUrl}/rest/v1/rpc/toast_loyalty_request`, {
    method: "POST", headers, body: JSON.stringify({ p_brand_id: brand.id, p_request: request }),
  });
  if (!r.ok) {
    console.error(await r.text());
    return json(500, { errorCode: "ERROR_INTERNAL" });
  }
  const out = await r.json() as { http_status: number; body: unknown };
  return json(out.http_status ?? 200, out.body);
});
