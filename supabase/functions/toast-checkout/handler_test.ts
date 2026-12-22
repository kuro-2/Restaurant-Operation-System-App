// deno test supabase/functions/toast-checkout/ — signatures, amounts, late payments, refunds, create.
import { assert, assertEquals } from "jsr:@std/assert@1";
import { hmacSha256Base64 } from "../_shared/toast_signature.ts";
import {
  creds,
  installFetch,
  INTERNAL_TOKEN,
  internalOk,
  jsonRes,
  on,
  post,
  type Route,
  rpcRoute,
  toastLogin,
} from "../_shared/test_utils.ts";
import { handler, paidCents } from "./handler.ts";

const REF = "cs_0123456789abcdef0123456789abcdef";
const SECRET = "whsec_test";
const future = () => new Date(Date.now() + 10 * 60_000).toISOString();

type Seen = { confirms: any[]; reports: any[]; refunds: any[] };

function routes(row: Record<string, unknown>, seen: Seen, extra: Route[] = [], checkoutSettings: Record<string, unknown> = {}): Route[] {
  return [
    internalOk,
    toastLogin,
    ...extra,
    on("GET", /\/rest\/v1\/payment_checkout_sessions\?/, () =>
      jsonRes(200, [{
        id: "sess-1",
        brand_id: "b1",
        store_id: "s1",
        session_ref: REF,
        amount_cents: 4028,
        purpose: "ORDER",
        order_id: "o1",
        reservation_id: null,
        mode: "SANDBOX",
        status: "OPEN",
        provider_session_id: "prov-1",
        provider_payment_id: null,
        checkout_url: null,
        guest_session_id: null,
        expires_at: future(),
        ...row,
      }])),
    on("GET", /\/rest\/v1\/orders\?/, () => jsonRes(200, [{ order_number: 41, guest_email: "g@example.com" }])),
    rpcRoute("integration_credentials", (a) =>
      a.p_provider === "TOAST_CHECKOUT"
        ? creds("TOAST_CHECKOUT", checkoutSettings, { secrets: { webhook_secret: SECRET } })
        : creds("TOAST", { api_host: "https://ws-sandbox-api.eng.toasttab.com" })),
    rpcRoute("checkout_confirm", (a) => {
      seen.confirms.push(a);
      return { status: a.p_paid ? "PAID" : "FAILED" };
    }),
    rpcRoute("checkout_status", () => ({ status: row.status ?? "OPEN" })),
    rpcRoute("checkout_set_page", (a) => ({ status: "OPEN", url: a.p_url })),
    rpcRoute("integration_report", (a) => {
      seen.reports.push(a);
      return null;
    }),
    rpcRoute("checkout_refund_result", (a) => {
      seen.refunds.push(a);
      return null;
    }),
  ];
}
const fresh = (): Seen => ({ confirms: [], reports: [], refunds: [] });

async function signed(body: unknown, secret = SECRET) {
  const raw = new TextEncoder().encode(JSON.stringify(body));
  const sig = await hmacSha256Base64(secret, raw);
  return new Request("https://fn.test/toast-checkout?action=webhook", {
    method: "POST",
    headers: { "toast-signature": sig, "toast-timestamp": String(Date.now()), "content-type": "application/json" },
    body: raw,
  });
}

Deno.test("webhook: unsigned or wrongly signed is refused, nothing confirmed", async () => {
  const seen = fresh();
  const f = installFetch(routes({}, seen));
  try {
    const unsigned = new Request("https://fn.test/toast-checkout?action=webhook", {
      method: "POST",
      headers: { "toast-timestamp": String(Date.now()) },
      body: JSON.stringify({ externalReference: REF, status: "PAID", amount: 40.28 }),
    });
    assertEquals((await handler(unsigned)).status, 401);
    assertEquals((await handler(await signed({ externalReference: REF, status: "PAID" }, "wrong"))).status, 401);
    assertEquals(seen.confirms.length, 0);
  } finally {
    f.restore();
  }
});

