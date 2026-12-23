// Toast Orders API v2: make the order the database built (toast_order_payload) valid before it is sent,
// and find an order Toast may already have (so an uncertain send is never punched twice).
//
// Toast rejects an order without a dining option, a selection without item + itemGroup GUIDs, a
// modifier without item + optionGroup GUIDs, or a customer without first name, last name, phone AND
// email. Those are caught here and reported as "needs Toast mapping" instead of being sent.
// Payment: when the guest paid on the hosted checkout and that checkout does not attach the payment to
// the Toast check itself (TOAST_CHECKOUT.checkout_attaches_payment, falling back to the TOAST setting),
// the check gets an OTHER tender (settings.other_payment_guid) for the amount paid, tip separate.
// openedDate = promisedDate for scheduled orders (Toast rule). Money arrives in integer cents and is
// converted to dollars only here, at the wire.
import { bool, isUuid, num, str } from "./platform.ts";

type Obj = Record<string, unknown>;

export type OrderRow = {
  id: string;
  external_id?: string | null;
  order_number?: number | null;
  fulfillment_mode?: string | null;
  total_cents: number;
  tip_cents?: number | null;
  pos_status?: string | null;
  pos_attempts?: number | null;
  toast_order_guid?: string | null;
  toast_business_date?: string | number | null;
};

export type PrepareInput = {
  payload: Obj;
  order: OrderRow;
  toastSettings: Obj;
  checkoutSettings?: Obj | null;
};

export type Prepared =
  | { ok: true; body: Obj; externalId: string; warnings: string[] }
  | { ok: false; problems: string[] };

export const centsToDollars = (cents: number) => Math.round(cents) / 100;

const ref = (guid: unknown, entityType: string) => (isUuid(guid) ? { guid, entityType } : null);
const guidOf = (v: unknown) => (v && typeof v === "object" ? (v as Obj).guid : undefined);
const modeWord = (m: string) => (m || "this order type").toLowerCase().replace(/_/g, " ");

/** Toast date-time: 2026-12-22T18:30:00.000+0000 */
export function toToastDate(d: Date): string {
  return d.toISOString().replace("Z", "+0000");
}

/** "2026-12-22", 20261222 or "20261222" → "20261222" (Toast businessDate). */
export function businessDateParam(v: unknown): string | null {
  const digits = String(v ?? "").replace(/\D/g, "");
  return digits.length === 8 ? digits : null;
}

/** Whether the hosted checkout puts the payment on the Toast check itself (then we must not add one). */
export function checkoutAttachesPayment(toastSettings: Obj, checkoutSettings?: Obj | null): boolean {
  return bool(checkoutSettings?.checkout_attaches_payment) ?? bool(toastSettings.checkout_attaches_payment) ?? false;
}

