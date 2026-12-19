// OpenTable partner API client (Booking API for availability / slot locks / reservations,
// Sync API for changes). OpenTable issues partner credentials per integration; hosts and paths are
// settings so the values OpenTable gives you can be entered without a code change:
//   api_host        default sandbox https://platform.otqa.com · production https://platform.opentable.com
//   oauth_url       default sandbox https://oauth-pp.otqa.com/api/v2/oauth/token · production https://oauth.opentable.com/api/v2/oauth/token
//   rid             the restaurant's OpenTable id (per restaurant)
//   availability_path  /booking/v1/{rid}/availability
//   lock_path          /booking/v1/{rid}/slot_locks
//   book_path          /booking/v1/{rid}/reservations
//   reservation_path   /booking/v1/{rid}/reservations/{confirmation}
//   sync_path          /sync/v2/reservations
import { type Credentials, fetchRetry, num, pickAny, str } from "./platform.ts";

type Token = { value: string; expires: number };
const tokens = new Map<string, Token>();

const prod = (c: Credentials) => c.connection!.mode === "PRODUCTION";
export const otHost = (c: Credentials) =>
  str(c.connection!.settings.api_host, prod(c) ? "https://platform.opentable.com" : "https://platform.otqa.com").replace(/\/+$/, "");
export const otRid = (c: Credentials) => {
  const rid = str(c.connection!.settings.rid);
  if (!rid) throw new Error("Add this restaurant's OpenTable RID in Integrations → OpenTable.");
  return rid;
};
export const otPath = (c: Credentials, key: string, d: string, vars: Record<string, string> = {}) => {
  let p = str(c.connection!.settings[key], d).replace("{rid}", encodeURIComponent(otRid(c)));
  for (const [k, v] of Object.entries(vars)) p = p.replace(`{${k}}`, encodeURIComponent(v));
  return p;
};

export async function otToken(c: Credentials): Promise<string> {
  const id = c.secrets.client_id, secret = c.secrets.client_secret;
  if (!id || !secret) throw new Error("Add the OpenTable client ID and secret in Integrations → OpenTable.");
  const url = str(
    c.connection!.settings.oauth_url,
    prod(c) ? "https://oauth.opentable.com/api/v2/oauth/token" : "https://oauth-pp.otqa.com/api/v2/oauth/token",
  );
  const key = `${url}|${id}`;
  const hit = tokens.get(key);
  if (hit && hit.expires > Date.now() + 60_000) return hit.value;
  const r = await fetchRetry(`${url}?grant_type=client_credentials`, {
    method: "POST",
    headers: { authorization: `Basic ${btoa(`${id}:${secret}`)}`, "content-type": "application/x-www-form-urlencoded" },
    body: "grant_type=client_credentials",
  });
  const b = await r.json().catch(() => ({}));
  if (!r.ok || !b.access_token) throw new Error(`OpenTable login failed (${r.status}).`);
  tokens.set(key, { value: b.access_token, expires: Date.now() + num(b.expires_in, 3600) * 1000 });
  return b.access_token;
}

export async function otFetch(c: Credentials, path: string, init: RequestInit = {}) {
  const tok = await otToken(c);
  const r = await fetchRetry(`${otHost(c)}${path}`, {
    ...init,
    headers: { authorization: `Bearer ${tok}`, "content-type": "application/json", accept: "application/json", ...(init.headers ?? {}) },
  });
  const text = await r.text();
  let body: unknown = text;
  try {
    body = text ? JSON.parse(text) : null;
  } catch { /* text */ }
  return { status: r.status, body };
}

/** "2026-12-20T19:00" in America/Detroit → UTC ISO. Strings that carry an offset are kept. */
export function localToUtc(local: string, tz: string): string {
  if (/[zZ]|[+-]\d\d:?\d\d$/.test(local)) return new Date(local).toISOString();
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

/** One OpenTable reservation → the shape opentable_ingest expects. */
export function normalizeReservation(x: Record<string, unknown>, tz: string): Record<string, unknown> | null {
  const id = str(pickAny(x, ["id", "reservation_id", "rid_reservation_id", "confirmation_number", "confirmationNumber"]));
  if (!id) return null;
  const utc = str(pickAny(x, ["scheduled_time_utc", "date_time_utc", "dateTimeUtc"]));
  const local = str(pickAny(x, ["scheduled_time", "date_time", "dateTime", "start_time"]));
  if (!utc && !local) return null;
  const updated = str(pickAny(x, ["updated_at_utc", "updated_at", "updatedAt", "modified_date"]));
  const version = num(pickAny(x, ["version", "revision"]), 0) || (updated ? Math.floor(new Date(updated).getTime() / 1000) : 0);
  const g = (pickAny(x, ["guest", "diner", "customer"]) ?? {}) as Record<string, unknown>;
  const phone = pickAny(g, ["phone.number", "phone", "phone_number", "mobile"]) ?? pickAny(x, ["phone.number", "phone"]);
  const tables = pickAny(x, ["table_numbers", "tables", "table_number", "tableLabel"]);
  return {
    id,
    confirmationNumber: str(pickAny(x, ["confirmation_number", "confirmationNumber"])) || undefined,
    version,
    state: str(pickAny(x, ["state", "status", "reservation_state"]), "Booked").replace(/[\s_-]/g, "").replace(/^canceled$/i, "Cancelled"),
    partySize: num(pickAny(x, ["party_size", "partySize", "covers"]), 2),
    dateTime: utc ? new Date(utc).toISOString() : localToUtc(local, tz),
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
    updatedAt: updated || undefined,
  };
}

/** Availability answer → the app's slot list. */
export function normalizeSlots(body: unknown, tz: string): { time: string; label: string; start_at: string; available: boolean; token?: string }[] {
  const arr = (pickAny(body, ["times", "availability", "slots", "items", "data.times"]) ?? (Array.isArray(body) ? body : [])) as unknown[];
  const out: { time: string; label: string; start_at: string; available: boolean; token?: string }[] = [];
  for (const raw of arr) {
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
      token: str(pickAny(s, ["slot_hash", "slotHash", "token", "reservation_token"])) || undefined,
    });
  }
  return out.sort((a, b) => a.start_at.localeCompare(b.start_at));
}
