// OpenTable partner API client (Booking API: availability / slot locks / reservations; Sync API: changes).
//
// OpenTable issues partner credentials and its API documentation per integration, so hosts and paths are
// SETTINGS on the OPENTABLE connection. The defaults below are our best reading of the partner Booking /
// Sync APIs and are NOT confirmed against OpenTable's docs for PCD:
//   api_host           sandbox https://platform.otqa.com · production https://platform.opentable.com
//   oauth_url          sandbox https://oauth-pp.otqa.com/api/v2/oauth/token · production https://oauth.opentable.com/api/v2/oauth/token
//   rid                the restaurant's OpenTable id (per restaurant)
//   availability_path  /booking/v1/{rid}/availability
//   lock_path          /booking/v1/{rid}/slot_locks
//   book_path          /booking/v1/{rid}/reservations
//   reservation_path   /booking/v1/{rid}/reservations/{confirmation}
//   sync_path          /sync/v2/reservations
// Paths are never guessed silently: in PRODUCTION a missing path is an error ("enter it from OpenTable's
// docs") unless settings.use_default_paths = true, and a 404 on a default path says so in the report.
import { httpFetch } from "./http.ts";
import { type Credentials, isUuid, num, pickAny, str } from "./platform.ts";
import { TokenCache, withAuthRetry } from "./token_cache.ts";

export const otTokens = new TokenCache();

export const OT_DEFAULT_PATHS: Record<string, string> = {
  availability_path: "/booking/v1/{rid}/availability",
  lock_path: "/booking/v1/{rid}/slot_locks",
  book_path: "/booking/v1/{rid}/reservations",
  reservation_path: "/booking/v1/{rid}/reservations/{confirmation}",
  sync_path: "/sync/v2/reservations",
};

const prod = (c: Credentials) => c.connection!.mode === "PRODUCTION";
const isQaHost = (h: string) => /otqa|-pp\.|sandbox|staging/i.test(h);

export const otHost = (c: Credentials) => {
  const set = str(c.connection!.settings.api_host);
  const fallback = prod(c) ? "https://platform.opentable.com" : "https://platform.otqa.com";
  // a QA host in PRODUCTION (or the production host in SANDBOX) is a leftover from switching modes
  if (set && (c.connection!.settings.api_host_override === true || isQaHost(set) !== prod(c))) return set.replace(/\/+$/, "");
  return fallback;
};
export const otOauthUrl = (c: Credentials) => {
  const set = str(c.connection!.settings.oauth_url);
  const fallback = prod(c) ? "https://oauth.opentable.com/api/v2/oauth/token" : "https://oauth-pp.otqa.com/api/v2/oauth/token";
  if (set && (c.connection!.settings.api_host_override === true || isQaHost(set) !== prod(c))) return set;
  return fallback;
};
export const otRid = (c: Credentials) => {
  const rid = str(c.connection!.settings.rid);
  if (!rid) throw new Error("Add this restaurant's OpenTable RID in Integrations → OpenTable.");
  return rid;
};

/** True when `key` is not configured and the documented default would be used. */
export const usesDefaultPath = (c: Credentials, key: string) => !str(c.connection!.settings[key]);

export const otPath = (c: Credentials, key: string, d = OT_DEFAULT_PATHS[key], vars: Record<string, string> = {}) => {
  const set = str(c.connection!.settings[key]);
  if (!set && prod(c) && c.connection!.settings.use_default_paths !== true) {
    throw new Error(`Enter the OpenTable ${key.replace(/_/g, " ")} from OpenTable's partner docs in Integrations → OpenTable.`);
  }
  let p = (set || d).replace("{rid}", encodeURIComponent(otRid(c)));
  for (const [k, v] of Object.entries(vars)) p = p.replace(`{${k}}`, encodeURIComponent(v));
  if (!p.startsWith("/") || p.includes("://")) throw new Error(`The OpenTable ${key} must be a path starting with /.`);
  return p;
};

