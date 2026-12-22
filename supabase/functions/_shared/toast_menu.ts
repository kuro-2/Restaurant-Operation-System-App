// Toast menu read helpers (Menus API v2 + Stock API v1). Pure functions.
//
// The Edge Function does NOT decide what the app sells. Toast's Menus v2 document goes to
// toast_ingest_menu (migration 20261222000300) exactly as Toast sent it; the database applies Toast's
// own rules there: visibility per channel (settings.menu_channels / menu_filters), menu include/exclude,
// serving times, open-priced and $0 items left out (and listed), SIZE_PRICE items shown "from" the
// smallest size (price_is_from) with the size choice required. Filtering or re-pricing here would hide
// items the database keeps (e.g. "pick your cut" items priced by a required choice) and would apply the
// size rule twice.
//
// What the Edge adds:
//   • stock — /stock/v1/inventory lists items that are not simply IN_STOCK. quantity <= 0 means
//     OUT_OF_STOCK (Toast rule). Rows go to the database as p_stock (toast_ingest_menu) or p_inventory
//     (toast_ingest_stock, the stock-only path). A stock read that failed sends NULL, never [] (a full
//     empty list would put every Toast sold-out back in stock).
//   • change detection — /menus/v2/metadata.lastUpdated plus a fingerprint of the stock list are compared
//     with the last successful read: neither changed ⇒ nothing to do; only stock changed ⇒ stock-only.
import { num, str } from "./platform.ts";

type Obj = Record<string, unknown>;

export type StockRow = {
  guid: string;
  multiLocationId?: string;
  status: "IN_STOCK" | "QUANTITY" | "OUT_OF_STOCK";
  quantity: number | null;
};

/** Stock API answer → rows the app understands (quantity <= 0 ⇒ OUT_OF_STOCK). */
export function normalizeStock(body: unknown): StockRow[] {
  const out: StockRow[] = [];
  for (const raw of stockList(body) ?? []) {
    const x = raw as Obj;
    const guid = str(x.guid) || str(x.itemGuid) || str(x.menuItemGuid);
    const multiLocationId = str(x.multiLocationId) || undefined;
    if (!guid && !multiLocationId) continue;
    let status = str(x.status, "IN_STOCK").toUpperCase() as StockRow["status"];
    const q = x.quantity === null || x.quantity === undefined ? null : num(x.quantity, 0);
    if (status === "QUANTITY" && q !== null && q <= 0) status = "OUT_OF_STOCK";
    if (!["IN_STOCK", "QUANTITY", "OUT_OF_STOCK"].includes(status)) status = "IN_STOCK";
    const row: StockRow = { guid, status, quantity: status === "OUT_OF_STOCK" ? 0 : q };
    if (multiLocationId) row.multiLocationId = multiLocationId;
    out.push(row);
  }
  return out.sort((a, b) => a.guid.localeCompare(b.guid) || (a.multiLocationId ?? "").localeCompare(b.multiLocationId ?? ""));
}

/**
 * The stock rows inside a Stock API answer or a stock webhook event: a bare array, {inventory: [...]},
 * {items: [...]}, an event's `details` holding either, or one row. null when there is nothing row-shaped
 * (the caller then reads the whole inventory instead).
 */
export function stockList(body: unknown): unknown[] | null {
  if (Array.isArray(body)) return body;
  if (!body || typeof body !== "object") return null;
  const b = body as Obj;
  for (const k of ["inventory", "items", "details"]) {
    if (b[k] !== undefined) {
      const inner = stockList(b[k]);
      if (inner) return inner;
    }
  }
  if (str(b.guid) || str(b.itemGuid) || str(b.menuItemGuid) || str(b.multiLocationId)) {
    return typeof b.status === "string" || b.quantity !== undefined ? [b] : null;
  }
  return null;
}

/** Short stable fingerprint of the stock list (FNV-1a). */
export function stockFingerprint(stock: StockRow[]): string {
  let h = 0x811c9dc5;
  for (const s of stock) {
    for (const ch of `${s.guid}${s.multiLocationId ? `@${s.multiLocationId}` : ""}:${s.status}:${s.quantity ?? ""};`) {
      h ^= ch.charCodeAt(0);
      h = Math.imul(h, 0x01000193) >>> 0;
    }
  }
  return `${stock.length}-${h.toString(16)}`;
}

/** Skip the full pull when Toast's lastUpdated and the stock fingerprint match the last good read. */
export function menuUnchanged(
  last: { last_updated?: unknown; stock_fingerprint?: unknown } | null,
  now: { lastUpdated: string | null; stockFingerprint: string },
): boolean {
  if (!last || !now.lastUpdated) return false;
  return str(last.last_updated) === now.lastUpdated && str(last.stock_fingerprint) === now.stockFingerprint;
}

/** The menu itself is unchanged since the last good read, but the stock list is not ⇒ stock-only update. */
export function onlyStockChanged(
  last: { last_updated?: unknown; stock_fingerprint?: unknown } | null,
  now: { lastUpdated: string | null; stockFingerprint: string },
): boolean {
  if (!last || !now.lastUpdated) return false;
  return str(last.last_updated) === now.lastUpdated && str(last.stock_fingerprint) !== now.stockFingerprint;
}

/** Count the menu items a document holds (for reports and tests). */
export function countItems(doc: unknown): number {
  let n = 0;
  const walk = (groups: unknown) => {
    for (const g of Array.isArray(groups) ? groups as Obj[] : []) {
      n += Array.isArray(g.menuItems) ? g.menuItems.length : 0;
      walk(g.menuGroups);
    }
  };
  for (const m of ((doc as Obj)?.menus as Obj[] | undefined) ?? []) walk(m.menuGroups);
  return n;
}

/** Toast discounts (Configuration API) → the shape toast_ingest_menu expects. */
export function mapDiscounts(body: unknown) {
  if (!Array.isArray(body)) return [];
  return (body as Obj[]).map((x) => ({
    guid: x.guid,
    name: x.name,
    active: x.active ?? true,
    type: x.type === "PERCENT" || x.type === "OPEN_PERCENT" ? "PERCENT" : x.type === "BOGO" ? "BOGO" : "FIXED",
    percentage: x.percentage,
    amount: x.amount,
  }));
}
