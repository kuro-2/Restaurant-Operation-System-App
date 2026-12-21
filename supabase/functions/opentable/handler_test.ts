// deno test supabase/functions/opentable/ — availability limits, booking safety, floor states.
import { assert, assertEquals } from "jsr:@std/assert@1";
import { creds, installFetch, INTERNAL_TOKEN, internalOk, jsonRes, on, post, type Route, rpcRoute } from "../_shared/test_utils.ts";
import { handler, limiter } from "./handler.ts";

const B = "b0000000-0000-4000-8000-000000000003", S = "e0000000-0000-4000-8000-000000000006";
const RID = "aaaaaaaa-aaaa-4aaa-8aaa-aaaaaaaaaaaa";
const SETTINGS = { rid: "123", lead_minutes: 60, max_party: 8, service_hours: { "0": ["11:00", "22:00"], "1": ["11:00", "22:00"], "2": ["11:00", "22:00"], "3": ["11:00", "22:00"], "4": ["11:00", "22:00"], "5": ["11:00", "22:00"], "6": ["11:00", "22:00"] } };
const START = "2027-01-05T17:00:00.000Z"; // 12:00 Detroit

const otLogin: Route = (c) => /oauth\/token/.test(c.url) ? jsonRes(200, { access_token: "ot", expires_in: 3600 }) : undefined;

function base(row: Record<string, unknown>, results: any[], extra: Route[] = []): Route[] {
  return [
    internalOk,
    otLogin,
    ...extra,
    rpcRoute("integration_credentials", () => creds("OPENTABLE", SETTINGS)),
    on("GET", /\/rest\/v1\/reservations\?/, () =>
      jsonRes(200, [{ id: RID, status: "REQUESTED", party_size: 4, start_at: START, first_name: "Rachel", last_name: "Moore", phone_10d: "3135550101", ...row }])),
    rpcRoute("opentable_booking_result", (a) => {
      results.push(a);
      return { status: a.p_ok ? "CONFIRMED" : "FAILED" };
    }),
    rpcRoute("integration_report", (a) => {
      results.push({ report: a });
      return null;
    }),
  ];
}
const write = (action: string) => post("https://fn.test/opentable", { action, reservation_id: RID, brand_id: B, store_id: S }, { "x-internal-token": INTERNAL_TOKEN });
const DAY = new Date(Date.now() + 30 * 86400_000).toISOString().slice(0, 10); // always in the future
const avail = (party = 2, ip = "1.2.3.4") =>
  post("https://fn.test/opentable", { action: "availability", brand_id: B, store_id: S, date: DAY, party_size: party }, { "x-forwarded-for": ip });

Deno.test("availability: searches from opening time, enforces max party, rate-limits per IP", async () => {
  limiter.reset();
  const f = installFetch([
    otLogin,
    rpcRoute("integration_credentials", () => creds("OPENTABLE", SETTINGS)),
    on("GET", /\/availability\?/, (c) => {
      const start = new URL(c.url).searchParams.get("start_date_time")!;
      return jsonRes(200, { times: [{ date_time: start, slot_hash: `h-${start.slice(11)}` }] });
    }),
  ]);
  try {
    const r = await (await handler(avail())).json();
    assertEquals(r.slots[0].time, "11:00");
    assertEquals(r.slots[0].token, "h-11:00");
    const big = await (await handler(avail(9))).json();
    assertEquals([big.slots.length, big.max_party], [0, 8]);
    assert(String(big.message).includes("1 to 8 guests"));
    const before = f.count(/\/availability\?/);
    for (let i = 0; i < 40; i++) await handler(avail(2, "9.9.9.9"));
    const limited = await handler(avail(2, "9.9.9.9"));
    assertEquals((await limited.json()).rate_limited, true);
    assert(Number(limited.headers.get("retry-after")) >= 1);
    assert(f.count(/\/availability\?/) - before <= 30 * 7, "OpenTable is not called once the caller is limited");
    assertEquals((await (await handler(avail(2, "5.5.5.5"))).json()).rate_limited, undefined);
  } finally {
    f.restore();
    limiter.reset();
  }
});

Deno.test("book: the slot token from availability goes into the slot lock; one reservation POST", async () => {
  const results: any[] = [];
  const f = installFetch(base({}, results, [
    on("GET", /\/availability\?/, () => jsonRes(200, { times: [{ date_time: "2027-01-05T12:00", slot_hash: "HASH-12" }] })),
    on("POST", /\/slot_locks$/, () => jsonRes(201, { reservation_token: "LOCK-1", expires_at: "2027-01-05T16:10:00Z" })),
    on("POST", /\/reservations$/, () => jsonRes(201, { reservation_id: "R-1", confirmation_number: "5413" })),
  ]));
  try {
    const r = await (await handler(write("book"))).json();
    assertEquals(r.ok, true);
    const lock = f.calls.find((c) => /slot_locks$/.test(c.url))!;
    assertEquals((lock.body as any).slot_hash, "HASH-12");
    const book = f.calls.find((c) => /reservations$/.test(c.url) && c.method === "POST")!;
    assertEquals((book.body as any).reservation_token, "LOCK-1");
    assertEquals(results[0].p_ot_reservation_id, "R-1");
    assertEquals(results[0].p_confirmation, "5413");
  } finally {
    f.restore();
  }
});

