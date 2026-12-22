// The hosted-checkout contract, kept in one place.
//
// IMPORTANT: Toast does not publish a third-party hosted-checkout API. This file is the ADAPTER: every
// path and field name below is a setting on the TOAST_CHECKOUT connection (PCD Kitchen → Integrations →
// Toast checkout), so the real contract (from Toast's partner team, or a PSP that posts the payment back
// to Toast) can be entered without a code change. The defaults are placeholders, not a known Toast API.
//
//   create_path            POST, opens a checkout session                     default /checkout/v1/sessions
//   status_path            GET, reports a session ({id} provider id, {ref} ours) default /checkout/v1/sessions/{id}
//   refund_path            POST, refunds a paid session ({id}, {ref}, {payment}) default /checkout/v1/sessions/{id}/refunds
//   url_field              page address in the create answer                  default checkoutUrl | url | redirectUrl
//   id_field               provider session id in the create answer           default id | guid | sessionId
//   status_field           status                                             default status | state
//   paid_values            statuses meaning "paid"                            default PAID, COMPLETED, CAPTURED, SUCCEEDED, APPROVED
//   failed_values          statuses meaning "finished, not paid"              default FAILED, DECLINED, CANCELLED, CANCELED, EXPIRED, VOIDED
//   amount_field           amount paid (dollars unless amount_in_cents)       default amount | totalAmount | payment.amount
//   tip_field              tip added on the page (same unit)                  default tipAmount | payment.tipAmount | tip
//   amount_includes_tip    amount_field already contains the tip              default true
//   require_amount         a "paid" answer without an amount is not accepted  default true
//   payment_id_field       provider payment id                                default paymentGuid | payment.guid | paymentId
//   reference_field        our session reference echoed back                  default externalReference | reference | metadata.session_ref
//   refund_id_field        refund id in the refund answer                     default id | guid | refundId
//   refund_status_field    refund status                                      default status | state
//   create_dedupes / refund_dedupes  the provider de-duplicates on our reference (allows retries on 5xx)
//   lookup_before_create   ask status_path by our reference before creating   default true
//   app_return_url         where the page sends the guest back (app link)     falls back to return_url
// Nothing is marked paid on the shopper's word: the app's return only triggers a server-side status
// check, and webhooks must be signed. The database decides what a verdict means (including late ones).
import { bool, num, pick, pickAny, str } from "./platform.ts";

export type Settings = Record<string, unknown>;
export type SessionRow = {
  session_ref: string;
  amount_cents: number;
  purpose: "ORDER" | "RESERVATION_DEPOSIT";
  order_id: string | null;
  reservation_id: string | null;
  expires_at: string;
  provider_session_id?: string | null;
  provider_payment_id?: string | null;
};

const list = (v: unknown, d: string[]) =>
  (Array.isArray(v) ? v.map(String) : typeof v === "string" && v ? v.split(",") : d).map((x) => x.trim().toUpperCase());
const paths = (v: unknown, d: string[]) => (typeof v === "string" && v ? v.split("|").map((x) => x.trim()) : d);

export const DEFAULT_CREATE_PATH = "/checkout/v1/sessions";
export const DEFAULT_STATUS_PATH = "/checkout/v1/sessions/{id}";
export const DEFAULT_REFUND_PATH = "/checkout/v1/sessions/{id}/refunds";

/** Fill {id} / {ref} / {payment} into a configured path. Only a path is accepted, never a full URL. */
export function contractPath(template: string, vars: { id?: string | null; ref: string; payment?: string | null }): string {
  const t = template.trim();
  if (!t.startsWith("/") || t.includes("://") || t.startsWith("//")) throw new Error("Checkout paths must start with / (host is set separately).");
  return t
    .replaceAll("{id}", encodeURIComponent(vars.id || vars.ref))
    .replaceAll("{ref}", encodeURIComponent(vars.ref))
    .replaceAll("{payment}", encodeURIComponent(vars.payment ?? ""));
}

export const createPath = (s: Settings) => contractPath(str(s.create_path, DEFAULT_CREATE_PATH), { ref: "" });
export function statusPath(s: Settings, providerId: string, ref: string): string {
  return contractPath(str(s.status_path, DEFAULT_STATUS_PATH), { id: providerId, ref });
}
/** Status path addressed by OUR reference (to find a session whose create answer was lost). */
export function statusPathByRef(s: Settings, ref: string): string | null {
  const t = str(s.status_path, DEFAULT_STATUS_PATH);
  return t.includes("{ref}") || t.includes("{id}") ? contractPath(t, { id: ref, ref }) : null;
}
export function refundPath(s: Settings, row: SessionRow): string {
  return contractPath(str(s.refund_path, DEFAULT_REFUND_PATH), {
    id: row.provider_session_id ?? "",
    ref: row.session_ref,
    payment: row.provider_payment_id ?? "",
  });
}

