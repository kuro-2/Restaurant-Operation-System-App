// deno test supabase/functions/_shared/opentable_test.ts — OpenTable mapping, windows, cursor, paths.
import { assert, assertEquals, assertThrows } from "jsr:@std/assert@1";
import {
  advanceCursor,
  availabilityWindows,
  filterSlots,
  mapOtState,
  matchesReservation,
  maxParty,
  normalizeReservation,
  normalizeSlots,
  otCallError,
  otHost,
  otPath,
  otReservationId,
  toEpochMs,
} from "./opentable.ts";
import { RateLimiter } from "./rate_limit.ts";
import type { Credentials } from "./platform.ts";

const TZ = "America/Detroit";
const c = (mode: string, settings: Record<string, unknown>): Credentials => ({
  connection: { id: "x", brand_id: "b", store_id: "s", provider: "OPENTABLE", mode: mode as "SANDBOX", settings: { rid: "123", ...settings } },
  secrets: {},
  store: null,
});

Deno.test("OpenTable states map completely; unknown states are not guessed", () => {
  const cases: [string, string | null][] = [
    ["Booked", "Booked"],
    ["Confirmed", "Booked"],
    ["Pending", "Pending"],
    ["Cancelled", "Cancelled"],
    ["Canceled", "Cancelled"],
    ["CancelledWeb", "Cancelled"],
    ["Cancelled by restaurant", "Cancelled"],
    ["No Show", "NoShow"],
    ["no_show", "NoShow"],
    ["Seated", "Seated"],
    ["Partially Seated", "Seated"],
    ["CheckDropped", "Seated"],
    ["Assumed Finished", "Done"],
    ["Done", "Done"],
    ["Finished", "Done"],
    ["Arrived", "Arrived"],
    ["Partially Arrived", "Arrived"],
    ["Running Late", "Late"],
    ["Mystery", null],
  ];
  for (const [raw, want] of cases) assertEquals(mapOtState(raw), want, raw);
});

Deno.test("one OpenTable id for booking and sync (no duplicate reservations)", () => {
  const bookAnswer = { reservation_id: "R-1", id: "internal-9", confirmation_number: "541308" };
  const syncRecord = { id: "internal-9", reservation_id: "R-1", confirmation_number: "541308", state: "Booked", date_time_utc: "2026-12-21T00:00:00Z" };
  assertEquals(otReservationId(bookAnswer), "R-1");
  assertEquals(normalizeReservation(syncRecord, TZ)!.id, "R-1");
});

Deno.test("sync cursor: instants, mixed formats, never backwards, never into the future", () => {
  assertEquals(toEpochMs("2026-12-20T23:58:00"), Date.parse("2026-12-20T23:58:00Z"), "no zone = UTC");
  let cur = "2026-12-20T20:00:00.000Z";
  cur = advanceCursor(cur, "2026-12-20T16:30:00-05:00"); // 21:30Z: later
  assertEquals(cur, "2026-12-20T21:30:00.000Z");
  cur = advanceCursor(cur, "2026-12-20T21:00:00+00:00"); // earlier: ignored
  assertEquals(cur, "2026-12-20T21:30:00.000Z");
  cur = advanceCursor(cur, "2026-12-20 22:00:00"); // no zone
  assertEquals(cur, "2026-12-20T22:00:00.000Z");
  assertEquals(advanceCursor(cur, "garbage"), cur);
  assertEquals(advanceCursor(cur, "2099-01-01T00:00:00Z"), cur);
});

Deno.test("availability windows follow service hours (lunch store searches from 11:00)", () => {
  const lunch = { service_hours: { "2": ["11:00", "22:00"] }, last_seating_before_close: 60 };
  const w = availabilityWindows(lunch, "2026-12-22"); // a Tuesday
  assertEquals(w[0], { start: "2026-12-22T11:00", backward: 0, forward: 150 });
  assertEquals(w.at(-1)!.start.slice(11) <= "21:00", true);
  const covered = w.reduce((m, x) => m + x.forward + 1, 0);
  assert(covered >= 600, "11:00 → 21:00 last seating is covered");
  assertEquals(availabilityWindows({ service_hours: { "1": ["11:00", "22:00"] } }, "2026-12-22"), [], "closed that day");
  assertEquals(availabilityWindows({}, "2026-12-22"), [{ start: "2026-12-22T17:00", backward: 120, forward: 360 }]);
});

