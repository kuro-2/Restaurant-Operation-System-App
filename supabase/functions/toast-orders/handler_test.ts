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
import { handler } from "./handler.ts";

const G = (n: number) => `00000000-0000-4000-8000-${String(n).padStart(12, "0")}`;
const ORDER = "11111111-1111-4111-8111-111111111111";
const req = () => post("https://fn.test/toast-orders", { brand_id: "b1", store_id: "s1", order_id: ORDER }, { "x-internal-token": INTERNAL_TOKEN });

function routes(opts: { attempts?: number; post: () => Response; bulk?: unknown[]; results: unknown[] }): Route[] {
  return [
    internalOk,
    toastLogin,
    rpcRoute("integration_credentials", (a) =>
      a.p_provider === "TOAST"
        ? creds("TOAST", { dining_options: { PICKUP: G(900) }, other_payment_guid: G(901) })
        : { connection: null }),
    on("GET", /\/rest\/v1\/orders\?/, () =>
      jsonRes(200, [{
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
      }])),
    rpcRoute("toast_order_payload", () => ({
      externalId: "ext-1",
      checks: [{ selections: [{ item: { guid: G(1) }, itemGroup: { guid: G(2) }, quantity: 1, displayName: "Burger", modifiers: [] }] }],
    })),
    rpcRoute("toast_order_result", (a) => {
      opts.results.push(a);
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
