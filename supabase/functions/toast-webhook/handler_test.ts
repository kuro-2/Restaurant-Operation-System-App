// deno test supabase/functions/toast-webhook/ — brand required, Vault secret, safe restaurantGuid.
import { assertEquals } from "jsr:@std/assert@1";
import { hmacSha256Base64 } from "../_shared/toast_signature.ts";
import { creds, installFetch, jsonRes, type Route, rpcRoute } from "../_shared/test_utils.ts";
import { handler, sanitizeEvent, webhookAction } from "./handler.ts";

const SECRET = "toast-wh";

async function signed(url: string, body: unknown) {
  const raw = new TextEncoder().encode(JSON.stringify(body));
  return new Request(url, {
    method: "POST",
    headers: { "toast-signature": await hmacSha256Base64(SECRET, raw), "toast-timestamp": String(Date.now()) },
    body: raw,
  });
}

const routes = (ingested: any[]): Route[] => [
  rpcRoute("brand_by_slug", (a) => (a.p_slug === "pcd" ? { id: "b1" } : null)),
  rpcRoute("integration_credentials", () => creds("TOAST", {}, { secrets: { webhook_secret: SECRET } })),
  rpcRoute("ingest_toast_webhook", (a) => {
    ingested.push(a);
    return { accepted: true, duplicate: false };
  }),
  () => jsonRes(200, []),
];

Deno.test("toast-webhook: no ?brand is a 400 (never a default brand)", async () => {
  const f = installFetch(routes([]));
  try {
    assertEquals((await handler(await signed("https://fn.test/toast-webhook", { guid: "e1" }))).status, 400);
  } finally {
    f.restore();
  }
});

Deno.test("toast-webhook: signed with the connection's secret; a bad restaurantGuid is stored, not a 500", async () => {
  const ingested: any[] = [];
  const f = installFetch(routes(ingested));
  try {
    const res = await handler(await signed("https://fn.test/toast-webhook?brand=pcd", { guid: "e1", eventCategory: "orders", restaurantGuid: "not-a-uuid" }));
    assertEquals(res.status, 200);
    assertEquals(ingested[0].p_event.restaurantGuid, undefined);
    assertEquals(ingested[0].p_event.restaurantGuidRaw, "not-a-uuid");
    const bad = new Request("https://fn.test/toast-webhook?brand=pcd", {
      method: "POST",
      headers: { "toast-signature": "AAAA", "toast-timestamp": String(Date.now()) },
      body: "{}",
    });
    assertEquals((await handler(bad)).status, 401);
  } finally {
    f.restore();
  }
});

Deno.test("toast-webhook: event routing", () => {
  assertEquals(webhookAction({ eventCategory: "menus", eventType: "menus_updated" }), "menu");
  assertEquals(webhookAction({ eventCategory: "stock" }), "stock");
  assertEquals(webhookAction({ eventCategory: "orders" }), "none");
  assertEquals(sanitizeEvent({ restaurantGuid: "7a1e2b3c-0000-4abc-8def-000000000029" }).restaurantGuid, "7a1e2b3c-0000-4abc-8def-000000000029");
});

Deno.test("toast-webhook: a stock event updates sold-outs only (toast_ingest_stock with the event's rows)", async () => {
  const ingested: any[] = [];
  const stock: any[] = [];
  const RG = "7a1e2b3c-0000-4abc-8def-000000000029";
  const f = installFetch([
    rpcRoute("toast_ingest_stock", (a) => {
      stock.push(a);
      return { ok: true };
    }),
    rpcRoute("toast_ingest_menu", () => {
      throw new Error("a stock event must not re-read the menu");
    }),
    (c) => /\/rest\/v1\/stores\?/.test(c.url) ? jsonRes(200, [{ id: "s1" }]) : undefined,
    ...routes(ingested),
  ]);
  try {
    const res = await handler(await signed("https://fn.test/toast-webhook?brand=pcd", {
      guid: "e2",
      eventCategory: "stock",
      restaurantGuid: RG,
      details: [{ guid: "i-86", multiLocationId: "ml-86", status: "OUT_OF_STOCK", quantity: null }],
    }));
    assertEquals((await res.json()).action, "stock");
    for (let i = 0; i < 20 && stock.length === 0; i++) await new Promise((r) => setTimeout(r, 5));
    assertEquals(stock, [{ p_store_id: "s1", p_inventory: [{ guid: "i-86", status: "OUT_OF_STOCK", quantity: 0, multiLocationId: "ml-86" }], p_full: false }]);
  } finally {
    f.restore();
  }
});
