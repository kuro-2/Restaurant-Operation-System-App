// The menu read itself (steps: toast-sync/handler.ts). Shared with toast-webhook, which runs it when Toast
// says a menu or stock changed.
import {
  credentials,
  eq,
  errText,
  isMissingFunction,
  report,
  rpc,
  selectRows,
  str,
} from "./platform.ts";
import { toastError, toastFetch } from "./toast.ts";
import {
  countItems,
  filterMenuForApp,
  mapDiscounts,
  menuUnchanged,
  normalizeStock,
  onlineChannels,
  stockFingerprint,
} from "./toast_menu.ts";

async function lastGoodRead(storeId: string): Promise<Record<string, unknown> | null> {
  try {
    const rows = await selectRows<{ detail: Record<string, unknown> }>(
      "integration_runs",
      `store_id=${eq(storeId)}&provider=eq.TOAST&kind=eq.MENU_CHECK&ok=is.true&order=id.desc&limit=1&select=detail`,
    );
    return rows[0]?.detail ?? null;
  } catch {
    return null; // cannot tell → do the full read
  }
}

export async function syncMenu(brandId: string, storeId: string, opts: { force?: boolean } = {}): Promise<Record<string, unknown>> {
  try {
    const c = await credentials(brandId, storeId, "TOAST");
    const settings = c.connection!.settings;

    const meta = await toastFetch(c, "/menus/v2/metadata");
    const lastUpdated = meta.status === 200 ? str((meta.body as Record<string, unknown>)?.lastUpdated) || null : null;

    const stockRes = await toastFetch(c, "/stock/v1/inventory");
    const stockOk = stockRes.status === 200;
    const stock = stockOk ? normalizeStock(stockRes.body) : [];
    const fingerprint = stockOk ? stockFingerprint(stock) : "unknown";

    if (!opts.force && stockOk && menuUnchanged(await lastGoodRead(storeId), { lastUpdated, stockFingerprint: fingerprint })) {
      await report(brandId, storeId, "TOAST", "MENU_READ", true, "Menu checked: nothing changed in Toast since the last read.", {
        last_updated: lastUpdated,
        skipped: true,
      });
      return { ok: true, skipped: true, last_updated: lastUpdated };
    }

    const menus = await toastFetch(c, "/menus/v2/menus");
    if (menus.status !== 200) throw new Error(`Menus API answered ${menus.status}: ${toastError(menus.body)}`);
    let discounts: unknown = [];
    if (settings.import_discounts !== false) {
      const d = await toastFetch(c, "/config/v2/discounts");
      if (d.status === 200) discounts = mapDiscounts(d.body);
    }

    const channels = onlineChannels(settings);
    let filtered = filterMenuForApp(menus.body, { channels, stock });
    let out: Record<string, unknown>;
    let stockMode = "database";
    try {
      out = await rpc("toast_ingest_menu", { p_store_id: storeId, p_menus: filtered.menus, p_discounts: discounts, p_stock: stock });
    } catch (e) {
      if (!isMissingFunction(e)) throw e;
      // older database: no p_stock argument → keep 86'd items off the menu instead
      stockMode = "filtered";
      filtered = filterMenuForApp(menus.body, { channels, stock, dropOutOfStock: true });
      out = await rpc("toast_ingest_menu", { p_store_id: storeId, p_menus: filtered.menus, p_discounts: discounts });
    }

    if (out && out.ok !== false) {
      const d = filtered.dropped;
      const notes = [
        d.hidden ? `${d.hidden} POS-only menus, groups or items left out` : "",
        d.unpriced ? `${d.unpriced} items without a price left out (${filtered.unpricedNames.slice(0, 3).join(", ")})` : "",
        d.out_of_stock ? `${d.out_of_stock} items 86'd in Toast` : "",
        stockOk ? "" : `stock not read (${stockRes.status})`,
      ].filter(Boolean);
      await report(brandId, storeId, "TOAST", "MENU_CHECK", true,
        `Menu read: ${countItems(filtered.menus)} items for the app${notes.length ? `; ${notes.join("; ")}` : ""}.`, {
          last_updated: lastUpdated,
          stock_fingerprint: fingerprint,
          stock_mode: stockMode,
          stock_count: stock.length,
          dropped: d,
          unpriced: filtered.unpricedNames,
        });
    }
    return out ?? { ok: false };
  } catch (e) {
    const msg = errText(e);
    await report(brandId, storeId, "TOAST", "MENU_READ", false, `Menu read failed: ${msg}`);
    return { ok: false, error: msg };
  }
}
