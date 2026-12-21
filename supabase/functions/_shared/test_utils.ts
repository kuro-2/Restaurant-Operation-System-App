// Test helpers: a scripted fetch, fake environment and instant sleeps. Tests run with no permissions
// (no network, no env), so everything external goes through these.
import { setHttpRuntime } from "./http.ts";
import { otTokens } from "./opentable.ts";
import { setEnv } from "./platform.ts";
import { toastTokens } from "./toast.ts";

export type Call = { url: string; method: string; headers: Headers; body: unknown };
export type Route = (call: Call) => Response | Promise<Response> | undefined;

export const jsonRes = (status: number, body: unknown, headers: Record<string, string> = {}) =>
  new Response(body === undefined ? null : JSON.stringify(body), { status, headers: { "content-type": "application/json", ...headers } });

export const DB = "https://db.test";

/** Install a fake fetch that answers through `routes` (first one returning a Response wins). */
export function installFetch(routes: Route[]): { calls: Call[]; restore: () => void; count: (re: RegExp, method?: string) => number } {
  const calls: Call[] = [];
  const original = globalThis.fetch;
  globalThis.fetch = (async (input: RequestInfo | URL, init?: RequestInit) => {
    const url = typeof input === "string" ? input : input instanceof URL ? input.href : input.url;
    const method = String(init?.method ?? "GET").toUpperCase();
    let body: unknown = init?.body ?? null;
    if (typeof body === "string") {
      try {
        body = JSON.parse(body);
      } catch { /* keep */ }
    }
    const call = { url, method, headers: new Headers(init?.headers), body };
    calls.push(call);
    for (const r of routes) {
      const res = await r(call);
      if (res) return res;
    }
    throw new Error(`unexpected fetch ${method} ${url}`);
  }) as typeof fetch;
  setEnv({ SUPABASE_URL: DB, SUPABASE_SERVICE_ROLE_KEY: "service-key" });
  setHttpRuntime({ sleep: async () => {}, random: () => 0 });
  toastTokens.clear();
  otTokens.clear();
  return {
    calls,
    restore: () => {
      globalThis.fetch = original;
      setEnv(null);
      setHttpRuntime();
    },
    count: (re, method) => calls.filter((c) => re.test(c.url) && (!method || c.method === method)).length,
  };
}

/** Route helper: match a method + URL pattern. */
export const on = (method: string, re: RegExp, fn: (c: Call) => Response | Promise<Response>): Route => (c) =>
  c.method === method && re.test(c.url) ? fn(c) : undefined;

/** Database RPC route: /rest/v1/rpc/<name>. */
export const rpcRoute = (name: string, fn: (args: Record<string, unknown>, c: Call) => unknown): Route => (c) =>
  c.method === "POST" && c.url === `${DB}/rest/v1/rpc/${name}` ? Promise.resolve(fn(c.body as Record<string, unknown>, c)).then((b) => jsonRes(200, b ?? null)) : undefined;

export const internalOk: Route = rpcRoute("internal_token_ok", () => true);
export const INTERNAL_TOKEN = "x".repeat(40);

export const post = (url: string, body: unknown, headers: Record<string, string> = {}) =>
  new Request(url, { method: "POST", headers: { "content-type": "application/json", ...headers }, body: JSON.stringify(body) });

export const toastLogin: Route = (c) =>
  /authentication\/v1\/authentication\/login$/.test(c.url) ? jsonRes(200, { token: { accessToken: "tok", expiresIn: 86400 } }) : undefined;

/** A connection as integration_credentials returns it. */
export function creds(provider: string, settings: Record<string, unknown> = {}, extra: Record<string, unknown> = {}) {
  return {
    connection: { id: `conn-${provider}`, brand_id: "b1", store_id: null, provider, mode: "SANDBOX", settings, ...(extra.connection as object ?? {}) },
    secrets: { client_id: "cid", client_secret: "csec", ...(extra.secrets as object ?? {}) },
    store: { id: "s1", name: "Prime 29", timezone: "America/Detroit", toast_restaurant_guid: "4eb08932-ef41-42e3-8d46-66bb70826083" },
  };
}

/** A network failure after the request was sent (connection reset): an uncertain outcome. */
export const resetError = () => new TypeError("error sending request: connection reset by peer");
/** A failure before anything was sent. */
export const refusedError = () => new TypeError("error sending request for url: tcp connect error: Connection refused (os error 111)");
