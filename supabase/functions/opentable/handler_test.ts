// deno test supabase/functions/opentable/ — availability limits, booking safety, floor states.
import { assert, assertEquals } from "jsr:@std/assert@1";
import { creds, installFetch, INTERNAL_TOKEN, internalOk, jsonRes, on, post, type Route, rpcRoute } from "../_shared/test_utils.ts";
import { bookingTokens, handler, limiter } from "./handler.ts";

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

// ---- C2: covered bookings lock before payment, book with the held token afterwards ----------------------
const writeWith = (action: string, extra: Record<string, unknown>) =>
  post("https://fn.test/opentable", { action, reservation_id: RID, brand_id: B, store_id: S, ...extra }, { "x-internal-token": INTERNAL_TOKEN });
const lockRoute = (seen: any[]): Route =>
  rpcRoute("opentable_lock_result", (a) => {
    seen.push(a);
    return { id: RID, status: "PENDING_PAYMENT" };
  });

Deno.test("lock (C2): the app's slot token goes to OpenTable; opentable_lock_result gets token + expiry", async () => {
  const results: any[] = [];
  const locks: any[] = [];
  const f = installFetch(base({ status: "PENDING_PAYMENT" }, results, [
    lockRoute(locks),
    on("POST", /\/slot_locks$/, () => jsonRes(201, { reservation_token: "LOCK-7", expires_at: "2027-01-05T16:10:00Z" })),
  ]));
  try {
    const r = await (await handler(writeWith("lock", { slot_token: "SLOT-HASH" }))).json();
    assertEquals([r.ok, r.reservation_token], [true, "LOCK-7"]);
    assertEquals(f.count(/\/availability\?/), 0, "the given slot token is used, no second availability read");
    assertEquals((f.calls.find((c) => /slot_locks$/.test(c.url))!.body as any).slot_hash, "SLOT-HASH");
    assertEquals(locks, [{ p_reservation_id: RID, p_ok: true, p_token: "LOCK-7", p_expires_at: "2027-01-05T16:10:00Z", p_error: null }]);
    assertEquals(f.count(/\/reservations$/, "POST"), 0, "a lock never books");
  } finally {
    f.restore();
  }
});

Deno.test("lock (C2): slot taken ⇒ opentable_lock_result(ok=false) with a friendly reason; cancelled ⇒ skipped", async () => {
  const results: any[] = [];
  const locks: any[] = [];
  const f = installFetch(base({ status: "PENDING_PAYMENT" }, results, [lockRoute(locks), on("POST", /\/slot_locks$/, () => jsonRes(409, {}))]));
  try {
    const r = await (await handler(writeWith("lock", { slot_token: "S" }))).json();
    assertEquals(r.ok, false);
    assertEquals([locks[0].p_ok, locks[0].p_token, locks[0].p_error], [false, null, "That time was just taken. Please pick another."]);
  } finally {
    f.restore();
  }
  const locks2: any[] = [];
  const g = installFetch(base({ status: "CANCELLED" }, [], [lockRoute(locks2)]));
  try {
    const r = await (await handler(writeWith("lock", { slot_token: "S" }))).json();
    assert(String(r.skipped).includes("cancelled"));
    assertEquals([locks2.length, g.count(/slot_locks/)], [0, 0]);
  } finally {
    g.restore();
  }
});

Deno.test("book (C2): the held lock token (reservations.ot_slot_token) is sent; no second lock", async () => {
  const results: any[] = [];
  const f = installFetch(base({ ot_slot_token: "LOCK-7", ot_locked_at: "2027-01-05T15:55:00Z", ot_avail_token: "SLOT-HASH" }, results, [
    on("POST", /\/reservations$/, () => jsonRes(201, { reservation_id: "R-7", confirmation_number: "700" })),
  ]));
  try {
    const r = await (await handler(write("book"))).json();
    assertEquals(r.ok, true);
    assertEquals(f.count(/slot_locks/), 0);
    assertEquals((f.calls.find((c) => /reservations$/.test(c.url) && c.method === "POST")!.body as any).reservation_token, "LOCK-7");
    assertEquals([results[0].p_ok, results[0].p_ot_reservation_id], [true, "R-7"]);
  } finally {
    f.restore();
  }
});