/** Error text for a failed call, pointing at the path setting when a guessed default got a 404. */
export function otCallError(c: Credentials, key: string, status: number, body: unknown): string {
  const b = typeof body === "object" && body ? str((body as Record<string, unknown>).message) || JSON.stringify(body).slice(0, 160) : String(body ?? "").slice(0, 160);
  const hint = status === 404 && usesDefaultPath(c, key)
    ? ` (default path ${OT_DEFAULT_PATHS[key]}; enter ${key} from OpenTable's docs)`
    : "";
  return `OpenTable answered ${status}${hint}: ${b}`;
}

async function login(c: Credentials) {
  const id = c.secrets.client_id, secret = c.secrets.client_secret;
  if (!id || !secret) throw new Error("Add the OpenTable client ID and secret in Integrations → OpenTable.");
  const r = await httpFetch(`${otOauthUrl(c)}?grant_type=client_credentials`, {
    method: "POST",
    headers: { authorization: `Basic ${btoa(`${id}:${secret}`)}`, "content-type": "application/x-www-form-urlencoded" },
    body: "grant_type=client_credentials",
  }, { providerDedupes: true }); // a token request creates nothing
  const b = await r.json().catch(() => ({}));
  if (!r.ok || !b.access_token) throw new Error(`OpenTable login failed (${r.status}).`);
  return { accessToken: String(b.access_token), expiresInSeconds: num(b.expires_in, 3600) };
}

const tokenKey = (c: Credentials) => `${otOauthUrl(c)}|${c.secrets.client_id ?? ""}`;

export function otFetch(c: Credentials, path: string, init: RequestInit = {}, opts: { providerDedupes?: boolean } = {}) {
  return withAuthRetry(otTokens, tokenKey(c), () => login(c), async (tok) => {
    const r = await httpFetch(`${otHost(c)}${path}`, {
      ...init,
      headers: { authorization: `Bearer ${tok}`, "content-type": "application/json", accept: "application/json", ...(init.headers ?? {}) },
    }, opts);
    const text = await r.text();
    let body: unknown = text;
    try {
      body = text ? JSON.parse(text) : null;
    } catch { /* text */ }
    return { status: r.status, body };
  });
}

// ---- time -----------------------------------------------------------------------------------------------

/** "2026-12-20T19:00" in America/Detroit → UTC ISO. Strings that carry an offset are kept. */
export function localToUtc(local: string, tz: string): string {
  if (/[zZ]$|[+-]\d\d:?\d\d$/.test(local)) return new Date(local).toISOString();
  const [d, t = "00:00"] = local.replace(" ", "T").split("T");
  const [y, m, day] = d.split("-").map(Number);
  const [hh, mm, ss = 0] = t.split(":").map(Number);
  const guess = Date.UTC(y, m - 1, day, hh, mm, ss);
  const offset = (ms: number) => {
    const p = new Intl.DateTimeFormat("en-US", {
      timeZone: tz,
      hourCycle: "h23",
      year: "numeric",
      month: "2-digit",
      day: "2-digit",
      hour: "2-digit",
      minute: "2-digit",
      second: "2-digit",
    }).formatToParts(new Date(ms));
    const v = (k: string) => Number(p.find((x) => x.type === k)!.value);
    return Date.UTC(v("year"), v("month") - 1, v("day"), v("hour"), v("minute"), v("second")) - ms;
  };
  let ms = guess - offset(guess);
  ms = guess - offset(ms); // second pass settles DST edges
  return new Date(ms).toISOString();
}

/** UTC ISO → "2026-12-20T19:00" in the restaurant's time zone. */
export function utcToLocal(iso: string, tz: string): string {
  const p = new Intl.DateTimeFormat("en-CA", {
    timeZone: tz,
    hourCycle: "h23",
    year: "numeric",
    month: "2-digit",
    day: "2-digit",
    hour: "2-digit",
    minute: "2-digit",
  }).formatToParts(new Date(iso));
  const v = (k: string) => p.find((x) => x.type === k)!.value;
  return `${v("year")}-${v("month")}-${v("day")}T${v("hour")}:${v("minute")}`;
}

