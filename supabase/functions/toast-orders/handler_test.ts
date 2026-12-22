// deno test supabase/functions/toast-orders/ — the order write never punches a ticket twice.
import { assert, assertEquals } from "jsr:@std/assert@1";
import {
  creds,
  installFetch,
  INTERNAL_TOKEN,
  internalOk,
  jsonRes,
  on,
  post,
  resetError,
  type Route,
  rpcRoute,
  toastLogin,
} from "../_shared/test_utils.ts";
import { handler, IN_FLIGHT_MS, inFlightSince, sendingNote } from "./handler.ts";

const G = (n: number) => `00000000-0000-4000-8000-${String(n).padStart(12, "0")}`;
const ORDER = "11111111-1111-4111-8111-111111111111";
const req = () => post("https://fn.test/toast-orders", { brand_id: "b1", store_id: "s1", order_id: ORDER }, { "x-internal-token": INTERNAL_TOKEN });

type OrderState = Record<string, unknown>;

/** The order row, with PostgREST's PATCH as a compare-and-set on updated_at (like the real filter). */
function orderRoutes(row: OrderState): Route[] {
  let tick = 0;
  return [
    on("GET", /\/rest\/v1\/orders\?/, () => jsonRes(200, [{ ...row }])),
    on("PATCH", /\/rest\/v1\/orders\?/, (c) => {
      const want = decodeURIComponent(new URL(c.url).searchParams.get("updated_at") ?? "").replace(/^eq\./, "");
      if (want !== row.updated_at) return jsonRes(200, []);
      Object.assign(row, c.body as object, { updated_at: `2026-12-22T10:00:0${++tick}.000000+00:00` });
      return jsonRes(200, [{ ...row }]);
    }),
  ];
}

function routes(opts: { attempts?: number; post: () => Response; bulk?: unknown[]; results: unknown[]; row?: OrderState }): Route[] {
  const row: OrderState = opts.row ?? {
    id: ORDER,
    external_id: "ext-1",
    order_number: 7,
    fulfillment_mode: "PICKUP",
    total_cents: 2000,
    tip_cents: 0,
    pos_status: "SENT",
    pos_attempts: opts.attempts ?? 1,
    toast_order_guid: null,
    toast_business_date: "2026-12-22",
    pos_failure_reason: null,
    updated_at: "2026-12-22T10:00:00.000000+00:00",
  };
  return [
    internalOk,
    toastLogin,
    rpcRoute("integration_credentials", (a) =>
      a.p_provider === "TOAST"
        ? creds("TOAST", { dining_options: { PICKUP: G(900) }, other_payment_guid: G(901) })
        : { connection: null }),
    ...orderRoutes(row),
    rpcRoute("toast_order_payload", () => ({
      externalId: "ext-1",
      checks: [{ selections: [{ item: { guid: G(1) }, itemGroup: { guid: G(2) }, quantity: 1, displayName: "Burger", modifiers: [] }] }],
    })),
    rpcRoute("toast_order_result", (a) => {
      opts.results.push(a);
      // like the database: the send's note is cleared / replaced by the result
      row.pos_failure_reason = a.p_ok ? null : a.p_error;
      row.pos_status = a.p_ok ? "ACCEPTED" : "FAILED";
      return null;
    }),
    rpcRoute("integration_report", () => null),
    on("POST", /\/orders\/v2\/orders$/, opts.post),
    on("GET", /\/orders\/v2\/ordersBulk/, () => jsonRes(200, opts.bulk ?? [])),
  ];
}

Deno.test("toast-orders: success sends one POST with a valid body and reports the guid", async () => {
  const results: any[] = [];
  const f = installFetch(routes({ post: () => jsonRes(200, { guid: "toast-1" }), results }));
  try {
    const r = await (await handler(req())).json();
    assertEquals(r.ok, true);
    assertEquals(f.count(/\/orders\/v2\/orders$/, "POST"), 1);
    const sent = f.calls.find((c) => /\/orders\/v2\/orders$/.test(c.url))!.body as any;
    assertEquals(sent.diningOption.guid, G(900));
    assertEquals(sent.checks[0].payments[0].amount, 20);
    assertEquals(results[0].p_ok, true);
    assertEquals(results[0].p_toast_guid, "toast-1");
  } finally {
    f.restore();
  }
});

