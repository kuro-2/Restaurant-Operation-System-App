// Stripe over plain HTTPS: form encoding (/v1) or JSON (/v2), the connected-account header, idempotency keys and webhook
// signatures. Nothing here knows about orders or apps. Keys come from Edge Function secrets:
//   STRIPE_TEST_KEY / STRIPE_LIVE_KEY                        restricted keys (rk_test_… / rk_live_…)
//   STRIPE_TEST_WEBHOOK_SECRET / STRIPE_LIVE_WEBHOOK_SECRET  whsec_…
import { httpFetch } from "./http.ts";
import { env } from "./platform.ts";

export const STRIPE_VERSION = "2026-12-16.endive";

/** Stripe refused the request (a definite answer: nothing happened). */
export class StripeError extends Error {
  constructor(message: string, readonly status: number, readonly code: string | null, readonly requestId: string | null) {
    super(message);
    this.name = "StripeError";
  }
}
/** The key for this environment isn't set, or is for the other one. */
export class NotConfigured extends Error {}

export function stripeKey(live: boolean): string {
  const name = live ? "STRIPE_LIVE_KEY" : "STRIPE_TEST_KEY";
  const k = (env(name) ?? "").trim();
  if (!k) throw new NotConfigured(`${name} is not set in Supabase → Edge Functions → Secrets.`);
  // a test key can never be used for real money, nor the reverse
  if (!new RegExp(`^(rk|sk)_${live ? "live" : "test"}_`).test(k)) throw new NotConfigured(`${name} is not a ${live ? "live" : "test"} key.`);
  return k;
}
export const hasKey = (live: boolean) => {
  try {
    return !!stripeKey(live);
  } catch {
    return false;
  }
};

/** {a: {b: [1]}} → a[b][0]=1 */
export function formEncode(o: Record<string, unknown>): string {
  const out: string[] = [];
  const walk = (v: unknown, k: string) => {
    if (v === undefined || v === null || v === "") return;
    if (Array.isArray(v)) v.forEach((x, i) => walk(x, `${k}[${i}]`));
    else if (typeof v === "object") { for (const [a, b] of Object.entries(v)) walk(b, k ? `${k}[${a}]` : a); }
    else out.push(`${encodeURIComponent(k)}=${encodeURIComponent(String(v))}`);
  };
  walk(o, "");
  return out.join("&");
}

/** The same object without its empty values, and without objects that end up empty. */
export function compact(v: unknown): unknown {
  if (v === undefined || v === null || v === "") return undefined;
  if (Array.isArray(v)) return v.map(compact).filter((x) => x !== undefined);
  if (typeof v !== "object") return v;
  const o = Object.entries(v).map(([k, x]) => [k, compact(x)]).filter(([, x]) => x !== undefined);
  return o.length ? Object.fromEntries(o) : undefined;
}

export type StripeCall = { live: boolean; account?: string | null; idempotencyKey?: string };

/**
 * One call. A POST always carries an idempotency key, so Stripe answers a repeat with the first result
 * and it is safe for http.ts to retry it.
 */
export async function stripe<T = Record<string, unknown>>(method: "GET" | "POST", path: string, params: Record<string, unknown>, c: StripeCall): Promise<T> {
  const base = env("STRIPE_API_BASE") || "https://api.stripe.com";
  const v2 = path.startsWith("/v2/");
  const form = v2 && method === "POST" ? JSON.stringify(compact(params) ?? {}) : formEncode(params);
  const headers: Record<string, string> = { authorization: `Bearer ${stripeKey(c.live)}`, "stripe-version": STRIPE_VERSION };
  if (c.account) headers["stripe-account"] = c.account;
  let url = `${base}${path}`;
  const init: RequestInit = { headers };
  if (method === "POST") {
    if (!c.idempotencyKey) throw new Error("Stripe writes need an idempotency key.");
    headers["content-type"] = v2 ? "application/json" : "application/x-www-form-urlencoded";
    headers["idempotency-key"] = c.idempotencyKey;
    init.method = "POST";
    init.body = form;
  } else if (form) url += `?${form}`;
  const r = await httpFetch(url, init, { timeoutMs: 12000, providerDedupes: true, maxAttempts: 2 });
  const body = await r.json().catch(() => ({})) as Record<string, unknown>;
  if (r.ok) return body as T;
  const e = (body.error ?? {}) as Record<string, unknown>;
  const msg = String(e.message ?? `Stripe answered ${r.status}`);
  // 5xx, 429 and 409 (same key still running) are not final answers
  if (r.status >= 500 || r.status === 429 || r.status === 409) throw new Error(`Stripe is busy (${r.status}): ${msg}`);
  throw new StripeError(msg, r.status, e.code ? String(e.code) : null, r.headers.get("request-id"));
}

const enc = new TextEncoder();
export async function hmacHex(secret: string, text: string): Promise<string> {
  const key = await crypto.subtle.importKey("raw", enc.encode(secret), { name: "HMAC", hash: "SHA-256" }, false, ["sign"]);
  const sig = new Uint8Array(await crypto.subtle.sign("HMAC", key, enc.encode(text)));
  return [...sig].map((b) => b.toString(16).padStart(2, "0")).join("");
}
export function sameText(a: string, b: string): boolean {
  if (a.length !== b.length) return false;
  let d = 0;
  for (let i = 0; i < a.length; i++) d |= a.charCodeAt(i) ^ b.charCodeAt(i);
  return d === 0;
}

/** "t=…,v1=…" over `${t}.${rawBody}`, at most 5 minutes old. Used by Stripe and by our own updates. */
export async function verifySignature(header: string | null, raw: string, secret: string, now = Date.now()): Promise<boolean> {
  if (!header || !secret) return false;
  const parts = header.split(",").map((p) => p.trim().split("="));
  const t = Number(parts.find(([k]) => k === "t")?.[1]);
  if (!Number.isFinite(t) || Math.abs(now / 1000 - t) > 300) return false;
  const want = await hmacHex(secret, `${t}.${raw}`);
  return parts.some(([k, v]) => k === "v1" && sameText(v ?? "", want));
}
