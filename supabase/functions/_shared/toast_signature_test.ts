// deno test supabase/functions/_shared/toast_signature_test.ts
import {
  hmacSha256Base64,
  MAX_PAYLOAD_BYTES,
  parseToastTimestamp,
  timingSafeEqual,
  verifyToastWebhook,
} from "./toast_signature.ts";

function assert(cond: unknown, msg: string): asserts cond {
  if (!cond) throw new Error(msg);
}

const secret = "whsec_test_only";
const body = new TextEncoder().encode(JSON.stringify({ eventCategory: "orders", guid: "evt-1" }));
const now = new Date("2026-12-13T12:00:00Z");

Deno.test("known HMAC vector (RFC 4231-style sanity)", async () => {
  // HMAC-SHA256("key", "The quick brown fox jumps over the lazy dog")
  const sig = await hmacSha256Base64("key", new TextEncoder().encode("The quick brown fox jumps over the lazy dog"));
  assert(sig === "97yD9DBThCSxMpjmqm+xQ+9NWaFJRhdZl0edvC0aPNg=", `unexpected ${sig}`);
});

Deno.test("valid signature within window is accepted", async () => {
  const sig = await hmacSha256Base64(secret, body);
  const r = await verifyToastWebhook({ secret, body, signatureHeader: sig, timestampHeader: String(now.getTime() - 60_000), now });
  assert(r.ok, JSON.stringify(r));
});

Deno.test("tampered body is rejected with 401", async () => {
  const sig = await hmacSha256Base64(secret, body);
  const tampered = new TextEncoder().encode(JSON.stringify({ eventCategory: "orders", guid: "evt-2" }));
  const r = await verifyToastWebhook({ secret, body: tampered, signatureHeader: sig, timestampHeader: now.toISOString(), now });
  assert(!r.ok && r.status === 401, JSON.stringify(r));
});

Deno.test("replayed event older than 5 minutes is rejected", async () => {
  const sig = await hmacSha256Base64(secret, body);
  const old = new Date(now.getTime() - 5 * 60_000 - 1).toISOString();
  const r = await verifyToastWebhook({ secret, body, signatureHeader: sig, timestampHeader: old, now });
  assert(!r.ok && r.status === 401 && r.reason.includes("±5"), JSON.stringify(r));
});

Deno.test("future-dated event beyond drift is rejected", async () => {
  const sig = await hmacSha256Base64(secret, body);
  const fut = String(now.getTime() + 6 * 60_000);
  const r = await verifyToastWebhook({ secret, body, signatureHeader: sig, timestampHeader: fut, now });
  assert(!r.ok && r.status === 401, JSON.stringify(r));
});

Deno.test("payload over 2MB is rejected with 413 before hashing", async () => {
  const big = new Uint8Array(MAX_PAYLOAD_BYTES + 1);
  const r = await verifyToastWebhook({ secret, body: big, signatureHeader: "x", timestampHeader: now.toISOString(), now });
  assert(!r.ok && r.status === 413, JSON.stringify(r));
});

Deno.test("missing headers are rejected", async () => {
  const r1 = await verifyToastWebhook({ secret, body, signatureHeader: null, timestampHeader: now.toISOString(), now });
  assert(!r1.ok && r1.status === 401, "missing signature");
  const r2 = await verifyToastWebhook({ secret, body, signatureHeader: "abc", timestampHeader: null, now });
  assert(!r2.ok && r2.status === 400, "missing timestamp");
});

Deno.test("timestamp parsing accepts seconds, millis and ISO", () => {
  assert(parseToastTimestamp("1765627200")?.toISOString() === "2025-12-13T12:00:00.000Z", "seconds");
  assert(parseToastTimestamp("1765627200000")?.toISOString() === "2025-12-13T12:00:00.000Z", "millis");
  assert(parseToastTimestamp("2025-12-13T12:00:00Z")?.getTime() === 1765627200000, "iso");
  assert(parseToastTimestamp("nope") === null, "invalid");
});

Deno.test("timingSafeEqual", () => {
  assert(timingSafeEqual("abc", "abc"), "equal");
  assert(!timingSafeEqual("abc", "abd"), "differs");
  assert(!timingSafeEqual("abc", "abcd"), "length");
});