/** Base URL + path, refusing anything but https. */
export function contractUrl(host: string, path: string): string {
  const h = host.replace(/\/+$/, "");
  if (!/^https:\/\/[^/]+$/.test(h)) throw new Error("Checkout host must be https://host with no path.");
  return `${h}${path}`;
}

export function createRequest(s: Settings, cs: SessionRow, restaurantGuid: string, extra: { orderNumber?: number; guestEmail?: string }) {
  const appReturn = str(s.app_return_url);
  const webReturn = str(s.return_url);
  const withRef = (u: string, more = "") => u ? `${u}${u.includes("?") ? "&" : "?"}ref=${encodeURIComponent(cs.session_ref)}${more}` : undefined;
  const back = appReturn || webReturn;
  return {
    restaurantGuid,
    externalReference: cs.session_ref,
    amount: Math.round(cs.amount_cents) / 100,
    amountInCents: Math.round(cs.amount_cents),
    currency: "USD",
    description: cs.purpose === "ORDER" ? `Order${extra.orderNumber ? ` #${extra.orderNumber}` : ""}` : "Reservation deposit",
    returnUrl: withRef(back),
    cancelUrl: withRef(back, "&cancelled=1"),
    fallbackUrl: appReturn && webReturn ? withRef(webReturn) : undefined,
    expiresAt: cs.expires_at,
    customer: extra.guestEmail ? { email: extra.guestEmail } : undefined,
    metadata: { session_ref: cs.session_ref, purpose: cs.purpose, order_id: cs.order_id, reservation_id: cs.reservation_id },
  };
}

