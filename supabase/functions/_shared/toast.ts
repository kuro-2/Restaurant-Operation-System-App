// Toast API client: machine-client login and restaurant-scoped calls.
//
// Hosts: the connection MODE decides the environment:
//   SANDBOX     settings.sandbox_host    → default https://ws-sandbox-api.eng.toasttab.com
//   PRODUCTION  settings.production_host → default https://ws-api.toasttab.com
// settings.api_host (older field, also written by the PCD seed and the Connections screen) is used only
// when it belongs to the same environment as the mode: a sandbox host is ignored in PRODUCTION and the
// production host is ignored in SANDBOX, so switching the mode can never send production keys to the
// sandbox or the reverse. settings.api_host_override = true forces api_host (for a host Toast issued).
//
// Restaurant: the store's own toast_restaurant_guid always wins. settings.restaurant_guid is used only on
// a store-scoped connection, never on a brand-wide one (which would point every restaurant at one Toast).
//
// Token: TokenCache (24 h token, refreshed in its final 60 s, single-flight), invalidated on 401 with one
// retry. Retries follow http.ts: a POST is never blindly repeated.
import { httpFetch } from "./http.ts";
import { type Credentials, str } from "./platform.ts";
import { TokenCache, withAuthRetry } from "./token_cache.ts";

export const TOAST_SANDBOX_HOST = "https://ws-sandbox-api.eng.toasttab.com";
export const TOAST_PRODUCTION_HOST = "https://ws-api.toasttab.com";

export const toastTokens = new TokenCache();

const looksSandbox = (host: string) => /sandbox|\.eng\.|qa|preprod|staging|dev/i.test(host);
const trim = (h: string) => h.replace(/\/+$/, "");

/** API host for the connection, chosen by mode (see header). */
export function toastHost(c: Credentials): string {
  const s = c.connection!.settings ?? {};
  const prod = c.connection!.mode === "PRODUCTION";
  const byMode = str(prod ? s.production_host : s.sandbox_host);
  if (byMode) return trim(byMode);
  const legacy = str(s.api_host);
  if (legacy) {
    if (s.api_host_override === true) return trim(legacy);
    const sandboxish = looksSandbox(legacy);
    if ((prod && !sandboxish) || (!prod && sandboxish)) return trim(legacy);
  }
  return prod ? TOAST_PRODUCTION_HOST : TOAST_SANDBOX_HOST;
}

/** The Toast restaurant GUID for this store (store column first; see header). */
export function restaurantGuid(c: Credentials): string {
  const fromStore = c.store?.toast_restaurant_guid ?? "";
  const scoped = c.connection?.store_id ? str(c.connection.settings?.restaurant_guid) : "";
  const g = fromStore || scoped;
  if (!g) throw new Error("Add this restaurant's Toast restaurant GUID in Integrations → Toast.");
  return g;
}

const tokenKey = (c: Credentials) => `${toastHost(c)}|${c.secrets.client_id ?? ""}`;

async function login(c: Credentials) {
  const clientId = c.secrets.client_id;
  const clientSecret = c.secrets.client_secret;
  if (!clientId || !clientSecret) throw new Error("Add the Toast client ID and secret in Integrations → Toast.");
  // Login is a POST but creates nothing: safe to retry (providerDedupes).
  const r = await httpFetch(`${toastHost(c)}/authentication/v1/authentication/login`, {
    method: "POST",
    headers: { "content-type": "application/json" },
    body: JSON.stringify({ clientId, clientSecret, userAccessType: "TOAST_MACHINE_CLIENT" }),
  }, { providerDedupes: true });
  const body = await r.json().catch(() => ({}));
  const value = body?.token?.accessToken as string | undefined;
  if (!r.ok || !value) throw new Error(`Toast login failed (${r.status}): ${body?.message ?? "check the client ID and secret"}`);
  return { accessToken: value, expiresInSeconds: Number(body.token.expiresIn ?? 86400) };
}

export function toastToken(c: Credentials): Promise<string> {
  return toastTokens.get(tokenKey(c), () => login(c));
}

export type ToastFetchOptions = {
  /** Toast de-duplicates this write (only set when Toast documents it). Enables retries on 5xx/timeouts. */
  providerDedupes?: boolean;
  timeoutMs?: number;
};

/** Restaurant-scoped call. Throws UncertainRequestError when a write may have gone through unanswered. */
export function toastFetch(
  c: Credentials,
  path: string,
  init: RequestInit = {},
  opts: ToastFetchOptions = {},
): Promise<{ status: number; body: unknown; headers: Headers }> {
  const guid = restaurantGuid(c);
  return withAuthRetry(toastTokens, tokenKey(c), () => login(c), async (tok) => {
    const r = await httpFetch(`${toastHost(c)}${path}`, {
      ...init,
      headers: {
        authorization: `Bearer ${tok}`,
        "Toast-Restaurant-External-ID": guid,
        "content-type": "application/json",
        ...(init.headers ?? {}),
      },
    }, opts);
    const text = await r.text();
    let body: unknown = text;
    try {
      body = text ? JSON.parse(text) : null;
    } catch { /* keep text */ }
    return { status: r.status, body, headers: r.headers };
  });
}

export function toastError(body: unknown): string {
  if (body && typeof body === "object") {
    const b = body as Record<string, unknown>;
    return str(b.message) || str(b.developerMessage) || str(b.error) || JSON.stringify(b).slice(0, 200);
  }
  return String(body ?? "").slice(0, 200);
}

/** 5xx / 408 after a write: the outcome is unknown and must be looked up before any new attempt. */
export const uncertainStatus = (status: number) => status >= 500 || status === 408;
