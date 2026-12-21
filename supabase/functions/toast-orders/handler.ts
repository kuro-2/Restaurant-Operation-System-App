// toast-orders: WRITE to Toast. Punches a paid app order into the restaurant's Toast POS (Orders API v2).
// The database builds the order JSON (toast_order_payload); this function makes it valid for Toast
// (toast_order.ts), sends it ONCE, and reports the result (toast_order_result).
//
// Never a duplicate kitchen ticket:
//   • the POST is not retried on a timeout or 5xx (Toast does not document de-duplication on externalId);
//   • when the outcome is unknown, Toast is asked whether it has an order with our externalId
//     (GET /orders/v2/ordersBulk) before anything is reported;
//   • a second attempt (orders.pos_attempts > 1, e.g. Retry in PCD Kitchen) looks the order up first.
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
  report,
  rpc,
  selectRows,
} from "../_shared/platform.ts";
import { toastError, toastFetch, uncertainStatus } from "../_shared/toast.ts";
import { businessDateParam, findOrderByExternalId, type OrderRow, prepareToastOrder } from "../_shared/toast_order.ts";

export const ORDER_COLUMNS = "id,external_id,order_number,fulfillment_mode,total_cents,tip_cents,pos_status,pos_attempts,toast_order_guid,toast_business_date";

type Lookup = { found: boolean; guid?: string; checked: boolean };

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
    const [order] = await selectRows<OrderRow>("orders", `id=${eq(order_id)}&select=${ORDER_COLUMNS}`);
    if (!order) return json(404, { ok: false, error: "Order not found" });
    if (order.pos_status === "ACCEPTED" && order.toast_order_guid) {
      return json(200, { ok: true, guid: order.toast_order_guid, already: true });
    }

    const payload = await rpc<Record<string, unknown>>("toast_order_payload", { p_order_id: order_id });
    const prep = prepareToastOrder({
      payload,
      order,
      toastSettings: c.connection!.settings,
      checkoutSettings: checkout?.connection?.settings ?? null,
    });
    if (!prep.ok) {
      const err = `Needs Toast mapping: ${prep.problems.join(" ")}`.slice(0, 300);
      await result(order_id, false, null, err);
      return json(200, { ok: false, error: err, problems: prep.problems });
    }

    const get = (path: string) => toastFetch(c, path);
    const lookup = () =>
      findOrderByExternalId(get, prep.externalId, { businessDate: businessDateParam(order.toast_business_date) });

    // A repeat attempt: Toast may already have it from the earlier one.
    if ((order.pos_attempts ?? 0) > 1) {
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
