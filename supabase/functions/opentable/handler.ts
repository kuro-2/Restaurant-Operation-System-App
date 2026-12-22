// opentable: READ availability and WRITE bookings / changes to OpenTable.
//   { action: "availability", brand_id, store_id, date: "YYYY-MM-DD", party_size }   (app; public, rate-limited)
//   { action: "lock",   reservation_id, brand_id, store_id, slot_token? }             (database) slot lock only
//   { action: "book",   reservation_id, brand_id, store_id, slot_token?, reservation_token?, staff_booking? } (database)
//   { action: "cancel" | "update", reservation_id, brand_id, store_id }               (database)
//
// Booking = slot lock (carrying the availability slot token) + reservation, as OpenTable's Booking API
// requires. A covered booking (deposit / cover charge / ticket) is locked BEFORE the guest pays: "lock"
// reports opentable_lock_result(p_reservation_id, p_ok, p_token, p_expires_at, p_error); the database keeps
// the lock token in reservations.ot_slot_token and caps the checkout to the lock's expiry. After payment,
// "book" sends that token (reservation_token in the body, else reservations.ot_slot_token); without one, or
// when OpenTable refuses an expired token, it locks afresh (slot_token from availability) and books once.
// Only a reservation still REQUESTED is booked (a guest who cancelled meanwhile is not booked
// back in) — except a staff booking: a walk-in or phone booking made in PCD Kitchen / Nexora while OpenTable
// is live is SEATED or CONFIRMED locally at once, and the database sends it with staff_booking=true so the
// table also exists on OpenTable (F6). For those the exact availability slot is not required (a walk-in sits
// down at 19:07, not on a 15-minute slot): the lock is taken for the booking's own time and OpenTable decides.
// Every POST carries partner_reference = our reservation id, and sync carries it back (F8), so a booking whose
// answer was lost is recognised by id, never re-created. Neither POST is retried blindly: an unanswered reservation is looked up in the Sync API before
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

/**
 * Lock the reservation's slot. `slotToken` is OpenTable's availability slot token (the app's slot.token);
 * without it the slot is looked up again. Returns the lock's reservation token.
 */
