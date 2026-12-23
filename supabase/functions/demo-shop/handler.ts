// demo-shop: a small shop that has nothing to do with PCD, to show and test the payment service as another
// app would use it. Test money only: it refuses to work with a live access key.
// Set up from the payments admin page (Apps → Demo shop), which puts its access key in the vault.
//   POST { action: "shop" } · { action: "buy", restaurant, item } · { action: "status" | "cancel" | "refund", payment_id }
import { PayClient, PayError } from "../_shared/pay_client.ts";
import { clientIp, cors, env, errText, json, rpc } from "../_shared/platform.ts";
import { RateLimiter } from "../_shared/rate_limit.ts";

const ITEMS = [
  { id: "mug", name: "Coffee mug", price: 1200 },
  { id: "tote", name: "Tote bag", price: 1850 },
  { id: "tee", name: "T-shirt", price: 2500 },
];
const limiter = new RateLimiter();

export async function handler(req: Request): Promise<Response> {
  if (req.method === "OPTIONS") return new Response(null, { headers: cors });
  if (req.method !== "POST") return json(405, { error: "POST only" });
  if (!limiter.hit(clientIp(req), { limit: 60, windowMs: 60_000 }).ok) return json(429, { error: "Too many tries. Wait a minute." });
  const b = await req.json().catch(() => ({})) as Record<string, string>;
  try {
    const cfg = await rpc<{ access_key: string | null; restaurants: { id: string; name: string }[] }>("demo_shop_config", {});
    if (b.action === "shop") return json(200, { items: ITEMS, restaurants: cfg.restaurants, ready: !!cfg.access_key });
    if (!cfg.access_key?.startsWith("pay_test_")) return json(409, { error: "The demo shop isn't set up yet." });
    const pay = new PayClient(`${env("SUPABASE_URL")}/functions/v1/pay`, cfg.access_key);
    if (b.action === "buy") {
      const item = ITEMS.find((i) => i.id === b.item); // the price is ours, never the browser's
      if (!item) return json(400, { error: "Pick something to buy." });
      const page = `${env("PAY_PAGES_URL") || "https://kuro-2.github.io/Restaurant-Operation-System-App/payments"}/demo.html`;
      return json(200, await pay.take({ restaurant: b.restaurant, amount: item.price, reference: `demo-${crypto.randomUUID()}`, description: `${item.name} (demo shop)`, return_url: page }));
    }
    const id = String(b.payment_id ?? "");
    if (!/^pay_[0-9a-f]{32}$/.test(id)) return json(404, { error: "Payment not found." });
    if (b.action === "status") return json(200, await pay.status(id));
    if (b.action === "cancel") return json(200, await pay.cancel(id));
    if (b.action === "refund") return json(200, (await pay.refund(id, { reference: "demo-refund" })).payment);
    return json(400, { error: "Unknown action." });
  } catch (e) {
    if (e instanceof PayError) return json(e.status, { error: e.message, code: e.code });
    console.error("demo-shop", errText(e));
    return json(502, { error: "Something went wrong. Please try again." });
  }
}
