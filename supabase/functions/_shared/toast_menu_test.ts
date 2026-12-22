// deno test supabase/functions/_shared/toast_menu_test.ts — stock rows, change detection, discounts.
// (What the app sells is decided by toast_ingest_menu in SQL; see toast-sync/handler_test.ts for the
// untouched hand-over, including the real Prime 29 menu.)
import { assert, assertEquals } from "jsr:@std/assert@1";
import { countItems, mapDiscounts, menuUnchanged, normalizeStock, onlyStockChanged, stockFingerprint, stockList } from "./toast_menu.ts";

Deno.test("stock rows: quantity <= 0 is OUT_OF_STOCK; multiLocationId kept; rows without ids dropped", () => {
  const stock = normalizeStock([
    { guid: "i-86", status: "OUT_OF_STOCK", quantity: null },
    { guid: "i-burger", status: "QUANTITY", quantity: 0 },
    { guid: "o-glass", status: "QUANTITY", quantity: 4, multiLocationId: "ml-1" },
    { status: "OUT_OF_STOCK" },
    { guid: "i-odd", status: "WHATEVER" },
  ]);
  assertEquals(stock.map((s) => [s.guid, s.status, s.quantity, s.multiLocationId]), [
    ["i-86", "OUT_OF_STOCK", 0, undefined],
    ["i-burger", "OUT_OF_STOCK", 0, undefined],
    ["i-odd", "IN_STOCK", null, undefined],
    ["o-glass", "QUANTITY", 4, "ml-1"],
  ]);
  assertEquals(normalizeStock({ inventory: [{ guid: "a", status: "OUT_OF_STOCK" }] }).length, 1);
});

Deno.test("stock rows inside webhook events", () => {
  assertEquals(stockList({ details: [{ guid: "a", status: "OUT_OF_STOCK" }] })?.length, 1);
  assertEquals(stockList({ details: { inventory: [{ guid: "a" }, { guid: "b" }] } })?.length, 2);
  assertEquals(stockList({ details: { guid: "a", status: "IN_STOCK" } })?.length, 1);
  assertEquals(stockList({ details: { restaurantGuid: "r" } }), null, "nothing row-shaped ⇒ read the whole inventory");
  assertEquals(stockList(null), null);
});

Deno.test("change detection: lastUpdated + stock fingerprint; stock-only when just the stock moved", () => {
  const fp = stockFingerprint(normalizeStock([{ guid: "a", status: "OUT_OF_STOCK" }]));
  assertEquals(fp, stockFingerprint(normalizeStock([{ guid: "a", status: "OUT_OF_STOCK" }])));
  assert(fp !== stockFingerprint([]));
  assert(fp !== stockFingerprint(normalizeStock([{ guid: "a", multiLocationId: "m", status: "OUT_OF_STOCK" }])));
  const T = "2026-12-19T23:01:17.611+0000";
  const last = { last_updated: T, stock_fingerprint: fp };
  assert(menuUnchanged(last, { lastUpdated: T, stockFingerprint: fp }));
  assert(!menuUnchanged(last, { lastUpdated: "2026-12-20T00:00:00.000+0000", stockFingerprint: fp }));
  assert(!menuUnchanged(last, { lastUpdated: T, stockFingerprint: "0-0" }));
  assert(!menuUnchanged(null, { lastUpdated: "x", stockFingerprint: fp }));
  assert(!menuUnchanged(last, { lastUpdated: null, stockFingerprint: fp }));
  assert(onlyStockChanged(last, { lastUpdated: T, stockFingerprint: "0-0" }));
  assert(!onlyStockChanged(last, { lastUpdated: T, stockFingerprint: fp }));
  assert(!onlyStockChanged(last, { lastUpdated: "2026-12-20T00:00:00.000+0000", stockFingerprint: "0-0" }));
  assert(!onlyStockChanged(null, { lastUpdated: T, stockFingerprint: "0-0" }));
});

Deno.test("countItems walks nested groups; discounts map to the ingest shape", () => {
  const doc = { menus: [{ menuGroups: [{ menuItems: [{}, {}], menuGroups: [{ menuItems: [{}] }] }] }] };
  assertEquals(countItems(doc), 3);
  assertEquals(mapDiscounts([{ guid: "d", name: "x", type: "OPEN_PERCENT", percentage: 5 }])[0].type, "PERCENT");
  assertEquals(mapDiscounts({}), []);
});
