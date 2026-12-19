// Shared plumbing for the integration Edge Functions (toast-sync, toast-orders, toast-checkout,
// opentable, opentable-sync).
//
// Who may call:
//   • the database (pg_net), sending x-internal-token: a random token kept in Supabase Vault
//     ('platform:internal_token') and checked here through the internal_token_ok RPC. Nothing has to be
//     copied into function secrets.
//   • the apps, for the few read-only or self-checking actions (OpenTable availability, starting or
//     checking a Toast checkout by its unguessable session reference).
// Credentials (Toast client id/secret, OpenTable client id/secret, webhook secrets) never leave the
// database except to these functions, through integration_credentials (service role only).

export const json = (status: number, body: unknown, extra: Record<string, string> = {}) =>
  new Response(JSON.stringify(body), {
    status,
    headers: { "content-type": "application/json", ...cors, ...extra },
  });

export const cors = {
  "access-control-allow-origin": "*",
  "access-control-allow-headers": "authorization, x-client-info, apikey, content-type, x-internal-token",
  "access-control-allow-methods": "POST, OPTIONS",
};

const supabaseUrl = () => Deno.env.get("SUPABASE_URL")!;
const serviceKey = () => Deno.env.get("SUPABASE_SERVICE_ROLE_KEY")!;

/** Call a database function with the service role. Throws with the database's message on failure. */
export async function rpc<T = unknown>(name: string, args: Record<string, unknown>): Promise<T> {
  const r = await fetch(`${supabaseUrl()}/rest/v1/rpc/${name}`, {
    method: "POST",
    headers: {
      apikey: serviceKey(),
      authorization: `Bearer ${serviceKey()}`,
      "content-type": "application/json",
    },
    body: JSON.stringify(args),
  });
  const text = await r.text();
  if (!r.ok) {
    let msg = text;
    try {
      msg = JSON.parse(text).message ?? text;
    } catch { /* keep text */ }
    throw new Error(`${name}: ${msg}`);
  }
  return (text ? JSON.parse(text) : null) as T;
}

/** True when the request came from our own database (pg_net). */
export async function isInternal(req: Request): Promise<boolean> {
  const tok = req.headers.get("x-internal-token");
  if (!tok || tok.length < 32) return false;
  try {
    return await rpc<boolean>("internal_token_ok", { p_token: tok });
  } catch {
    return false;
  }
}

export type Connection = {
  id: string;
  brand_id: string;
  store_id: string | null;
  provider: string;
  mode: "OFF" | "SIMULATED" | "SANDBOX" | "PRODUCTION";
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
  return c;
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
export const num = (v: unknown, d = 0) => (typeof v === "number" && Number.isFinite(v) ? v : Number(v ?? d) || d);

/** fetch with a timeout and one retry on network errors / 5xx / 429. */
export async function fetchRetry(url: string, init: RequestInit, timeoutMs = 20000): Promise<Response> {
  let last: unknown;
  for (let attempt = 0; attempt < 2; attempt++) {
    const ctl = new AbortController();
    const t = setTimeout(() => ctl.abort(), timeoutMs);
    try {
      const r = await fetch(url, { ...init, signal: ctl.signal });
      if ((r.status >= 500 || r.status === 429) && attempt === 0) {
        await new Promise((res) => setTimeout(res, 800));
        continue;
      }
      return r;
    } catch (e) {
      last = e;
      if (attempt === 0) await new Promise((res) => setTimeout(res, 800));
    } finally {
      clearTimeout(t);
    }
  }
  throw last instanceof Error ? last : new Error("Network error");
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
