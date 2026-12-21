// toast-sync: READ from Toast. One restaurant's menu, stock and discounts → toast_ingest_menu.
//
//   1. GET /menus/v2/metadata  (lastUpdated)        ┐ if both match the last good read, stop here:
//   2. GET /stock/v1/inventory (86'd / counted items) ┘ nothing changed, no full menu pull.
//   3. GET /menus/v2/menus, GET /config/v2/discounts
//   4. toast_ingest_menu(p_store_id, p_menus, p_discounts, p_stock) — menus filtered to what the app may
//      sell (toast_menu.ts). When the database function has no p_stock argument yet, the call is repeated
//      without it and 86'd items are left out of the menu instead.
// Called by the database (menu sync schedule or "Sync now") and by toast-webhook (menu / stock events)
// with x-internal-token. Body: { brand_id, store_id, force? }
import { cors, isInternal, json } from "../_shared/platform.ts";
import { syncMenu } from "../_shared/toast_menu_sync.ts";

export async function handler(req: Request): Promise<Response> {
  if (req.method === "OPTIONS") return new Response(null, { headers: cors });
  if (req.method !== "POST") return json(405, { error: "POST only" });
  if (!(await isInternal(req))) return json(401, { error: "Not allowed" });
  const { brand_id, store_id, force } = await req.json().catch(() => ({}));
  if (!brand_id || !store_id) return json(400, { error: "brand_id and store_id are required" });
  return json(200, await syncMenu(brand_id, store_id, { force: force === true }));
}
