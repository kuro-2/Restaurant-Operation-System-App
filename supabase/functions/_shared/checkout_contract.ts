// The Toast hosted checkout contract, kept in one place.
// Toast is building this checkout for us, so the exact field names may differ from these defaults.
// Every name below can be changed in PCD Kitchen → Integrations → Toast checkout (connection settings)
// without a code change:
//   create_path            POST path that opens a checkout session          default /checkout/v1/sessions
//   status_path            GET path that reports a session ({id} = session)  default /checkout/v1/sessions/{id}
//   url_field              where the response puts the page address         default checkoutUrl | url | redirectUrl
//   id_field               where the response puts the session id           default id | guid | sessionId
//   status_field           where the status is                             default status | state
//   paid_values            statuses that mean "paid"                        default PAID, COMPLETED, CAPTURED, SUCCEEDED, APPROVED
//   failed_values          statuses that mean "not paid, finished"          default FAILED, DECLINED, CANCELLED, CANCELED, EXPIRED, VOIDED
//   amount_field           paid amount (dollars unless amount_in_cents)     default amount | totalAmount | payment.amount
//   payment_id_field       Toast payment GUID                                default paymentGuid | payment.guid | paymentId
//   reference_field        our session reference echoed back (webhooks)     default externalReference | reference | metadata.session_ref
// Nothing is marked paid on the shopper's word: the app's return only triggers a server-side status
// check, and webhooks must be signed (and are re-checked against the status endpoint when it exists).
import { num, pick, pickAny, str } from "./platform.ts";

export type Settings = Record<string, unknown>;
export type SessionRow = {
  session_ref: string;
  amount_cents: number;
  purpose: "ORDER" | "RESERVATION_DEPOSIT";
  order_id: string | null;
  reservation_id: string | null;
  expires_at: string;
};

const list = (v: unknown, d: string[]) =>
  (Array.isArray(v) ? v.map(String) : typeof v === "string" && v ? v.split(",") : d).map((x) => x.trim().toUpperCase());
const paths = (v: unknown, d: string[]) => (typeof v === "string" && v ? v.split("|").map((x) => x.trim()) : d);

export function createRequest(s: Settings, cs: SessionRow, restaurantGuid: string, extra: { orderNumber?: number; guestEmail?: string }) {
  const returnUrl = str(s.return_url);
  const sep = returnUrl.includes("?") ? "&" : "?";
  return {
    restaurantGuid,
    externalReference: cs.session_ref,
    amount: Math.round(cs.amount_cents) / 100,
    amountInCents: cs.amount_cents,
    currency: "USD",
    description: cs.purpose === "ORDER" ? `Order${extra.orderNumber ? ` #${extra.orderNumber}` : ""}` : "Reservation deposit",
    returnUrl: returnUrl ? `${returnUrl}${sep}ref=${encodeURIComponent(cs.session_ref)}` : undefined,
    cancelUrl: returnUrl ? `${returnUrl}${sep}ref=${encodeURIComponent(cs.session_ref)}&cancelled=1` : undefined,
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
  amount_cents?: number;
  payment_id?: string;
  card?: { brand?: string; last4?: string; label?: string };
  reason?: string;
  raw_status?: string;
  reference?: string;
};

export function parseStatus(s: Settings, body: unknown): Verdict {
  const status = str(pickAny(body, paths(s.status_field, ["status", "state", "paymentStatus", "data.status"]))).toUpperCase();
  const paid = list(s.paid_values, ["PAID", "COMPLETED", "CAPTURED", "SUCCEEDED", "SUCCESS", "APPROVED", "AUTHORIZED_AND_CAPTURED"]);
  const failed = list(s.failed_values, ["FAILED", "DECLINED", "CANCELLED", "CANCELED", "EXPIRED", "VOIDED", "ABANDONED"]);
  const rawAmount = pickAny(body, paths(s.amount_field, ["amount", "totalAmount", "payment.amount", "amountPaid", "data.amount"]));
  const inCents = s.amount_in_cents === true;
  const amount_cents = rawAmount === undefined ? undefined : Math.round(num(rawAmount) * (inCents ? 1 : 100));
  const brand = str(pickAny(body, ["card.brand", "payment.cardType", "cardType", "payment.card.brand"]));
  const last4 = str(pickAny(body, ["card.last4", "payment.last4Digits", "last4Digits", "payment.card.last4"]));
  return {
    state: paid.includes(status) ? "PAID" : failed.includes(status) ? "FAILED" : "PENDING",
    amount_cents,
    payment_id: str(pickAny(body, paths(s.payment_id_field, ["paymentGuid", "payment.guid", "paymentId", "data.paymentGuid"]))) || undefined,
    card: brand || last4 ? { brand: brand || "Card", last4, label: `${brand || "Card"}${last4 ? ` ···· ${last4}` : ""}` } : undefined,
    reason: str(pickAny(body, ["failureReason", "reason", "message", "error.message"])) || (failed.includes(status) ? status : undefined),
    raw_status: status,
    reference: str(pickAny(body, paths(s.reference_field, ["externalReference", "reference", "metadata.session_ref", "data.externalReference"]))) ||
      undefined,
  };
}

export function statusPath(s: Settings, providerId: string, ref: string): string {
  return str(s.status_path, "/checkout/v1/sessions/{id}").replace("{id}", encodeURIComponent(providerId || ref)).replace(
    "{ref}",
    encodeURIComponent(ref),
  );
}

export { pick };