Deno.test("book (C2): held lock expired (410) ⇒ one fresh lock with the slot token, one more POST", async () => {
  const results: any[] = [];
  let posts = 0;
  const f = installFetch(base({ ot_slot_token: "OLD", ot_locked_at: "2027-01-05T15:55:00Z" }, results, [
    on("POST", /\/slot_locks$/, () => jsonRes(201, { reservation_token: "LOCK-NEW" })),
    on("POST", /\/reservations$/, (c) => {
      posts++;
      return (c.body as any).reservation_token === "OLD" ? jsonRes(410, { message: "lock expired" }) : jsonRes(201, { reservation_id: "R-8", confirmation_number: "800" });
    }),
  ]));
  try {
    const r = await (await handler(writeWith("book", { slot_token: "SLOT-HASH" }))).json();
    assertEquals(r.ok, true);
    assertEquals(posts, 2);
    assertEquals((f.calls.find((c) => /slot_locks$/.test(c.url))!.body as any).slot_hash, "SLOT-HASH");
    assertEquals(results[0].p_ot_reservation_id, "R-8");
  } finally {
    f.restore();
  }
});

Deno.test("book (C2): only REQUESTED is booked (a PENDING_PAYMENT hold waits for the payment)", async () => {
  const f = installFetch(base({ status: "PENDING_PAYMENT", ot_slot_token: "LOCK-7" }, []));
  try {
    const r = await (await handler(write("book"))).json();
    assert(String(r.skipped).includes("pending_payment"));
    assertEquals(f.count(/\/reservations$/, "POST"), 0);
  } finally {
    f.restore();
  }
});

Deno.test("book (C2): tokens — unlocked ot_slot_token is the availability slot token, an expired lock is not sent", () => {
  assertEquals(bookingTokens({ ot_slot_token: "AV" }, {}), { held: "", slot: "AV" });
  assertEquals(bookingTokens({ ot_slot_token: "LK", ot_avail_token: "AV", ot_locked_at: "2027-01-01T00:00:00Z" }, {}), { held: "LK", slot: "AV" });
  assertEquals(
    bookingTokens({ ot_slot_token: "LK", ot_avail_token: "AV", ot_locked_at: "2020-01-01T00:00:00Z", ot_lock_expires_at: "2020-01-01T00:10:00Z" }, {}),
    { held: "", slot: "AV" },
  );
  assertEquals(bookingTokens({ ot_slot_token: "LK", ot_locked_at: "x" }, { reservation_token: "BODY-LK", slot_token: "BODY-AV" }), {
    held: "BODY-LK",
    slot: "BODY-AV",
  });
});

Deno.test("book (C2): no cover, not locked ⇒ the stored slot token goes into one fresh lock (never sent as a reservation token)", async () => {
  const results: any[] = [];
  const f = installFetch(base({ ot_slot_token: "AV-9" }, results, [
    on("POST", /\/slot_locks$/, () => jsonRes(201, { reservation_token: "LOCK-9" })),
    on("POST", /\/reservations$/, () => jsonRes(201, { reservation_id: "R-9", confirmation_number: "900" })),
  ]));
  try {
    const r = await (await handler(write("book"))).json();
    assertEquals(r.ok, true);
    assertEquals((f.calls.find((c) => /slot_locks$/.test(c.url))!.body as any).slot_hash, "AV-9");
    assertEquals((f.calls.find((c) => /reservations$/.test(c.url) && c.method === "POST")!.body as any).reservation_token, "LOCK-9");
    assertEquals(f.count(/\/availability\?/), 0);
  } finally {
    f.restore();
  }
});

Deno.test("availability: a made-up left-most X-Forwarded-For hop gets no fresh bucket (the gateway's last hop counts)", async () => {
  limiter.reset();
  const f = installFetch([
    otLogin,
    rpcRoute("integration_credentials", () => creds("OPENTABLE", SETTINGS)),
    on("GET", /\/availability\?/, () => jsonRes(200, { times: [] })),
  ]);
  try {
    let limited = 0;
    for (let i = 0; i < 40; i++) {
      // a scraper rotating the first hop; the platform appends its real address last
      const r = await (await handler(avail(2, `10.0.${i}.1, 203.0.113.7`))).json();
      if (r.rate_limited) limited++;
    }
    assert(limited >= 10, `the spoofed hop must not reset the limit (limited ${limited} of 40)`);
    // another real caller is unaffected
    assertEquals((await (await handler(avail(2, "10.9.9.9, 198.51.100.4"))).json()).rate_limited, undefined);
  } finally {
    f.restore();
    limiter.reset();
  }
});

const staffWrite = (staff: boolean) =>
  post("https://fn.test/opentable", { action: "book", reservation_id: RID, brand_id: B, store_id: S, staff_booking: staff }, { "x-internal-token": INTERNAL_TOKEN });

