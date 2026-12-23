// Small, fast checks of the payment service's own rules (no database). The whole flow, with the real database,
// is supabase/tests/payments_e2e.ts.
import { assert, assertEquals, assertRejects } from "jsr:@std/assert@1";
import { PayClient, PayError, readUpdate } from "../_shared/pay_client.ts";
import { compact, formEncode, hasKey, hmacHex, stripe, STRIPE_VERSION, StripeError, verifySignature } from "../_shared/stripe.ts";
import { DB, installFetch, jsonRes, on, post, rpcRoute } from "../_shared/test_utils.ts";
import { setEnv } from "../_shared/platform.ts";
import { accountRequest, branding, cleanLook, goodUrl, handler, readAccount, readSession } from "./handler.ts";

Deno.test("form encoding nests like Stripe expects and leaves empty values out", () => {
  assertEquals(formEncode({ a: 1, b: { c: ["x y"], d: undefined, e: null, f: "" }, g: [{ h: true }] }), "a=1&b%5Bc%5D%5B0%5D=x%20y&g%5B0%5D%5Bh%5D=true");
});

Deno.test("/v2 calls are JSON without the empty values", async () => {
  assertEquals(compact({ a: 1, b: { c: undefined, d: "" }, e: [{ f: false, g: null }] }), { a: 1, e: [{ f: false }] });
  const f = installFetch([on("POST", /api\.stripe\.com/, () => jsonRes(200, { id: "x" }))]);
  setEnv({ STRIPE_TEST_KEY: "rk_test_x" });
  try {
    await stripe("POST", "/v2/core/accounts", { a: { b: true }, c: undefined }, { live: false, idempotencyKey: "k" });
    assertEquals([f.calls[0].headers.get("content-type"), f.calls[0].body], ["application/json", { a: { b: true } }]);
  } finally {
    f.restore();
    setEnv(null);
  }
});

Deno.test("the look of the card page: known values only, in Stripe's words", () => {
  assertEquals(cleanLook({ background: "#171717", button: "red", corners: "pill", font: "comic", logo: "http://x.test/a.png", extra: 1 }), { background: "#171717", corners: "pill" });
  assertEquals(cleanLook({ corners: "constructor" }), {});
  assertEquals([branding({}), branding(null), branding("x")], [undefined, undefined, undefined]);
  assertEquals(compact(branding({ button: "#F70206", corners: "square", logo: "https://x.test/a.png", icon: "https://x.test/i.png" })), { button_color: "#F70206", border_style: "rectangular", logo: { type: "url", url: "https://x.test/a.png" }, icon: { type: "url", url: "https://x.test/i.png" } });
});

Deno.test("signatures: right secret, right body, not old", async () => {
  const now = 1_800_000_000_000, t = now / 1000, body = '{"a":1}';
  const v1 = await hmacHex("whsec_a", `${t}.${body}`);
  assert(await verifySignature(`t=${t},v0=zz,v1=bad,v1=${v1}`, body, "whsec_a", now));
  assert(!await verifySignature(`t=${t},v1=${v1}`, body + " ", "whsec_a", now));
  assert(!await verifySignature(`t=${t},v1=${v1}`, body, "whsec_b", now));
  assert(!await verifySignature(`t=${t},v1=${v1}`, body, "", now));
  assert(!await verifySignature(`t=${t},v1=${v1}`, body, "whsec_a", now + 301_000));
  assert(!await verifySignature(null, body, "whsec_a", now));
});

Deno.test("a test key never works for live, and the other way round", () => {
  setEnv({ STRIPE_TEST_KEY: "rk_live_x", STRIPE_LIVE_KEY: "rk_test_x" });
  assertEquals([hasKey(false), hasKey(true)], [false, false]);
  setEnv({ STRIPE_TEST_KEY: " rk_test_x\n", STRIPE_LIVE_KEY: "sk_live_x" });
  assertEquals([hasKey(false), hasKey(true)], [true, true]);
  setEnv(null);
});

Deno.test("a Stripe write carries the version, the account and an idempotency key; 4xx is final, 5xx is not", async () => {
  let answer = () => jsonRes(200, { id: "x" });
  const f = installFetch([on("POST", /api\.stripe\.com/, () => answer())]);
  setEnv({ STRIPE_TEST_KEY: "rk_test_x" });
  try {
    await stripe("POST", "/v1/refunds", { amount: 5 }, { live: false, account: "acct_1", idempotencyKey: "k" });
    const h = f.calls[0].headers;
    assertEquals([h.get("stripe-version"), h.get("stripe-account"), h.get("idempotency-key")], [STRIPE_VERSION, "acct_1", "k"]);
    await assertRejects(() => stripe("POST", "/v1/refunds", {}, { live: false }), Error, "idempotency");
    answer = () => jsonRes(400, { error: { message: "no", code: "c" } });
    await assertRejects(() => stripe("POST", "/v1/refunds", {}, { live: false, idempotencyKey: "k" }), StripeError, "no");
    answer = () => jsonRes(500, {});
    const e = await assertRejects(() => stripe("POST", "/v1/refunds", {}, { live: false, idempotencyKey: "k" }), Error);
    assert(!(e instanceof StripeError));
  } finally {
    f.restore();
  }
});

