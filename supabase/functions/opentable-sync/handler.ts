// opentable-sync: every 2–4 minutes (the restaurant picks), pull what changed on OpenTable since the last
// run (new bookings from opentable.com or the phone, cancellations, arrivals, seatings, no-shows) and
// apply it to the app (opentable_ingest). Pages through the Sync API until it is caught up.
//   • the cursor is compared as instants, never as strings, and only moves forward;
//   • a record whose OpenTable state we do not recognise is NOT applied (it would otherwise default to
//     "confirmed" and could reopen a cancelled booking); the run report lists those states;
//   • each record carries partner_reference (our reservation id, sent when we booked it), which ot_upsert
//     matches first: a booking we marked FAILED or CANCELLED is attached and cancelled on OpenTable, not re-created.
// Called by the database's minute job with x-internal-token. Body: { brand_id, store_id, since }
import { advanceCursor, normalizeReservation, otCallError, otFetch, otPath, otRid, toEpochMs } from "../_shared/opentable.ts";
import { cors, credentials, errText, isInternal, json, report, rpc, str } from "../_shared/platform.ts";

export type SyncPage = { items: Record<string, unknown>[]; next: string | null };

/** One Sync API page → its records and the next page's path (same host only). */
export function readPage(body: unknown): SyncPage {
  const b = (body ?? {}) as Record<string, unknown>;
  const items = (Array.isArray(body) ? body : (b.items ?? b.reservations ?? b.data ?? [])) as Record<string, unknown>[];
  const next = str(b.nextPageUrl) || str(b.next_page_url) || str((b.links as Record<string, unknown>)?.next);
  return { items: Array.isArray(items) ? items : [], next: next ? next.replace(/^https?:\/\/[^/]+/, "") : null };
}

/** Where to start: two minutes before the last cursor (ingest is idempotent), or 24 h back on first run. */
export function syncFrom(since: unknown, now = Date.now()): Date {
  const ms = toEpochMs(since);
  return Number.isFinite(ms) ? new Date(Math.min(ms, now) - 120_000) : new Date(now - 24 * 3600_000);
}

export async function handler(req: Request): Promise<Response> {
  if (req.method === "OPTIONS") return new Response(null, { headers: cors });
  if (req.method !== "POST") return json(405, { error: "POST only" });
  if (!(await isInternal(req))) return json(401, { error: "Not allowed" });
  const { brand_id, store_id, since } = await req.json().catch(() => ({}));
  if (!brand_id || !store_id) return json(400, { error: "brand_id and store_id are required" });

  try {
    const c = await credentials(brand_id, store_id, "OPENTABLE");
    const tz = c.store?.timezone ?? "America/Detroit";
    const from = syncFrom(since);
    const records: Record<string, unknown>[] = [];
    const unknownStates = new Set<string>();
    let cursor = from.toISOString();
    let path: string | null = `${otPath(c, "sync_path")}?${new URLSearchParams({
      rid: otRid(c),
      updated_after: from.toISOString().replace(/\.\d{3}Z$/, "Z"),
      limit: "200",
    })}`;
    for (let page = 0; path && page < 25; page++) {
      const r = await otFetch(c, path);
      if (r.status !== 200) throw new Error(otCallError(c, "sync_path", r.status, r.body));
      const p = readPage(r.body);
      for (const x of p.items) {
        const n = normalizeReservation(x, tz);
        if (!n) continue;
        if (n.updatedAt) cursor = advanceCursor(cursor, n.updatedAt);
        if (n.state === null) {
          unknownStates.add(String(n.stateRaw ?? "?"));
          continue;
        }
        records.push(n);
      }
      path = p.next;
    }
    const out = await rpc("opentable_ingest", { p_store_id: store_id, p_records: records, p_cursor: cursor });
    if (unknownStates.size) {
      await report(brand_id, store_id, "OPENTABLE", "SYNC_NOTE", true,
        `Left ${unknownStates.size === 1 ? "one OpenTable state" : `${unknownStates.size} OpenTable states`} unapplied: ${[...unknownStates].join(", ")}.`,
        { unknown_states: [...unknownStates] });
    }
    return json(200, out);
  } catch (e) {
    const msg = errText(e);
    await report(brand_id, store_id, "OPENTABLE", "SYNC", false, `Sync failed: ${msg}`);
    return json(200, { ok: false, error: msg });
  }
}
