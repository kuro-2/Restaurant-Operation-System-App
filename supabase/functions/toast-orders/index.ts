// toast-orders: WRITE to Toast. Punches an app order into the restaurant's Toast POS (Orders API v2).
// The order JSON is built in the database (toast_order_payload) from the order, its selections and the
// Toast GUIDs stored when the menu was read; this function only sends it and reports the result
// (toast_order_result), so a retry from PCD Kitchen sends exactly the same order.
// Called by the database after payment is verified, with x-internal-token. Body: { brand_id, store_id, order_id }
import { credentials, cors, isInternal, json, report, rpc } from "../_shared/platform.ts";
import { toastError, toastFetch } from "../_shared/toast.ts";

Deno.serve(async (req) => {
  if (req.method === "OPTIONS") return new Response(null, { headers: cors });
  if (req.method !== "POST") return json(405, { error: "POST only" });
  if (!(await isInternal(req))) return json(401, { error: "Not allowed" });
  const { brand_id, store_id, order_id } = await req.json().catch(() => ({}));
  if (!brand_id || !store_id || !order_id) return json(400, { error: "brand_id, store_id and order_id are required" });

  try {
    const c = await credentials(brand_id, store_id, "TOAST");
    const payload = await rpc<Record<string, unknown>>("toast_order_payload", { p_order_id: order_id });
    const r = await toastFetch(c, "/orders/v2/orders", {
      method: "POST",
      body: JSON.stringify(payload),
      // Toast de-duplicates on externalId; this header also guards against a double send on retry.
      headers: { "Toast-Idempotency-Key": String(payload.externalId ?? order_id) },
    });
    if (r.status >= 200 && r.status < 300) {
      const guid = (r.body as Record<string, unknown>)?.guid as string | undefined;
      await rpc("toast_order_result", { p_order_id: order_id, p_ok: true, p_toast_guid: guid ?? null, p_error: null });
      return json(200, { ok: true, guid });
    }
    const err = `Toast answered ${r.status}: ${toastError(r.body)}`;
    await rpc("toast_order_result", { p_order_id: order_id, p_ok: false, p_toast_guid: null, p_error: err });
    return json(200, { ok: false, error: err });
  } catch (e) {
    const msg = e instanceof Error ? e.message : String(e);
    try {
      await rpc("toast_order_result", { p_order_id: order_id, p_ok: false, p_toast_guid: null, p_error: msg });
    } catch {
      await report(brand_id, store_id, "TOAST", "ORDER_WRITE", false, `Order send failed: ${msg}`, { order_id });
    }
    return json(200, { ok: false, error: msg });
  }
});
