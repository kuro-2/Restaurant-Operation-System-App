// toast-orders: WRITE to Toast. Punches a paid app order into the restaurant's Toast POS (Orders API v2).
// The database builds the order JSON (toast_order_payload); this function makes it valid for Toast
// (toast_order.ts), sends it ONCE, and reports the result (toast_order_result).
//
// Never a duplicate kitchen ticket:
//   • the POST is not retried on a timeout or 5xx (Toast does not document de-duplication on externalId);
//   • when the outcome is unknown, Toast is asked whether it has an order with our externalId
//     (GET /orders/v2/ordersBulk) before anything is reported;
//   • a second attempt (orders.pos_attempts > 1, e.g. Retry in PCD Kitchen) looks the order up first;
//   • one send per order at a time (in-flight guard): before the POST the order row is re-read and claimed
//     with a compare-and-set on orders.updated_at, writing pos_failure_reason = "Sending to Toast… started
//     <ISO time>". A request that finds a claim younger than 2 minutes (a double Retry tap, pg_net sending two
//     queued calls together, another isolate) does nothing and reports nothing; the running send reports.
//     toast_order_result clears or replaces the note. A claim older than 2 minutes is stale (the send died)
//     and the next attempt looks the order up in Toast by externalId first, so it is never punched twice.
// Called by the database after payment is verified, with x-internal-token. Body: { brand_id, store_id, order_id }
import { isUncertain } from "../_shared/http.ts";
import {
  cors,
  credentials,
  eq,
  errText,
  isInternal,
  json,
  maybeCredentials,
  patchRows,
  report,
  rpc,
  selectRows,
} from "../_shared/platform.ts";
import { toastError, toastFetch, uncertainStatus } from "../_shared/toast.ts";
import { businessDateParam, findOrderByExternalId, type OrderRow, prepareToastOrder } from "../_shared/toast_order.ts";

export const ORDER_COLUMNS =
  "id,external_id,order_number,fulfillment_mode,total_cents,tip_cents,pos_status,pos_attempts,toast_order_guid,toast_business_date,pos_failure_reason,updated_at";

type Lookup = { found: boolean; guid?: string; checked: boolean };
type Row = OrderRow & { pos_failure_reason?: string | null; updated_at?: string | null };

/** How long a send in progress keeps other sends of the same order away. */
export const IN_FLIGHT_MS = 2 * 60_000;
const SENDING = "Sending to Toast… started ";

/** The note a send in progress leaves on the order (pos_failure_reason). */
export const sendingNote = (at: number) => `${SENDING}${new Date(at).toISOString()}`;

/** When another send of this order started, if that was under IN_FLIGHT_MS ago; else null. */
export function inFlightSince(o: Pick<Row, "pos_failure_reason" | "pos_status">, now = Date.now()): number | null {
  const note = String(o.pos_failure_reason ?? "");
  if (o.pos_status === "ACCEPTED" || !note.startsWith(SENDING)) return null;
  const at = Date.parse(note.slice(SENDING.length));
  if (!Number.isFinite(at)) return null;
  return now - at < IN_FLIGHT_MS && at <= now + 60_000 ? at : null;
}

type Claim =
  | { kind: "claimed"; order: Row }
  | { kind: "busy"; since: number }
  | { kind: "accepted"; order: Row }
  | { kind: "unclaimed"; order: Row; why: string };

/**
 * Take the order for this send: compare-and-set on updated_at (any other write in between makes it miss,
 * and the row is read again). Two sends at once: exactly one PATCH matches, the other sees the claim.
 */
export async function claimOrder(orderId: string, first: Row, now = Date.now): Promise<Claim> {
  let o = first;
  for (let i = 0; i < 3; i++) {
    if (o.pos_status === "ACCEPTED" && o.toast_order_guid) return { kind: "accepted", order: o };
    const since = inFlightSince(o, now());
    if (since !== null) return { kind: "busy", since };
    if (!o.updated_at) return { kind: "unclaimed", order: o, why: "no updated_at" };
    let rows: Row[];
    try {
      rows = await patchRows<Row>("orders", `id=${eq(orderId)}&updated_at=${eq(String(o.updated_at))}&select=${ORDER_COLUMNS}`, {
        pos_failure_reason: sendingNote(now()),
      });
    } catch (e) {
      return { kind: "unclaimed", order: o, why: errText(e) };
    }
    if (rows[0]) return { kind: "claimed", order: rows[0] };
    const [again] = await selectRows<Row>("orders", `id=${eq(orderId)}&select=${ORDER_COLUMNS}`);
    if (!again) return { kind: "unclaimed", order: o, why: "order not found" };
    o = again;
  }
  return { kind: "unclaimed", order: o, why: "the order kept changing" };
}

async function result(orderId: string, ok: boolean, guid: string | null, error: string | null) {
  await rpc("toast_order_result", { p_order_id: orderId, p_ok: ok, p_toast_guid: guid, p_error: error });
}

