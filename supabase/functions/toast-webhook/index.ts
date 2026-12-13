// Toast webhook ingress (replaces the Go realtime_edge HTTP listener on Supabase).
// POST /functions/v1/toast-webhook?brand=<brand_slug>
// Verifies Base64 HMAC-SHA256 signature, ±5 min drift, 2 MB cap, then stores the event
// idempotently (unique brand_id + event_guid) via public.ingest_toast_webhook (service role).
//
// Secrets (supabase secrets set ...):
//   TOAST_WEBHOOK_SECRET   – shared secret from the Toast partner portal
//   SUPABASE_URL / SUPABASE_SERVICE_ROLE_KEY are injected automatically by Supabase.
import { MAX_PAYLOAD_BYTES, verifyToastWebhook } from "../_shared/toast_signature.ts";

const json = (status: number, body: unknown) =>
  new Response(JSON.stringify(body), { status, headers: { "content-type": "application/json" } });

Deno.serve(async (req) => {
  if (req.method !== "POST") return json(405, { error: "POST only" });

  const declared = Number(req.headers.get("content-length") ?? "0");
  if (declared > MAX_PAYLOAD_BYTES) return json(413, { error: "Payload exceeds 2MB limit" });

  const secret = Deno.env.get("TOAST_WEBHOOK_SECRET");
  if (!secret) return json(503, { error: "TOAST_WEBHOOK_SECRET not configured" });

  const body = new Uint8Array(await req.arrayBuffer());
  const verdict = await verifyToastWebhook({
    secret,
    body,
    signatureHeader: req.headers.get("toast-signature"),
    timestampHeader: req.headers.get("toast-timestamp"),
  });
  if (!verdict.ok) return json(verdict.status, { error: verdict.reason });

  let event: Record<string, unknown>;
  try {
    event = JSON.parse(new TextDecoder().decode(body));
  } catch {
    return json(400, { error: "Body is not JSON" });
  }

  const supabaseUrl = Deno.env.get("SUPABASE_URL")!;
  const serviceKey = Deno.env.get("SUPABASE_SERVICE_ROLE_KEY")!;
  const slug = new URL(req.url).searchParams.get("brand") ?? "pips";

  const rpc = async (fn: string, args: unknown) => {
    const r = await fetch(`${supabaseUrl}/rest/v1/rpc/${fn}`, {
      method: "POST",
      headers: { apikey: serviceKey, authorization: `Bearer ${serviceKey}`, "content-type": "application/json" },
      body: JSON.stringify(args),
    });
    if (!r.ok) throw new Error(`${fn} failed: ${r.status} ${await r.text()}`);
    return r.json();
  };

  try {
    const brand = await rpc("brand_by_slug", { p_slug: slug });
    if (!brand?.id) return json(404, { error: "Unknown brand" });
    const result = await rpc("ingest_toast_webhook", {
      p_brand_id: brand.id,
      p_event: event,
      p_bytes: body.byteLength,
      p_signature_valid: true,
      p_toast_ts: verdict.timestamp.toISOString(),
    });
    // Toast expects a fast 2xx; processing happens asynchronously from toast_webhook_events.
    return json(200, result);
  } catch (e) {
    console.error(e);
    return json(500, { error: "ingest failed" });
  }
});
