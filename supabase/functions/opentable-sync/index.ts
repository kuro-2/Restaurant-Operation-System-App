// opentable-sync: every 2–4 minutes (the restaurant picks), pull what changed on OpenTable since the last
// run (new bookings from opentable.com or the phone, cancellations, arrivals, seatings, no-shows) and
// apply it to the app (opentable_ingest). Pages through the Sync API until it is caught up.
// Called by the database's minute job with x-internal-token. Body: { brand_id, store_id, since }
import { credentials, cors, isInternal, json, report, rpc, str } from "../_shared/platform.ts";
import { normalizeReservation, otFetch, otPath, otRid } from "../_shared/opentable.ts";

Deno.serve(async (req) => {
  if (req.method === "OPTIONS") return new Response(null, { headers: cors });
  if (req.method !== "POST") return json(405, { error: "POST only" });
  if (!(await isInternal(req))) return json(401, { error: "Not allowed" });
  const { brand_id, store_id, since } = await req.json().catch(() => ({}));
  if (!brand_id || !store_id) return json(400, { error: "brand_id and store_id are required" });

  try {
    const c = await credentials(brand_id, store_id, "OPENTABLE");
    const tz = c.store?.timezone ?? "America/Detroit";
    // overlap by two minutes so nothing that changed during the last run is missed (ingest is idempotent)
    const from = since ? new Date(new Date(since).getTime() - 120_000) : new Date(Date.now() - 24 * 3600_000);
    const records: Record<string, unknown>[] = [];
    let newest = from.toISOString();
    let path: string | null = `${otPath(c, "sync_path", "/sync/v2/reservations")}?${new URLSearchParams({
      rid: otRid(c),
      updated_after: from.toISOString().replace(/\.\d{3}Z$/, "Z"),
      limit: "200",
    })}`;
    for (let page = 0; path && page < 25; page++) {
      const r = await otFetch(c, path);
      if (r.status !== 200) throw new Error(`OpenTable answered ${r.status}`);
      const b = r.body as Record<string, unknown>;
      const items = (Array.isArray(b) ? b : (b.items ?? b.reservations ?? b.data ?? [])) as Record<string, unknown>[];
      for (const x of items) {
        const n = normalizeReservation(x, tz);
        if (!n) continue;
        records.push(n);
        if (n.updatedAt && String(n.updatedAt) > newest) newest = new Date(String(n.updatedAt)).toISOString();
      }
      const next = str(b.nextPageUrl) || str(b.next_page_url) || str((b.links as Record<string, unknown>)?.next);
      path = next ? next.replace(/^https?:\/\/[^/]+/, "") : null;
    }
    const out = await rpc("opentable_ingest", { p_store_id: store_id, p_records: records, p_cursor: newest });
    return json(200, out);
  } catch (e) {
    const msg = e instanceof Error ? e.message : String(e);
    await report(brand_id, store_id, "OPENTABLE", "SYNC", false, `Sync failed: ${msg}`);
    return json(200, { ok: false, error: msg });
  }
});