Deno.test("slots: tokens kept, lead time and hours enforced, duplicates dropped", () => {
  const slots = normalizeSlots({
    times: [
      { date_time: "2026-12-22T11:00", slot_hash: "h11" },
      { date_time: "2026-12-22T12:00", slot_hash: "h12" },
      { date_time: "2026-12-22T21:45", slot_hash: "late" },
      { date_time: "2026-12-22T12:00", slot_hash: "h12" },
    ],
  }, TZ);
  const now = Date.parse("2026-12-22T15:30:00Z"); // 10:30 local
  const kept = filterSlots(slots, { date: "2026-12-22", tz: TZ, now, settings: { lead_minutes: 60, service_hours: { "2": ["11:00", "22:00"] } } });
  assertEquals(kept.map((s) => [s.time, s.token]), [["12:00", "h12"]]);
  assertEquals(maxParty({ max_party: 8 }), 8);
  assertEquals(maxParty({}), 10);
});

Deno.test("paths: documented defaults in SANDBOX, explicit paths required in PRODUCTION, 404 hint", () => {
  assertEquals(otPath(c("SANDBOX", {}), "lock_path"), "/booking/v1/123/slot_locks");
  assertThrows(() => otPath(c("PRODUCTION", {}), "lock_path"), Error, "partner docs");
  assertEquals(otPath(c("PRODUCTION", { use_default_paths: true }), "sync_path"), "/sync/v2/reservations");
  assertEquals(otPath(c("PRODUCTION", { book_path: "/v2/{rid}/book" }), "book_path"), "/v2/123/book");
  assertThrows(() => otPath(c("SANDBOX", { book_path: "https://x/y" }), "book_path"));
  assert(otCallError(c("SANDBOX", {}), "availability_path", 404, { message: "nope" }).includes("default path"));
  assertEquals(otHost(c("PRODUCTION", { api_host: "https://platform.otqa.com" })), "https://platform.opentable.com");
});

Deno.test("a lost booking is recognised by time, party and guest", () => {
  const n = normalizeReservation({
    reservation_id: "R-7",
    state: "Booked",
    party_size: 4,
    date_time_utc: "2026-12-23T00:00:00Z",
    guest: { first_name: "Rachel", last_name: "Moore", phone: { number: "+1 (313) 555-0101" } },
  }, TZ)!;
  const r = { start_at: "2026-12-23T00:00:00+00:00", party_size: 4, phone_10d: "3135550101", first_name: "Rachel", last_name: "Moore" };
  assert(matchesReservation(n, r));
  assert(!matchesReservation(n, { ...r, party_size: 2 }));
  assert(!matchesReservation(n, { ...r, start_at: "2026-12-23T00:30:00Z" }));
});

Deno.test("rate limiter: per key, sliding over the window", () => {
  let t = 0;
  const l = new RateLimiter(() => t);
  const lim = { limit: 3, windowMs: 60_000 };
  assert(l.hit("ip:1", lim).ok && l.hit("ip:1", lim).ok && l.hit("ip:1", lim).ok);
  const blocked = l.hit("ip:1", lim);
  assertEquals(blocked.ok, false);
  assert(blocked.retryAfterSeconds >= 1);
  assert(l.hit("ip:2", lim).ok, "other callers are not affected");
  t = 60_000 + 30_000; // half the previous window still counts (1.5 of 3)
  assert(l.hit("ip:1", lim).ok);
  t = 200_000;
  assert(l.hit("ip:1", lim).ok && l.hit("ip:1", lim).ok && l.hit("ip:1", lim).ok);
});

Deno.test("F8: partner_reference (our reservation id) is carried by normalizeReservation and wins the match", () => {
  const OURS = "AAAAAAAA-AAAA-4AAA-8AAA-AAAAAAAAAAAA";
  const n = normalizeReservation({
    reservation_id: "ot-1",
    partner_reference: OURS,
    state: "Booked",
    party_size: 4,
    date_time_utc: "2027-01-05T17:00:00Z",
    guest: { first_name: "Someone", last_name: "Else" },
  }, "America/Detroit")!;
  assertEquals(n.partner_reference, OURS.toLowerCase());
  assertEquals(n.partnerReference, OURS.toLowerCase());
  // camelCase from the API, and a reference that is not one of our ids is ignored
  assertEquals(normalizeReservation({ id: "x", partnerReference: OURS, date_time_utc: "2027-01-05T17:00:00Z" }, "UTC")!.partner_reference, OURS.toLowerCase());
  assertEquals(
    normalizeReservation({ id: "x", partner_reference: "other-partner-77", date_time_utc: "2027-01-05T17:00:00Z" }, "UTC")!.partner_reference,
    undefined,
  );
  // our id matches even though the name differs; another reservation id never matches, even with the same guest
  const r = { id: OURS.toLowerCase(), start_at: "2027-01-05T17:00:00Z", party_size: 4, first_name: "Rachel", last_name: "Moore" };
  assertEquals(matchesReservation(n, r), true);
  assertEquals(matchesReservation(n, { ...r, id: "bbbbbbbb-bbbb-4bbb-8bbb-bbbbbbbbbbbb", first_name: "Someone", last_name: "Else" }), false);
});
