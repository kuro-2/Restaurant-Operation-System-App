// Toast Loyalty partner endpoint (Toast calls US during checkout at the POS).
// POST /functions/v1/toast-loyalty?brand=<brand_slug>
// The 7 transaction types (SEARCH, INQUIRE, VALIDATE, REDEEM, ACCRUE, REVERSE, SIGNUP, + TRANSFER
// velocity guard) are answered by the database (toast_loyalty_request). Unknown identifiers answer
// HTTP 404 { errorCode: "ERROR_ACCOUNT_INVALID" } as Toast requires.
//
// NOT LIVE until Toast certifies PCD for its Loyalty partner program (standard API access does not
// include it). How Toast authenticates these calls must be confirmed against Toast's Loyalty Integration
// spec at onboarding; until then this endpoint:
//   • answers 503 unless switched on (TOAST connection setting loyalty_enabled = true, or the function
//     secret TOAST_LOYALTY_ENABLED=true);
//   • checks a Base64 HMAC-SHA256 Toast-Signature with the connection secret 'loyalty_secret' (or the
//     TOAST_LOYALTY_SECRET function secret) — the same scheme as webhooks, which is an assumption.
import { env, json, maybeCredentials, rpc } from "../_shared/platform.ts";
import { MAX_PAYLOAD_BYTES, verifyToastWebhook } from "../_shared/toast_signature.ts";

export async function handler(req: Request): Promise<Response> {
  if (req.method !== "POST") return json(405, { error: "POST only" });
  const declared = Number(req.headers.get("content-length") ?? "0");
  if (declared > MAX_PAYLOAD_BYTES) return json(413, { errorCode: "ERROR_INVALID_REQUEST" });
  const slug = new URL(req.url).searchParams.get("brand");
  if (!slug || !/^[a-z0-9-]{2,40}$/.test(slug)) return json(400, { errorCode: "ERROR_INVALID_REQUEST", message: "brand is required" });

  let brand: { id?: string } | null = null;
  try {
    brand = await rpc<{ id?: string }>("brand_by_slug", { p_slug: slug });
  } catch {
    return json(500, { errorCode: "ERROR_INTERNAL" });
  }
  if (!brand?.id) return json(404, { errorCode: "ERROR_ACCOUNT_INVALID" });

  const conn = await maybeCredentials(brand.id, null, "TOAST");
  const enabled = conn?.connection?.settings.loyalty_enabled === true || env("TOAST_LOYALTY_ENABLED") === "true";
  if (!enabled) return json(503, { errorCode: "ERROR_INTERNAL", message: "Loyalty is not switched on for this brand." });
  const secret = conn?.secrets.loyalty_secret || env("TOAST_LOYALTY_SECRET");
  if (!secret) return json(503, { errorCode: "ERROR_INTERNAL", message: "Loyalty secret not configured" });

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

  try {
    const out = await rpc<{ http_status: number; body: unknown }>("toast_loyalty_request", { p_brand_id: brand.id, p_request: request });
    return json(out?.http_status ?? 200, out?.body ?? {});
  } catch (e) {
    console.error(e);
    return json(500, { errorCode: "ERROR_INTERNAL" });
  }
}