Deno.test("toast-orders: a 502 is not re-posted; Toast is asked and the order it already has is accepted", async () => {
  const results: any[] = [];
  const f = installFetch(routes({ post: () => jsonRes(502, {}), bulk: [{ guid: "toast-9", externalId: "ext-1" }], results }));
  try {
    const r = await (await handler(req())).json();
    assertEquals(r.ok, true);
    assertEquals(r.reconciled, true);
    assertEquals(f.count(/\/orders\/v2\/orders$/, "POST"), 1);
    assertEquals(results[0].p_toast_guid, "toast-9");
  } finally {
    f.restore();
  }
});

Deno.test("toast-orders: a dropped connection is not re-posted; not in Toast ⇒ failed with 'Retry is safe'", async () => {
  const results: any[] = [];
  const f = installFetch(routes({
    post: () => {
      throw resetError();
    },
    results,
  }));
  try {
    const r = await (await handler(req())).json();
    assertEquals(r.ok, false);
    assertEquals(f.count(/\/orders\/v2\/orders$/, "POST"), 1);
    assertEquals(results[0].p_ok, false);
    assert(String(results[0].p_error).includes("Retry is safe"));
  } finally {
    f.restore();
  }
});

Deno.test("toast-orders: a retry looks the order up first and does not post when Toast has it", async () => {
  const results: any[] = [];
  const f = installFetch(routes({ attempts: 2, post: () => jsonRes(200, { guid: "dup" }), bulk: [{ guid: "toast-1", externalId: "ext-1" }], results }));
  try {
    const r = await (await handler(req())).json();
    assertEquals(r.found_existing, true);
    assertEquals(f.count(/\/orders\/v2\/orders$/, "POST"), 0);
    assertEquals(results[0].p_toast_guid, "toast-1");
  } finally {
    f.restore();
  }
});

Deno.test("toast-orders: unmapped dining option is reported, nothing is sent", async () => {
  const results: any[] = [];
  const base = routes({ post: () => jsonRes(200, {}), results });
  base.splice(2, 1, rpcRoute("integration_credentials", (a) => a.p_provider === "TOAST" ? creds("TOAST", {}) : { connection: null }));
  const f = installFetch(base);
  try {
    const r = await (await handler(req())).json();
    assertEquals(r.ok, false);
    assertEquals(f.count(/toasttab|orders\/v2/), 0);
    assert(String(results[0].p_error).startsWith("Needs Toast mapping"));
  } finally {
    f.restore();
  }
});

Deno.test("toast-orders: callers without the internal token are refused", async () => {
  const f = installFetch([rpcRoute("internal_token_ok", () => false)]);
  try {
    assertEquals((await handler(req())).status, 401);
  } finally {
    f.restore();
  }
});

Deno.test("toast-orders: the send claims the order first (compare-and-set) and a first send does not look up", async () => {
  const results: any[] = [];
  const f = installFetch(routes({ post: () => jsonRes(200, { guid: "toast-1" }), results }));
  try {
    const r = await (await handler(req())).json();
    assertEquals(r.ok, true);
    const patch = f.calls.find((c) => c.method === "PATCH")!;
    assert(decodeURIComponent(patch.url).includes("updated_at=eq.2026-12-22T10:00:00.000000+00:00"));
    assert(String((patch.body as any).pos_failure_reason).startsWith("Sending to Toast"));
    assertEquals(f.count(/ordersBulk/), 0);
  } finally {
    f.restore();
  }
});

Deno.test("toast-orders: two sends of the same order at once (double Retry, pg_net together) ⇒ one Toast POST", async () => {
  const results: any[] = [];
  let release!: () => void;
  const gate = new Promise<void>((r) => (release = r));
  const f = installFetch(routes({
    attempts: 1,
    post: () => jsonRes(200, { guid: "toast-1" }),
    results,
  }));
  // hold the first Toast POST open until the second call has run
  const original = globalThis.fetch;
  globalThis.fetch = (async (input: RequestInfo | URL, init?: RequestInit) => {
    const url = String(input instanceof Request ? input.url : input);
    if (/\/orders\/v2\/orders$/.test(url) && String(init?.method).toUpperCase() === "POST") await gate;
    return original(input, init);
  }) as typeof fetch;
  try {
    const first = handler(req());
    // let the first call claim the order and reach the POST
    for (let i = 0; i < 50 && f.count(/\/orders\/v2\/orders$/, "POST") === 0; i++) await new Promise((r) => setTimeout(r, 1));
    const second = await (await handler(req())).json();
    assertEquals(second.skipped, "in_flight");
    release();
    const r1 = await (await first).json();
    assertEquals(r1.ok, true);
    assertEquals(f.count(/\/orders\/v2\/orders$/, "POST"), 1);
    assertEquals(results.length, 1, "only the running send reports");
  } finally {
    globalThis.fetch = original;
    f.restore();
  }
});

