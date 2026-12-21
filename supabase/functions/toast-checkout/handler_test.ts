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
import { handler } from "./handler.ts";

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

Deno.test("refund: internal only; posts once to the configured refund path and reports the result", async () => {
  const seen = fresh();
  const f = installFetch(routes({ status: "PAID", provider_payment_id: "pay-1" }, seen, [
    on("POST", /\/payments\/pay-1\/refund$/, () => jsonRes(200, { status: "REFUNDED", id: "rf-1" })),
  ], { refund_path: "/payments/{payment}/refund" }));
  try {
    const anon = await handler(post("https://fn.test/toast-checkout", { action: "refund", session_ref: REF }));
    assertEquals(anon.status, 401);
    const r = await (await handler(post("https://fn.test/toast-checkout", { action: "refund", session_ref: REF, amount_cents: 1500 }, {
      "x-internal-token": INTERNAL_TOKEN,
    }))).json();
    assertEquals([r.ok, r.state, r.refund_id], [true, "REFUNDED", "rf-1"]);
    const sent = f.calls.find((c) => /refund$/.test(c.url))!;
    assertEquals((sent.body as any).amountInCents, 1500);
    assertEquals(sent.headers.get("idempotency-key"), "rf_0123456789abcdef0123456789abcdef_1500");
    assertEquals(seen.refunds[0].p_ok, true);
    const tooMuch = await handler(post("https://fn.test/toast-checkout", { action: "refund", session_ref: REF, amount_cents: 999999 }, {
      "x-internal-token": INTERNAL_TOKEN,
    }));
    assertEquals(tooMuch.status, 400);
  } finally {
    f.restore();
  }
});

Deno.test("refund: a 500 is not retried and is reported as unknown", async () => {
  const seen = fresh();
  const f = installFetch(routes({ status: "PAID" }, seen, [on("POST", /refunds$/, () => jsonRes(500, {}))]));
  try {
    const r = await (await handler(post("https://fn.test/toast-checkout", { action: "refund", session_ref: REF }, {
      "x-internal-token": INTERNAL_TOKEN,
    }))).json();
    assertEquals([r.ok, r.uncertain], [false, true]);
    assertEquals(f.count(/refunds$/, "POST"), 1);
    assertEquals(seen.refunds[0].p_ok, false);
  } finally {
    f.restore();
  }
});