export function parseCreate(s: Settings, body: unknown): { url: string; id: string } {
  const url = str(pickAny(body, paths(s.url_field, ["checkoutUrl", "url", "redirectUrl", "data.checkoutUrl", "data.url"])));
  const id = str(pickAny(body, paths(s.id_field, ["id", "guid", "sessionId", "checkoutId", "data.id"])));
  if (!/^https:\/\//.test(url)) throw new Error("Toast did not return a checkout page address.");
  return { url, id };
}

export type Verdict = {
  state: "PAID" | "FAILED" | "PENDING";
  /** amount as the provider reported it (may include a tip added on the page) */
  total_cents?: number;
  tip_cents?: number;
  /**
   * F1: the amount charged EXCLUDING the tip (total minus tip): what is compared with the session amount.
   * The tip is never inside it; it travels separately as tip_cents.
   */
  amount_cents?: number;
  /** everything the card was charged: amount + tip (+ any surcharge). What a full refund may return. */
  charged_cents?: number;
  payment_id?: string;
  card?: { brand?: string; last4?: string; label?: string };
  reason?: string;
  raw_status?: string;
  reference?: string;
};

const toCents = (raw: unknown, inCents: boolean) => (raw === undefined ? undefined : Math.round(num(raw, NaN) * (inCents ? 1 : 100)));

export function parseStatus(s: Settings, body: unknown): Verdict {
  const status = str(pickAny(body, paths(s.status_field, ["status", "state", "paymentStatus", "data.status"]))).toUpperCase();
  const paid = list(s.paid_values, ["PAID", "COMPLETED", "CAPTURED", "SUCCEEDED", "SUCCESS", "APPROVED", "AUTHORIZED_AND_CAPTURED"]);
  const failed = list(s.failed_values, ["FAILED", "DECLINED", "CANCELLED", "CANCELED", "EXPIRED", "VOIDED", "ABANDONED"]);
  const inCents = s.amount_in_cents === true;
  let total = toCents(pickAny(body, paths(s.amount_field, ["amount", "totalAmount", "payment.amount", "amountPaid", "data.amount"])), inCents);
  let tip = toCents(pickAny(body, paths(s.tip_field, ["tipAmount", "payment.tipAmount", "tip", "data.tipAmount"])), inCents);
  if (total !== undefined && !Number.isFinite(total)) total = undefined;
  if (tip !== undefined && (!Number.isFinite(tip) || tip < 0)) tip = undefined;
  const includesTip = bool(s.amount_includes_tip) ?? true;
  const base = total === undefined ? undefined : includesTip ? total - (tip ?? 0) : total;
  const brand = str(pickAny(body, ["card.brand", "payment.cardType", "cardType", "payment.card.brand"]));
  const last4 = str(pickAny(body, ["card.last4", "payment.last4Digits", "last4Digits", "payment.card.last4"]));
  return {
    state: paid.includes(status) ? "PAID" : failed.includes(status) ? "FAILED" : "PENDING",
    total_cents: total,
    tip_cents: tip,
    amount_cents: base,
    charged_cents: total === undefined ? undefined : includesTip ? total : total + (tip ?? 0),
    payment_id: str(pickAny(body, paths(s.payment_id_field, ["paymentGuid", "payment.guid", "paymentId", "data.paymentGuid"]))) || undefined,
    card: brand || last4 ? { brand: brand || "Card", last4, label: `${brand || "Card"}${last4 ? ` ···· ${last4}` : ""}` } : undefined,
    reason: str(pickAny(body, ["failureReason", "reason", "message", "error.message"])) || (failed.includes(status) ? status : undefined),
    raw_status: status,
    reference: str(pickAny(body, paths(s.reference_field, ["externalReference", "reference", "metadata.session_ref", "data.externalReference"]))) ||
      undefined,
  };
}

/** Our session reference inside a webhook body (configured field first). */
export function webhookReference(s: Settings, body: unknown): string {
  return str(pickAny(body, paths(s.reference_field, ["externalReference", "reference", "metadata.session_ref", "data.externalReference"])));
}

export type AmountCheck =
  | { ok: true; amount_cents: number; overpaid_cents: number }
  | { ok: false; reason: "missing" | "short"; amount_cents?: number };

/**
 * Is a "paid" verdict for the right money? A tip added on the page is fine (it is not part of the base);
 * paying more than asked (a surcharge) is accepted and noted; less, or no amount at all, is not.
 */
export function checkAmount(s: Settings, v: Verdict, expectedCents: number): AmountCheck {
  if (v.amount_cents === undefined) {
    return (bool(s.require_amount) ?? true) ? { ok: false, reason: "missing" } : { ok: true, amount_cents: expectedCents, overpaid_cents: 0 };
  }
  if (v.amount_cents < expectedCents) return { ok: false, reason: "short", amount_cents: v.amount_cents };
  return { ok: true, amount_cents: expectedCents, overpaid_cents: v.amount_cents - expectedCents };
}

// ---- refunds ------------------------------------------------------------------------------------------

/** Our refund reference: one per database refund row, so a repeat call asks for the same refund. */
export const refundReference = (refundId: string) => `rf_${refundId.replace(/-/g, "").toLowerCase()}`;

export function refundRequest(row: SessionRow, amountCents: number, reason: string, refundRef: string, currency = "USD") {
  return {
    externalReference: refundRef,
    sessionReference: row.session_ref,
    sessionId: row.provider_session_id || undefined,
    paymentGuid: row.provider_payment_id || undefined,
    amount: Math.round(amountCents) / 100,
    amountInCents: Math.round(amountCents),
    currency,
    reason: reason.slice(0, 200),
  };
}

export type RefundVerdict = { state: "REFUNDED" | "PENDING" | "FAILED"; refund_id?: string; raw_status?: string; reason?: string };

export function parseRefund(s: Settings, httpStatus: number, body: unknown): RefundVerdict {
  const status = str(pickAny(body, paths(s.refund_status_field, ["status", "state", "refundStatus", "data.status"]))).toUpperCase();
  const refund_id = str(pickAny(body, paths(s.refund_id_field, ["id", "guid", "refundId", "refundGuid", "data.id"]))) || undefined;
  const done = list(s.refunded_values, ["REFUNDED", "SUCCEEDED", "SUCCESS", "COMPLETED", "PROCESSED", "VOIDED", "APPROVED"]);
  const bad = list(s.refund_failed_values, ["FAILED", "DECLINED", "REJECTED", "ERROR"]);
  if (httpStatus < 200 || httpStatus >= 300) {
    return { state: "FAILED", refund_id, raw_status: status || String(httpStatus), reason: str(pickAny(body, ["message", "error.message", "reason"])) || `HTTP ${httpStatus}` };
  }
  if (bad.includes(status)) return { state: "FAILED", refund_id, raw_status: status, reason: str(pickAny(body, ["message", "reason"])) || status };
  if (done.includes(status)) return { state: "REFUNDED", refund_id, raw_status: status };
  return { state: "PENDING", refund_id, raw_status: status || undefined };
}

export { pick };
