// The menu and stock reads themselves (steps: toast-sync/handler.ts). Shared with toast-webhook, which runs
// them when Toast says a menu or stock changed.
//
// Contracts (migration 20261222000300, service_role only):
//   toast_ingest_menu(p_store_id uuid, p_menus jsonb, p_discounts jsonb, p_stock jsonb)
//     p_menus  = Toast's Menus v2 answer, untouched (the database applies visibility, menu picks, serving
//                times, open/$0 prices and SIZE_PRICE "from" prices itself)
//     p_stock  = Stock API rows, applied as the FULL inventory; NULL when the stock read failed
//   toast_ingest_stock(p_store_id uuid, p_inventory jsonb, p_full boolean)
//     stock-only: p_full = true for a whole /stock/v1/inventory read, false for a webhook's changed rows
import { credentials, eq, errText, report, rpc, selectRows, str } from "./platform.ts";
import { toastError, toastFetch } from "./toast.ts";
import {
  countItems,
  mapDiscounts,
  menuUnchanged,
  normalizeStock,
  onlyStockChanged,
  stockFingerprint,
  stockList,
  type StockRow,
} from "./toast_menu.ts";

type Obj = Record<string, unknown>;

async function lastGoodRead(storeId: string): Promise<Obj | null> {
  try {
    const rows = await selectRows<{ detail: Obj }>(
      "integration_runs",
      `store_id=${eq(storeId)}&provider=eq.TOAST&kind=eq.MENU_CHECK&ok=is.true&order=id.desc&limit=1&select=detail`,
    );
    return rows[0]?.detail ?? null;
  } catch {
    return null; // cannot tell → do the full read
  }
}

/** Whole inventory from the Stock API, or null when it could not be read. */
async function readInventory(c: Awaited<ReturnType<typeof credentials>>): Promise<{ rows: StockRow[] | null; status: number }> {
  const r = await toastFetch(c, "/stock/v1/inventory");
  return { rows: r.status === 200 ? normalizeStock(r.body) : null, status: r.status };
}

async function ingestStock(storeId: string, rows: StockRow[], full: boolean): Promise<Obj> {
  return (await rpc<Obj>("toast_ingest_stock", { p_store_id: storeId, p_inventory: rows, p_full: full })) ?? { ok: false };
}

export async function syncMenu(brandId: string, storeId: string, opts: { force?: boolean } = {}): Promise<Obj> {
  try {
    const c = await credentials(brandId, storeId, "TOAST");
    const settings = c.connection!.settings;

    const meta = await toastFetch(c, "/menus/v2/metadata");
    const lastUpdated = meta.status === 200 ? str((meta.body as Obj)?.lastUpdated) || null : null;

    const inv = await readInventory(c);
    const stock = inv.rows;
    const fingerprint = stock ? stockFingerprint(stock) : "unknown";
    const last = opts.force ? null : await lastGoodRead(storeId);

    if (!opts.force && stock && menuUnchanged(last, { lastUpdated, stockFingerprint: fingerprint })) {
      await report(brandId, storeId, "TOAST", "MENU_READ", true, "Menu checked: nothing changed in Toast since the last read.", {
        last_updated: lastUpdated,
        skipped: true,
      });
      return { ok: true, skipped: true, last_updated: lastUpdated };
    }

    if (!opts.force && stock && onlyStockChanged(last, { lastUpdated, stockFingerprint: fingerprint })) {
      // same menu, new sold-outs / counts: no full menu pull
      const out = await ingestStock(storeId, stock, true);
      if (out.ok !== false) {
        await report(brandId, storeId, "TOAST", "MENU_CHECK", true, "Menu unchanged in Toast; stock updated.", {
          last_updated: lastUpdated,
          stock_fingerprint: fingerprint,
          stock_count: stock.length,
          stock_only: true,
        });
      }
      return { ...out, stock_only: true };
    }

    const menus = await toastFetch(c, "/menus/v2/menus");
    if (menus.status !== 200) throw new Error(`Menus API answered ${menus.status}: ${toastError(menus.body)}`);
    let discounts: unknown = [];
    if (settings.import_discounts !== false) {
      const d = await toastFetch(c, "/config/v2/discounts");
      if (d.status === 200) discounts = mapDiscounts(d.body);
    }

    // Toast's menu exactly as sent; the database decides what is shown and how it is priced.
    const out = await rpc<Obj>("toast_ingest_menu", {
      p_store_id: storeId,
      p_menus: menus.body,
      p_discounts: discounts,
      p_stock: stock, // null when not read: Toast sold-outs already recorded stay as they are
    });

    if (out && out.ok !== false) {
      const published = Number(out.items_published ?? NaN);
      await report(brandId, storeId, "TOAST", "MENU_CHECK", true,
        `Menu read: ${Number.isFinite(published) ? published : "?"} of ${countItems(menus.body)} Toast items in the app` +
          (stock ? "." : `; stock not read (${inv.status}).`), {
          last_updated: lastUpdated,
          stock_fingerprint: fingerprint,
          stock_count: stock?.length ?? null,
          toast_items: countItems(menus.body),
          items_published: Number.isFinite(published) ? published : null,
        });
    }
    return out ?? { ok: false };
  } catch (e) {
    const msg = errText(e);
    await report(brandId, storeId, "TOAST", "MENU_READ", false, `Menu read failed: ${msg}`);
    return { ok: false, error: msg };
  }
}

/**
 * Stock only ('menu_stock'). With `inventory` (rows from a stock webhook) only those rows change
 * (p_full = false unless `full`); without it the whole Stock API inventory is read (p_full = true) and the
 * change-detection fingerprint is moved on, so the next menu check does not redo it.
 */
export async function syncStock(brandId: string, storeId: string, opts: { inventory?: unknown; full?: boolean } = {}): Promise<Obj> {
  try {
    const given = opts.inventory === undefined || opts.inventory === null ? null : stockList(opts.inventory);
    if (given) {
      const rows = normalizeStock(given);
      if (rows.length === 0) return { ok: true, skipped: "no stock rows" };
      return { ...(await ingestStock(storeId, rows, opts.full === true)), partial: opts.full !== true };
    }
    const c = await credentials(brandId, storeId, "TOAST");
    const inv = await readInventory(c);
    if (!inv.rows) throw new Error(`Stock API answered ${inv.status}`);
    const out = await ingestStock(storeId, inv.rows, true);
    const last = await lastGoodRead(storeId);
    if (out.ok !== false && last && str(last.last_updated)) {
      await report(brandId, storeId, "TOAST", "MENU_CHECK", true, "Stock updated from Toast.", {
        ...last,
        stock_fingerprint: stockFingerprint(inv.rows),
        stock_count: inv.rows.length,
        stock_only: true,
      });
    }
    return out;
  } catch (e) {
    const msg = errText(e);
    await report(brandId, storeId, "TOAST", "STOCK_READ", false, `Stock read failed: ${msg}`);
    return { ok: false, error: msg };
  }
}
