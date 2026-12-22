// deno test supabase/functions/_shared/checkout_contract_test.ts — hosted checkout adapter.
import { assert, assertEquals, assertThrows } from "jsr:@std/assert@1";
import {
  checkAmount,
  contractPath,
  contractUrl,
  createPath,
  createRequest,
  parseRefund,
  parseStatus,
  refundPath,
  refundReference,
  refundRequest,
  statusPathByRef,
  webhookReference,
} from "./checkout_contract.ts";

const row = {
  session_ref: "cs_0123456789abcdef0123456789abcdef",
  amount_cents: 4028,
  purpose: "ORDER" as const,
  order_id: "o1",
  reservation_id: null,
  expires_at: "2026-12-18T15:00:00Z",
  provider_session_id: "prov-1",
  provider_payment_id: "pay-1",
};

Deno.test("contract paths: placeholders filled, full URLs refused", () => {
  assertEquals(createPath({}), "/checkout/v1/sessions");
  assertEquals(contractPath("/x/{id}/y/{ref}", { id: "a b", ref: "cs_1" }), "/x/a%20b/y/cs_1");
  assertEquals(contractPath("/x/{id}", { id: "", ref: "cs_1" }), "/x/cs_1");
  assertThrows(() => contractPath("https://evil.example/steal", { ref: "cs" }));
  assertThrows(() => contractPath("//evil.example/x", { ref: "cs" }));
  assertEquals(statusPathByRef({ status_path: "/s?ref={ref}" }, "cs_1"), "/s?ref=cs_1");
  assertEquals(contractUrl("https://pay.example/", "/a"), "https://pay.example/a");
  assertThrows(() => contractUrl("http://pay.example", "/a"));
  assertThrows(() => contractUrl("https://pay.example/base", "/a"));
});

Deno.test("create request: app link return with web fallback; server amount in cents and dollars", () => {
  const b = createRequest({ app_return_url: "pcd://checkout/done", return_url: "https://pcd.example/#/checkout/done" }, row, "rg", {});
  assertEquals(b.returnUrl, `pcd://checkout/done?ref=${row.session_ref}`);
  assertEquals(b.fallbackUrl, `https://pcd.example/#/checkout/done?ref=${row.session_ref}`);
  assertEquals(b.amountInCents, 4028);
  assertEquals(b.amount, 40.28);
  assertEquals(b.expiresAt, row.expires_at);
});

Deno.test("status: a tip added on the page is separated from the base amount", () => {
  const v = parseStatus({}, { status: "PAID", amount: 45.28, tipAmount: 5 });
  assertEquals([v.total_cents, v.tip_cents, v.amount_cents], [4528, 500, 4028]);
  assertEquals(checkAmount({}, v, 4028), { ok: true, amount_cents: 4028, overpaid_cents: 0 });
  const excl = parseStatus({ amount_includes_tip: false, amount_in_cents: true }, { status: "PAID", amount: 4028, tipAmount: 500 });
  assertEquals(excl.amount_cents, 4028);
});

Deno.test("amount check: missing amount refused by default, short refused, surcharge accepted and noted", () => {
  const noAmount = parseStatus({}, { status: "PAID" });
  assertEquals(checkAmount({}, noAmount, 4028), { ok: false, reason: "missing" });
  assertEquals(checkAmount({ require_amount: false }, noAmount, 4028).ok, true);
  assertEquals(checkAmount({}, parseStatus({}, { status: "PAID", amount: 40 }), 4028), { ok: false, reason: "short", amount_cents: 4000 });
  assertEquals(checkAmount({}, parseStatus({}, { status: "PAID", amount: 41.28 }), 4028), { ok: true, amount_cents: 4028, overpaid_cents: 100 });
});

Deno.test("webhook reference: configured field first, defaults otherwise", () => {
  assertEquals(webhookReference({}, { metadata: { session_ref: "cs_1" } }), "cs_1");
  assertEquals(webhookReference({ reference_field: "data.ref" }, { data: { ref: "cs_2" } }), "cs_2");
});

Deno.test("refunds: path, request body, one reference per database refund, verdicts", () => {
  assertEquals(refundPath({}, row), "/checkout/v1/sessions/prov-1/refunds");
  assertEquals(refundPath({ refund_path: "/payments/{payment}/refund" }, row), "/payments/pay-1/refund");
  const ref = refundReference("6F1C2D3E-0000-4000-8000-00000000AB12");
  assertEquals(ref, "rf_6f1c2d3e00004000800000000000ab12");
  const b = refundRequest(row, 1500, "OpenTable could not book the table", ref);
  assertEquals([b.amount, b.amountInCents, b.externalReference, b.paymentGuid, b.currency], [15, 1500, ref, "pay-1", "USD"]);
  assertEquals(refundRequest(row, 1500, "x", ref, "CAD").currency, "CAD");
  assertEquals(parseRefund({}, 200, { status: "SUCCEEDED", id: "rf9" }), { state: "REFUNDED", refund_id: "rf9", raw_status: "SUCCEEDED" });
  assertEquals(parseRefund({}, 202, {}).state, "PENDING");
  assertEquals(parseRefund({}, 200, { status: "DECLINED" }).state, "FAILED");
  const bad = parseRefund({}, 422, { message: "already refunded" });
  assertEquals([bad.state, bad.reason], ["FAILED", "already refunded"]);
  assert(parseRefund({ refunded_values: "DONE" }, 200, { state: "done" }).state === "REFUNDED");
});
