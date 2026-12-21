// Toast menu read helpers (Menus API v2 + Stock API v1). Pure functions, tested with the real Prime 29
// menu when it is available locally.
//
// What reaches the app (toast_ingest_menu) and what does not:
//   • visibility — a menu, group, item or modifier option shows only when its `visibility` includes an
//     online channel (TOAST_ONLINE_ORDERING or ORDERING_PARTNERS; settings.online_channels overrides).
//     POS-only menus (bar, banquet, internal) never appear in the app.
//   • price — Toast returns price = null for size-, time- and open-priced items. A SIZE_PRICE item keeps
//     a $0 base when its required Size group carries the prices (the guest picks Glass / Bottle and pays
//     that option's price); any other item without a price is left out instead of showing as $0.00.
//   • stock — /stock/v1/inventory lists items that are not simply IN_STOCK. quantity <= 0 means
//     OUT_OF_STOCK (Toast rule). Stock rows go to the database as p_stock; when the database function
//     does not take p_stock yet, 86'd items and options are left out of the menu instead.
//   • change detection — /menus/v2/metadata.lastUpdated plus a fingerprint of the stock list are compared
//     with the last successful read; when neither changed the full menu pull is skipped.
import { num, str } from "./platform.ts";

type Obj = Record<string, unknown>;

export const DEFAULT_ONLINE_CHANNELS = ["TOAST_ONLINE_ORDERING", "ORDERING_PARTNERS"];

export type StockRow = { guid: string; status: "IN_STOCK" | "QUANTITY" | "OUT_OF_STOCK"; quantity: number | null };

export function onlineChannels(settings: Obj): string[] {
  const v = settings.online_channels;
  const list = Array.isArray(v) ? v.map(String) : typeof v === "string" && v ? v.split(",") : DEFAULT_ONLINE_CHANNELS;
  return list.map((x) => x.trim().toUpperCase()).filter(Boolean);
}

/** No `visibility` field → visible (older payloads); an empty list → hidden everywhere. */
export function isVisibleOnline(visibility: unknown, channels: string[]): boolean {
  if (!Array.isArray(visibility)) return true;
  return visibility.some((v) => channels.includes(String(v).toUpperCase()));
}

/** Stock API answer → rows the app understands (quantity <= 0 ⇒ OUT_OF_STOCK). */
export function normalizeStock(body: unknown): StockRow[] {
  const arr = Array.isArray(body) ? body : (Array.isArray((body as Obj)?.inventory) ? (body as Obj).inventory as unknown[] : []);
  const out: StockRow[] = [];
  for (const raw of arr) {
    const x = raw as Obj;
    const guid = str(x.guid) || str(x.itemGuid) || str(x.menuItemGuid);
    if (!guid) continue;
    let status = str(x.status, "IN_STOCK").toUpperCase() as StockRow["status"];
    const q = x.quantity === null || x.quantity === undefined ? null : num(x.quantity, 0);
    if (status === "QUANTITY" && q !== null && q <= 0) status = "OUT_OF_STOCK";
    if (!["IN_STOCK", "QUANTITY", "OUT_OF_STOCK"].includes(status)) status = "IN_STOCK";
    out.push({ guid, status, quantity: status === "OUT_OF_STOCK" ? 0 : q });
  }
  return out.sort((a, b) => a.guid.localeCompare(b.guid));
}

