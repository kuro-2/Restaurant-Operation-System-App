// deno test supabase/functions/_shared/toast_menu_test.ts
// The last test reads the real Prime 29 Menus v2 export when it exists on this machine and the run may
// read it (deno test --allow-read=<path>); otherwise it is skipped. The file is never copied into the repo.
import { assert, assertEquals } from "jsr:@std/assert@1";
import {
  countItems,
  filterMenuForApp,
  isVisibleOnline,
  menuUnchanged,
  normalizeStock,
  stockFingerprint,
} from "./toast_menu.ts";

const ONLINE = ["TOAST_ONLINE_ORDERING", "POS"];
const doc = () => ({
  menus: [
    {
      guid: "m-food",
      name: "FOOD",
      visibility: ["TOAST_ONLINE_ORDERING", "ORDERING_PARTNERS", "POS"],
      menuGroups: [{
        guid: "g-mains",
        name: "Mains",
        visibility: ONLINE,
        menuItems: [
          { guid: "i-burger", name: "Burger", visibility: ONLINE, price: 18, pricingStrategy: "BASE_PRICE", modifierGroupReferences: [1] },
          { guid: "i-staff", name: "Staff meal", visibility: ["POS"], price: 0, pricingStrategy: "BASE_PRICE" },
          { guid: "i-market", name: "Market fish", visibility: ONLINE, price: null, pricingStrategy: "OPEN_PRICE" },
          {
            guid: "i-wine",
            name: "Champagne",
            visibility: ONLINE,
            price: null,
            pricingStrategy: "SIZE_PRICE",
            pricingRules: { sizeSpecificPricingGuid: "grp-size" },
            modifierGroupReferences: [2],
          },
          { guid: "i-86", name: "Oysters", visibility: ONLINE, price: 24, pricingStrategy: "BASE_PRICE" },
        ],
        menuGroups: [{ guid: "g-empty", name: "Hidden", visibility: ["POS"], menuItems: [{ guid: "i-x", visibility: ["POS"], price: 1 }] }],
      }],
    },
    { guid: "m-bar", name: "DRINKS", visibility: ["POS"], menuGroups: [{ guid: "g-bar", menuItems: [{ guid: "i-beer", price: 7 }] }] },
  ],
  modifierGroupReferences: {
    "1": { referenceId: 1, guid: "grp-temp", name: "Temp", minSelections: 0, modifierOptionReferences: [10, 11] },
    "2": { referenceId: 2, guid: "grp-size", name: "Size", minSelections: 1, maxSelections: 1, modifierOptionReferences: [20, 21] },
  },
  modifierOptionReferences: {
    "10": { referenceId: 10, guid: "o-rare", name: "Rare", price: 0, visibility: ONLINE },
    "11": { referenceId: 11, guid: "o-secret", name: "Secret", price: 0, visibility: ["POS"] },
    "20": { referenceId: 20, guid: "o-glass", name: "Glass", price: 27, visibility: ONLINE },
    "21": { referenceId: 21, guid: "o-bottle", name: "Bottle", price: 108, visibility: ONLINE },
  },
});

const items = (m: unknown) => {
  const out: string[] = [];
  const walk = (gs: any[]) => gs?.forEach((g) => (g.menuItems?.forEach((i: any) => out.push(i.guid)), walk(g.menuGroups)));
  (m as any).menus.forEach((x: any) => walk(x.menuGroups));
  return out;
};

Deno.test("menu: only online-visible, priced items reach the app; size-priced items keep a $0 base", () => {
  const r = filterMenuForApp(doc());
  assertEquals(items(r.menus), ["i-burger", "i-wine", "i-86"]);
  const wine = (r.menus as any).menus[0].menuGroups[0].menuItems[1];
  assertEquals(wine.price, 0);
  assertEquals(r.dropped.unpriced, 1);
  assertEquals(r.unpricedNames, ["Market fish"]);
  assertEquals((r.menus as any).menus.length, 1, "POS-only menu left out");
  assertEquals((r.menus as any).menus[0].menuGroups[0].menuGroups.length, 0, "no empty categories");
  assertEquals((r.menus as any).modifierGroupReferences["1"].modifierOptionReferences, [10], "POS-only option left out");
});