Deno.test("book (F6): a staff walk-in SEATED / phone booking CONFIRMED is sent with staff_booking=true; not without it", async () => {
  for (const status of ["SEATED", "CONFIRMED"]) {
    const results: any[] = [];
    // a walk-in at 12:07: not one of OpenTable's slots, so the lock is taken for the booking's own time
    const f = installFetch(base({ status, start_at: "2027-01-05T17:07:00.000Z" }, results, [
      on("GET", /\/availability\?/, () => jsonRes(200, { times: [] })),
      on("POST", /\/slot_locks$/, () => jsonRes(201, { reservation_token: "LOCK-W" })),
      on("POST", /\/reservations$/, () => jsonRes(201, { reservation_id: "R-W", confirmation_number: "88" })),
    ]));
    try {
      const r = await (await handler(staffWrite(true))).json();
      assertEquals(r.ok, true, status);
      const lock = f.calls.find((c) => /slot_locks$/.test(c.url))!.body as any;
      assertEquals(lock.date_time, "2027-01-05T12:07");
      assertEquals(lock.slot_hash, undefined);
      assertEquals(f.count(/\/reservations$/, "POST"), 1);
      assertEquals(results[0].p_ok, true);
      assertEquals(results[0].p_raw.staff_booking, true);
    } finally {
      f.restore();
    }
    const g = installFetch(base({ status }, []));
    try {
      const r = await (await handler(staffWrite(false))).json();
      assert(String(r.skipped).includes(status.toLowerCase()));
      assertEquals(g.count(/opentable|otqa/), 0);
    } finally {
      g.restore();
    }
  }
});

Deno.test("book (F6): staff_booking does not open other states (COMPLETED, CANCELLED, PENDING_PAYMENT stay skipped)", async () => {
  for (const status of ["COMPLETED", "CANCELLED", "PENDING_PAYMENT", "NO_SHOW"]) {
    const f = installFetch(base({ status }, []));
    try {
      const r = await (await handler(staffWrite(true))).json();
      assert(String(r.skipped).includes(status.toLowerCase()), status);
      assertEquals(f.count(/opentable|otqa/), 0);
    } finally {
      f.restore();
    }
  }
});

Deno.test("book (F6): OpenTable refusing a staff booking is reported with p_raw.staff_booking so the seated table stays", async () => {
  const results: any[] = [];
  const f = installFetch(base({ status: "SEATED" }, results, [
    on("GET", /\/availability\?/, () => jsonRes(200, { times: [] })),
    on("POST", /\/slot_locks$/, () => jsonRes(422, { message: "outside shift" })),
  ]));
  try {
    const r = await (await handler(staffWrite(true))).json();
    assertEquals(r.ok, false);
    assertEquals(results[0].p_ok, false);
    assertEquals(results[0].p_raw, { staff_booking: true });
  } finally {
    f.restore();
  }
});

Deno.test("book (F8): partner_reference = our reservation id is sent; a lost answer is found by it, not by name", async () => {
  const results: any[] = [];
  const f = installFetch(base({}, results, [
    on("GET", /\/availability\?/, () => jsonRes(200, { times: [{ date_time: "2027-01-05T12:00", slot_hash: "H" }] })),
    on("POST", /\/slot_locks$/, () => jsonRes(201, { reservation_token: "LOCK-1" })),
    on("POST", /\/reservations$/, () => jsonRes(504, {})),
    on("GET", /\/sync\/v2\/reservations/, () =>
      jsonRes(200, {
        items: [
          // same time, party and guest but someone else's booking (no / another reference): not ours
          { reservation_id: "R-OTHER", partner_reference: "bbbbbbbb-bbbb-4bbb-8bbb-bbbbbbbbbbbb", state: "Booked", party_size: 4, date_time_utc: START, guest: { first_name: "Rachel", last_name: "Moore", phone: "3135550101" } },
          // ours, the guest name typed differently on OpenTable's side
          { reservation_id: "R-MINE", confirmation_number: "4242", partner_reference: RID, state: "Booked", party_size: 4, date_time_utc: START, guest: { first_name: "R", last_name: "M" } },
        ],
      })),
  ]));
  try {
    const r = await (await handler(write("book"))).json();
    assertEquals(r.ok, true);
    const sent = f.calls.find((c) => /reservations$/.test(c.url) && c.method === "POST")!.body as any;
    assertEquals(sent.partner_reference, RID);
    assertEquals(f.count(/\/reservations$/, "POST"), 1);
    assertEquals(results[0].p_ot_reservation_id, "R-MINE");
  } finally {
    f.restore();
  }
});