async function lockSlot(
  c: Credentials,
  r: Res,
  tz: string,
  slotTokenGiven?: string,
  opts: { anyTime?: boolean } = {},
): Promise<{ token: string; expiresAt?: string }> {
  const startUtc = new Date(String(r.start_at)).toISOString();
  const party = Number(r.party_size);
  let slotToken = slotTokenGiven ?? "";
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
    if (!slot && !opts.anyTime) throw new Error("That time is no longer available. Please pick another.");
    slotToken = slot?.token ?? "";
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
  const mine = (n: Res) => !!n.partner_reference && String(n.partner_reference) === String(r.id).toLowerCase();
  const all = items.map((x) => ({ x, n: normalizeReservation(x, tz) })).filter((e) => e.n && e.n.state !== "Cancelled");
  // our own id echoed back (partner_reference) first; the time/party/guest match only for records without one
  const hit = all.find((e) => mine(e.n!)) ?? all.find((e) => matchesReservation(e.n!, r));
  return hit ? { ...hit.x, _normalized: hit.n } : null;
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

type Post = { body: Res | null; uncertain: string; refused?: { status: number; body: unknown } };

/** One reservation POST. A definite refusal is returned (not thrown) so an expired lock can be renewed once. */
async function postBooking(c: Credentials, r: Res, token: string): Promise<Post> {
  const phone = String(r.phone_10d ?? "");
  const payload = {
    reservation_token: token,
    first_name: r.first_name || "Guest",
    last_name: r.last_name || "-",
    email_address: r.email ?? undefined,
    phone: phone ? { number: phone, country_code: "US" } : undefined,
    special_request: [r.occasion, r.seating_preference, r.dietary, r.special_request].filter(Boolean).join(" · ") || undefined,
    origin: "pcd-app",
    partner_reference: r.id,
  };
  try {
    const res = await otFetch(c, otPath(c, "book_path"), {
      method: "POST",
      headers: { "Idempotency-Key": String(r.id) },
      body: JSON.stringify(payload),
    });
    if (res.status >= 500 || res.status === 408) return { body: null, uncertain: `OpenTable answered ${res.status}` };
    if (res.status < 200 || res.status >= 300) return { body: null, uncertain: "", refused: { status: res.status, body: res.body } };
    return { body: (res.body ?? {}) as Res, uncertain: "" };
  } catch (e) {
    if (!isUncertain(e)) throw e;
    return { body: null, uncertain: errText(e) };
  }
}

/** C2: opentable_lock_result(p_reservation_id, p_ok, p_token, p_expires_at, p_error) — service_role only. */
async function lockResult(r: Res, ok: boolean, token: string | null, expiresAt: string | null, error: string | null) {
  return await rpc("opentable_lock_result", {
    p_reservation_id: r.id,
    p_ok: ok,
    p_token: token,
    p_expires_at: expiresAt,
    p_error: error,
  });
}

/**
 * Which tokens to book with (migration 20261222000400). reservations.ot_slot_token is the availability slot
 * token until opentable_lock_result replaces it with the lock's reservation token (ot_locked_at set);
 * ot_avail_token always keeps the availability slot token. The database also sends both in the body.
 */
export function bookingTokens(r: Res, given: Res): { held: string; slot: string } {
  const locked = !!str(r.ot_locked_at);
  const lockLive = locked && !(str(r.ot_lock_expires_at) && Date.parse(String(r.ot_lock_expires_at)) <= Date.now());
  return {
    held: str(given.reservation_token) || (lockLive ? str(r.ot_slot_token) : ""),
    slot: str(given.slot_token) || str(r.ot_avail_token) || (locked ? "" : str(r.ot_slot_token)),
  };
}

/** Statuses a staff walk-in / phone booking may have when it is sent to OpenTable (F6). */
export const STAFF_BOOKING_STATES = ["SEATED", "CONFIRMED"];

/** May "book" send this reservation to OpenTable? REQUESTED always; SEATED / CONFIRMED only as a staff booking. */
export function bookable(r: Res, staffBooking: boolean): boolean {
  const st = String(r.status ?? "");
  return st === "REQUESTED" || (staffBooking && STAFF_BOOKING_STATES.includes(st));
}

async function book(c: Credentials, r: Res, tz: string, given: Res): Promise<Response> {
  const staff = given.staff_booking === true;
  if (!bookable(r, staff)) return json(200, { ok: true, skipped: `reservation is ${String(r.status).toLowerCase()}` });
  if (str(r.ot_reservation_id)) return json(200, { ok: true, skipped: "already on OpenTable" });
  // the lock taken before payment (C2), else a fresh one with the availability slot token
  const { held, slot } = bookingTokens(r, given);
  const freshLock = async () => (await lockSlot(c, r, tz, slot, { anyTime: staff })).token;
  let post = await postBooking(c, r, held || await freshLock());
  if (post.refused && held && [404, 409, 410, 422].includes(post.refused.status)) {
    // the held lock expired or was released. A 409 could also mean "already booked": look first, and only
    // when the booking is not on OpenTable take one fresh lock and POST once more.
    const found = await findBooking(c, r, tz).catch(() => null);
    post = found ? { body: found, uncertain: "" } : await postBooking(c, r, await freshLock());
  }
  if (post.refused) {
    throw new Error(post.refused.status === 409 || post.refused.status === 410
      ? "That time was just taken. Please pick another."
      : otCallError(c, "book_path", post.refused.status, post.refused.body));
  }
  let bb = post.body;
  if (!bb) {
    const found = await findBooking(c, r, tz).catch(() => null);
    if (!found) throw new Error(`${post.uncertain}. The booking is not on OpenTable.`);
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
    await bookingResult(r, false, otId, confirmation || null, "Cancelled by the guest while booking; released on OpenTable.", { opentable: bb, staff_booking: staff || undefined });
    return json(200, { ok: true, released: true });
  }
  const out = await bookingResult(r, true, otId, confirmation || otId, null, { opentable: bb, staff_booking: staff || undefined });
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
      if (!["PENDING_PAYMENT", "REQUESTED"].includes(String(r.status))) {
        return json(200, { ok: true, skipped: `reservation is ${String(r.status).toLowerCase()}` });
      }
      const l = await lockSlot(c, r, tz, str(body.slot_token) || bookingTokens(r, {}).slot);
      const out = await lockResult(r, true, l.token, l.expiresAt ?? null, null);
      return json(200, { ok: true, reservation_token: l.token, expires_at: l.expiresAt ?? null, reservation: out });
    }
    if (action === "book") return await book(c, r, tz, body);
    if (action === "cancel" || action === "update") return await change(c, r, tz, action, brand_id, store_id);
    return json(400, { error: "Unknown action" });
  } catch (e) {
    const msg = errText(e);
    if (action === "book") {
      // a staff booking that OpenTable refused stays seated / confirmed here: p_raw.staff_booking tells the database
      await bookingResult(r, false, null, null, msg, body.staff_booking === true ? { staff_booking: true } : {}).catch(() => {});
    } else if (action === "lock") {
      await lockResult(r, false, null, null, msg).catch(() => {});
    } else {
      await report(brand_id, store_id, "OPENTABLE", action.toUpperCase() || "WRITE", false, msg, { reservation_id: r.id });
    }
    return json(200, { ok: false, error: msg });
  }
}
