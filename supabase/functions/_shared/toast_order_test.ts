// deno test supabase/functions/_shared/toast_order_test.ts — Toast Orders API v2 payload.
import { assert, assertEquals } from "jsr:@std/assert@1";
import { businessDateParam, checkoutAttachesPayment, findOrderByExternalId, prepareToastOrder } from "./toast_order.ts";

const G = (n: number) => `00000000-0000-4000-8000-${String(n).padStart(12, "0")}`;
const DINE = G(900), OTHER = G(901), REWARD = G(902);

// what toast_order_payload builds (SQL)
const payload = (over: Record<string, unknown> = {}, sel: Record<string, unknown>[] | null = null, cust: Record<string, unknown> | null = null) => ({
  entityType: "Order",
  externalId: "ord-ext-1",
  numberOfGuests: 1,
  checks: [{
    entityType: "Check",
    customer: cust ?? { firstName: "Rachel", lastName: "Moore", email: "r@example.com", phone: "3135550101" },
    selections: sel ?? [{
      entityType: "MenuItemSelection",
      item: { guid: G(1) },
      itemGroup: { guid: G(2) },
      quantity: 2,
      displayName: "Wagyu Burger",
      modifiers: [{ entityType: "MenuItemSelection", quantity: 1, item: { guid: G(3) }, optionGroup: { guid: G(4) } }],
    }],
  }],
  restaurantGuid: G(99),
  ...over,
});
const order = { id: "o1", external_id: "ord-ext-1", order_number: 41, fulfillment_mode: "PICKUP", total_cents: 4528, tip_cents: 500 };
const toast = { dining_options: { PICKUP: DINE, DELIVERY: "" }, other_payment_guid: OTHER, checkout_attaches_payment: false };

Deno.test("order: a valid payload gets dining option, typed references, OTHER tender with tip, no restaurantGuid", () => {
  const p = prepareToastOrder({ payload: payload(), order, toastSettings: toast });
  assert(p.ok);
  const b = p.body as Record<string, any>;
  assertEquals(b.externalId, "ord-ext-1");
  assertEquals(b.diningOption, { guid: DINE, entityType: "DiningOption" });
  assertEquals(b.restaurantGuid, undefined);
  const sel = b.checks[0].selections[0];
  assertEquals(sel.item, { guid: G(1), entityType: "MenuItem" });
  assertEquals(sel.itemGroup, { guid: G(2), entityType: "MenuGroup" });
  assertEquals(sel.modifiers[0].optionGroup, { guid: G(4), entityType: "MenuOptionGroup" });
  assertEquals(b.checks[0].customer.phone, "3135550101");
  const pay = b.checks[0].payments[0];
  assertEquals(pay.type, "OTHER");
  assertEquals(pay.otherPayment.guid, OTHER);
  assertEquals(pay.amount, 40.28); // 4528 - 500 cents
  assertEquals(pay.tipAmount, 5);
});

Deno.test("order: scheduled orders carry openedDate = promisedDate", () => {
  const p = prepareToastOrder({ payload: payload({ promisedDate: "2026-12-23T18:30:00.000+0000" }), order, toastSettings: toast });
  assert(p.ok);
  assertEquals(p.body.promisedDate, "2026-12-23T18:30:00.000+0000");
  assertEquals(p.body.openedDate, "2026-12-23T18:30:00.000+0000");
});

Deno.test("order: unmapped dining option, item group or option is refused before sending", () => {
  const noDining = prepareToastOrder({ payload: payload(), order, toastSettings: { ...toast, dining_options: { PICKUP: "" } } });
  assert(!noDining.ok);
  assert(noDining.problems[0].includes("dining option for pickup"));
  const noGroup = prepareToastOrder({
    payload: payload({}, [{ item: { guid: G(1) }, quantity: 1, displayName: "Fries", modifiers: [{ item: { guid: null }, optionGroup: { guid: G(4) } }] }]),
    order,
    toastSettings: toast,
  });
  assert(!noGroup.ok);
  assert(noGroup.problems.some((x) => x.includes("Fries has no Toast menu group")));
  assert(noGroup.problems.some((x) => x.includes("An option on Fries")));
});

Deno.test("order: a customer without email or phone is left off and the check is named instead", () => {
  const p = prepareToastOrder({ payload: payload({}, null, { firstName: "Sam", lastName: "Lee", phone: "3135550101" }), order, toastSettings: toast });
  assert(p.ok);
  const check = (p.body.checks as Record<string, unknown>[])[0];
  assertEquals(check.customer, undefined);
  assertEquals(check.tabName, "Sam L.");
});

Deno.test("order: when the checkout attaches the payment, no OTHER tender is added (TOAST_CHECKOUT setting wins)", () => {
  assertEquals(checkoutAttachesPayment({ checkout_attaches_payment: false }, { checkout_attaches_payment: true }), true);
  assertEquals(checkoutAttachesPayment({ checkout_attaches_payment: true }, {}), true);
  assertEquals(checkoutAttachesPayment({}, null), false);
  const p = prepareToastOrder({ payload: payload(), order, toastSettings: toast, checkoutSettings: { checkout_attaches_payment: true } });
  assert(p.ok);
  assertEquals((p.body.checks as Record<string, unknown>[])[0].payments, undefined);
});

Deno.test("order: free reward items use the configured 100% discount instead of a price override", () => {
  const sel = [{ item: { guid: G(1) }, itemGroup: { guid: G(2) }, quantity: 1, displayName: "Free Fries", externalPriceAmount: 0 }];
  const withDiscount = prepareToastOrder({ payload: payload({}, sel), order, toastSettings: { ...toast, reward_discount_guid: REWARD } });
  assert(withDiscount.ok);
  const s = ((withDiscount.body.checks as any[])[0].selections as any[])[0];
  assertEquals(s.externalPriceAmount, undefined);
  assertEquals(s.appliedDiscounts[0].discount.guid, REWARD);
  const without = prepareToastOrder({ payload: payload({}, sel), order, toastSettings: toast });
  assert(without.ok);
  assertEquals(without.warnings.length, 1);
});

Deno.test("order: delivery needs a full address", () => {
  const p = prepareToastOrder({
    payload: payload({ deliveryInfo: { address1: "1 Main", city: "Detroit" } }),
    order: { ...order, fulfillment_mode: "DELIVERY" },
    toastSettings: { ...toast, dining_options: { DELIVERY: DINE } },
  });
  assert(!p.ok);
  assert(p.problems.some((x) => x.includes("ZIP")));
});

Deno.test("order lookup: pages through ordersBulk by business date until it finds our externalId", async () => {
  const seen: string[] = [];
  const page = (n: number) => Array.from({ length: n }, (_, i) => ({ guid: `g${i}`, externalId: `other-${i}` }));
  const get = async (path: string) => {
    seen.push(path);
    const p = Number(new URLSearchParams(path.split("?")[1]).get("page"));
    return { status: 200, body: p === 1 ? page(100) : [...page(3), { guid: "mine", externalId: "ord-ext-1" }] };
  };
  const r = await findOrderByExternalId(get, "ord-ext-1", { businessDate: businessDateParam("2026-12-22") });
  assertEquals(r, { found: true, guid: "mine", checked: true });
  assert(seen[0].includes("businessDate=20261222"));
  const none = await findOrderByExternalId(async () => ({ status: 200, body: [] }), "x");
  assertEquals(none, { found: false, checked: true });
  const down = await findOrderByExternalId(async () => ({ status: 500, body: null }), "x");
  assertEquals(down.checked, false);
});
