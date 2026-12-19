// Toast API client: machine-client login (token cached per client id), restaurant-scoped calls.
// Hosts: sandbox https://ws-sandbox-api.eng.toasttab.com, production https://ws-api.toasttab.com
// (or whatever Toast issued; settings.api_host wins).
import { type Credentials, fetchRetry, str } from "./platform.ts";

type Token = { value: string; expires: number };
const tokens = new Map<string, Token>();

export function toastHost(c: Credentials): string {
  const s = c.connection!.settings;
  const fallback = c.connection!.mode === "PRODUCTION" ? "https://ws-api.toasttab.com" : "https://ws-sandbox-api.eng.toasttab.com";
  return str(s.api_host, fallback).replace(/\/+$/, "");
}

export async function toastToken(c: Credentials): Promise<string> {
  const clientId = c.secrets.client_id;
  const clientSecret = c.secrets.client_secret;
  if (!clientId || !clientSecret) throw new Error("Add the Toast client ID and secret in Integrations → Toast.");
  const key = `${toastHost(c)}|${clientId}`;
  const hit = tokens.get(key);
  if (hit && hit.expires > Date.now() + 60_000) return hit.value;
  const r = await fetchRetry(`${toastHost(c)}/authentication/v1/authentication/login`, {
    method: "POST",
    headers: { "content-type": "application/json" },
    body: JSON.stringify({ clientId, clientSecret, userAccessType: "TOAST_MACHINE_CLIENT" }),
  });
  const body = await r.json().catch(() => ({}));
  const value = body?.token?.accessToken as string | undefined;
  if (!r.ok || !value) throw new Error(`Toast login failed (${r.status}): ${body?.message ?? "check the client ID and secret"}`);
  tokens.set(key, { value, expires: Date.now() + (Number(body.token.expiresIn ?? 3600) * 1000) });
  return value;
}

export function restaurantGuid(c: Credentials): string {
  const g = str(c.connection!.settings.restaurant_guid) || c.store?.toast_restaurant_guid || "";
  if (!g) throw new Error("Add this restaurant's Toast restaurant GUID in Integrations → Toast.");
  return g;
}

export async function toastFetch(c: Credentials, path: string, init: RequestInit = {}): Promise<{ status: number; body: unknown }> {
  const tok = await toastToken(c);
  const r = await fetchRetry(`${toastHost(c)}${path}`, {
    ...init,
    headers: {
      authorization: `Bearer ${tok}`,
      "Toast-Restaurant-External-ID": restaurantGuid(c),
      "content-type": "application/json",
      ...(init.headers ?? {}),
    },
  });
  const text = await r.text();
  let body: unknown = text;
  try {
    body = text ? JSON.parse(text) : null;
  } catch { /* keep text */ }
  return { status: r.status, body };
}

export function toastError(body: unknown): string {
  if (body && typeof body === "object") {
    const b = body as Record<string, unknown>;
    return str(b.message) || str(b.developerMessage) || str(b.error) || JSON.stringify(b).slice(0, 200);
  }
  return String(body ?? "").slice(0, 200);
}