export async function handler(req: Request): Promise<Response> {
  if (req.method === "OPTIONS") return new Response(null, { headers: cors });
  if (req.method !== "POST") return json(405, { error: "POST only" });
  if (!(await isInternal(req))) return json(401, { error: "Not allowed" });
  const { brand_id, store_id, order_id } = await req.json().catch(() => ({}));
  if (!brand_id || !store_id || !order_id) return json(400, { error: "brand_id, store_id and order_id are required" });

  try {
    const c = await credentials(brand_id, store_id, "TOAST");
    const checkout = await maybeCredentials(brand_id, store_id, "TOAST_CHECKOUT");
    const [first] = await selectRows<Row>("orders", `id=${eq(order_id)}&select=${ORDER_COLUMNS}`);
    if (!first) return json(404, { ok: false, error: "Order not found" });
    if (first.pos_status === "ACCEPTED" && first.toast_order_guid) {
      return json(200, { ok: true, guid: first.toast_order_guid, already: true });
    }
    // another send of this order is running: leave it to finish and report (no second ticket, no clobbered result)
    const busy = inFlightSince(first);
    if (busy !== null) return json(200, { ok: true, skipped: "in_flight", since: new Date(busy).toISOString() });

    const payload = await rpc<Record<string, unknown>>("toast_order_payload", { p_order_id: order_id });
    const prep = prepareToastOrder({
      payload,
      order: first,
      toastSettings: c.connection!.settings,
      checkoutSettings: checkout?.connection?.settings ?? null,
    });
    if (!prep.ok) {
      const err = `Needs Toast mapping: ${prep.problems.join(" ")}`.slice(0, 300);
      await result(order_id, false, null, err);
      return json(200, { ok: false, error: err, problems: prep.problems });
    }

    const claim = await claimOrder(order_id, first);
    if (claim.kind === "busy") return json(200, { ok: true, skipped: "in_flight", since: new Date(claim.since).toISOString() });
    if (claim.kind === "accepted") return json(200, { ok: true, guid: claim.order.toast_order_guid, already: true });
    const order = claim.order;

    const get = (path: string) => toastFetch(c, path);
    const lookup = () =>
      findOrderByExternalId(get, prep.externalId, { businessDate: businessDateParam(order.toast_business_date) });

    // A repeat attempt: Toast may already have it from the earlier one. Also when the claim could not be
    // taken (we cannot be sure no other send ran), and a stale claim (an earlier send that never reported).
    const staleClaim = String(first.pos_failure_reason ?? "").startsWith(SENDING);
    if ((order.pos_attempts ?? 0) > 1 || claim.kind === "unclaimed" || staleClaim) {
      const seen = await lookup().catch((): Lookup => ({ found: false, checked: false }));
      if (seen.found) {
        await result(order_id, true, seen.guid ?? null, null);
        return json(200, { ok: true, guid: seen.guid, found_existing: true });
      }
    }

    let status = 0, body: unknown = null, uncertainNote = "";
    try {
      const r = await toastFetch(c, "/orders/v2/orders", { method: "POST", body: JSON.stringify(prep.body) });
      status = r.status;
      body = r.body;
      if (uncertainStatus(status)) uncertainNote = `Toast answered ${status}`;
    } catch (e) {
      if (!isUncertain(e)) throw e;
      uncertainNote = errText(e);
    }

    if (uncertainNote) {
      const seen = await lookup().catch((): Lookup => ({ found: false, checked: false }));
      if (seen.found) {
        await result(order_id, true, seen.guid ?? null, null);
        return json(200, { ok: true, guid: seen.guid, reconciled: true });
      }
      const err = seen.checked
        ? `${uncertainNote}. We checked: the order is not in Toast, so Retry is safe.`
        : `${uncertainNote}. Toast could not be checked; Retry looks the order up in Toast before sending it again.`;
      await result(order_id, false, null, err);
      return json(200, { ok: false, error: err, uncertain: !seen.checked });
    }

    if (status >= 200 && status < 300) {
      const guid = (body as Record<string, unknown>)?.guid as string | undefined;
      await result(order_id, true, guid ?? null, null);
      if (prep.warnings.length) {
        await report(brand_id, store_id, "TOAST", "ORDER_WRITE_NOTE", true, prep.warnings[0], { order_id, warnings: prep.warnings });
      }
      return json(200, { ok: true, guid, warnings: prep.warnings });
    }
    const err = `Toast answered ${status}: ${toastError(body)}`;
    await result(order_id, false, null, err);
    return json(200, { ok: false, error: err });
  } catch (e) {
    const msg = errText(e);
    try {
      await result(order_id, false, null, msg);
    } catch {
      await report(brand_id, store_id, "TOAST", "ORDER_WRITE", false, `Order send failed: ${msg}`, { order_id });
    }
    return json(200, { ok: false, error: msg });
  }
}
