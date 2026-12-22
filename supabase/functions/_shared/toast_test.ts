// deno test supabase/functions/_shared/toast_test.ts — Toast client: hosts, restaurant, token rules.
import { assertEquals, assertRejects, assertThrows } from "jsr:@std/assert@1";
import type { Credentials } from "./platform.ts";
import { restaurantGuid, TOAST_PRODUCTION_HOST, TOAST_SANDBOX_HOST, toastFetch, toastHost } from "./toast.ts";
import { TokenCache, withAuthRetry } from "./token_cache.ts";
import { creds, installFetch, jsonRes } from "./test_utils.ts";

const c = (mode: string, settings: Record<string, unknown>, storeId: string | null = null, storeGuid: string | null = "store-guid"): Credentials => ({
  connection: { id: "x", brand_id: "b", store_id: storeId, provider: "TOAST", mode: mode as "SANDBOX", settings },
  secrets: { client_id: "id", client_secret: "s" },
  store: { id: "s1", name: "S", timezone: "America/Detroit", toast_restaurant_guid: storeGuid },
});

Deno.test("toastHost: the mode decides; a leftover host of the other environment is ignored", () => {
  // the PCD seed stores the sandbox host in api_host; switching to PRODUCTION must not keep it
  assertEquals(toastHost(c("PRODUCTION", { api_host: TOAST_SANDBOX_HOST })), TOAST_PRODUCTION_HOST);
  assertEquals(toastHost(c("SANDBOX", { api_host: TOAST_PRODUCTION_HOST })), TOAST_SANDBOX_HOST);
  assertEquals(toastHost(c("SANDBOX", { api_host: TOAST_SANDBOX_HOST + "/" })), TOAST_SANDBOX_HOST);
  assertEquals(toastHost(c("PRODUCTION", { production_host: "https://toast-prod.example" })), "https://toast-prod.example");
  assertEquals(toastHost(c("PRODUCTION", { api_host: "https://sandbox.special", api_host_override: true })), "https://sandbox.special");
  assertEquals(toastHost(c("SANDBOX", {})), TOAST_SANDBOX_HOST);
});

Deno.test("restaurantGuid: the store's own GUID wins over a brand-wide setting", () => {
  assertEquals(restaurantGuid(c("SANDBOX", { restaurant_guid: "brand-wide" })), "store-guid");
  // brand-wide connection without a store GUID: the brand-wide value is NOT used
  assertThrows(() => restaurantGuid(c("SANDBOX", { restaurant_guid: "brand-wide" }, null, null)));
  // a store-scoped connection may carry it
  assertEquals(restaurantGuid(c("SANDBOX", { restaurant_guid: "scoped" }, "s1", null)), "scoped");
});

Deno.test("token cache: single-flight, cached until its final 60 s, refreshed after", async () => {
  let t = 0, logins = 0;
  const cache = new TokenCache(() => t);
  const login = async () => {
    logins++;
    await Promise.resolve();
    return { accessToken: `tok${logins}`, expiresInSeconds: 86400 };
  };
  const [a, b, d] = await Promise.all([cache.get("k", login), cache.get("k", login), cache.get("k", login)]);
  assertEquals([a, b, d, logins], ["tok1", "tok1", "tok1", 1]);
  t = 86400_000 - 60_001;
  assertEquals(await cache.get("k", login), "tok1");
  t = 86400_000 - 60_000;
  assertEquals(await cache.get("k", login), "tok2");
});

Deno.test("token cache: a failed login is not cached; invalidate during a login drops its result", async () => {
  const cache = new TokenCache();
  await assertRejects(() => cache.get("k", () => Promise.reject(new Error("down"))));
  let release!: () => void;
  const gate = new Promise<void>((r) => release = r);
  const p = cache.get("k", async () => {
    await gate;
    return { accessToken: "old", expiresInSeconds: 100 };
  });
  cache.invalidate("k");
  release();
  assertEquals(await p, "old");
  assertEquals(cache.needsRefresh("k"), true);
});

Deno.test("withAuthRetry: 401 invalidates and retries once with a fresh login", async () => {
  const cache = new TokenCache();
  let n = 0;
  const seen: string[] = [];
  const res = await withAuthRetry(cache, "k", async () => ({ accessToken: `t${++n}`, expiresInSeconds: 3600 }), async (tok) => {
    seen.push(tok);
    return { status: tok === "t1" ? 401 : 200 };
  });
  assertEquals(res.status, 200);
  assertEquals(seen, ["t1", "t2"]);
  // a second 401 is returned, not looped on
  const again = await withAuthRetry(cache, "k2", async () => ({ accessToken: "x", expiresInSeconds: 3600 }), async () => ({ status: 401 }));
  assertEquals(again.status, 401);
});

Deno.test("toastFetch: one login for many calls, re-login after 401, restaurant header sent", async () => {
  let logins = 0, firstMenus = true;
  const f = installFetch([
    (call) => {
      if (/authentication\/login$/.test(call.url)) return jsonRes(200, { token: { accessToken: `tok${++logins}`, expiresIn: 86400 } });
      if (/menus\/v2\/metadata/.test(call.url)) {
        if (firstMenus) {
          firstMenus = false;
          return jsonRes(401, { message: "expired" });
        }
        return jsonRes(200, { lastUpdated: "x", auth: call.headers.get("authorization"), rg: call.headers.get("toast-restaurant-external-id") });
      }
    },
  ]);
  try {
    const cr = creds("TOAST") as unknown as Credentials;
    const r = await toastFetch(cr, "/menus/v2/metadata");
    assertEquals(r.status, 200);
    assertEquals((r.body as Record<string, string>).auth, "Bearer tok2");
    assertEquals((r.body as Record<string, string>).rg, "7a1e2b3c-0000-4abc-8def-000000000029");
    await toastFetch(cr, "/menus/v2/metadata");
    assertEquals(logins, 2);
  } finally {
    f.restore();
  }
});