/** Short stable fingerprint of the stock list (FNV-1a). */
export function stockFingerprint(stock: StockRow[]): string {
  let h = 0x811c9dc5;
  for (const s of stock) {
    for (const ch of `${s.guid}:${s.status}:${s.quantity ?? ""};`) {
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

export type MenuFilterResult = {
  menus: Obj;
  dropped: { hidden: number; unpriced: number; out_of_stock: number; options_hidden: number };
  unpricedNames: string[];
};

/**
 * Copy of the Menus v2 document holding only what the app may sell (see header). `dropOutOfStock` is used
 * when the database cannot take the stock list itself.
 */
export function filterMenuForApp(doc: unknown, opts: { channels?: string[]; stock?: StockRow[]; dropOutOfStock?: boolean } = {}): MenuFilterResult {
  const channels = opts.channels ?? DEFAULT_ONLINE_CHANNELS;
  const src: Obj = Array.isArray(doc) ? { menus: doc } : { ...(doc as Obj ?? {}) };
  const out86 = new Set((opts.stock ?? []).filter((s) => s.status === "OUT_OF_STOCK").map((s) => s.guid));
  const drop86 = opts.dropOutOfStock === true;
  const dropped = { hidden: 0, unpriced: 0, out_of_stock: 0, options_hidden: 0 };
  const unpricedNames: string[] = [];

  const groupRefs = { ...((src.modifierGroupReferences ?? {}) as Record<string, Obj>) };
  const optionRefs = (src.modifierOptionReferences ?? {}) as Record<string, Obj>;

  // modifier options the app may offer
  const hiddenOptionIds = new Set<string>();
  for (const [id, o] of Object.entries(optionRefs)) {
    if (!isVisibleOnline(o.visibility, channels) || (drop86 && out86.has(str(o.guid)))) hiddenOptionIds.add(id);
  }
  for (const [id, g] of Object.entries(groupRefs)) {
    const ids = Array.isArray(g.modifierOptionReferences) ? g.modifierOptionReferences : [];
    const keep = ids.filter((x) => !hiddenOptionIds.has(String(x)));
    if (keep.length !== ids.length) {
      dropped.options_hidden += ids.length - keep.length;
      groupRefs[id] = { ...g, modifierOptionReferences: keep };
    }
  }
  const groupByGuid = new Map(Object.values(groupRefs).map((g) => [str(g.guid), g]));

  const priced = (it: Obj): Obj | null => {
    const p = it.price;
    if (typeof p === "number" && Number.isFinite(p)) return it;
    const strategy = str(it.pricingStrategy).toUpperCase();
    if (strategy === "SIZE_PRICE") {
      const sizeGuid = str((it.pricingRules as Obj | null)?.sizeSpecificPricingGuid);
      const g = groupByGuid.get(sizeGuid);
      const opts = Array.isArray(g?.modifierOptionReferences) ? g!.modifierOptionReferences as unknown[] : [];
      const allPriced = opts.length > 0 &&
        opts.every((x) => typeof optionRefs[String(x)]?.price === "number");
      if (g && num(g.minSelections, 0) >= 1 && allPriced) return { ...it, price: 0 };
    }
    return null;
  };

  const walkGroups = (groups: unknown): Obj[] => {
    const kept: Obj[] = [];
    for (const raw of Array.isArray(groups) ? groups : []) {
      const g = raw as Obj;
      if (!isVisibleOnline(g.visibility, channels)) {
        dropped.hidden++;
        continue;
      }
      const items: Obj[] = [];
      for (const rawIt of Array.isArray(g.menuItems) ? g.menuItems : []) {
        const it = rawIt as Obj;
        if (!isVisibleOnline(it.visibility, channels)) {
          dropped.hidden++;
          continue;
        }
        if (drop86 && out86.has(str(it.guid))) {
          dropped.out_of_stock++;
          continue;
        }
        const p = priced(it);
        if (!p) {
          dropped.unpriced++;
          if (unpricedNames.length < 10) unpricedNames.push(str(it.name, "Item"));
          continue;
        }
        items.push(p);
      }
      const sub = walkGroups(g.menuGroups);
      if (items.length === 0 && sub.length === 0) continue; // nothing to sell here: no empty category
      kept.push({ ...g, menuItems: items, menuGroups: sub });
    }
    return kept;
  };

  const menus: Obj[] = [];
  for (const raw of Array.isArray(src.menus) ? src.menus : []) {
    const m = raw as Obj;
    if (!isVisibleOnline(m.visibility, channels)) {
      dropped.hidden++;
      continue;
    }
    menus.push({ ...m, menuGroups: walkGroups(m.menuGroups) });
  }
  return { menus: { ...src, menus, modifierGroupReferences: groupRefs }, dropped, unpricedNames };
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
