// deno test supabase/functions/_shared/integrations_test.ts
import { assert, assertEquals, assertThrows } from "jsr:@std/assert@1";
import { createRequest, parseCreate, parseStatus, statusPath } from "./checkout_contract.ts";
import { localToUtc, normalizeReservation, normalizeSlots, utcToLocal } from "./opentable.ts";

const session = {
  session_ref: "cs_0123456789abcdef0123456789abcdef",
  amount_cents: 4028,
  purpose: "ORDER" as const,
  order_id: "o1",
  reservation_id: null,
  expires_at: "2026-12-18T15:00:00Z",
};

Deno.test("checkout: create request carries our reference and the server amount", () => {
  const b = createRequest({ return_url: "https://app.example/#/checkout/done" }, session, "rg-1", { orderNumber: 41 });
  assertEquals(b.amount, 40.28);
  assertEquals(b.amountInCents, 4028);
  assertEquals(b.externalReference, session.session_ref);
  assertEquals(b.restaurantGuid, "rg-1");
  assert(b.returnUrl!.endsWith(`?ref=${session.session_ref}`));
  assert(b.cancelUrl!.includes("cancelled=1"));
  assertEquals(b.description, "Order #41");
});

Deno.test("checkout: page address and id are read from default or configured fields", () => {
  assertEquals(parseCreate({}, { checkoutUrl: "https://pay.toast/x", id: "abc" }), { url: "https://pay.toast/x", id: "abc" });
  assertEquals(parseCreate({ url_field: "data.link", id_field: "data.token" }, { data: { link: "https://p/1", token: "t" } }), {
    url: "https://p/1",
    id: "t",
  });
  assertThrows(() => parseCreate({}, { checkoutUrl: "http://insecure" }));
});

Deno.test("checkout: status verdicts", () => {
  const paid = parseStatus({}, { status: "COMPLETED", amount: 40.28, paymentGuid: "pg", card: { brand: "Visa", last4: "4242" } });
  assertEquals(paid.state, "PAID");
  assertEquals(paid.amount_cents, 4028);
  assertEquals(paid.payment_id, "pg");
  assertEquals(paid.card?.label, "Visa ···· 4242");
  assertEquals(parseStatus({}, { status: "declined" }).state, "FAILED");
  assertEquals(parseStatus({}, { status: "OPEN" }).state, "PENDING");
  assertEquals(parseStatus({ paid_values: "SETTLED", amount_in_cents: true }, { state: "settled", amount: 4028 }).amount_cents, 4028);
  assertEquals(parseStatus({ paid_values: "SETTLED" }, { state: "settled" }).state, "PAID");
});

Deno.test("checkout: status path", () => {
  assertEquals(statusPath({}, "abc", "cs_1"), "/checkout/v1/sessions/abc");
  assertEquals(statusPath({ status_path: "/x/{ref}" }, "", "cs_1"), "/x/cs_1");
});

Deno.test("opentable: local/UTC conversion across DST", () => {
  assertEquals(localToUtc("2026-12-20T19:00", "America/Detroit"), "2026-12-21T00:00:00.000Z");
  assertEquals(localToUtc("2026-07-04T19:00", "America/Detroit"), "2026-07-04T23:00:00.000Z");
  assertEquals(localToUtc("2026-07-04T19:00:00Z", "America/Detroit"), "2026-07-04T19:00:00.000Z");
  assertEquals(utcToLocal("2026-12-21T00:00:00Z", "America/Detroit"), "2026-12-20T19:00");
});

Deno.test("opentable: reservation records are normalized for ingest", () => {
  const n = normalizeReservation({
    reservation_id: "ot-9",
    confirmation_number: "541308",
    state: "Seated",
    party_size: 4,
    scheduled_time: "2026-12-20T19:00",
    updated_at: "2026-12-20T23:58:00Z",
    table_numbers: ["12", "13"],
    guest: { first_name: "Rachel", last_name: "M", email: "r@example.com", phone: { number: "3135550101" } },
  }, "America/Detroit")!;
  assertEquals(n.id, "ot-9");
  assertEquals(n.state, "Seated");
  assertEquals(n.partySize, 4);
  assertEquals(n.dateTime, "2026-12-21T00:00:00.000Z");
  assertEquals(n.tableLabel, "12+13");
  assertEquals((n.guest as Record<string, unknown>).phone, "3135550101");
  assert(Number(n.version) > 0);
  assertEquals(normalizeReservation({ id: "x" }, "UTC"), null);
  assertEquals(normalizeReservation({ id: "x", state: "canceled", date_time_utc: "2026-01-01T01:00:00Z" }, "UTC")!.state, "Cancelled");
});

Deno.test("opentable: availability slots", () => {
  const s = normalizeSlots({ times: ["2026-12-20T19:00", { date_time: "2026-12-20T17:30", slot_hash: "h1" }] }, "America/Detroit");
  assertEquals(s.map((x) => x.label), ["5:30 PM", "7:00 PM"]);
  assertEquals(s[0].token, "h1");
  assertEquals(s[1].start_at, "2026-12-21T00:00:00.000Z");
});
