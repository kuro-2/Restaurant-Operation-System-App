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
  assertEquals(sanitizeEvent({ restaurantGuid: "4eb08932-ef41-42e3-8d46-66bb70826083" }).restaurantGuid, "4eb08932-ef41-42e3-8d46-66bb70826083");
});