Deno.test("only complete + paid is paid", () => {
  const pi = { id: "pi_1", latest_charge: { payment_method_details: { card: { brand: "visa", last4: "4242" } } } };
  assertEquals(readSession({ status: "complete", payment_status: "paid", amount_total: 10, currency: "usd", payment_intent: pi }),
    { state: "paid", amount: 10, currency: "usd", payment_id: "pi_1", card: { brand: "Visa", last4: "4242", label: "Visa ···· 4242" } });
  assertEquals(readSession({ status: "complete", payment_status: "unpaid" }).state, "open");
  assertEquals(readSession({ status: "open", payment_status: "unpaid" }).state, "open");
  assertEquals(readSession({ status: "expired", payment_status: "unpaid" }).state, "expired");
});

Deno.test("accounts: the restaurant pays Stripe's fee and Stripe carries the losses", () => {
  const a = accountRequest({ id: "m", slug: "x", name: "X", owner_email: "o@x.test" }, { business_type: "company", legal_name: "X LLC", tax_id: "12-3456789", phone: "(313) 555-0100", statement_name: "PRIME*29" });
  assertEquals(a, {
    display_name: "X", contact_email: "o@x.test", contact_phone: "+13135550100", dashboard: "full",
    identity: { country: "US", entity_type: "company", business_details: { registered_name: "X LLC", id_numbers: [{ type: "us_ein", value: "123456789" }] } },
    configuration: { merchant: { capabilities: { card_payments: { requested: true } }, mcc: "5812", support: { phone: "+13135550100" }, statement_descriptor: { descriptor: "PRIME29" } } },
    defaults: { currency: "usd", responsibilities: { fees_collector: "stripe", losses_collector: "stripe" }, profile: { doing_business_as: "X" } },
    metadata: { restaurant: "x", merchant_id: "m" },
  });
  // nothing known but the name: the owner's form asks for the rest
  assertEquals(accountRequest({ id: "m", slug: "x", name: "X", owner_email: "o@x.test" }, {}).identity, { country: "US" });
  assertEquals(accountRequest({ id: "m", slug: "x", name: "X", owner_email: "o@x.test" }, { business_type: "individual", tax_id: "1" }).identity, { country: "US", entity_type: "individual" });
  assertEquals(readAccount({ charges_enabled: true, requirements: { currently_due: ["a", "b"], past_due: ["a"] } }).requirements, ["a", "b"]);
});

Deno.test("return addresses: https, or localhost while developing", () => {
  assertEquals(["https://a.test/x?y=1", "http://localhost:3000", "http://a.test", "javascript:alert(1)", "https://u:p@a.test", "", null].map(goodUrl), [true, true, false, false, false, false, false]);
});

Deno.test("no access key, wrong shape of key, unsigned webhook, foreign tick: refused before any work", async () => {
  const f = installFetch([rpcRoute("pay_app_by_key", () => null), rpcRoute("internal_token_ok", () => false)]);
  try {
    assertEquals((await handler(post(`${DB}/functions/v1/pay`, {}))).status, 401);
    assertEquals((await handler(post(`${DB}/functions/v1/pay`, {}, { authorization: "Bearer hello" }))).status, 401);
    assertEquals(f.calls.length, 0);
    assertEquals((await handler(post(`${DB}/functions/v1/pay/webhook`, { id: "evt" }))).status, 400);
    assertEquals((await handler(post(`${DB}/functions/v1/pay/tick`, {}, { "x-internal-token": "y".repeat(40) }))).status, 401);
    assertEquals((await handler(post(`${DB}/functions/v1/pay/admin`, { action: "home" }))).status, 403);
  } finally {
    f.restore();
  }
});

Deno.test("the plug: errors keep their code, and updates need the right signature", async () => {
  const f = installFetch([on("POST", /\/pay$/, () => jsonRes(409, { error: "Not yet.", code: "restaurant_not_ready" }))]);
  try {
    const e = await assertRejects(() => new PayClient("https://x.test/pay/", "k").take({ restaurant: "a", amount: 1, reference: "r", return_url: "https://a.test" }), PayError, "Not yet.");
    assertEquals(e.code, "restaurant_not_ready");
  } finally {
    f.restore();
  }
  const raw = '{"type":"payment.paid","payment":{}}', t = Math.floor(Date.now() / 1000);
  assertEquals((await readUpdate(raw, `t=${t},v1=${await hmacHex("s", `${t}.${raw}`)}`, "s"))?.type, "payment.paid");
  assertEquals(await readUpdate(raw, `t=${t},v1=${await hmacHex("x", `${t}.${raw}`)}`, "s"), null);
});