export function prepareToastOrder(input: PrepareInput): Prepared {
  const { payload, order, toastSettings } = input;
  const problems: string[] = [];
  const warnings: string[] = [];
  const mode = str(order.fulfillment_mode, "PICKUP").toUpperCase();

  const externalId = str(payload.externalId) || str(order.external_id) || `pcd-app:${order.id}`;

  // dining option
  const diningMap = (toastSettings.dining_options ?? {}) as Obj;
  const dining = guidOf(payload.diningOption) ?? diningMap[mode];
  const diningRef = ref(dining, "DiningOption");
  if (!diningRef) problems.push(`Pick the Toast dining option for ${modeWord(mode)} in Integrations → Toast.`);

  // checks / selections
  const srcCheck = ((payload.checks as Obj[] | undefined) ?? [])[0] ?? {};
  const srcSel = (srcCheck.selections as Obj[] | undefined) ?? [];
  if (srcSel.length === 0) problems.push("The order has no items.");
  const rewardDiscount = str(toastSettings.reward_discount_guid);
  const selections: Obj[] = [];
  for (const s of srcSel) {
    const name = str(s.displayName, "An item");
    const item = ref(guidOf(s.item), "MenuItem");
    const group = ref(guidOf(s.itemGroup), "MenuGroup");
    if (!item) problems.push(`${name} is not linked to a Toast menu item.`);
    if (!group) problems.push(`${name} has no Toast menu group. Read the menu from Toast again.`);
    const qty = num(s.quantity, 1);
    if (!(qty > 0)) problems.push(`${name} has no quantity.`);
    const modifiers: Obj[] = [];
    for (const m of (s.modifiers as Obj[] | undefined) ?? []) {
      const mi = ref(guidOf(m.item), "MenuItem");
      const mg = ref(guidOf(m.optionGroup), "MenuOptionGroup");
      if (!mi || !mg) {
        problems.push(`An option on ${name} is not linked to Toast. Read the menu from Toast again.`);
        continue;
      }
      modifiers.push({ entityType: "MenuItemSelection", item: mi, optionGroup: mg, quantity: num(m.quantity, 1) || 1 });
    }
    const sel: Obj = {
      entityType: "MenuItemSelection",
      item,
      itemGroup: group,
      quantity: qty,
      modifiers,
    };
    if (str(s.displayName)) sel.displayName = s.displayName;
    if (s.externalPriceAmount !== undefined && s.externalPriceAmount !== null) {
      // free reward / promo item: a 100 % item discount configured in Toast is the clean way
      if (num(s.externalPriceAmount, -1) === 0 && isUuid(rewardDiscount)) {
        sel.appliedDiscounts = [{ entityType: "AppliedDiscount", discount: { guid: rewardDiscount, entityType: "Discount" } }];
      } else {
        sel.externalPriceAmount = num(s.externalPriceAmount, 0);
        warnings.push(
          `${name} is free in the app; Toast only accepts a price override on open-price items. Add a 100% item discount in Toast and its GUID as reward_discount_guid.`,
        );
      }
    }
    selections.push(sel);
  }

  // customer: Toast needs all four fields, otherwise leave it off and name the tab
  const cust = (srcCheck.customer ?? {}) as Obj;
  const first = str(cust.firstName).trim(), last = str(cust.lastName).trim();
  const email = str(cust.email).trim(), phone = str(cust.phone).replace(/\D/g, "");
  const check: Obj = { entityType: "Check", selections };
  if (first && last && email && phone.length >= 10) {
    check.customer = { entityType: "Customer", firstName: first, lastName: last, email, phone };
  } else {
    const tab = [first, last && last !== "-" ? `${last[0]}.` : ""].filter(Boolean).join(" ") ||
      (order.order_number ? `App #${order.order_number}` : "App order");
    check.tabName = tab.slice(0, 40);
  }
  if (Array.isArray(srcCheck.appliedDiscounts) && srcCheck.appliedDiscounts.length) check.appliedDiscounts = srcCheck.appliedDiscounts;

  // payment
  const total = Math.round(num(order.total_cents, 0));
  const tip = Math.max(0, Math.round(num(order.tip_cents, 0)));
  // taken by the payment service: Toast has not seen this money, whatever the Toast checkout is set to
  if (payload.paidOutsideToast === true || !checkoutAttachesPayment(toastSettings, input.checkoutSettings)) {
    const other = str(toastSettings.other_payment_guid) || str(input.checkoutSettings?.other_payment_guid);
    if (isUuid(other)) {
      const srcPay = ((srcCheck.payments as Obj[] | undefined) ?? [])[0] ?? {};
      const pay: Obj = {
        entityType: "Payment",
        type: "OTHER",
        otherPayment: { guid: other, entityType: "AlternatePaymentType" },
        amount: centsToDollars(Math.max(0, total - tip)),
        tipAmount: centsToDollars(tip),
      };
      if (str(srcPay.externalReference)) pay.externalReference = srcPay.externalReference;
      check.payments = [pay];
    } else {
      warnings.push("No Toast 'Other' payment type is set, so the check stays open in Toast. Add other_payment_guid in Integrations → Toast.");
    }
  }

  // delivery
  let deliveryInfo: Obj | undefined;
  if (mode === "DELIVERY") {
    const d = (payload.deliveryInfo ?? {}) as Obj;
    for (const k of ["address1", "city", "state", "zipCode"]) {
      if (!str(d[k])) problems.push(`The delivery address is missing ${k === "zipCode" ? "the ZIP code" : `the ${k === "address1" ? "street" : k}`}.`);
    }
    deliveryInfo = d;
  }

  if (problems.length) return { ok: false, problems: [...new Set(problems)] };

  const body: Obj = {
    entityType: "Order",
    externalId,
    diningOption: diningRef,
    numberOfGuests: num(payload.numberOfGuests, 1) || 1,
    checks: [check],
  };
  const promised = str(payload.promisedDate);
  if (promised) {
    body.promisedDate = promised;
    body.openedDate = promised; // Toast: openedDate = promisedDate for scheduled orders
  }
  if (deliveryInfo) body.deliveryInfo = deliveryInfo;
  return { ok: true, body, externalId, warnings };
}

/** Find an order Toast already has with our externalId (a page of ordersBulk at a time). */
export async function findOrderByExternalId(
  get: (path: string) => Promise<{ status: number; body: unknown }>,
  externalId: string,
  opts: { businessDate?: string | null; since?: Date; until?: Date; maxPages?: number } = {},
): Promise<{ found: boolean; guid?: string; checked: boolean }> {
  const pageSize = 100;
  const maxPages = opts.maxPages ?? 10;
  for (let page = 1; page <= maxPages; page++) {
    const q = new URLSearchParams({ pageSize: String(pageSize), page: String(page) });
    if (opts.businessDate) q.set("businessDate", opts.businessDate);
    else {
      q.set("startDate", toToastDate(opts.since ?? new Date(Date.now() - 6 * 3600_000)));
      q.set("endDate", toToastDate(opts.until ?? new Date(Date.now() + 5 * 60_000)));
    }
    const r = await get(`/orders/v2/ordersBulk?${q}`);
    if (r.status !== 200 || !Array.isArray(r.body)) return { found: false, checked: false };
    const hit = (r.body as Obj[]).find((o) => str(o.externalId) === externalId);
    if (hit) return { found: true, guid: str(hit.guid) || undefined, checked: true };
    if ((r.body as unknown[]).length < pageSize) return { found: false, checked: true };
  }
  return { found: false, checked: false }; // too many orders to be sure
}
