// toast-sync: READ from Toast. One restaurant's menu, stock and discounts.
//
// Body (x-internal-token): { brand_id, store_id, action?: "menu" | "menu_stock", force?, inventory?, full? }
//
// action "menu" (default; database menu schedule, "Sync now", toast-webhook menu events):
//   1. GET /menus/v2/metadata  (lastUpdated)        ┐ both match the last good read ⇒ stop here.
//   2. GET /stock/v1/inventory (86'd / counted items) ┘ only the stock changed ⇒ toast_ingest_stock(full).
//   3. GET /menus/v2/menus, GET /config/v2/discounts
//   4. toast_ingest_menu(p_store_id, p_menus, p_discounts, p_stock) — p_menus is Toast's answer untouched;
//      the database applies visibility, menu picks, serving times, prices (SIZE_PRICE ⇒ price_is_from).
//      p_stock is null when the Stock API could not be read.
// action "menu_stock" (stock polls, toast-webhook stock events):
//   toast_ingest_stock(p_store_id, p_inventory, p_full) — `inventory` given ⇒ just those rows
//   (p_full = full === true); none ⇒ GET /stock/v1/inventory and p_full = true.
import { cors, isInternal, json } from "../_shared/platform.ts";
import { syncMenu, syncStock } from "../_shared/toast_menu_sync.ts";

export async function handler(req: Request): Promise<Response> {
  if (req.method === "OPTIONS") return new Response(null, { headers: cors });
  if (req.method !== "POST") return json(405, { error: "POST only" });
  if (!(await isInternal(req))) return json(401, { error: "Not allowed" });
  const { brand_id, store_id, force, action, inventory, full } = await req.json().catch(() => ({}));
  if (!brand_id || !store_id) return json(400, { error: "brand_id and store_id are required" });
  if (action === "menu_stock") return json(200, await syncStock(brand_id, store_id, { inventory, full: full === true }));
  if (action !== undefined && action !== "menu") return json(400, { error: "Unknown action" });
  return json(200, await syncMenu(brand_id, store_id, { force: force === true }));
}
