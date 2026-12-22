// deno test supabase/functions/toast-sync/ — metadata short-circuit, untouched menu + stock hand-over,
// stock-only path. The last test sends the real Prime 29 Menus v2 export when this run may read it
// (deno test --allow-read=<path>); otherwise it is skipped. The file is never copied into the repo.
import { assert, assertEquals } from "jsr:@std/assert@1";
import { stockFingerprint } from "../_shared/toast_menu.ts";
import { creds, installFetch, INTERNAL_TOKEN, internalOk, jsonRes, on, post, type Route, rpcRoute, toastLogin } from "../_shared/test_utils.ts";
import { handler } from "./handler.ts";

const LAST = "2026-12-19T23:01:17.611+0000";
const MENU = {
  menus: [{
    guid: "m1",
    name: "FOOD",
    visibility: ["TOAST_ONLINE_ORDERING", "POS"],
    menuGroups: [{
      guid: "g1",
      name: "Mains",
      menuItems: [
        { guid: "i-ok", name: "Burger", price: 18, visibility: ["TOAST_ONLINE_ORDERING"] },
        { guid: "i-86", name: "Oysters", price: 24, visibility: ["TOAST_ONLINE_ORDERING"] },
        { guid: "i-pos", name: "Staff meal", price: 0, visibility: ["POS"] },
        {
          guid: "i-wine",
          name: "Champagne",
          price: null,
          pricingStrategy: "SIZE_PRICE",
          pricingRules: { sizeSpecificPricingGuid: "grp-size" },
          visibility: ["TOAST_ONLINE_ORDERING"],
          modifierGroupReferences: [2],
        },
      ],
    }],
  }],
  modifierGroupReferences: {
    "2": { referenceId: 2, guid: "grp-size", name: "Size", minSelections: 1, maxSelections: 1, modifierOptionReferences: [20, 21] },
  },
  modifierOptionReferences: {
    "20": { referenceId: 20, guid: "o-glass", name: "Glass", price: 27, visibility: ["POS"] },
    "21": { referenceId: 21, guid: "o-bottle", name: "Bottle", price: 108, visibility: ["TOAST_ONLINE_ORDERING"] },
  },
};
const STOCK = [{ guid: "i-86", status: "OUT_OF_STOCK", quantity: null, multiLocationId: "ml-86" }];
const STOCK_ROWS = [{ guid: "i-86", status: "OUT_OF_STOCK", quantity: 0, multiLocationId: "ml-86" }];
const req = (body: Record<string, unknown> = {}) =>
  post("https://fn.test/toast-sync", { brand_id: "b1", store_id: "s1", ...body }, { "x-internal-token": INTERNAL_TOKEN });

type Seen = { reports: any[]; menu: any[]; stock: any[] };
const fresh = (): Seen => ({ reports: [], menu: [], stock: [] });

function routes(lastDetail: Record<string, unknown> | null, seen: Seen, opts: { menu?: unknown; stockStatus?: number } = {}): Route[] {
  return [
    internalOk,
    toastLogin,
    rpcRoute("integration_credentials", () => creds("TOAST")),
    on("GET", /menus\/v2\/metadata/, () => jsonRes(200, { restaurantGuid: "rg", lastUpdated: LAST })),
    on("GET", /stock\/v1\/inventory/, () => jsonRes(opts.stockStatus ?? 200, (opts.stockStatus ?? 200) === 200 ? STOCK : { message: "nope" })),
    on("GET", /menus\/v2\/menus/, () => jsonRes(200, opts.menu ?? MENU)),
    on("GET", /config\/v2\/discounts/, () => jsonRes(200, [{ guid: "d1", name: "10%", type: "PERCENT", percentage: 10 }])),
    on("GET", /\/rest\/v1\/integration_runs\?/, () => jsonRes(200, lastDetail ? [{ detail: lastDetail }] : [])),
    rpcRoute("toast_ingest_menu", (a) => {
      seen.menu.push(a);
      return { ok: true, items_published: 3 };
    }),
    rpcRoute("toast_ingest_stock", (a) => {
      seen.stock.push(a);
      return { ok: true, sold_out: 1 };
    }),
    rpcRoute("integration_report", (a) => {
      seen.reports.push(a);
      return null;
    }),
  ];
}

Deno.test("toast-sync: nothing changed (lastUpdated + stock) ⇒ no menu pull, no ingest", async () => {
  const seen = fresh();
  const fp = stockFingerprint(STOCK_ROWS as any);
  const f = installFetch(routes({ last_updated: LAST, stock_fingerprint: fp }, seen));
  try {
    const r = await (await handler(req())).json();
    assertEquals(r.skipped, true);
    assertEquals([f.count(/menus\/v2\/menus/), seen.menu.length, seen.stock.length], [0, 0, 0]);
    // "Sync now" with force still reads it
    await handler(req({ force: true }));
    assertEquals(f.count(/menus\/v2\/menus/), 1);
  } finally {
    f.restore();
  }
});

