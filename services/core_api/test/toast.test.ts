// node --test --experimental-strip-types services/core_api/test/
import { test } from "node:test";
import assert from "node:assert/strict";
import { REFRESH_WINDOW_MS, ToastTokenCache } from "../src/toast/toast_auth.ts";
import { businessDate, detectCycles, maxDepth, promisedOpenedDate } from "../src/toast/modifier_graph.ts";

const DAY_S = 86_400;

test("token is cached for its 24h lifetime", async () => {
  let t = 0;
  const cache = new ToastTokenCache(async () => ({ token: { accessToken: `tok${t}`, expiresIn: DAY_S, tokenType: "Bearer" } }), () => t);
  assert.equal(await cache.getAccessToken(), "tok0");
  t = (DAY_S * 1000) - REFRESH_WINDOW_MS - 1; // 1 ms before the refresh window
  assert.equal(await cache.getAccessToken(), "tok0");
  assert.equal(cache.fetchCount, 1);
});

test("token refreshes in its final 60 seconds", async () => {
  let t = 0;
  const cache = new ToastTokenCache(async () => ({ token: { accessToken: `tok${t}`, expiresIn: DAY_S, tokenType: "Bearer" } }), () => t);
  await cache.getAccessToken();
  t = DAY_S * 1000 - REFRESH_WINDOW_MS; // exactly 60s left
  assert.equal(await cache.getAccessToken(), `tok${t}`);
  assert.equal(cache.fetchCount, 2);
});

test("concurrent callers share one refresh (single-flight)", async () => {
  let calls = 0;
  const cache = new ToastTokenCache(async () => {
    calls++;
    await new Promise((r) => setTimeout(r, 10));
    return { token: { accessToken: "shared", expiresIn: DAY_S, tokenType: "Bearer" } };
  });
  const tokens = await Promise.all(Array.from({ length: 25 }, () => cache.getAccessToken()));
  assert.ok(tokens.every((x) => x === "shared"));
  assert.equal(calls, 1);
});

test("invalidate after 401 forces re-auth", async () => {
  const cache = new ToastTokenCache(async () => ({ token: { accessToken: "x", expiresIn: DAY_S, tokenType: "Bearer" } }));
  await cache.getAccessToken();
  cache.invalidate();
  await cache.getAccessToken();
  assert.equal(cache.fetchCount, 2);
});

test("failed refresh does not poison the cache", async () => {
  let fail = true;
  const cache = new ToastTokenCache(async () => {
    if (fail) throw new Error("toast down");
    return { token: { accessToken: "ok", expiresIn: DAY_S, tokenType: "Bearer" } };
  });
  await assert.rejects(cache.getAccessToken());
  fail = false;
  assert.equal(await cache.getAccessToken(), "ok");
});

test("modifier cycle detection (visitedGroupRefIds)", () => {
  const groups = [
    { referenceId: "patty", name: "Patty", childGroupRefs: ["cheese"] },
    { referenceId: "cheese", name: "Cheese", childGroupRefs: ["melt"] },
    { referenceId: "melt", name: "Melt", childGroupRefs: [] },
  ];
  assert.deepEqual(detectCycles(groups), []);
  assert.equal(maxDepth(groups, "patty"), 3);
  groups[2].childGroupRefs.push("patty");
  const cycles = detectCycles(groups);
  assert.equal(cycles.length, 1);
  assert.deepEqual(cycles[0], ["patty", "cheese", "melt", "patty"]);
  assert.equal(maxDepth(groups, "patty"), Infinity);
});

test("openedDate equals promisedDate for scheduled orders", () => {
  const d = promisedOpenedDate(new Date("2026-12-14T17:30:00Z"));
  assert.equal(d.openedDate, d.promisedDate);
  assert.equal(d.promisedDate, "2026-12-14T17:30:00.000+0000");
  assert.deepEqual(promisedOpenedDate(null), {});
});

test("business date uses 4 AM local cutoff", () => {
  // 3:30 AM New York on Dec 14 still belongs to business date Dec 13
  assert.equal(businessDate(new Date("2026-12-14T08:30:00Z"), "America/New_York"), 20261213);
  // 4:30 AM New York belongs to Dec 14
  assert.equal(businessDate(new Date("2026-12-14T09:30:00Z"), "America/New_York"), 20261214);
});

test("a login running when the token is invalidated (401) is not cached", async () => {
  let release: () => void = () => {};
  const gate = new Promise<void>((r) => (release = r));
  let n = 0;
  const cache = new ToastTokenCache(async () => {
    n++;
    if (n === 1) await gate;
    return { token: { accessToken: `tok${n}`, expiresIn: DAY_S, tokenType: "Bearer" } };
  });
  const first = cache.getAccessToken();
  cache.invalidate();
  release();
  assert.equal(await first, "tok1");
  assert.equal(cache.needsRefresh(), true);
  assert.equal(await cache.getAccessToken(), "tok2");
});

test("a login answer without a token is an error and is not cached", async () => {
  const cache = new ToastTokenCache(async () => ({ token: { accessToken: "", expiresIn: DAY_S, tokenType: "Bearer" } }));
  await assert.rejects(() => cache.getAccessToken());
  assert.equal(cache.needsRefresh(), true);
});
