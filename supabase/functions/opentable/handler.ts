// opentable: READ availability and WRITE bookings / changes to OpenTable.
//   { action: "availability", brand_id, store_id, date: "YYYY-MM-DD", party_size }   (app; public, rate-limited)
//   { action: "lock",   reservation_id, brand_id, store_id }                          (database) slot lock only
//   { action: "book",   reservation_id, brand_id, store_id, reservation_token? }      (database)
//   { action: "cancel" | "update", reservation_id, brand_id, store_id }               (database)
//
// Booking = slot lock (carrying the availability slot token) + reservation, as OpenTable's Booking API
// requires. Only a reservation still REQUESTED is booked (a guest who cancelled meanwhile is not booked
// back in). Neither POST is retried blindly: an unanswered reservation is looked up in the Sync API before
// anything is reported, so a deposit is never kept for a table that was not booked, nor a table booked twice.
// Restaurant floor states (arrived, seated, finished, no-show) and table moves are NOT written to OpenTable:
// the partner Booking API is guest-side; the floor lives in OpenTable GuestCenter and comes back by sync.
// Results go back to the database (opentable_booking_result / integration_report), which tells the app.
import { isUncertain } from "../_shared/http.ts";
import {
  availabilityWindows,
  filterSlots,
  matchesReservation,
  maxParty,
  normalizeReservation,
  normalizeSlots,
  otCallError,
  otFetch,
  otPath,
  otReservationId,
  otRid,
  type Slot,
  utcToLocal,
} from "../_shared/opentable.ts";
import {
  clientIp,
  type Credentials,
  cors,
  credentials,
  env,
  eq,
  errText,
  isInternal,
  isMissingFunction,
  isUuid,
  json,
  num,
  report,
  rpc,
  selectRows,
  str,
} from "../_shared/platform.ts";
import { RateLimiter } from "../_shared/rate_limit.ts";

export const limiter = new RateLimiter();
const FLOOR_STATES = ["ARRIVED", "LATE", "SEATED", "COMPLETED", "NO_SHOW"];

type Res = Record<string, unknown>;

async function reservation(id: string): Promise<Res | null> {
  if (!isUuid(id)) return null;
  const rows = await selectRows<Res>("reservations", `id=${eq(id)}&select=*`);
  return rows[0] ?? null;
}

/** All slots OpenTable offers for a date and party (one call per service-hours window). */
async function fetchSlots(c: Credentials, date: string, party: number, tz: string): Promise<{ slots: Slot[]; closed: boolean }> {
  const s = c.connection!.settings;
  const windows = availabilityWindows(s, date);
  if (windows.length === 0) return { slots: [], closed: true };
  const all: Slot[] = [];
  for (const w of windows) {
    const q = new URLSearchParams({
      start_date_time: w.start,
      party_size: String(party),
      forward_minutes: String(w.forward),
      backward_minutes: String(w.backward),
    });
    const r = await otFetch(c, `${otPath(c, "availability_path")}?${q}`);
    if (r.status !== 200) throw new Error(otCallError(c, "availability_path", r.status, r.body));
    all.push(...normalizeSlots(r.body, tz));
  }
  return { slots: filterSlots(all, { date, tz, settings: s }), closed: false };
}

async function availability(req: Request, body: Res): Promise<Response> {
  const brand_id = String(body.brand_id ?? ""), store_id = String(body.store_id ?? "");
  if (!isUuid(brand_id) || !isUuid(store_id)) return json(400, { error: "Pick a restaurant." });
  const perIp = limiter.hit(`ip:${clientIp(req)}`, { limit: num(env("OT_AVAILABILITY_PER_IP_PER_MIN"), 30), windowMs: 60_000 });
  const perBrand = perIp.ok
    ? limiter.hit(`brand:${brand_id}`, { limit: num(env("OT_AVAILABILITY_PER_BRAND_PER_MIN"), 300), windowMs: 60_000 })
    : perIp;
  if (!perIp.ok || !perBrand.ok) {
    const wait = Math.max(perIp.retryAfterSeconds, perBrand.retryAfterSeconds);
    // 200 like the other "no times" answers, so the app shows the message (Retry-After for other clients)
    return json(200, { slots: [], rate_limited: true, message: "Lots of people are looking right now. Please try again in a moment." }, {
      "retry-after": String(wait),
    });
  }
  const date = String(body.date ?? "");
  const party = Number(body.party_size ?? 2);
  if (!/^\d{4}-\d{2}-\d{2}$/.test(date) || !Number.isInteger(party) || party < 1) return json(400, { error: "Pick a date and party size." });
  try {
    const c = await credentials(brand_id, store_id, "OPENTABLE");
    const s = c.connection!.settings;
    const mp = maxParty(s);
    if (party > mp) {
      return json(200, { slots: [], max_party: mp, message: `Online bookings are for 1 to ${mp} guests. For a bigger party, please call us.` });
    }
    const tz = c.store?.timezone ?? "America/Detroit";
    const { slots, closed } = await fetchSlots(c, date, party, tz);
    return json(200, {
      mode: c.connection!.mode,
      date,
      party_size: party,
      slots, // each with OpenTable's slot token when it sends one (book re-reads it if the database has none)
      closed: closed || undefined,
      message: closed ? "We're not taking reservations that day." : undefined,
      deposit_cents_per_guest: num(s.deposit_cents_per_guest, 0),
      max_party: mp,
    });
  } catch (e) {
    await report(brand_id, store_id, "OPENTABLE", "AVAILABILITY", false, errText(e));
    return json(200, { slots: [], message: "Live availability is unavailable right now. Please try again or call us." });
  }
}