Deno.test("webhook: signed, status API down ⇒ the signed body decides; a tip on the page is fine", async () => {
  const seen = fresh();
  const f = installFetch(routes({}, seen, [on("GET", /\/checkout\/v1\/sessions\//, () => jsonRes(503, {}))]));
  try {
    const res = await handler(await signed({ externalReference: REF, status: "COMPLETED", amount: 45.28, tipAmount: 5, paymentGuid: "pg" }));
    assertEquals(res.status, 200);
    assertEquals(seen.confirms.length, 1);
    const v = seen.confirms[0];
    assertEquals(v.p_paid, true);
    assertEquals(v.p_verification.verified_by, "signed_webhook");
    assertEquals(v.p_verification.amount_cents, 4028);
    assertEquals(v.p_verification.tip_cents, 500);
  } finally {
    f.restore();
  }
});

Deno.test("verify: paid without an amount is not accepted and staff are told", async () => {
  const seen = fresh();
  const f = installFetch(routes({}, seen, [on("GET", /\/checkout\/v1\/sessions\/prov-1$/, () => jsonRes(200, { status: "PAID", externalReference: REF }))]));
  try {
    const r = await (await handler(post("https://fn.test/toast-checkout", { action: "verify", session_ref: REF }))).json();
    assertEquals(r.state, "PENDING");
    assertEquals(seen.confirms.length, 0);
    assert(seen.reports.some((x) => String(x.p_summary).includes("without an amount")));
  } finally {
    f.restore();
  }
});

Deno.test("verify: short payment is passed to the database (it decides) and flagged for a refund", async () => {
  const seen = fresh();
  const f = installFetch(routes({}, seen, [on("GET", /\/checkout\/v1\/sessions\/prov-1$/, () => jsonRes(200, { status: "PAID", amount: 30 }))]));
  try {
    await handler(post("https://fn.test/toast-checkout", { action: "verify", session_ref: REF }));
    assertEquals(seen.confirms[0].p_verification.amount_cents, 3000);
    assert(seen.reports.some((x) => x.p_kind === "CHECKOUT_AMOUNT_MISMATCH"));
  } finally {
    f.restore();
  }
});

Deno.test("verify: a payment after the session expired is still reported (late) and staff alerted", async () => {
  const seen = fresh();
  const f = installFetch(routes({ status: "EXPIRED", expires_at: new Date(Date.now() - 60_000).toISOString() }, seen, [
    on("GET", /\/checkout\/v1\/sessions\/prov-1$/, () => jsonRes(200, { status: "PAID", amount: 40.28 })),
  ]));
  try {
    await handler(post("https://fn.test/toast-checkout", { action: "verify", session_ref: REF }));
    assertEquals(seen.confirms.length, 1);
    assertEquals(seen.confirms[0].p_verification.late, true);
    assert(seen.reports.some((x) => x.p_kind === "CHECKOUT_LATE_PAYMENT"));
  } finally {
    f.restore();
  }
});

Deno.test("create: an expiring session gets no page; a lost create is found by reference, not re-created", async () => {
  const seen = fresh();
  const f1 = installFetch(routes({ status: "CREATED", expires_at: new Date(Date.now() + 30_000).toISOString() }, seen));
  try {
    assertEquals((await handler(post("https://fn.test/toast-checkout", { action: "create", session_ref: REF }))).status, 409);
  } finally {
    f1.restore();
  }
  const f = installFetch(routes({ status: "CREATED", provider_session_id: null }, seen, [
    on("GET", /\/checkout\/v1\/sessions\/cs_/, () => jsonRes(200, { status: "OPEN", checkoutUrl: "https://pay.example/p/1", id: "prov-1" })),
  ]));
  try {
    const r = await (await handler(post("https://fn.test/toast-checkout", { action: "create", session_ref: REF }))).json();
    assertEquals(r.reused, true);
    assertEquals(f.count(/\/checkout\/v1\/sessions$/, "POST"), 0);
  } finally {
    f.restore();
  }
});

Deno.test("create: a 502 is not retried (no second checkout page)", async () => {
  const seen = fresh();
  const f = installFetch(routes({ status: "CREATED" }, seen, [
    on("GET", /\/checkout\/v1\/sessions\//, () => jsonRes(404, {})),
    on("POST", /\/checkout\/v1\/sessions$/, () => jsonRes(502, {})),
  ]));
  try {
    const res = await handler(post("https://fn.test/toast-checkout", { action: "create", session_ref: REF }));
    assertEquals(res.status, 502);
    assertEquals(f.count(/\/checkout\/v1\/sessions$/, "POST"), 1);
  } finally {
    f.restore();
  }
});

const REFUND_ID = "6f1c2d3e-0000-4000-8000-00000000ab12";
const refundDetails = (over: Record<string, unknown> = {}) => ({
  refund_id: REFUND_ID,
  brand_id: "b1",
  store_id: "s1",
  amount_cents: 1500,
  currency: "USD",
  method: "TOAST_API",
  status: "PENDING",
  session_ref: REF,
  provider_session_id: "prov-1",
  provider_payment_id: "pay-1",
  refund_path: null,
  ...over,
});
const refundRoute = (over: Record<string, unknown> = {}, asked: any[] = []): Route =>
  rpcRoute("checkout_refund_request", (a) => {
    asked.push(a);
    return refundDetails(over);
  });
const refundCall = (body: Record<string, unknown> = {}, internal = true) =>
  post("https://fn.test/toast-checkout", { action: "refund", refund_id: REFUND_ID, session_ref: REF, ...body },
    internal ? { "x-internal-token": INTERNAL_TOKEN } : {});

Deno.test("refund (C1): internal only; reads checkout_refund_request(refund_id), posts once, reports checkout_refund_result", async () => {
  const seen = fresh();
  const asked: any[] = [];
  const f = installFetch(routes({ status: "PAID", provider_payment_id: "pay-1" }, seen, [
    refundRoute({}, asked),
    on("POST", /\/payments\/pay-1\/refund$/, () => jsonRes(200, { status: "REFUNDED", id: "rf-1" })),
  ], { refund_path: "/payments/{payment}/refund" }));
  try {
    assertEquals((await handler(refundCall({}, false))).status, 401);
    assertEquals((await handler(refundCall({ refund_id: "nope" }))).status, 400);
    const r = await (await handler(refundCall())).json();
    assertEquals([r.ok, r.state, r.reference], [true, "REFUNDED", "rf-1"]);
    assertEquals(asked, [{ p_refund_id: REFUND_ID }]);
    const sent = f.calls.find((c) => /refund$/.test(c.url))!;
    assertEquals((sent.body as any).amountInCents, 1500, "the amount comes from the database");
    assertEquals(sent.headers.get("idempotency-key"), "rf_6f1c2d3e00004000800000000000ab12");
    assertEquals(seen.refunds, [{ p_refund_id: REFUND_ID, p_ok: true, p_reference: "rf-1", p_error: null }]);
  } finally {
    f.restore();
  }
});

Deno.test("refund (C1): the database's refund_path wins; accepted-but-processing still reports ok with our reference", async () => {
  const seen = fresh();
  const f = installFetch(routes({ status: "PAID" }, seen, [
    refundRoute({ refund_path: "/sessions/{ref}/refund" }),
    on("POST", /\/sessions\/cs_[0-9a-f]+\/refund$/, () => jsonRes(202, {})),
  ]));
  try {
    const r = await (await handler(refundCall())).json();
    assertEquals([r.ok, r.state], [true, "PENDING"]);
    assertEquals(seen.refunds[0].p_reference, "rf_6f1c2d3e00004000800000000000ab12");
  } finally {
    f.restore();
  }
});

Deno.test("refund (C1): a 500 is not retried; reported not ok so staff refund it by hand", async () => {
  const seen = fresh();
  const f = installFetch(routes({ status: "PAID" }, seen, [refundRoute(), on("POST", /refunds$/, () => jsonRes(500, {}))]));
  try {
    const r = await (await handler(refundCall())).json();
    assertEquals([r.ok, r.uncertain], [false, true]);
    assertEquals(f.count(/refunds$/, "POST"), 1);
    assertEquals([seen.refunds[0].p_ok, seen.refunds[0].p_reference], [false, null]);
    assert(String(seen.refunds[0].p_error).includes("Check the payment in Toast"));
  } finally {
    f.restore();
  }
});

Deno.test("refund (C1): declined by Toast ⇒ not ok with Toast's reason", async () => {
  const seen = fresh();
  const f = installFetch(routes({ status: "PAID" }, seen, [refundRoute(), on("POST", /refunds$/, () => jsonRes(422, { message: "already refunded" }))]));
  try {
    const r = await (await handler(refundCall())).json();
    assertEquals(r.ok, false);
    assertEquals(seen.refunds[0], { p_refund_id: REFUND_ID, p_ok: false, p_reference: null, p_error: "already refunded" });
  } finally {
    f.restore();
  }
});

Deno.test("refund (C1): settled or manual refunds are skipped; wrong checkout and over-refunds are refused", async () => {
  for (const over of [{ status: "SUCCEEDED" }, { method: "MANUAL" }]) {
    const seen = fresh();
    const f = installFetch(routes({ status: "PAID" }, seen, [refundRoute(over)]));
    try {
      const r = await (await handler(refundCall())).json();
      assertEquals(r.ok, true);
      assert(r.skipped);
      assertEquals(f.count(/refunds$/, "POST"), 0);
      assertEquals(seen.refunds.length, 0);
    } finally {
      f.restore();
    }
  }
  {
    const seen = fresh();
    const f = installFetch(routes({ status: "PAID" }, seen, [refundRoute()]));
    try {
      const other = "cs_ffffffffffffffffffffffffffffffff";
      assertEquals((await handler(refundCall({ session_ref: other }))).status, 400);
      assertEquals(seen.refunds.length, 0);
    } finally {
      f.restore();
    }
  }
  {
    const seen = fresh();
    const f = installFetch(routes({ status: "PAID" }, seen, [refundRoute({ amount_cents: 999999 })]));
    try {
      const r = await (await handler(refundCall())).json();
      assertEquals(r.ok, false);
      assertEquals(f.count(/refunds$/, "POST"), 0);
      assertEquals(seen.refunds[0].p_ok, false);
    } finally {
      f.restore();
    }
  }
});

Deno.test("verify (F1): amount_cents excludes the tip, tip_cents separate, charged_cents = everything charged", async () => {
  const seen = fresh();
  // session 40.28; the guest added a 5.00 tip on the page: the provider reports 45.28 including the tip
  const f = installFetch(routes({}, seen, [on("GET", /\/checkout\/v1\/sessions\/prov-1$/, () => jsonRes(200, { status: "PAID", amount: 45.28, tipAmount: 5 }))]));
  try {
    await handler(post("https://fn.test/toast-checkout", { action: "verify", session_ref: REF }));
    const v = seen.confirms[0].p_verification;
    assertEquals(seen.confirms[0].p_paid, true);
    assertEquals(v.amount_cents, 4028); // = the session amount: the database compares it as-is, no second tip deduction
    assertEquals(v.tip_cents, 500);
    assertEquals(v.total_cents, 4528);
    assertEquals(v.charged_cents, 4528);
    assertEquals(v.overpaid_cents, 0);
    assertEquals(seen.reports.some((x) => x.p_kind === "CHECKOUT_AMOUNT_MISMATCH"), false);
  } finally {
    f.restore();
  }
});

Deno.test("verify (F1): no tip ⇒ tip_cents 0; a provider that reports the tip outside the amount still adds up", async () => {
  const seen = fresh();
  const f = installFetch(routes({}, seen, [on("GET", /\/checkout\/v1\/sessions\/prov-1$/, () => jsonRes(200, { status: "PAID", amount: 40.28 }))]));
  try {
    await handler(post("https://fn.test/toast-checkout", { action: "verify", session_ref: REF }));
    assertEquals(seen.confirms[0].p_verification.tip_cents, 0);
    assertEquals(seen.confirms[0].p_verification.amount_cents, 4028);
  } finally {
    f.restore();
  }
  const seen2 = fresh();
  const g = installFetch(routes({}, seen2, [on("GET", /\/checkout\/v1\/sessions\/prov-1$/, () => jsonRes(200, { status: "PAID", amount: 40.28, tipAmount: 3 }))], {
    amount_includes_tip: false,
  }));
  try {
    await handler(post("https://fn.test/toast-checkout", { action: "verify", session_ref: REF }));
    const v = seen2.confirms[0].p_verification;
    assertEquals([v.amount_cents, v.tip_cents, v.charged_cents], [4028, 300, 4328]);
  } finally {
    g.restore();
  }
});

Deno.test("verify (F1): a short payment with a tip is short by the amount excluding the tip", async () => {
  const seen = fresh();
  // 35.00 charged of which 5.00 tip: 30.00 toward a 40.28 order
  const f = installFetch(routes({}, seen, [on("GET", /\/checkout\/v1\/sessions\/prov-1$/, () => jsonRes(200, { status: "PAID", amount: 35, tipAmount: 5 }))]));
  try {
    await handler(post("https://fn.test/toast-checkout", { action: "verify", session_ref: REF }));
    const v = seen.confirms[0].p_verification;
    assertEquals([v.amount_cents, v.tip_cents, v.charged_cents], [3000, 500, 3500]);
    assert(seen.reports.some((x) => x.p_kind === "CHECKOUT_AMOUNT_MISMATCH"));
  } finally {
    f.restore();
  }
});

Deno.test("refund (F1): a paid order's refund may include the tip (capped at what the card was charged)", () => {
  const row = { amount_cents: 4028, late_amount_cents: null, verification: { amount_cents: 4028, tip_cents: 500, total_cents: 4528, charged_cents: 4528 } } as any;
  assertEquals(paidCents(row), 4528);
  // older rows without charged_cents: amount + overpaid + tip
  assertEquals(paidCents({ ...row, verification: { amount_cents: 4028, overpaid_cents: 100, tip_cents: 500 } }), 4628);
  assertEquals(paidCents({ ...row, verification: {} }), 4028);
});
