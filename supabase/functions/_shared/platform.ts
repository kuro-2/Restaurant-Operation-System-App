// Shared plumbing for the integration Edge Functions (toast-sync, toast-orders, toast-checkout,
// toast-webhook, toast-loyalty, opentable, opentable-sync).
//
// Who may call:
//   • the database (pg_net), sending x-internal-token: a random token kept in Supabase Vault
//     ('platform:internal_token') and checked here through the internal_token_ok RPC. Nothing has to be
//     copied into function secrets.
//   • the apps, for the few read-only or self-checking actions (OpenTable availability, starting or
//     checking a Toast checkout by its unguessable session reference).
//   • Toast, for signed webhooks.
// Credentials (Toast client id/secret, OpenTable client id/secret, webhook secrets) never leave the
// database except to these functions, through integration_credentials (service role only).
import { type FetchOptions, httpFetch } from "./http.ts";

export const cors = {
  "access-control-allow-origin": "*",
  // every header the apps send: a browser blocks the whole call if one is missing (x-brand-id: api_contracts/config.dart)
  "access-control-allow-headers": "authorization, x-client-info, apikey, content-type, x-brand-id, x-internal-token",
  "access-control-allow-methods": "POST, OPTIONS",
};

export const json = (status: number, body: unknown, extra: Record<string, string> = {}) =>
  new Response(JSON.stringify(body), {
    status,
    headers: { "content-type": "application/json", ...cors, ...extra },
  });

// ---- environment (swappable in tests, which run without --allow-env) --------------------------------
let envOverride: Record<string, string> | null = null;
export function setEnv(values: Record<string, string> | null) {
  envOverride = values;
}
export function env(key: string): string | undefined {
  if (envOverride) return envOverride[key];
  try {
    return Deno.env.get(key);
  } catch {
    return undefined;
  }
}

const supabaseUrl = () => env("SUPABASE_URL") ?? "";
const serviceKey = () => env("SUPABASE_SERVICE_ROLE_KEY") ?? "";
const serviceHeaders = () => ({
  apikey: serviceKey(),
  authorization: `Bearer ${serviceKey()}`,
  "content-type": "application/json",
});

/** A database error, with PostgREST's code (PGRST202 = function / argument list not found). */
export class RpcError extends Error {
  constructor(message: string, readonly code: string | null, readonly status: number) {
    super(message);
    this.name = "RpcError";
  }
}
export const isMissingFunction = (e: unknown) =>
  e instanceof RpcError && (e.code === "PGRST202" || /could not find the function/i.test(e.message));

/** Call a database function with the service role. Throws RpcError with the database's message. */
export async function rpc<T = unknown>(name: string, args: Record<string, unknown>): Promise<T> {
  const r = await globalThis.fetch(`${supabaseUrl()}/rest/v1/rpc/${name}`, {
    method: "POST",
    headers: serviceHeaders(),
    body: JSON.stringify(args),
  });
  const text = await r.text();
  if (!r.ok) {
    let msg = text, code: string | null = null;
    try {
      const b = JSON.parse(text);
      msg = b.message ?? text;
      code = b.code ?? null;
    } catch { /* keep text */ }
    throw new RpcError(`${name}: ${msg}`, code, r.status);
  }
  return (text ? JSON.parse(text) : null) as T;
}

/** Read rows with the service role (PostgREST query string, e.g. "id=eq.x&select=*"). */
export async function selectRows<T = Record<string, unknown>>(table: string, query: string): Promise<T[]> {
  const r = await globalThis.fetch(`${supabaseUrl()}/rest/v1/${table}?${query}`, { headers: serviceHeaders() });
  if (!r.ok) throw new Error(`${table}: ${r.status} ${(await r.text()).slice(0, 200)}`);
  const rows = await r.json();
  return Array.isArray(rows) ? rows as T[] : [];
}

/**
 * Update rows with the service role and return the rows that changed (PostgREST PATCH with
 * Prefer: return=representation). The filter in `query` makes it a compare-and-set: no row back = the
 * row no longer matched (someone else changed it first).
 */
export async function patchRows<T = Record<string, unknown>>(table: string, query: string, values: Record<string, unknown>): Promise<T[]> {
  const r = await globalThis.fetch(`${supabaseUrl()}/rest/v1/${table}?${query}`, {
    method: "PATCH",
    headers: { ...serviceHeaders(), prefer: "return=representation" },
    body: JSON.stringify(values),
  });
  if (!r.ok) throw new Error(`${table}: ${r.status} ${(await r.text()).slice(0, 200)}`);
  const rows = await r.json().catch(() => []);
  return Array.isArray(rows) ? rows as T[] : [];
}