/** Lock the reservation's slot with OpenTable's slot token. */
async function lockSlot(c: Credentials, r: Res, tz: string, given?: string): Promise<{ token: string; expiresAt?: string }> {
  const startUtc = new Date(String(r.start_at)).toISOString();
  const party = Number(r.party_size);
  let slotToken = given || str(r.ot_slot_token);
  if (!slotToken) {
    const date = utcToLocal(startUtc, tz).slice(0, 10);
    const q = new URLSearchParams({
      start_date_time: utcToLocal(startUtc, tz),
      party_size: String(party),
      forward_minutes: "0",
      backward_minutes: "0",
    });
    const a = await otFetch(c, `${otPath(c, "availability_path")}?${q}`);
    if (a.status !== 200) throw new Error(otCallError(c, "availability_path", a.status, a.body));
    const slot = normalizeSlots(a.body, tz).find((x) => x.start_at === startUtc && x.available && utcToLocal(x.start_at, tz).startsWith(date));
    if (!slot) throw new Error("That time is no longer available. Please pick another.");
    slotToken = slot.token ?? "";
  }
  const body: Res = { party_size: party, date_time: utcToLocal(startUtc, tz), reservation_attribute: "default" };
  if (slotToken) body.slot_hash = slotToken;
  let lock;
  try {
    lock = await otFetch(c, otPath(c, "lock_path"), { method: "POST", body: JSON.stringify(body) });
  } catch (e) {
    // an unanswered lock simply expires on OpenTable's side; nothing was booked
    throw new Error(isUncertain(e) ? "OpenTable did not answer while holding the table. Please try again." : errText(e));
  }
  if (lock.status < 200 || lock.status >= 300) {
    throw new Error(lock.status === 409 || lock.status === 410
      ? "That time was just taken. Please pick another."
      : otCallError(c, "lock_path", lock.status, lock.body));
  }
  const lb = (lock.body ?? {}) as Res;
  const token = str(lb.reservation_token) || str(lb.token) || str(lb.slot_lock_id) || str(lb.id);
  if (!token) throw new Error("OpenTable held the table but sent no reservation token.");
  return { token, expiresAt: str(lb.expires_at) || str(lb.expiresAt) || undefined };
}

/** After an unanswered reservation POST: is there now an OpenTable booking matching `r`? */
async function findBooking(c: Credentials, r: Res, tz: string): Promise<Res | null> {
  const q = new URLSearchParams({
    rid: otRid(c),
    updated_after: new Date(Date.now() - 15 * 60_000).toISOString().replace(/\.\d{3}Z$/, "Z"),
    limit: "200",
  });
  const s = await otFetch(c, `${otPath(c, "sync_path")}?${q}`);
  if (s.status !== 200) return null;
  const b = s.body as Res;
  const items = (Array.isArray(b) ? b : (b?.items ?? b?.reservations ?? b?.data ?? [])) as Res[];
  for (const x of items) {
    const n = normalizeReservation(x, tz);
    if (n && n.state !== "Cancelled" && matchesReservation(n, r)) return { ...x, _normalized: n };
  }
  return null;
}

async function bookingResult(r: Res, ok: boolean, otId: string | null, confirmation: string | null, error: string | null, raw: Res = {}) {
  return await rpc("opentable_booking_result", {
    p_reservation_id: r.id,
    p_ok: ok,
    p_ot_reservation_id: otId,
    p_confirmation: confirmation,
    p_error: error,
    p_raw: raw,
  });
}

