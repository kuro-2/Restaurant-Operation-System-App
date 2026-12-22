// deno test supabase/functions/opentable-sync/ — unknown states skipped, cursor as instants, paging.
import { assertEquals } from "jsr:@std/assert@1";
import { creds, installFetch, INTERNAL_TOKEN, internalOk, jsonRes, on, post, rpcRoute } from "../_shared/test_utils.ts";
import { handler, readPage, syncFrom } from "./handler.ts";

Deno.test("opentable-sync: pages, skips unknown states, advances the cursor by instant", async () => {
  const ingested: any[] = [], reports: any[] = [];
  const f = installFetch([
    internalOk,
    (c) => /oauth\/token/.test(c.url) ? jsonRes(200, { access_token: "ot", expires_in: 3600 }) : undefined,
    rpcRoute("integration_credentials", () => creds("OPENTABLE", { rid: "123" })),
    on("GET", /\/sync\/v2\/reservations\?page=2/, () =>
      jsonRes(200, { items: [{ reservation_id: "R-3", state: "CancelledWeb", party_size: 4, date_time_utc: "2026-12-22T00:00:00Z", updated_at: "2026-12-21 05:00:00" }] })),
    on("GET", /\/sync\/v2\/reservations\?/, () =>
      jsonRes(200, {
        items: [
          { reservation_id: "R-1", state: "Assumed Finished", party_size: 2, date_time_utc: "2026-12-21T00:00:00Z", updated_at: "2026-12-21T02:00:00-05:00" },
          { reservation_id: "R-2", state: "Teleported", party_size: 2, date_time_utc: "2026-12-21T00:00:00Z", updated_at: "2026-12-21T06:00:00Z" },
        ],
        nextPageUrl: "https://platform.otqa.com/sync/v2/reservations?page=2",
      })),
    rpcRoute("opentable_ingest", (a) => {
      ingested.push(a);
      return { created: 1, updated: 1 };
    }),
    rpcRoute("integration_report", (a) => {
      reports.push(a);
      return null;
    }),
  ]);
  try {
    const res = await handler(post("https://fn.test/opentable-sync", { brand_id: "b1", store_id: "s1", since: "2026-12-21T00:00:00Z" }, {
      "x-internal-token": INTERNAL_TOKEN,
    }));
    assertEquals(res.status, 200);
    const recs = ingested[0].p_records;
    assertEquals(recs.map((r: any) => [r.id, r.state]), [["R-1", "Done"], ["R-3", "Cancelled"]]);
    assertEquals(ingested[0].p_cursor, "2026-12-21T07:00:00.000Z"); // 02:00-05:00 = 07:00Z beats 06:00Z and 05:00Z
    assertEquals(reports.find((r) => r.p_kind === "SYNC_NOTE").p_detail.unknown_states, ["Teleported"]);
  } finally {
    f.restore();
  }
});

Deno.test("opentable-sync helpers", () => {
  assertEquals(readPage([{ a: 1 }]).items.length, 1);
  assertEquals(readPage({ items: [], links: { next: "https://x.y/next?p=2" } }).next, "/next?p=2");
  assertEquals(syncFrom("2026-12-21T00:02:00Z", Date.parse("2026-12-22T00:00:00Z")).toISOString(), "2026-12-21T00:00:00.000Z");
  assertEquals(syncFrom(null, Date.parse("2026-12-22T00:00:00Z")).toISOString(), "2026-12-21T00:00:00.000Z");
});

Deno.test("opentable-sync (F8): partner_reference reaches opentable_ingest so ot_upsert can match our own booking", async () => {
  const OURS = "aaaaaaaa-aaaa-4aaa-8aaa-aaaaaaaaaaaa";
  const ingested: any[] = [];
  const f = installFetch([
    internalOk,
    (c) => /oauth\/token/.test(c.url) ? jsonRes(200, { access_token: "ot", expires_in: 3600 }) : undefined,
    rpcRoute("integration_credentials", () => creds("OPENTABLE", { rid: "123" })),
    on("GET", /\/sync\/v2\/reservations\?/, () =>
      jsonRes(200, {
        items: [
          { reservation_id: "R-7", partner_reference: OURS, state: "Booked", party_size: 4, date_time_utc: "2027-01-05T17:00:00Z", updated_at: "2026-12-22T10:00:00Z" },
          { reservation_id: "R-8", state: "Booked", party_size: 2, date_time_utc: "2027-01-05T18:00:00Z", updated_at: "2026-12-22T10:00:00Z" },
        ],
      })),
    rpcRoute("opentable_ingest", (a) => {
      ingested.push(a);
      return { created: 1, updated: 1 };
    }),
    rpcRoute("integration_report", () => null),
  ]);
  try {
    await handler(post("https://fn.test/opentable-sync", { brand_id: "b1", store_id: "s1", since: "2026-12-22T09:00:00Z" }, { "x-internal-token": INTERNAL_TOKEN }));
    const recs = ingested[0].p_records;
    assertEquals(recs[0].partner_reference, OURS);
    assertEquals(recs[0].partnerReference, OURS);
    assertEquals(recs[1].partner_reference, undefined);
  } finally {
    f.restore();
  }
});
