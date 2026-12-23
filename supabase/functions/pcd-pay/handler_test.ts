import { assertEquals } from "jsr:@std/assert@1";
import type { Payment } from "../_shared/pay_client.ts";
import { prepareToastOrder } from "../_shared/toast_order.ts";
import { comparePrices, handler, verdict } from "./handler.ts";

const p = (x: Partial<Payment>): Payment => ({ payment_id: "pay_1", status: "waiting", pay_url: null, restaurant: "r", amount: 1000, currency: "usd", reference: "cs_1", mode: "test", refunded_amount: 0, ...x });

Deno.test("what the database is told for each answer", () => {
  assertEquals(verdict(p({})), null);
  const paid = verdict(p({ status: "paid", paid_amount: 1000 }))!;
  assertEquals([paid.paid, paid.verification.amount_cents, paid.verification.payment_id], [true, 1000, "pay_1"]);
  assertEquals(verdict(p({ status: "expired", reason: "Cancelled." }))!.reason, "CANCELLED");
  assertEquals(verdict(p({ status: "expired", reason: "The payment page timed out." }))!.reason, "EXPIRED");
  // paid too late: the service sends the money back, so for the order it is not paid
  assertEquals(verdict(p({ status: "refunded", paid_amount: 1000, late: true }))!.paid, false);
  assertEquals(verdict(p({ status: "failed", reason: "No." }))!.reason, "No.");
});

Deno.test("Toast's total is compared without tip and delivery, two cents of rounding allowed", () => {
  const o = { id: "o", total_cents: 3500, tip_cents: 500, delivery_fee_cents: 399 };
  assertEquals(comparePrices({ checks: [{ totalAmount: 26.01 }] }, o)!.ok, true);
  assertEquals(comparePrices({ checks: [{ totalAmount: 26.03 }] }, o)!.ok, true);
  assertEquals(comparePrices({ checks: [{ totalAmount: 26.04 }] }, o)!.ok, false);
  assertEquals(comparePrices({ checks: [] }, o), null);
  assertEquals(comparePrices({ checks: [{}] }, o), null);
});

Deno.test("money taken outside Toast always goes on the check, whatever the Toast checkout is set to", () => {
  const g = "7a1e2b3c-0000-4abc-8def-000000000001";
  const payload = { diningOption: { guid: g }, checks: [{ selections: [{ item: { guid: g }, itemGroup: { guid: g }, quantity: 1 }] }] };
  const run = (outside: boolean) =>
    prepareToastOrder({ payload: { ...payload, paidOutsideToast: outside }, order: { id: "o", total_cents: 1200, tip_cents: 200 }, toastSettings: { other_payment_guid: g }, checkoutSettings: { checkout_attaches_payment: true } });
  const pays = (r: ReturnType<typeof run>) => (r.ok ? (r.body.checks as { payments?: { amount: number; tipAmount: number }[] }[])[0].payments : null);
  assertEquals(pays(run(false)), undefined);
  assertEquals([pays(run(true))![0].amount, pays(run(true))![0].tipAmount], [10, 2]);
});

Deno.test("a browser may send every header the web app sends", async () => {
  const r = await handler(new Request("https://x.test/pcd-pay", { method: "OPTIONS" }));
  const allowed = r.headers.get("access-control-allow-headers")!.split(",").map((h) => h.trim());
  // supabase_flutter's own headers, and x-brand-id from packages/api_contracts/lib/src/config.dart
  for (const h of ["authorization", "apikey", "content-type", "x-client-info", "x-brand-id"]) assertEquals(allowed.includes(h), true, h);
});
