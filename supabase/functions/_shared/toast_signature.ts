// Toast webhook signature verification (master plan §Toast POS protocol).
// - Signature header: Toast-Signature = Base64(HMAC-SHA256(secret, rawBody))
// - Timestamp header: Toast-Timestamp (epoch ms or ISO-8601); reject drift > ±5 minutes (replay window)
// - Payload cap: 2 MB (2_097_152 bytes) — rejected before any parsing
// Pure functions: no Deno globals, so this file is shared by tests and handlers.

export const MAX_PAYLOAD_BYTES = 2_097_152;
export const MAX_CLOCK_DRIFT_MS = 5 * 60 * 1000;

export type VerifyResult =
  | { ok: true; timestamp: Date }
  | { ok: false; status: 400 | 401 | 413; reason: string };

const encoder = new TextEncoder();

export async function hmacSha256Base64(secret: string, body: Uint8Array<ArrayBuffer>): Promise<string> {
  const key = await crypto.subtle.importKey(
    "raw",
    encoder.encode(secret),
    { name: "HMAC", hash: "SHA-256" },
    false,
    ["sign"],
  );
  const sig = new Uint8Array(await crypto.subtle.sign("HMAC", key, body));
  let bin = "";
  for (const b of sig) bin += String.fromCharCode(b);
  return btoa(bin);
}

/** Constant-time string comparison (prevents timing oracles on the signature). */
export function timingSafeEqual(a: string, b: string): boolean {
  const ab = encoder.encode(a);
  const bb = encoder.encode(b);
  let diff = ab.length ^ bb.length;
  const n = Math.max(ab.length, bb.length);
  for (let i = 0; i < n; i++) diff |= (ab[i] ?? 0) ^ (bb[i] ?? 0);
  return diff === 0;
}

export function parseToastTimestamp(raw: string | null): Date | null {
  if (!raw) return null;
  const trimmed = raw.trim();
  const asNum = Number(trimmed);
  const d = Number.isFinite(asNum) && trimmed !== ""
    ? new Date(asNum < 1e12 ? asNum * 1000 : asNum)
    : new Date(trimmed);
  return Number.isNaN(d.getTime()) ? null : d;
}

export async function verifyToastWebhook(opts: {
  secret: string;
  body: Uint8Array<ArrayBuffer>;
  signatureHeader: string | null;
  timestampHeader: string | null;
  now?: Date;
}): Promise<VerifyResult> {
  if (opts.body.byteLength > MAX_PAYLOAD_BYTES) {
    return { ok: false, status: 413, reason: "Payload exceeds 2MB limit" };
  }
  const ts = parseToastTimestamp(opts.timestampHeader);
  if (!ts) return { ok: false, status: 400, reason: "Missing or invalid Toast-Timestamp" };
  const now = opts.now ?? new Date();
  if (Math.abs(now.getTime() - ts.getTime()) > MAX_CLOCK_DRIFT_MS) {
    return { ok: false, status: 401, reason: "Timestamp outside ±5 minute window (possible replay)" };
  }
  if (!opts.signatureHeader) return { ok: false, status: 401, reason: "Missing Toast-Signature" };
  const expected = await hmacSha256Base64(opts.secret, opts.body);
  if (!timingSafeEqual(expected, opts.signatureHeader.trim())) {
    return { ok: false, status: 401, reason: "Signature mismatch" };
  }
  return { ok: true, timestamp: ts };
}