Deno.test("toast-orders: a fresh claim by another send ⇒ skipped (nothing posted, nothing reported)", async () => {
  const results: any[] = [];
  const row = {
    id: ORDER, external_id: "ext-1", order_number: 7, fulfillment_mode: "PICKUP", total_cents: 2000, tip_cents: 0,
    pos_status: "SENT", pos_attempts: 2, toast_order_guid: null, toast_business_date: "2026-12-22",
    pos_failure_reason: sendingNote(Date.now() - 30_000), updated_at: "2026-12-22T10:00:00.000000+00:00",
  };
  const f = installFetch(routes({ post: () => jsonRes(200, { guid: "dup" }), results, row }));
  try {
    const r = await (await handler(req())).json();
    assertEquals(r.skipped, "in_flight");
    assertEquals(f.count(/toasttab|orders\/v2/), 0);
    assertEquals(f.count(/\/rest\/v1\/orders/, "PATCH"), 0);
    assertEquals(results.length, 0);
  } finally {
    f.restore();
  }
});

Deno.test("toast-orders: a stale claim (send died > 2 min ago) is taken over, and Toast is asked by externalId first", async () => {
  const results: any[] = [];
  const row = {
    id: ORDER, external_id: "ext-1", order_number: 7, fulfillment_mode: "PICKUP", total_cents: 2000, tip_cents: 0,
    pos_status: "SENT", pos_attempts: 1, toast_order_guid: null, toast_business_date: "2026-12-22",
    pos_failure_reason: sendingNote(Date.now() - IN_FLIGHT_MS - 5_000), updated_at: "2026-12-22T10:00:00.000000+00:00",
  };
  const f = installFetch(routes({ post: () => jsonRes(200, { guid: "dup" }), bulk: [{ guid: "toast-1", externalId: "ext-1" }], results, row }));
  try {
    const r = await (await handler(req())).json();
    assertEquals(r.found_existing, true);
    assertEquals(f.count(/\/orders\/v2\/orders$/, "POST"), 0);
    assertEquals(results[0].p_toast_guid, "toast-1");
  } finally {
    f.restore();
  }
});

Deno.test("toast-orders: the claim lost to another write is re-read; a claim that cannot be taken still looks up first", async () => {
  const results: any[] = [];
  const base = routes({ post: () => jsonRes(200, { guid: "toast-2" }), results });
  // the PATCH endpoint is down: we cannot be sure no other send ran, so Toast is asked before posting
  const f = installFetch([on("PATCH", /\/rest\/v1\/orders\?/, () => jsonRes(503, { message: "down" })), ...base]);
  try {
    const r = await (await handler(req())).json();
    assertEquals(r.ok, true);
    assertEquals(f.count(/ordersBulk/), 1);
    assertEquals(f.count(/\/orders\/v2\/orders$/, "POST"), 1);
  } finally {
    f.restore();
  }
});

Deno.test("toast-orders: inFlightSince reads only our own fresh note", () => {
  const now = Date.parse("2026-12-22T10:00:00Z");
  assertEquals(inFlightSince({ pos_status: "SENT", pos_failure_reason: sendingNote(now - 60_000) }, now), now - 60_000);
  assertEquals(inFlightSince({ pos_status: "SENT", pos_failure_reason: sendingNote(now - IN_FLIGHT_MS) }, now), null);
  assertEquals(inFlightSince({ pos_status: "ACCEPTED", pos_failure_reason: sendingNote(now) }, now), null);
  assertEquals(inFlightSince({ pos_status: "FAILED", pos_failure_reason: "Toast answered 500" }, now), null);
  assertEquals(inFlightSince({ pos_status: "SENT", pos_failure_reason: null }, now), null);
  assertEquals(inFlightSince({ pos_status: "SENT", pos_failure_reason: "Sending to Toast… started nonsense" }, now), null);
});