Deno.test("book: a reservation already cancelled by the guest is not booked", async () => {
  const results: any[] = [];
  const f = installFetch(base({ status: "CANCELLED" }, results));
  try {
    const r = await (await handler(write("book"))).json();
    assert(String(r.skipped).includes("cancelled"));
    assertEquals(f.count(/opentable|otqa/), 0);
  } finally {
    f.restore();
  }
});

Deno.test("book: slot taken (409) ⇒ FAILED with a friendly reason", async () => {
  const results: any[] = [];
  const f = installFetch(base({}, results, [
    on("GET", /\/availability\?/, () => jsonRes(200, { times: [{ date_time: "2027-01-05T12:00", slot_hash: "H" }] })),
    on("POST", /\/slot_locks$/, () => jsonRes(409, { message: "taken" })),
  ]));
  try {
    await handler(write("book"));
    assertEquals(results[0].p_ok, false);
    assertEquals(results[0].p_error, "That time was just taken. Please pick another.");
  } finally {
    f.restore();
  }
});

Deno.test("book: reservation POST answers 500 ⇒ not re-posted; found via sync ⇒ confirmed", async () => {
  const results: any[] = [];
  const f = installFetch(base({}, results, [
    on("GET", /\/availability\?/, () => jsonRes(200, { times: [{ date_time: "2027-01-05T12:00", slot_hash: "H" }] })),
    on("POST", /\/slot_locks$/, () => jsonRes(201, { reservation_token: "LOCK-1" })),
    on("POST", /\/reservations$/, () => jsonRes(500, {})),
    on("GET", /\/sync\/v2\/reservations/, () =>
      jsonRes(200, {
        items: [{ reservation_id: "R-9", confirmation_number: "77", state: "Booked", party_size: 4, date_time_utc: START, guest: { first_name: "Rachel", last_name: "Moore", phone: "3135550101" } }],
      })),
  ]));
  try {
    const r = await (await handler(write("book"))).json();
    assertEquals(r.ok, true);
    assertEquals(f.count(/\/reservations$/, "POST"), 1);
    assertEquals(results[0].p_ok, true);
    assertEquals(results[0].p_ot_reservation_id, "R-9");
  } finally {
    f.restore();
  }
});

Deno.test("book: reservation POST answers 500 and nothing on OpenTable ⇒ FAILED (deposit can be refunded)", async () => {
  const results: any[] = [];
  const f = installFetch(base({}, results, [
    on("GET", /\/availability\?/, () => jsonRes(200, { times: [{ date_time: "2027-01-05T12:00", slot_hash: "H" }] })),
    on("POST", /\/slot_locks$/, () => jsonRes(201, { reservation_token: "LOCK-1" })),
    on("POST", /\/reservations$/, () => jsonRes(500, {})),
    on("GET", /\/sync\/v2\/reservations/, () => jsonRes(200, { items: [] })),
  ]));
  try {
    await handler(write("book"));
    assertEquals(f.count(/\/reservations$/, "POST"), 1);
    assertEquals(results[0].p_ok, false);
    assert(String(results[0].p_error).includes("not on OpenTable"));
  } finally {
    f.restore();
  }
});

Deno.test("update: floor states are not written to OpenTable and do not touch connection health", async () => {
  const results: any[] = [];
  const f = installFetch(base({ status: "SEATED", ot_confirmation_number: "5413", ot_reservation_id: "R-1" }, results));
  try {
    const r = await (await handler(write("update"))).json();
    assertEquals(r.ok, true);
    assertEquals(f.count(/otqa|opentable\.com/), 0);
    assertEquals(results.length, 0);
  } finally {
    f.restore();
  }
});

Deno.test("cancel: DELETE on OpenTable; already gone counts as done", async () => {
  const results: any[] = [];
  const f = installFetch(base({ status: "CANCELLED", ot_confirmation_number: "5413" }, results, [
    on("DELETE", /\/reservations\/5413$/, () => jsonRes(404, {})),
  ]));
  try {
    const r = await (await handler(write("cancel"))).json();
    assertEquals(r.ok, true);
    assertEquals(results[0].report.p_ok, true);
  } finally {
    f.restore();
  }
});
