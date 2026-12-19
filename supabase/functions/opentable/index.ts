// opentable: READ availability and WRITE bookings / changes to OpenTable.
//   { action: "availability", brand_id, store_id, date: "YYYY-MM-DD", party_size }   (app; read only)
//   { action: "book" | "cancel" | "update", reservation_id, brand_id, store_id }      (database, x-internal-token)
// A booking is a slot lock followed by the reservation itself, as OpenTable's Booking API requires.
// Results go back to the database (opentable_booking_result / integration_report), which tells the app.
import { credentials, cors, isInternal, json, report, rpc, str } from "../_shared/platform.ts";
import { normalizeSlots, otFetch, otPath, utcToLocal } from "../_shared/opentable.ts";

async function reservation(id: string) {
  const key = Deno.env.get("SUPABASE_SERVICE_ROLE_KEY")!;
  const r = await fetch(`${Deno.env.get("SUPABASE_URL")}/rest/v1/reservations?id=eq.${id}&select=*`, {
    headers: { apikey: key, authorization: `Bearer ${key}` },
  });
  const rows = await r.json();
  return Array.isArray(rows) && rows.length ? rows[0] as Record<string, unknown> : null;
}

const errText = (b: unknown) =>
  typeof b === "object" && b ? str((b as Record<string, unknown>).message) || JSON.stringify(b).slice(0, 200) : String(b).slice(0, 200);

Deno.serve(async (req) => {
  if (req.method === "OPTIONS") return new Response(null, { headers: cors });
  if (req.method !== "POST") return json(405, { error: "POST only" });
  const body = await req.json().catch(() => ({}));
  const { action, brand_id, store_id } = body as Record<string, string>;
  if (!brand_id || !store_id) return json(400, { error: "brand_id and store_id are required" });

  // ---- availability (public information) --------------------------------------------------------
  if (action === "availability") {
    const date = String(body.date ?? "");
    const party = Number(body.party_size ?? 2);
    if (!/^\d{4}-\d{2}-\d{2}$/.test(date) || !(party >= 1 && party <= 20)) return json(400, { error: "Pick a date and party size." });
    try {
      const c = await credentials(brand_id, store_id, "OPENTABLE");
      const tz = c.store?.timezone ?? "America/Detroit";
      const s = c.connection!.settings;
      const q = new URLSearchParams({
        start_date_time: `${date}T${str(s.search_from, "17:00")}`,
        party_size: String(party),
        forward_minutes: String(s.forward_minutes ?? 360),
        backward_minutes: String(s.backward_minutes ?? 120),
      });
      const r = await otFetch(c, `${otPath(c, "availability_path", "/booking/v1/{rid}/availability")}?${q}`);
      if (r.status !== 200) throw new Error(`OpenTable answered ${r.status}: ${errText(r.body)}`);
      const slots = normalizeSlots(r.body, tz).filter((x) => utcToLocal(x.start_at, tz).startsWith(date));
      return json(200, {
        mode: c.connection!.mode,
        date,
        party_size: party,
        slots,
        deposit_cents_per_guest: Number(s.deposit_cents_per_guest ?? 0),
        max_party: Number(s.max_party ?? 10),
      });
    } catch (e) {
      const msg = e instanceof Error ? e.message : String(e);
      await report(brand_id, store_id, "OPENTABLE", "AVAILABILITY", false, msg);
      return json(200, { slots: [], message: "Live availability is unavailable right now. Please try again or call us." });
    }
  }

  // ---- writes (from the database only) -----------------------------------------------------------
  if (!(await isInternal(req))) return json(401, { error: "Not allowed" });
  const r = body.reservation_id ? await reservation(String(body.reservation_id)) : null;
  if (!r) return json(404, { error: "Reservation not found" });

  try {
    const c = await credentials(brand_id, store_id, "OPENTABLE");
    const tz = c.store?.timezone ?? "America/Detroit";
    if (action === "book") {
      const local = utcToLocal(String(r.start_at), tz);
      const lock = await otFetch(c, otPath(c, "lock_path", "/booking/v1/{rid}/slot_locks"), {
        method: "POST",
        body: JSON.stringify({ party_size: r.party_size, date_time: local, reservation_attribute: "default" }),
      });
      if (lock.status < 200 || lock.status >= 300) throw new Error(`That time is no longer available (${lock.status}): ${errText(lock.body)}`);
      const lb = lock.body as Record<string, unknown>;
      const token = str(lb.reservation_token) || str(lb.token) || str(lb.slot_lock_id);
      const phone = String(r.phone_10d ?? "");
      const book = await otFetch(c, otPath(c, "book_path", "/booking/v1/{rid}/reservations"), {
        method: "POST",
        headers: { "Idempotency-Key": String(r.id) },
        body: JSON.stringify({
          reservation_token: token,
          first_name: r.first_name || "Guest",
          last_name: r.last_name || "-",
          email_address: r.email ?? undefined,
          phone: phone ? { number: phone, country_code: "US" } : undefined,
          special_request: [r.occasion, r.seating_preference, r.dietary, r.special_request].filter(Boolean).join(" · ") || undefined,
          origin: "pcd-app",
        }),
      });
      if (book.status < 200 || book.status >= 300) throw new Error(`OpenTable answered ${book.status}: ${errText(book.body)}`);
      const bb = book.body as Record<string, unknown>;
      const confirmation = str(bb.confirmation_number) || str(bb.confirmationNumber);
      const otId = str(bb.reservation_id) || str(bb.id) || confirmation;
      const out = await rpc("opentable_booking_result", {
        p_reservation_id: r.id,
        p_ok: true,
        p_ot_reservation_id: otId,
        p_confirmation: confirmation || otId,
        p_error: null,
        p_raw: { opentable: bb },
      });
      return json(200, { ok: true, reservation: out });
    }
    if (action === "cancel" || action === "update") {
      const conf = String(r.ot_confirmation_number ?? r.ot_reservation_id ?? "");
      if (!conf) return json(200, { ok: true, skipped: "not on OpenTable" });
      const path = otPath(c, "reservation_path", "/booking/v1/{rid}/reservations/{confirmation}", { confirmation: conf });
      const res = action === "cancel"
        ? await otFetch(c, path, { method: "DELETE" })
        : await otFetch(c, path, {
          method: "PUT",
          body: JSON.stringify({
            party_size: r.party_size,
            date_time: utcToLocal(String(r.start_at), tz),
            status: r.status,
            table_numbers: r.table_label ? String(r.table_label).split("+") : undefined,
          }),
        });
      const ok = res.status >= 200 && res.status < 300;
      await report(brand_id, store_id, "OPENTABLE", action.toUpperCase(), ok,
        ok ? `${action === "cancel" ? "Cancel" : "Change"} written to OpenTable (${conf}).` : `OpenTable answered ${res.status}: ${errText(res.body)}`,
        { reservation_id: r.id });
      return json(200, { ok });
    }
    return json(400, { error: "Unknown action" });
  } catch (e) {
    const msg = e instanceof Error ? e.message : String(e);
    if (action === "book") {
      await rpc("opentable_booking_result", {
        p_reservation_id: r.id,
        p_ok: false,
        p_ot_reservation_id: null,
        p_confirmation: null,
        p_error: msg,
        p_raw: {},
      }).catch(() => {});
    } else {
      await report(brand_id, store_id, "OPENTABLE", String(action ?? "WRITE").toUpperCase(), false, msg, { reservation_id: r.id });
    }
    return json(200, { ok: false, error: msg });
  }
});