/** Timestamp → epoch ms. A string without a zone is read as UTC (OpenTable's *_utc fields). NaN if unreadable. */
export function toEpochMs(v: unknown): number {
  if (typeof v === "number") return v;
  const s = str(v).trim();
  if (!s) return NaN;
  const hasZone = /[zZ]$|[+-]\d\d:?\d\d$/.test(s);
  return Date.parse(hasZone ? s : `${s.replace(" ", "T")}Z`);
}

/** Sync cursor: only ever moves forward, compared as instants (never as strings). */
export function advanceCursor(current: string, candidate: unknown): string {
  const a = toEpochMs(current), b = toEpochMs(candidate);
  if (!Number.isFinite(b) || b > Date.now() + 5 * 60_000) return current; // unreadable or in the future: ignore
  return !Number.isFinite(a) || b > a ? new Date(b).toISOString() : current;
}

// ---- reservations ---------------------------------------------------------------------------------------

/** The ONE id we store as ot_reservation_id — used by booking and by sync alike. */
export function otReservationId(x: Record<string, unknown>): string {
  return str(pickAny(x, ["reservation_id", "reservationId", "id", "rid_reservation_id", "confirmation_number", "confirmationNumber"]));
}

/**
 * OpenTable reservation state → the state names the database understands (ot_upsert), or null when the
 * state is unknown (the record is then not applied, so a cancelled booking can never be reopened by a
 * state we do not recognise).
 */
export function mapOtState(raw: unknown): "Pending" | "Booked" | "Arrived" | "Late" | "Seated" | "Done" | "Cancelled" | "NoShow" | null {
  const s = str(raw).toLowerCase().replace(/[\s_\-]/g, "");
  if (!s) return "Booked";
  if (s.includes("cancel")) return "Cancelled";
  if (s.includes("noshow")) return "NoShow";
  if (/finish|done|complete|left|closed/.test(s)) return "Done";
  if (/seated|appetizer|entree|dessert|checkdropped|paid|bussing/.test(s)) return "Seated";
  if (s.includes("arrived")) return "Arrived";
  if (s.includes("late")) return "Late";
  if (/^(booked|confirmed|reconfirmed|rebooked|modified|reserved)$/.test(s)) return "Booked";
  if (/^(pending|requested|waitlist|hold)$/.test(s)) return "Pending";
  return null;
}

/**
 * Our reservation id as OpenTable echoes it back: the "book" POST sends partner_reference = reservations.id.
 * Only a UUID counts (another partner's reference can never be one of ours, and the database casts it).
 */
export function partnerReference(x: Record<string, unknown>): string | undefined {
  const v = str(pickAny(x, ["partner_reference", "partnerReference", "partner_ref", "partnerRef", "partner.reference", "partner_reservation_id"]));
  return isUuid(v) ? v.toLowerCase() : undefined;
}

/**
 * One OpenTable reservation → the shape opentable_ingest expects (state null = unknown, see mapOtState).
 * partner_reference (also as partnerReference) is our own reservation id when we booked it: ot_upsert
 * matches on it first, so a booking we gave up on (FAILED after a lost answer, or CANCELLED) is attached and
 * cancelled on OpenTable instead of coming back as a new confirmed table.
 */
