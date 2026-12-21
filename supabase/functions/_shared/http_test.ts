// deno test supabase/functions/_shared/http_test.ts
import { assert, assertEquals, assertRejects } from "jsr:@std/assert@1";
import { backoffMs, httpFetch, isPreSendError, shouldRetry, UncertainRequestError } from "./http.ts";
import { installFetch, jsonRes, refusedError, resetError } from "./test_utils.ts";

const URL_ = "https://api.example/x";

Deno.test("retry policy: a POST is not retried on 5xx or a lost connection, a GET is", () => {
  assertEquals(shouldRetry({ method: "POST" }, 0, { status: 502 }), false);
  assertEquals(shouldRetry({ method: "POST" }, 0, { error: resetError() }), false);
  assertEquals(shouldRetry({ method: "GET" }, 0, { status: 502 }), true);
  assertEquals(shouldRetry({ method: "GET" }, 0, { error: resetError() }), true);
  assertEquals(shouldRetry({ method: "DELETE" }, 0, { status: 503 }), true);
});

Deno.test("retry policy: 429 and pre-send errors are retried for any method; 4xx never", () => {
  assertEquals(shouldRetry({ method: "POST" }, 0, { status: 429 }), true);
  assertEquals(shouldRetry({ method: "POST" }, 0, { error: refusedError() }), true);
  assertEquals(shouldRetry({ method: "POST" }, 0, { status: 400 }), false);
  assertEquals(shouldRetry({ method: "GET" }, 0, { status: 404 }), false);
  assertEquals(shouldRetry({ method: "POST", providerDedupes: true }, 0, { status: 500 }), true);
  assertEquals(shouldRetry({ method: "GET" }, 2, { status: 500 }), false, "attempts are capped");
});

Deno.test("pre-send errors are recognised; timeouts and resets are not", () => {
  assert(isPreSendError(refusedError()));
  assert(isPreSendError(new TypeError("dns error: failed to lookup address information")));
  assert(!isPreSendError(resetError()));
  assert(!isPreSendError(new DOMException("timed out", "TimeoutError")));
});

Deno.test("httpFetch: POST that gets 502 is sent exactly once; GET is retried", async () => {
  const f = installFetch([(c) => (c.method === "POST" || f.calls.length === 1 ? jsonRes(502, {}) : jsonRes(200, { ok: true }))]);
  try {
    const r = await httpFetch(URL_, { method: "POST", body: "{}" });
    assertEquals(r.status, 502);
    assertEquals(f.calls.length, 1);
    f.calls.length = 0;
    const g = await httpFetch(URL_, { method: "GET" });
    assertEquals(g.status, 200);
    assertEquals(f.calls.length, 2);
  } finally {
    f.restore();
  }
});

Deno.test("httpFetch: POST whose connection drops after sending throws UncertainRequestError, no retry", async () => {
  const f = installFetch([() => {
    throw resetError();
  }]);
  try {
    await assertRejects(() => httpFetch(URL_, { method: "POST", body: "{}" }), UncertainRequestError);
    assertEquals(f.calls.length, 1);
  } finally {
    f.restore();
  }
});

Deno.test("httpFetch: POST refused before sending is retried; 429 honours Retry-After", async () => {
  let n = 0;
  const f = installFetch([() => {
    n++;
    if (n === 1) throw refusedError();
    if (n === 2) return jsonRes(429, {}, { "retry-after": "1" });
    return jsonRes(201, { ok: true });
  }]);
  try {
    const r = await httpFetch(URL_, { method: "POST", body: "{}" }, { maxAttempts: 3 });
    assertEquals(r.status, 201);
    assertEquals(f.calls.length, 3);
  } finally {
    f.restore();
  }
});

Deno.test("backoff: Retry-After wins (capped), otherwise exponential", () => {
  assertEquals(backoffMs(0, "2", () => 0), 2000);
  assertEquals(backoffMs(0, "120", () => 0), 5000);
  assertEquals(backoffMs(0, null, () => 0), 400);
  assertEquals(backoffMs(2, null, () => 0), 1600);
});