export const eq = (v: string) => `eq.${encodeURIComponent(v)}`;

/** True when the request came from our own database (pg_net). */
export async function isInternal(req: Request): Promise<boolean> {
  const tok = req.headers.get("x-internal-token");
  if (!tok || tok.length < 32) return false;
  try {
    return await rpc<boolean>("internal_token_ok", { p_token: tok }) === true;
  } catch {
    return false;
  }
}

export type Mode = "OFF" | "SIMULATED" | "SANDBOX" | "PRODUCTION";
export type Connection = {
  id: string;
  brand_id: string;
  store_id: string | null;
  provider: string;
  mode: Mode;
  settings: Record<string, unknown>;
};
export type Credentials = {
  connection: Connection | null;
  secrets: Record<string, string>;
  store: { id: string; name: string; timezone: string; toast_restaurant_guid: string | null } | null;
};

export async function credentials(brandId: string, storeId: string | null, provider: string): Promise<Credentials> {
  const c = await rpc<Credentials>("integration_credentials", {
    p_brand_id: brandId,
    p_store_id: storeId,
    p_provider: provider,
  });
  if (!c?.connection?.id) throw new Error(`${provider} is not connected for this location.`);
  c.secrets ??= {};
  c.connection.settings ??= {};
  return c;
}

/** Same as credentials() but null when the provider is not connected (optional companions). */
export async function maybeCredentials(brandId: string, storeId: string | null, provider: string): Promise<Credentials | null> {
  try {
    return await credentials(brandId, storeId, provider);
  } catch {
    return null;
  }
}

export async function report(
  brandId: string,
  storeId: string | null,
  provider: string,
  kind: string,
  ok: boolean,
  summary: string,
  detail: Record<string, unknown> = {},
) {
  try {
    await rpc("integration_report", {
      p_brand_id: brandId,
      p_store_id: storeId,
      p_provider: provider,
      p_kind: kind,
      p_ok: ok,
      p_summary: summary.slice(0, 480),
      p_detail: detail,
    });
  } catch (e) {
    console.error("report failed", e);
  }
}

export const str = (v: unknown, d = "") => (typeof v === "string" && v.length > 0 ? v : d);
export const num = (v: unknown, d = 0) => {
  if (typeof v === "number") return Number.isFinite(v) ? v : d;
  if (v === null || v === undefined || v === "") return d;
  const n = Number(v);
  return Number.isFinite(n) ? n : d;
};
export const bool = (v: unknown): boolean | undefined =>
  v === true || v === "true" ? true : v === false || v === "false" ? false : undefined;
export const errText = (e: unknown) => (e instanceof Error ? e.message : String(e));

/**
 * fetch with a timeout and the write-safe retry policy (see http.ts). Kept under its old name; a POST is
 * no longer retried blindly.
 */
export function fetchRetry(url: string, init: RequestInit, timeoutMs = 20000, opts: Omit<FetchOptions, "timeoutMs"> = {}) {
  return httpFetch(url, init, { ...opts, timeoutMs });
}

/** Read a value from an object by a dotted path ("data.checkout.url"). */
export function pick(obj: unknown, path: string): unknown {
  let cur: unknown = obj;
  for (const k of path.split(".")) {
    if (cur == null || typeof cur !== "object") return undefined;
    cur = (cur as Record<string, unknown>)[k];
  }
  return cur;
}

/** First non-empty value among several candidate paths. */
export function pickAny(obj: unknown, paths: string[]): unknown {
  for (const p of paths) {
    const v = pick(obj, p);
    if (v !== undefined && v !== null && v !== "") return v;
  }
  return undefined;
}

export const UUID_RE = /^[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}$/i;
export const isUuid = (v: unknown): v is string => typeof v === "string" && UUID_RE.test(v);

/**
 * Client IP for rate limits. Proxies APPEND the address they saw to X-Forwarded-For, so the left-most hop is
 * whatever the caller chose to send and must not be trusted: a scraper sending a new value per request would
 * get a fresh bucket every time. The right-most hop is the one Supabase's gateway appended (the address that
 * actually connected). cf-connecting-ip / x-real-ip are set by the platform when there is no X-Forwarded-For.
 */
export function clientIp(req: Request): string {
  const hops = (req.headers.get("x-forwarded-for") ?? "").split(",").map((h) => h.trim()).filter(Boolean);
  if (hops.length) return hops[hops.length - 1];
  return req.headers.get("cf-connecting-ip")?.trim() || req.headers.get("x-real-ip")?.trim() || "unknown";
}
