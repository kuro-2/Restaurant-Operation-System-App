// deno test supabase/functions/_shared/platform_test.ts — the caller address used for rate limits.
import { assertEquals } from "jsr:@std/assert@1";
import { clientIp } from "./platform.ts";

const req = (headers: Record<string, string>) => new Request("https://fn.test/x", { method: "POST", headers });

Deno.test("clientIp: the right-most X-Forwarded-For hop (appended by the gateway), never the caller's left-most", () => {
  // the caller sends a made-up address; the platform appends the one that actually connected
  assertEquals(clientIp(req({ "x-forwarded-for": "6.6.6.6, 203.0.113.7" })), "203.0.113.7");
  assertEquals(clientIp(req({ "x-forwarded-for": "1.1.1.1,2.2.2.2 , 203.0.113.7 " })), "203.0.113.7");
  assertEquals(clientIp(req({ "x-forwarded-for": "203.0.113.7" })), "203.0.113.7");
  assertEquals(clientIp(req({ "x-forwarded-for": " , ", "cf-connecting-ip": "198.51.100.2" })), "198.51.100.2");
  assertEquals(clientIp(req({ "cf-connecting-ip": "198.51.100.2" })), "198.51.100.2");
  assertEquals(clientIp(req({ "x-real-ip": "192.0.2.9" })), "192.0.2.9");
  assertEquals(clientIp(req({})), "unknown");
});
