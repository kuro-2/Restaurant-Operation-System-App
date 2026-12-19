// toast-sync: READ from Toast. Pulls one restaurant's published menus (Menus API v2) and its discounts
// (Configuration API) and hands them to the database mapper (toast_ingest_menu), which turns them into
// app categories, items, option groups and offers waiting for approval.
// Called by the database (menu sync schedule or "Sync now" in PCD Kitchen) with x-internal-token.
// Body: { brand_id, store_id }
import { credentials, cors, isInternal, json, report, rpc } from "../_shared/platform.ts";
import { toastError, toastFetch } from "../_shared/toast.ts";

Deno.serve(async (req) => {
  if (req.method === "OPTIONS") return new Response(null, { headers: cors });
  if (req.method !== "POST") return json(405, { error: "POST only" });
  if (!(await isInternal(req))) return json(401, { error: "Not allowed" });
  const { brand_id, store_id } = await req.json().catch(() => ({}));
  if (!brand_id || !store_id) return json(400, { error: "brand_id and store_id are required" });

  try {
    const c = await credentials(brand_id, store_id, "TOAST");
    const menus = await toastFetch(c, "/menus/v2/menus");
    if (menus.status !== 200) throw new Error(`Menus API answered ${menus.status}: ${toastError(menus.body)}`);
    let discounts: unknown = [];
    if (c.connection!.settings.import_discounts !== false) {
      const d = await toastFetch(c, "/config/v2/discounts");
      if (d.status === 200 && Array.isArray(d.body)) {
        discounts = (d.body as Record<string, unknown>[]).map((x) => ({
          guid: x.guid,
          name: x.name,
          active: x.active ?? true,
          type: x.type === "PERCENT" || x.type === "OPEN_PERCENT" ? "PERCENT" : x.type === "BOGO" ? "BOGO" : "FIXED",
          percentage: x.percentage,
          amount: x.amount,
        }));
      }
    }
    const out = await rpc("toast_ingest_menu", { p_store_id: store_id, p_menus: menus.body, p_discounts: discounts });
    return json(200, out);
  } catch (e) {
    const msg = e instanceof Error ? e.message : String(e);
    await report(brand_id, store_id, "TOAST", "MENU_READ", false, `Menu read failed: ${msg}`);
    return json(200, { ok: false, error: msg });
  }
});