Deno.test("menu: stock rows: quantity <= 0 is OUT_OF_STOCK; 86'd items dropped only when asked", () => {
  const stock = normalizeStock([
    { guid: "i-86", status: "OUT_OF_STOCK", quantity: null },
    { guid: "i-burger", status: "QUANTITY", quantity: 0 },
    { guid: "o-glass", status: "QUANTITY", quantity: 4 },
    { status: "OUT_OF_STOCK" },
  ]);
  assertEquals(stock.map((s) => [s.guid, s.status, s.quantity]), [["i-86", "OUT_OF_STOCK", 0], ["i-burger", "OUT_OF_STOCK", 0], ["o-glass", "QUANTITY", 4]]);
  assertEquals(items(filterMenuForApp(doc(), { stock }).menus), ["i-burger", "i-wine", "i-86"]);
  const dropped = filterMenuForApp(doc(), { stock, dropOutOfStock: true });
  assertEquals(items(dropped.menus), ["i-wine"]);
  assertEquals(dropped.dropped.out_of_stock, 2);
});

Deno.test("menu: change detection compares lastUpdated and the stock fingerprint", () => {
  const fp = stockFingerprint(normalizeStock([{ guid: "a", status: "OUT_OF_STOCK" }]));
  assertEquals(fp, stockFingerprint(normalizeStock([{ guid: "a", status: "OUT_OF_STOCK" }])));
  assert(fp !== stockFingerprint([]));
  const last = { last_updated: "2026-12-19T23:01:17.611+0000", stock_fingerprint: fp };
  assert(menuUnchanged(last, { lastUpdated: "2026-12-19T23:01:17.611+0000", stockFingerprint: fp }));
  assert(!menuUnchanged(last, { lastUpdated: "2026-12-20T00:00:00.000+0000", stockFingerprint: fp }));
  assert(!menuUnchanged(last, { lastUpdated: "2026-12-19T23:01:17.611+0000", stockFingerprint: "0-0" }));
  assert(!menuUnchanged(null, { lastUpdated: "x", stockFingerprint: fp }));
  assert(!menuUnchanged(last, { lastUpdated: null, stockFingerprint: fp }));
});

Deno.test("menu: visibility rules", () => {
  assert(isVisibleOnline(undefined, ONLINE));
  assert(!isVisibleOnline([], ONLINE));
  assert(!isVisibleOnline(["POS"], ["TOAST_ONLINE_ORDERING"]));
});

const FIXTURE = "C:/Users/Neeraj Sharma/AppData/Local/Temp/claude/s/465018538265/scratchpad/toast/menus_v2_menus.json";
const canRead = (() => {
  try {
    return Deno.permissions.querySync({ name: "read", path: FIXTURE }).state === "granted";
  } catch {
    return false;
  }
})();

Deno.test({
  name: "menu: real Prime 29 Menus v2 export — POS-only menus and unpriced items never reach the app",
  ignore: !canRead,
  fn: async () => {
    let raw: string;
    try {
      raw = await Deno.readTextFile(FIXTURE);
    } catch {
      console.log("Prime 29 menu export not present; skipped");
      return;
    }
    const menu = JSON.parse(raw);
    const r = filterMenuForApp(menu);
    const names = (r.menus as any).menus.map((m: any) => m.name);
    assertEquals(names, ["FOOD"], "DRINKS, BANQUET, PHARMA, deposits and APPFRONT are POS-only");
    assert(countItems(r.menus) > 40 && countItems(r.menus) < countItems(menu));
    // a restaurant that wants its POS menus in the app adds POS to online_channels: size-priced wines
    // then keep a $0 base (the Size group carries Glass / Bottle prices) and open-priced items stay out
    const all = filterMenuForApp(menu, { channels: ["POS", "TOAST_ONLINE_ORDERING", "ORDERING_PARTNERS"] });
    assertEquals(all.dropped.unpriced, 3, "the 3 OPEN_PRICE items");
    assert(countItems(all.menus) > 500);
    const walk = (gs: any[]): any[] => gs.flatMap((g) => [...(g.menuItems ?? []), ...walk(g.menuGroups ?? [])]);
    const kept = (r.menus as any).menus.flatMap((m: any) => walk(m.menuGroups));
    assert(kept.every((i: any) => typeof i.price === "number"), "no null prices left");
    assert(kept.every((i: any) => i.visibility.includes("TOAST_ONLINE_ORDERING") || i.visibility.includes("ORDERING_PARTNERS")));
    assert(!kept.some((i: any) => i.pricingStrategy === "OPEN_PRICE"));
  },
});