async function book(c: Credentials, r: Res, tz: string, given: Res): Promise<Response> {
  if (r.status !== "REQUESTED") return json(200, { ok: true, skipped: `reservation is ${String(r.status).toLowerCase()}` });
  if (str(r.ot_reservation_id)) return json(200, { ok: true, skipped: "already on OpenTable" });
  const reservationToken = str(given.reservation_token) || (await lockSlot(c, r, tz, str(given.slot_token))).token;
  const phone = String(r.phone_10d ?? "");
  const payload = {
    reservation_token: reservationToken,
    first_name: r.first_name || "Guest",
    last_name: r.last_name || "-",
    email_address: r.email ?? undefined,
    phone: phone ? { number: phone, country_code: "US" } : undefined,
    special_request: [r.occasion, r.seating_preference, r.dietary, r.special_request].filter(Boolean).join(" · ") || undefined,
    origin: "pcd-app",
    partner_reference: r.id,
  };
  let bb: Res | null = null;
  let uncertain = "";
  try {
    const res = await otFetch(c, otPath(c, "book_path"), {
      method: "POST",
      headers: { "Idempotency-Key": String(r.id) },
      body: JSON.stringify(payload),
    });
    if (res.status >= 500 || res.status === 408) uncertain = `OpenTable answered ${res.status}`;
    else if (res.status < 200 || res.status >= 300) throw new Error(otCallError(c, "book_path", res.status, res.body));
    else bb = (res.body ?? {}) as Res;
  } catch (e) {
    if (!isUncertain(e)) throw e;
    uncertain = errText(e);
  }
  if (!bb) {
    const found = await findBooking(c, r, tz).catch(() => null);
    if (!found) throw new Error(`${uncertain}. The booking is not on OpenTable.`);
    bb = found;
  }
  const confirmation = str(bb.confirmation_number) || str(bb.confirmationNumber);
  const otId = otReservationId(bb) || confirmation;

  // the guest may have cancelled while we were booking: release the table instead of confirming
  const now = await reservation(String(r.id));
  if (now && now.status === "CANCELLED") {
    if (confirmation || otId) {
      await otFetch(c, otPath(c, "reservation_path", undefined, { confirmation: confirmation || otId }), { method: "DELETE" }).catch(() => null);
    }
    await bookingResult(r, false, otId, confirmation || null, "Cancelled by the guest while booking; released on OpenTable.", { opentable: bb });
    return json(200, { ok: true, released: true });
  }
  const out = await bookingResult(r, true, otId, confirmation || otId, null, { opentable: bb });
  return json(200, { ok: true, reservation: out });
}

async function change(c: Credentials, r: Res, tz: string, action: string, brand_id: string, store_id: string): Promise<Response> {
  const conf = String(r.ot_confirmation_number ?? r.ot_reservation_id ?? "");
  if (!conf) return json(200, { ok: true, skipped: "not on OpenTable" });
  const path = otPath(c, "reservation_path", undefined, { confirmation: conf });
  const isCancel = action === "cancel" || r.status === "CANCELLED";
  if (!isCancel && FLOOR_STATES.includes(String(r.status))) {
    return json(200, { ok: true, skipped: "floor states and tables are kept in OpenTable" });
  }
  let res;
  if (isCancel) {
    res = await otFetch(c, path, { method: "DELETE" });
    if (res.status === 404 || res.status === 410) res = { status: 200, body: { already: true } }; // already gone
  } else {
    // a party size or time change: hold the new slot, then modify with its token
    const { token } = await lockSlot(c, r, tz);
    res = await otFetch(c, path, {
      method: "PUT",
      body: JSON.stringify({ reservation_token: token, party_size: r.party_size, date_time: utcToLocal(String(r.start_at), tz) }),
    });
  }
  const ok = res.status >= 200 && res.status < 300;
  await report(brand_id, store_id, "OPENTABLE", isCancel ? "CANCEL" : "UPDATE", ok,
    ok ? `${isCancel ? "Cancel" : "Change"} written to OpenTable (${conf}).` : otCallError(c, "reservation_path", res.status, res.body),
    { reservation_id: r.id });
  return json(200, { ok });
}

export async function handler(req: Request): Promise<Response> {
  if (req.method === "OPTIONS") return new Response(null, { headers: cors });
  if (req.method !== "POST") return json(405, { error: "POST only" });
  const body = await req.json().catch(() => ({})) as Res;
  const action = String(body.action ?? "");
  if (action === "availability") return availability(req, body);

  // ---- writes (from the database only) ----------------------------------------------------------------
  const brand_id = String(body.brand_id ?? ""), store_id = String(body.store_id ?? "");
  if (!brand_id || !store_id) return json(400, { error: "brand_id and store_id are required" });
  if (!(await isInternal(req))) return json(401, { error: "Not allowed" });
  const r = await reservation(String(body.reservation_id ?? ""));
  if (!r) return json(404, { error: "Reservation not found" });

  try {
    const c = await credentials(brand_id, store_id, "OPENTABLE");
    const tz = c.store?.timezone ?? "America/Detroit";
    if (action === "lock") {
      const l = await lockSlot(c, r, tz, str(body.slot_token));
      try {
        await rpc("opentable_lock_result", { p_reservation_id: r.id, p_ok: true, p_token: l.token, p_expires_at: l.expiresAt ?? null, p_error: null });
      } catch (e) {
        if (!isMissingFunction(e)) throw e;
      }
      return json(200, { ok: true, reservation_token: l.token, expires_at: l.expiresAt ?? null });
    }
    if (action === "book") return await book(c, r, tz, body);
    if (action === "cancel" || action === "update") return await change(c, r, tz, action, brand_id, store_id);
    return json(400, { error: "Unknown action" });
  } catch (e) {
    const msg = errText(e);
    if (action === "book") {
      await bookingResult(r, false, null, null, msg).catch(() => {});
    } else if (action === "lock") {
      await rpc("opentable_lock_result", { p_reservation_id: r.id, p_ok: false, p_token: null, p_expires_at: null, p_error: msg }).catch(() => {});
    } else {
      await report(brand_id, store_id, "OPENTABLE", action.toUpperCase() || "WRITE", false, msg, { reservation_id: r.id });
    }
    return json(200, { ok: false, error: msg });
  }
}
