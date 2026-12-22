// Toast webhook ingress.  POST /functions/v1/toast-webhook?brand=<brand_slug>
// Size cap (2 MB, before reading), Base64 HMAC-SHA256 signature, ±5 min drift, then the event is stored
// idempotently (ingest_toast_webhook, unique brand + event guid) and Toast gets a fast 2xx.
// Then, in the background (same code as toast-sync): a menu event re-reads that restaurant's menu
// (toast_ingest_menu); a stock event updates sold-outs only (toast_ingest_stock) — with the rows the event
// carries when it has them, else by reading the whole Stock API inventory. Order events are stored for the
// kitchen's history.
//
// Secret: the brand's TOAST connection secret 'webhook_secret' (Vault, set in Integrations → Toast);
// the TOAST_WEBHOOK_SECRET function secret is used only when the connection has none.
import { env, isUuid, json, maybeCredentials, rpc, selectRows, eq, str } from "../_shared/platform.ts";
import { syncMenu, syncStock } from "../_shared/toast_menu_sync.ts";
import { MAX_PAYLOAD_BYTES, verifyToastWebhook } from "../_shared/toast_signature.ts";

type Obj = Record<string, unknown>;

/** What a Toast event asks us to do. */
export function webhookAction(event: Obj): "menu" | "stock" | "none" {
  const cat = `${str(event.eventCategory) || str(event.category)} ${str(event.eventType)}`.toLowerCase();
  if (/stock|inventory/.test(cat)) return "stock";
  if (/menu/.test(cat)) return "menu";
  return "none";
}

/** restaurantGuid that is not a UUID would make the database cast fail: keep it aside instead. */
export function sanitizeEvent(event: Obj): Obj {
  const g = event.restaurantGuid;
  if (g === undefined || g === null || isUuid(g)) return event;
  const { restaurantGuid: _drop, ...rest } = event;
  return { ...rest, restaurantGuidRaw: String(g).slice(0, 80) };
}

const background = (p: Promise<unknown>) => {
  const rt = (globalThis as { EdgeRuntime?: { waitUntil(p: Promise<unknown>): void } }).EdgeRuntime;
  if (rt?.waitUntil) rt.waitUntil(p.catch((e) => console.error(e)));
  else p.catch((e) => console.error(e));
};

export async function handler(req: Request): Promise<Response> {
  if (req.method !== "POST") return json(405, { error: "POST only" });
  const declared = Number(req.headers.get("content-length") ?? "0");
  if (declared > MAX_PAYLOAD_BYTES) return json(413, { error: "Payload exceeds 2MB limit" });

  const slug = new URL(req.url).searchParams.get("brand");
  if (!slug || !/^[a-z0-9-]{2,40}$/.test(slug)) return json(400, { error: "Add ?brand=<brand slug> to the webhook address." });

  let brand: { id?: string } | null = null;
  try {
    brand = await rpc<{ id?: string }>("brand_by_slug", { p_slug: slug });
  } catch (e) {
    console.error(e);
    return json(500, { error: "lookup failed" });
  }
  if (!brand?.id) return json(404, { error: "Unknown brand" });

  const conn = await maybeCredentials(brand.id, null, "TOAST");
  const secret = conn?.secrets.webhook_secret || env("TOAST_WEBHOOK_SECRET");
  if (!secret) return json(503, { error: "Webhook secret not set" });

  const body = new Uint8Array(await req.arrayBuffer());
  const verdict = await verifyToastWebhook({
    secret,
    body,
    signatureHeader: req.headers.get("toast-signature"),
    timestampHeader: req.headers.get("toast-timestamp"),
  });
  if (!verdict.ok) return json(verdict.status, { error: verdict.reason });

  let event: Obj;
  try {
    event = JSON.parse(new TextDecoder().decode(body));
  } catch {
    return json(400, { error: "Body is not JSON" });
  }
  if (!event || typeof event !== "object" || Array.isArray(event)) return json(400, { error: "Body is not an event" });
  const clean = sanitizeEvent(event);

  let result: Obj;
  try {
    result = await rpc<Obj>("ingest_toast_webhook", {
      p_brand_id: brand.id,
      p_event: clean,
      p_bytes: body.byteLength,
      p_signature_valid: true,
      p_toast_ts: verdict.timestamp.toISOString(),
    });
  } catch (e) {
    console.error(e);
    return json(500, { error: "ingest failed" }); // Toast retries later
  }

  const action = webhookAction(clean);
  if (action !== "none" && result?.duplicate !== true && isUuid(clean.restaurantGuid)) {
    const brandId = brand.id;
    background((async () => {
      const [store] = await selectRows<{ id: string }>(
        "stores",
        `brand_id=${eq(brandId)}&toast_restaurant_guid=${eq(String(clean.restaurantGuid))}&select=id`,
      );
      if (!store) return;
      if (action === "menu") await syncMenu(brandId, store.id, { force: true });
      else await syncStock(brandId, store.id, { inventory: clean.details ?? null });
    })());
  }
  return json(200, { ...result, action });
}