Deno.test("toast-sync: changed ⇒ Toast's menu goes to toast_ingest_menu untouched (SIZE_PRICE, POS-only kept for the SQL) + p_stock", async () => {
  const seen = fresh();
  const f = installFetch(routes(null, seen));
  try {
    const r = await (await handler(req())).json();
    assertEquals(r.ok, true);
    assertEquals(seen.menu.length, 1);
    const a = seen.menu[0];
    assertEquals(Object.keys(a).sort(), ["p_discounts", "p_menus", "p_stock", "p_store_id"]);
    assertEquals(a.p_menus, MENU, "no pre-filter and no price rewrite: the database applies Toast's rules");
    assertEquals(a.p_menus.menus[0].menuGroups[0].menuItems[3].price, null, "SIZE_PRICE keeps price null (SQL sets price_is_from)");
    assertEquals(a.p_stock, STOCK_ROWS);
    assertEquals(a.p_discounts[0].type, "PERCENT");
    const check = seen.reports.find((x) => x.p_kind === "MENU_CHECK");
    assertEquals([check.p_detail.last_updated, check.p_detail.items_published, check.p_detail.toast_items], [LAST, 3, 4]);
  } finally {
    f.restore();
  }
});

Deno.test("toast-sync: stock not read ⇒ p_stock is null (never [] — that would un-86 everything)", async () => {
  const seen = fresh();
  const f = installFetch(routes(null, seen, { stockStatus: 503 }));
  try {
    await handler(req());
    assertEquals(seen.menu[0].p_stock, null);
    const check = seen.reports.find((x) => x.p_kind === "MENU_CHECK");
    assertEquals(check.p_detail.stock_fingerprint, "unknown");
    assert(String(check.p_summary).includes("stock not read (503)"));
  } finally {
    f.restore();
  }
});

Deno.test("toast-sync: same menu, new stock ⇒ toast_ingest_stock(full) only, no menu pull", async () => {
  const seen = fresh();
  const f = installFetch(routes({ last_updated: LAST, stock_fingerprint: "0-811c9dc5" }, seen));
  try {
    const r = await (await handler(req())).json();
    assertEquals([r.ok, r.stock_only], [true, true]);
    assertEquals([f.count(/menus\/v2\/menus/), seen.menu.length], [0, 0]);
    assertEquals(seen.stock, [{ p_store_id: "s1", p_inventory: STOCK_ROWS, p_full: true }]);
    const check = seen.reports.find((x) => x.p_kind === "MENU_CHECK");
    assertEquals(check.p_detail.stock_fingerprint, stockFingerprint(STOCK_ROWS as any));
  } finally {
    f.restore();
  }
});

Deno.test("toast-sync menu_stock: given rows ⇒ toast_ingest_stock(p_full=false), Toast not called", async () => {
  const seen = fresh();
  const f = installFetch(routes(null, seen));
  try {
    const r = await (await handler(req({ action: "menu_stock", inventory: [{ guid: "i-1", status: "QUANTITY", quantity: 0 }] }))).json();
    assertEquals(r.ok, true);
    assertEquals(seen.stock, [{ p_store_id: "s1", p_inventory: [{ guid: "i-1", status: "OUT_OF_STOCK", quantity: 0 }], p_full: false }]);
    assertEquals(f.count(/toasttab/), 0);
  } finally {
    f.restore();
  }
});

Deno.test("toast-sync menu_stock: no rows ⇒ whole Stock API inventory, p_full=true, fingerprint moved on", async () => {
  const seen = fresh();
  const f = installFetch(routes({ last_updated: LAST, stock_fingerprint: "old" }, seen));
  try {
    const r = await (await handler(req({ action: "menu_stock" }))).json();
    assertEquals(r.ok, true);
    assertEquals(seen.stock[0].p_full, true);
    assertEquals(f.count(/menus\/v2\/menus/), 0);
    const check = seen.reports.find((x) => x.p_kind === "MENU_CHECK");
    assertEquals([check.p_detail.last_updated, check.p_detail.stock_fingerprint], [LAST, stockFingerprint(STOCK_ROWS as any)]);
    assertEquals((await handler(req({ action: "nope" }))).status, 400);
  } finally {
    f.restore();
  }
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
  name: "toast-sync: real Prime 29 Menus v2 export reaches toast_ingest_menu byte-for-byte (SIZE_PRICE items included)",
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
    const seen = fresh();
    const f = installFetch(routes(null, seen, { menu }));
    try {
      await handler(req());
      assertEquals(seen.menu[0].p_menus, menu);
      const walk = (gs: any[]): any[] => gs.flatMap((g) => [...(g.menuItems ?? []), ...walk(g.menuGroups ?? [])]);
      const sent = seen.menu[0].p_menus.menus.flatMap((m: any) => walk(m.menuGroups ?? []));
      assert(sent.some((i: any) => i.pricingStrategy === "SIZE_PRICE" && i.price === null), "size-priced items are not dropped or re-priced");
    } finally {
      f.restore();
    }
  },
});