export function normalizeReservation(x: Record<string, unknown>, tz: string): Record<string, unknown> | null {
  const id = otReservationId(x);
  if (!id) return null;
  const utc = str(pickAny(x, ["scheduled_time_utc", "date_time_utc", "dateTimeUtc"]));
  const local = str(pickAny(x, ["scheduled_time", "date_time", "dateTime", "start_time"]));
  if (!utc && !local) return null;
  const updated = str(pickAny(x, ["updated_at_utc", "updated_at", "updatedAt", "modified_date"]));
  const updatedMs = toEpochMs(updated);
  const version = num(pickAny(x, ["version", "revision"]), 0) || (Number.isFinite(updatedMs) ? Math.floor(updatedMs / 1000) : 0);
  const g = (pickAny(x, ["guest", "diner", "customer"]) ?? {}) as Record<string, unknown>;
  const phone = pickAny(g, ["phone.number", "phone", "phone_number", "mobile"]) ?? pickAny(x, ["phone.number", "phone"]);
  const tables = pickAny(x, ["table_numbers", "tables", "table_number", "tableLabel"]);
  const rawState = str(pickAny(x, ["state", "status", "reservation_state"]));
  const start = utc ? toEpochMs(utc) : NaN;
  const partnerRef = partnerReference(x);
  return {
    id,
    partner_reference: partnerRef,
    partnerReference: partnerRef,
    confirmationNumber: str(pickAny(x, ["confirmation_number", "confirmationNumber"])) || undefined,
    version,
    state: mapOtState(rawState),
    stateRaw: rawState || undefined,
    partySize: num(pickAny(x, ["party_size", "partySize", "covers"]), 2),
    dateTime: utc && Number.isFinite(start) ? new Date(start).toISOString() : localToUtc(local, tz),
    durationMinutes: num(pickAny(x, ["duration", "duration_minutes", "turn_time"]), 0) || undefined,
    tableLabel: Array.isArray(tables) ? tables.join("+") : (tables ? String(tables) : undefined),
    origin: str(pickAny(x, ["origin", "source", "booking_channel"])) || undefined,
    notes: str(pickAny(x, ["notes", "special_request", "guest_request", "visit_notes"])) || undefined,
    guest: {
      firstName: str(pickAny(g, ["first_name", "firstName"])),
      lastName: str(pickAny(g, ["last_name", "lastName"])),
      email: str(pickAny(g, ["email", "email_address", "emailAddress"])) || undefined,
      phone: phone ? String(phone) : undefined,
    },
    updatedAt: Number.isFinite(updatedMs) ? new Date(updatedMs).toISOString() : undefined,
  };
}

/** Does an OpenTable record look like the app reservation `r` (used to find a booking whose answer was lost)? */
export function matchesReservation(n: Record<string, unknown>, r: Record<string, unknown>): boolean {
  // our own id echoed back is the exact answer, either way
  const ref = str(n.partner_reference) || str(n.partnerReference);
  if (ref && r.id) return ref.toLowerCase() === String(r.id).toLowerCase();
  if (Math.abs(toEpochMs(n.dateTime) - toEpochMs(r.start_at)) > 60_000) return false;
  if (Number(n.partySize) !== Number(r.party_size)) return false;
  const g = (n.guest ?? {}) as Record<string, unknown>;
  const digits = (v: unknown) => String(v ?? "").replace(/\D/g, "").slice(-10);
  if (r.phone_10d && digits(g.phone) && digits(g.phone) === digits(r.phone_10d)) return true;
  if (r.email && g.email && String(g.email).toLowerCase() === String(r.email).toLowerCase()) return true;
  return !!r.last_name && !!g.lastName && String(g.lastName).toLowerCase() === String(r.last_name).toLowerCase() &&
    !!r.first_name && String(g.firstName ?? "").toLowerCase() === String(r.first_name).toLowerCase();
}

// ---- availability ---------------------------------------------------------------------------------------

export type Slot = { time: string; label: string; start_at: string; available: boolean; token?: string };

