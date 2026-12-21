// deno test supabase/functions/toast-sync/ — metadata short-circuit, stock hand-over, old-database fallback.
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
      ],
    }],
  }],
  modifierGroupReferences: {},
  modifierOptionReferences: {},
};
const STOCK = [{ guid: "i-86", status: "OUT_OF_STOCK", quantity: null }];
const req = (body: Record<string, unknown> = {}) =>
  post("https://fn.test/toast-sync", { brand_id: "b1", store_id: "s1", ...body }, { "x-internal-token": INTERNAL_TOKEN });

function routes(lastDetail: Record<string, unknown> | null, ingest: (a: Record<string, unknown>) => unknown, seenReports: any[]): Route[] {
  return [
    internalOk,
    toastLogin,
    rpcRoute("integration_credentials", () => creds("TOAST")),
    on("GET", /menus\/v2\/metadata/, () => jsonRes(200, { restaurantGuid: "rg", lastUpdated: LAST })),
    on("GET", /stock\/v1\/inventory/, () => jsonRes(200, STOCK)),
    on("GET", /menus\/v2\/menus/, () => jsonRes(200, MENU)),
    on("GET", /config\/v2\/discounts/, () => jsonRes(200, [{ guid: "d1", name: "10%", type: "PERCENT", percentage: 10 }])),
    on("GET", /\/rest\/v1\/integration_runs\?/, () => jsonRes(200, lastDetail ? [{ detail: lastDetail }] : [])),
    (c) => c.url.endsWith("/rest/v1/rpc/toast_ingest_menu") ? Promise.resolve(ingest(c.body as Record<string, unknown>)) as Promise<Response> : undefined,
    rpcRoute("integration_report", (a) => {
      seenReports.push(a);
      return null;
    }),
  ];
}

Deno.test("toast-sync: nothing changed (lastUpdated + stock) ⇒ no full menu pull", async () => {
  const reports: any[] = [];
  const fp = stockFingerprint([{ guid: "i-86", status: "OUT_OF_STOCK", quantity: 0 }]);
  const f = installFetch(routes({ last_updated: LAST, stock_fingerprint: fp }, () => jsonRes(200, {}), reports));
  try {
    const r = await (await handler(req())).json();
    assertEquals(r.skipped, true);
    assertEquals(f.count(/menus\/v2\/menus/), 0);
    assertEquals(f.count(/toast_ingest_menu/), 0);
    // "Sync now" with force still reads it
    await handler(req({ force: true }));
    assertEquals(f.count(/menus\/v2\/menus/), 1);
  } finally {
    f.restore();
  }
});

Deno.test("toast-sync: changed ⇒ full menu + stock rows go to toast_ingest_menu (p_stock)", async () => {
  const reports: any[] = [];
  const calls: any[] = [];
  const f = installFetch(routes(null, (a) => {
    calls.push(a);
    return jsonRes(200, { ok: true });
  }, reports));
  try {
    await handler(req());
    assertEquals(calls.length, 1);
    assertEquals(calls[0].p_stock, [{ guid: "i-86", status: "OUT_OF_STOCK", quantity: 0 }]);
    const names = calls[0].p_menus.menus[0].menuGroups[0].menuItems.map((i: any) => i.guid);
    assertEquals(names, ["i-ok", "i-86"], "the database gets the 86'd item and marks it");
    const check = reports.find((x) => x.p_kind === "MENU_CHECK");
    assertEquals(check.p_detail.last_updated, LAST);
  } finally {
    f.restore();
  }
});

Deno.test("toast-sync: database without p_stock ⇒ called again without it, 86'd items left out", async () => {
  const reports: any[] = [];
  const calls: any[] = [];
  const f = installFetch(routes(null, (a) => {
    calls.push(a);
    return "p_stock" in a
      ? jsonRes(404, { code: "PGRST202", message: "Could not find the function public.toast_ingest_menu(p_discounts, p_menus, p_stock, p_store_id)" })
      : jsonRes(200, { ok: true });
  }, reports));
  try {
    const r = await (await handler(req())).json();
    assertEquals(r.ok, true);
    assertEquals(calls.length, 2);
    const names = calls[1].p_menus.menus[0].menuGroups[0].menuItems.map((i: any) => i.guid);
    assertEquals(names, ["i-ok"]);
    assert(reports.some((x) => x.p_kind === "MENU_CHECK" && x.p_detail.stock_mode === "filtered"));
  } finally {
    f.restore();
  }
});