/** Availability answer → the app's slot list (with OpenTable's slot token, which the slot lock needs). */
export function normalizeSlots(body: unknown, tz: string): Slot[] {
  const arr = (pickAny(body, ["times", "availability", "slots", "items", "data.times"]) ?? (Array.isArray(body) ? body : [])) as unknown[];
  const out: Slot[] = [];
  for (const raw of Array.isArray(arr) ? arr : []) {
    const s = typeof raw === "string" ? { date_time: raw } : raw as Record<string, unknown>;
    const when = str(pickAny(s, ["date_time", "dateTime", "time", "start"]));
    if (!when) continue;
    const startUtc = localToUtc(when, tz);
    const local = utcToLocal(startUtc, tz);
    const hh = Number(local.slice(11, 13)), mm = local.slice(14, 16);
    out.push({
      time: local.slice(11, 16),
      label: `${hh % 12 === 0 ? 12 : hh % 12}:${mm} ${hh < 12 ? "AM" : "PM"}`,
      start_at: startUtc,
      available: pickAny(s, ["available"]) !== false,
      token: str(pickAny(s, ["slot_hash", "slotHash", "token", "reservation_token", "slot_token"])) || undefined,
    });
  }
  return out.sort((a, b) => a.start_at.localeCompare(b.start_at));
}

const toMin = (hhmm: string) => {
  const [h, m] = hhmm.split(":").map(Number);
  return h * 60 + (m || 0);
};
const fromMin = (m: number) => `${String(Math.floor(m / 60)).padStart(2, "0")}:${String(m % 60).padStart(2, "0")}`;

/** Reservation hours for a date: settings.service_hours["0".."6"] = [opens, closes]; null = closed. */
export function serviceHours(settings: Record<string, unknown>, date: string): { opens: number; lastSeat: number } | null | undefined {
  const sh = settings.service_hours as Record<string, unknown> | undefined;
  if (!sh || typeof sh !== "object") return undefined; // not configured
  const dow = new Date(`${date}T12:00:00Z`).getUTCDay();
  const day = sh[String(dow)];
  if (!Array.isArray(day) || day.length !== 2) return null;
  const opens = toMin(String(day[0])), closes = toMin(String(day[1]));
  const lastSeat = closes - num(settings.last_seating_before_close, 60);
  return lastSeat >= opens ? { opens, lastSeat } : null;
}

/**
 * The availability searches to run for a date: from opening to last seating, cut into windows no longer
 * than settings.max_window_minutes (default 150). Without service hours: the older single search
 * (search_from, default 17:00, 120 min back, 360 forward).
 */
export function availabilityWindows(settings: Record<string, unknown>, date: string): { start: string; backward: number; forward: number }[] {
  const h = serviceHours(settings, date);
  if (h === null) return [];
  if (h === undefined) {
    return [{ start: `${date}T${str(settings.search_from, "17:00")}`, backward: num(settings.backward_minutes, 120), forward: num(settings.forward_minutes, 360) }];
  }
  const max = Math.max(30, num(settings.max_window_minutes, 150));
  const out: { start: string; backward: number; forward: number }[] = [];
  for (let t = h.opens; t <= h.lastSeat; t += max + 1) {
    out.push({ start: `${date}T${fromMin(t)}`, backward: 0, forward: Math.min(max, h.lastSeat - t) });
    if (out.length >= 8) break;
  }
  return out;
}

/** Keep slots on the date, inside reservation hours and outside the booking lead time; de-duplicated. */
export function filterSlots(slots: Slot[], o: { date: string; tz: string; settings: Record<string, unknown>; now?: number }): Slot[] {
  const now = o.now ?? Date.now();
  const lead = num(o.settings.lead_minutes, 60) * 60_000;
  const h = serviceHours(o.settings, o.date);
  const seen = new Set<string>();
  return slots.filter((s) => {
    const local = utcToLocal(s.start_at, o.tz);
    if (!local.startsWith(o.date)) return false;
    if (Date.parse(s.start_at) < now + lead) return false;
    if (h) {
      const m = toMin(local.slice(11, 16));
      if (m < h.opens || m > h.lastSeat) return false;
    }
    if (seen.has(s.start_at)) return false;
    seen.add(s.start_at);
    return true;
  });
}

export const maxParty = (settings: Record<string, unknown>) => Math.min(50, Math.max(1, num(settings.max_party, 10)));
