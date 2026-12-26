// Payment service, end to end: the real Edge Functions (pay, pcd-pay, demo-shop, toast-orders) and the real database,
// with stand-ins for Stripe and Toast that keep state and honour idempotency keys. Nothing leaves the machine.
//
//   deno run --allow-run --allow-env supabase/tests/payments_e2e.ts "postgresql://postgres@127.0.0.1:5432/scratch_db"
//
// Use a throwaway database made from the migrations and the seed (supabase/local/run_local.sh): this writes to it.
// PSQL=<path> when psql is not on the PATH. A clean run ends with "PAYMENTS E2E: ALL CHECKS PASSED".
import { handler as demoShop } from "../functions/demo-shop/handler.ts";
import { handler as pay } from "../functions/pay/handler.ts";
import { handler as pcdPay } from "../functions/pcd-pay/handler.ts";
import { handler as toastOrders } from "../functions/toast-orders/handler.ts";
import { setHttpRuntime } from "../functions/_shared/http.ts";
import { setEnv } from "../functions/_shared/platform.ts";
import { hmacHex, STRIPE_VERSION } from "../functions/_shared/stripe.ts";

// deno-lint-ignore no-explicit-any
type Any = any;
const dbUrl = Deno.args[0];
if (!dbUrl) throw new Error("Give the address of a throwaway database.");
if (!/127\.0\.0\.1|localhost/.test(dbUrl)) throw new Error("Only a local throwaway database.");

// ---- database: one psql kept open; every query answers with one line of JSON ---------------------------
const psql = new Deno.Command(Deno.env.get("PSQL") ?? "psql", {
  args: ["-X", "-q", "-t", "-A", "-d", dbUrl],
  env: { PGCLIENTENCODING: "UTF8", PGOPTIONS: "-c client_min_messages=warning" },
  stdin: "piped",
  stdout: "piped",
  stderr: "inherit",
}).spawn();
const writer = psql.stdin.getWriter();
const reader = psql.stdout.pipeThrough(new TextDecoderStream()).getReader();
let buffer = "", turn: Promise<unknown> = Promise.resolve(), n = 0;
function raw(sql: string): Promise<string> {
  const run = async () => {
    const mark = `~~${++n}~~`;
    await writer.write(new TextEncoder().encode(`${sql}\n\\echo ${mark}\n`));
    while (!buffer.includes(mark)) {
      const { value, done } = await reader.read();
      if (done) throw new Error("psql stopped");
      buffer += value;
    }
    const i = buffer.indexOf(mark);
    const out = buffer.slice(0, i).trim();
    buffer = buffer.slice(i + mark.length);
    return out;
  };
  return (turn = turn.then(run, run)) as Promise<string>;
}
const lit = (v: unknown) => (v === null || v === undefined ? "null" : `'${String(v).replaceAll("'", "''")}'`);
const sql = async <T = Any>(q: string): Promise<T> => JSON.parse((await raw(`select coalesce(to_jsonb((${q})), 'null'::jsonb);`)) || "null");
const exec = async (q: string) => {
  const out = await raw(`do $x$ begin ${q} end $x$; select 'ok';`);
  if (out !== "ok") throw new Error(`sql failed: ${q}`);
};
await raw(`create function pg_temp.call(f text, j jsonb) returns jsonb language plpgsql as $f$
declare args text; r jsonb;
begin
  select string_agg(format('%I => %s', a.name, case when a.typ = 'jsonb'::regtype then format('nullif($1 -> %L, ''null'')', a.name) else format('($1 ->> %L)::%s', a.name, a.typ::regtype) end), ', ')
    into args from pg_proc p, unnest(p.proargnames, p.proargtypes::oid[]) as a(name, typ) where p.pronamespace = 'public'::regnamespace and p.proname = f and j ? a.name;
  execute format('select to_jsonb(public.%I(%s))', f, coalesce(args, '')) into r using j;
  return jsonb_build_object('ok', true, 'data', r);
exception when others then return jsonb_build_object('ok', false, 'message', sqlerrm, 'code', sqlstate);
end $f$;`);
const call = (f: string, args: unknown): Promise<Any> => sql(`pg_temp.call(${lit(f)}, ${lit(JSON.stringify(args))}::jsonb)`);
const db = async (f: string, args: unknown = {}): Promise<Any> => {
  const r = await call(f, args);
  if (!r.ok) throw new Error(`${f}: ${r.message}`);
  return r.data;
};

// ---- Stripe, standing in -------------------------------------------------------------------------------
const stripe = {
  accounts: {} as Record<string, Any>,
  sessions: {} as Record<string, Any>,
  intents: {} as Record<string, Any>,
  refunds: {} as Record<string, Any>,
  done: {} as Record<string, { body: string; res: Any }>,
  log: [] as { method: string; path: string; account: string | null; form: URLSearchParams }[],
  down: 0, // answer the next N calls with 500 after doing the work (the answer is lost)
  refundStatus: "succeeded",
  seq: 0,
};
const id = (p: string) => `${p}_${(++stripe.seq).toString().padStart(6, "0")}`;
const err = (status: number, message: string) => Response.json({ error: { message, code: "test" } }, { status });
function stripeApi(url: URL, method: string, headers: Headers, body: string): Response {
  const account = headers.get("stripe-account");
  // like the real one: /v2 takes JSON only, /v1 forms only
  const v2 = url.pathname.startsWith("/v2/");
  if (method === "POST" && headers.get("content-type") !== (v2 ? "application/json" : "application/x-www-form-urlencoded")) return err(400, "wrong content type");
  const f = new URLSearchParams(method === "GET" ? url.search : v2 ? "" : body);
  stripe.log.push({ method, path: url.pathname, account, form: f });
  if (headers.get("stripe-version") !== STRIPE_VERSION) return err(400, "wrong version");
  if (!/^Bearer rk_test_/.test(headers.get("authorization") ?? "")) return err(401, "wrong key");
  const key = headers.get("idempotency-key");
  if (method === "POST" && !key) return err(400, "no idempotency key");
  const saved = key ? stripe.done[key] : undefined;
  if (saved && saved.body !== body) return err(400, "Keys for idempotent requests can only be used with the same parameters");
  let res = saved?.res;
  if (!res) {
    res = stripeDo(url.pathname, method, f, account, v2 && body ? JSON.parse(body) : {});
    if (res instanceof Response) return res;
    if (key) stripe.done[key] = { body, res: structuredClone(res) };
  }
  if (stripe.down > 0) {
    stripe.down--;
    return err(500, "lost answer");
  }
  return Response.json(res);
}
function stripeDo(path: string, method: string, f: URLSearchParams, account: string | null, j: Any): Any {
  let m;
  if (path === "/v1/accounts" && method === "POST") return err(400, "Stripe no longer recommends Accounts v1 for new Connect integrations.");
  if (path === "/v2/core/accounts" && method === "POST") {
    const r = j.defaults?.responsibilities;
    if (r?.losses_collector !== "stripe" || r?.fees_collector !== "stripe" || j.dashboard !== "full" || !j.configuration?.merchant?.capabilities?.card_payments?.requested) return err(400, "bad account");
    const a = { id: id("acct"), details_submitted: false, charges_enabled: false, payouts_enabled: false, default_currency: "usd", requirements: { currently_due: ["external_account"], past_due: [] } };
    return stripe.accounts[a.id] = a;
  }
  if ((m = /^\/v1\/accounts\/(\w+)$/.exec(path))) return stripe.accounts[m[1]] ?? err(404, "no account");
  if (path === "/v2/core/account_links") return stripe.accounts[j.account] && j.use_case?.type === "account_onboarding" && /owner\.html#\w{64}$/.test(j.use_case.account_onboarding?.refresh_url) && /owner\.html\?back=1#\w{64}$/.test(j.use_case.account_onboarding?.return_url) ? { url: `https://connect.stripe.test/${j.account}` } : err(400, "bad link");
  if (!account || !stripe.accounts[account]) return err(400, "no such account");
  if (path === "/v1/checkout/sessions" && method === "POST") {
    if (f.has("payment_method_types[0]")) return err(400, "unknown parameter");
    if (!stripe.accounts[account].charges_enabled) return err(400, "account can't charge");
    if (f.get("branding_settings[logo][url]")?.includes("broken")) return err(400, "We could not load the logo.");
    const exp = Number(f.get("expires_at")), now = Date.now() / 1000;
    if (exp < now + 1800 || exp > now + 86400) return err(400, "expires_at out of range");
    const s = { id: id("cs_test"), account, status: "open", payment_status: "unpaid", currency: f.get("line_items[0][price_data][currency]"), amount_total: Number(f.get("line_items[0][price_data][unit_amount]")),
      metadata: { payment_ref: f.get("metadata[payment_ref]") }, payment_intent: null, url: "" };
    s.url = `https://checkout.stripe.test/${s.id}`;
    return stripe.sessions[s.id] = s;
  }
  if ((m = /^\/v1\/checkout\/sessions\/(\w+)(\/expire)?$/.exec(path))) {
    const s = stripe.sessions[m[1]];
    if (!s || s.account !== account) return err(404, "no session");
    if (m[2]) {
      if (s.status !== "open") return err(400, "session is not open");
      s.status = "expired";
    }
    return { ...s, payment_intent: s.payment_intent ? stripe.intents[s.payment_intent] : null };
  }
  if (path === "/v1/refunds" && method === "POST") {
    const pi = stripe.intents[f.get("payment_intent")!];
    const amount = Number(f.get("amount"));
    if (!pi || pi.account !== account) return err(404, "no payment");
    const gone = refundsOf(pi.id).filter((r) => r.status !== "failed").reduce((x, r) => x + r.amount, 0);
    if (gone + amount > pi.amount) return err(400, "Refund amount is greater than unrefunded amount");
    const r = { id: id("re"), payment_intent: pi.id, amount, status: stripe.refundStatus, metadata: { refund_ref: f.get("metadata[refund_ref]") }, failure_reason: null };
    return stripe.refunds[r.id] = r;
  }
  if (path === "/v1/refunds") return { data: refundsOf(f.get("payment_intent")!) };
  return err(404, `unknown ${method} ${path}`);
}
const refundsOf = (pi: string) => Object.values(stripe.refunds).filter((r) => r.payment_intent === pi);
/** The guest pays on Stripe's page. */
function payOnPage(url: string, amount?: number) {
  const s = stripe.sessions[url.split("/").pop()!];
  if (s.status !== "open") return false;
  const pi = { id: id("pi"), account: s.account, amount: amount ?? s.amount_total, latest_charge: { payment_method_details: { card: { brand: "visa", last4: "4242" } } } };
  stripe.intents[pi.id] = pi;
  Object.assign(s, { status: "complete", payment_status: "paid", payment_intent: pi.id, amount_total: pi.amount });
  return s;
}
async function stripeSends(type: string, account: string, object: Any, o: { id?: string; secret?: string; live?: boolean; at?: number } = {}) {
  const body = JSON.stringify({ id: o.id ?? id("evt"), type, livemode: o.live ?? false, account, data: { object } });
  const t = o.at ?? Math.floor(Date.now() / 1000);
  return await pay(new Request("https://db.test/functions/v1/pay/webhook", { method: "POST", body, headers: { "stripe-signature": `t=${t},v1=${await hmacHex(o.secret ?? "whsec_test_e2e", `${t}.${body}`)}` } }));
}
const sessionEvent = (s: Any) => ({ id: s.id, metadata: s.metadata, url: s.url });

// ---- Toast, standing in ----------------------------------------------------------------------------------
const toast = { price: 0, prices: 0, orders: [] as Any[], pricesDown: false };

// ---- the network -----------------------------------------------------------------------------------------
let appDown = false, updates = 0;
const other: Any[] = []; // updates another app received
globalThis.fetch = (async (input: Any, init?: RequestInit) => {
  const url = new URL(typeof input === "string" ? input : input.url ?? input.href);
  const method = String(init?.method ?? "GET").toUpperCase();
  const headers = new Headers(init?.headers);
  const body = typeof init?.body === "string" ? init.body : "";
  if (url.host === "api.stripe.com") return stripeApi(url, method, headers, body);
  if (url.host === "other-app.test") {
    other.push({ body, sig: headers.get("pay-signature") });
    return new Response(null, { status: appDown ? 503 : 204 });
  }
  if (url.host.endsWith("toasttab.com")) {
    if (/login$/.test(url.pathname)) return Response.json({ token: { accessToken: "t", expiresIn: 9999 } });
    if (url.pathname === "/orders/v2/prices") {
      toast.prices++;
      return toast.pricesDown ? Response.json({ message: "down" }, { status: 503 }) : Response.json({ checks: [{ totalAmount: toast.price / 100 }] });
    }
    if (url.pathname === "/orders/v2/orders") {
      toast.orders.push(JSON.parse(body));
      return Response.json({ guid: crypto.randomUUID() });
    }
    return Response.json([]);
  }
  if (url.host === "db.test") {
    const p = url.pathname;
    if (p.startsWith("/functions/v1/")) {
      const f = { "pay": pay, "pcd-pay": pcdPay, "demo-shop": demoShop, "toast-orders": toastOrders }[p.split("/")[3]];
      if (p.includes("pcd-pay")) {
        updates++;
        if (appDown) return new Response(null, { status: 503 });
      }
      return await f!(new Request(url, { method, headers, body: method === "GET" ? undefined : body }));
    }
    if (p === "/auth/v1/user") return headers.get("authorization") === `Bearer ${STAFF}` ? Response.json({ id: STAFF_ID }) : headers.get("authorization") === `Bearer ${STRANGER}` ? Response.json({ id: STRANGER_ID }) : new Response(null, { status: 401 });
    if (p.startsWith("/rest/v1/rpc/")) {
      const r = await call(p.split("/").pop()!, JSON.parse(body || "{}"));
      return r.ok ? Response.json(r.data) : Response.json({ message: r.message, code: r.code }, { status: 400 });
    }
    const [[col, v]] = [...url.searchParams].filter(([k]) => k !== "select");
    const table = p.split("/").pop()!;
    if (method === "PATCH") {
      const [[k, x]] = Object.entries(JSON.parse(body));
      await exec(`update public.${table} set ${k} = ${lit(x)} where ${col}::text = ${lit(v.replace(/^eq\./, ""))};`);
    }
    return Response.json(await sql(`select coalesce(jsonb_agg(t), '[]') from public.${table} t where ${col}::text = ${lit(v.replace(/^eq\./, ""))}`));
  }
  throw new Error(`unexpected ${method} ${url}`);
}) as typeof fetch;
setHttpRuntime({ sleep: async () => {}, random: () => 0 });
setEnv({ SUPABASE_URL: "https://db.test", SUPABASE_SERVICE_ROLE_KEY: "service", STRIPE_TEST_KEY: "rk_test_x", STRIPE_TEST_WEBHOOK_SECRET: "whsec_test_e2e", STRIPE_LIVE_WEBHOOK_SECRET: "whsec_live_e2e", PAY_PAGES_URL: "https://pages.test/payments" });

/** Run what the database asked pg_net to send (its own calls to our functions). */
let drained = await sql<number>("select coalesce(max(id), 0) from net.http_request_queue");
async function drain() {
  for (;;) {
    const list = await sql<Any[]>(`select coalesce(jsonb_agg(jsonb_build_object('id', id, 'url', url, 'headers', headers, 'body', body) order by id), '[]') from net.http_request_queue where id > ${drained}`);
    if (!list.length) return;
    for (const c of list) {
      drained = c.id;
      if (/\/(pay|pcd-pay|toast-orders)(\/|$)/.test(c.url)) await fetch(c.url, { method: "POST", headers: c.headers, body: JSON.stringify(c.body) }).then((r) => r.body?.cancel());
    }
  }
}
async function minute() {
  await raw("select pay.tick(), app.sweep_checkouts();");
  await drain();
}

// ---- helpers -----------------------------------------------------------------------------------------------
let checks = 0;
function ok(cond: unknown, msg: string) {
  if (!cond) {
    console.error(`CHECK FAILED: ${msg}`);
    Deno.exit(1);
  }
  checks++;
  console.log(`ok  ${msg}`);
}
const STAFF_ID = "a5000000-0000-4000-8000-000000000001", STRANGER_ID = "a5000000-0000-4000-8000-000000000002";
const STAFF = "a.b.staff", STRANGER = "a.b.stranger";
const BRAND = "b0000000-0000-4000-8000-000000000003", STORE = "e0000000-0000-4000-8000-000000000001";
const req = async (f: (r: Request) => Promise<Response>, path: string, body: unknown, auth?: string, method = "POST") => {
  const r = await f(new Request(`https://db.test/functions/v1/${path}`, { method, headers: { "content-type": "application/json", ...(auth ? { authorization: `Bearer ${auth}` } : {}) }, body: method === "GET" ? undefined : JSON.stringify(body) }));
  return { status: r.status, ...(await r.json()) } as Any;
};
const admin = (action: string, b: Any = {}, who = STAFF) => req(pay, "pay/admin", { action, live: false, ...b }, who);
const guest = (action: string, ref: string) => req(pcdPay, "pcd-pay", { action, session_ref: ref });

// ==== 1. our team sets everything up ==========================================================================
await exec(`insert into auth.users (instance_id, id, aud, role, email, encrypted_password, email_confirmed_at, raw_app_meta_data, raw_user_meta_data) values
  ('00000000-0000-0000-0000-000000000000', '${STAFF_ID}', 'authenticated', 'authenticated', 'team@pay.test', '', now(), '{}', '{}'),
  ('00000000-0000-0000-0000-000000000000', '${STRANGER_ID}', 'authenticated', 'authenticated', 'stranger@pay.test', '', now(), '{}', '{}');
  if not exists (select 1 from vault.secrets where name = 'platform:functions_url') then perform vault.create_secret('https://db.test/functions/v1', 'platform:functions_url', ''); end if;
  update vault.secrets set secret = 'https://db.test/functions/v1' where name = 'platform:functions_url' and false;`);
await raw("select pay.add_staff('team@pay.test', 'Team');");
await raw("select vault.update_secret((select id from vault.secrets where name = 'platform:functions_url'), 'https://db.test/functions/v1');");
ok((await admin("home", {}, STRANGER)).status === 403, "a login that isn't on the team can't open the admin page");
ok((await admin("home", {}, "nonsense")).status === 403, "no login, no admin page");
const add = await admin("merchant_add", { name: "Prime 29", owner_email: "owner@prime29.test", owner_name: "Pat" });
ok(add.merchant?.state === "WAITING_FOR_OWNER" && add.merchant.slug === "prime-29", "a restaurant is added and gets its Stripe account");
const m1 = add.merchant;
const link = await admin("owner_link", { id: m1.id });
const token = link.url.split("#")[1];
ok((await req(pay, "pay/owner", { token })).need_email && (await req(pay, "pay/owner", { token, email: "wrong@x.test" })).status === 403, "the owner page asks for the owner's email");
ok((await req(pay, "pay/owner", { token, email: "Owner@prime29.test ", action: "open" })).url.startsWith("https://connect.stripe.test/"), "the owner opens Stripe's form");
ok((await admin("merchant_save", { id: m1.id, accepting: true })).status === 400, "payments can't be switched on before the form is finished");
const app = await admin("app_save", { name: "PCD", update_url: "https://db.test/functions/v1/pcd-pay?action=update", merchants: [m1.id] });
ok(/^pay_test_/.test(app.access_key) && /^paysig_/.test(app.signing_secret), "PCD gets its own access key and signing secret");
const take = (b: Any = {}, key = app.access_key) => req(pay, "pay", { restaurant: "prime-29", amount: 2000, reference: `r-${crypto.randomUUID()}`, return_url: "https://app.test/back", ...b }, key);
ok((await take()).code === "restaurant_not_ready", "no payment before the restaurant is ready");
Object.assign(stripe.accounts[m1.provider_account_id], { details_submitted: true, charges_enabled: true, payouts_enabled: true, requirements: { currently_due: [], past_due: [] } });
await stripeSends("account.updated", m1.provider_account_id, { id: m1.provider_account_id });
const ready = (await admin("home")).merchants[0];
ok(ready.state === "READY" && ready.can_charge, "Stripe's update turns the restaurant Ready");
ok((await req(pay, "pay/owner", { token, email: "owner@prime29.test" })).status === 403, "the owner link closes once the form is done");

// ==== 2. another app, straight on the service ===================================================================
const m2 = (await admin("merchant_add", { name: "Corner Books", owner_email: "o@books.test" })).merchant;
Object.assign(stripe.accounts[m2.provider_account_id], { details_submitted: true, charges_enabled: true, payouts_enabled: true, requirements: {} });
await admin("merchant_check", { id: m2.id });
const shop = await admin("app_save", { name: "Books", update_url: "https://other-app.test/hook", merchants: [m2.id] });
ok((await take({}, shop.access_key)).code === "unknown_restaurant", "an app can only use its own restaurants");
ok((await take({}, "pay_test_" + "0".repeat(48))).status === 401, "a wrong access key is refused");
ok((await take({ amount: "20" })).status === 400 && (await take({ amount: 20.5 })).status === 400 && (await take({ return_url: "http://evil.test" })).status === 400, "bad amounts and addresses are refused");
const b1 = { restaurant: "corner-books", amount: 1500, reference: "book-1" };
const p1 = await take(b1, shop.access_key), p1again = await take(b1, shop.access_key);
ok(p1.status === 201 || p1.status === "waiting", "a payment starts");
ok(p1.payment_id === p1again.payment_id && p1.pay_url === p1again.pay_url, "asking twice gives the same payment, not two");
ok((await take({ ...b1, amount: 1600 }, shop.access_key)).code === "reference_used", "the same reference with another amount is refused");
ok((await req(pay, `pay/${p1.payment_id}`, null, app.access_key, "GET")).code === "unknown_payment", "one app can't see another app's payment");
const s1 = stripe.log.filter((l) => l.path === "/v1/checkout/sessions").at(-1)!;
ok(s1.account === m2.provider_account_id && s1.form.get("line_items[0][price_data][unit_amount]") === "1500" && s1.form.get("allowed_payment_method_types[0]") === "card", "the charge is made on the restaurant's own account, for the server's amount");
// each app's own look; one Stripe refuses never stops a payment
const looks = async (look: unknown, reference: string) => {
  await exec(`update pay.apps set look = '${JSON.stringify(look)}' where name = 'Books';`);
  const from = stripe.log.length, p = await take({ ...b1, reference }, shop.access_key);
  await req(pay, `pay/${p.payment_id}/cancel`, {}, shop.access_key);
  return { p, tries: stripe.log.slice(from).filter((l) => l.path === "/v1/checkout/sessions").map((l) => l.form) };
};
ok(s1.form.get("branding_settings[button_color]") === null, "an app without a look keeps the restaurant's own");
const look1 = await looks({ button: "#112233", corners: "pill" }, "look-1");
ok(look1.tries.length === 1 && look1.tries[0].get("branding_settings[button_color]") === "#112233" && look1.tries[0].get("branding_settings[border_style]") === "pill", "the card page gets the app's look");
const look2 = await looks({ logo: "https://x.test/broken.png" }, "look-2");
ok(!!look2.p.pay_url && look2.tries.length === 2 && look2.tries[1].get("branding_settings[logo][url]") === null, "a look Stripe refuses never stops a payment");
await looks({}, "look-3");
other.length = 0;
const paid1 = payOnPage(p1.pay_url);
ok((await stripeSends("checkout.session.completed", m2.provider_account_id, sessionEvent(paid1), { secret: "whsec_wrong" })).status === 400, "an unsigned event is refused");
ok((await stripeSends("checkout.session.completed", m2.provider_account_id, sessionEvent(paid1), { at: 1 })).status === 400, "an old event is refused");
appDown = true;
ok((await (await stripeSends("checkout.session.completed", m2.provider_account_id, sessionEvent(paid1), { id: "evt_same" })).json()).ok, "a signed event is accepted");
ok((await (await stripeSends("checkout.session.completed", m2.provider_account_id, sessionEvent(paid1), { id: "evt_same" })).json()).repeat, "the same event twice is handled once");
ok(other.length === 1, "the app is told (and was down)");
appDown = false;
await exec("update pay.updates set next_attempt_at = now() where delivered_at is null;");
await minute();
ok(other.length === 2 && JSON.parse(other[1].body).payment.status === "paid", "the update is sent again until the app answers");
const [t, v1] = [/t=(\d+)/.exec(other[1].sig)![1], /v1=(\w+)/.exec(other[1].sig)![1]];
ok(v1 === await hmacHex(shop.signing_secret, `${t}.${other[1].body}`), "the update is signed with the app's own secret");
const got = await req(pay, `pay/${p1.payment_id}`, null, shop.access_key, "GET");
ok(got.status === "paid" && got.card.last4 === "4242" && !JSON.stringify(got).includes("acct_"), "the app sees paid, the card's last four, and no Stripe ids");

// refunds
const r1 = await req(pay, `pay/${p1.payment_id}/refund`, { reference: "a", amount: 500 }, shop.access_key);
const r1b = await req(pay, `pay/${p1.payment_id}/refund`, { reference: "a", amount: 500 }, shop.access_key);
ok(r1.status === "succeeded" && r1.refund_id === r1b.refund_id && refundsOf(paid1.payment_intent).length === 1, "a repeated refund pays back once");
ok((await req(pay, `pay/${p1.payment_id}/refund`, { reference: "b", amount: 1001 }, shop.access_key)).code === "too_much", "never more than was paid");
stripe.down = 2; // the refund happens but its answer is lost
const r2 = await req(pay, `pay/${p1.payment_id}/refund`, { reference: "c" }, shop.access_key);
ok(r2.status === "pending" && refundsOf(paid1.payment_intent).length === 2, "a lost refund answer stays pending");
await exec("update pay.refunds set updated_at = now() - interval '5 minutes' where status = 'pending';");
await minute();
const full = await req(pay, `pay/${p1.payment_id}`, null, shop.access_key, "GET");
ok(full.status === "refunded" && full.refunded_amount === 1500 && refundsOf(paid1.payment_intent).length === 2, "the minute job finds it at Stripe and does not refund twice");

// time runs out, and money that lands anyway
const late = await take({ ...b1, reference: "book-late" }, shop.access_key);
await exec(`update pay.payments set expires_at = now() - interval '1 second' where ref = '${late.payment_id}';`);
await minute();
ok((await req(pay, `pay/${late.payment_id}`, null, shop.access_key, "GET")).status === "expired" && !payOnPage(late.pay_url), "when time is up Stripe's page is closed too");
const late2 = await take({ ...b1, reference: "book-late-2" }, shop.access_key);
await exec(`update pay.payments set status = 'expired' where ref = '${late2.payment_id}';`); // closed here while the page was still open
const paidLate = payOnPage(late2.pay_url);
await stripeSends("checkout.session.completed", m2.provider_account_id, sessionEvent(paidLate));
const l2 = await req(pay, `pay/${late2.payment_id}`, null, shop.access_key, "GET");
ok(l2.late && l2.refunded_amount === 1500 && refundsOf(paidLate.payment_intent).length === 1, "money that lands after closing goes straight back");
const odd = await take({ ...b1, reference: "book-odd" }, shop.access_key);
const paidOdd = payOnPage(odd.pay_url, 900);
await stripeSends("checkout.session.completed", m2.provider_account_id, sessionEvent(paidOdd));
ok((await req(pay, `pay/${odd.payment_id}`, null, shop.access_key, "GET")).refunded_amount === 900 && refundsOf(paidOdd.payment_intent)[0].amount === 900, "a wrong amount is never accepted and goes back in full");
stripe.down = 2;
const lost = await take({ ...b1, reference: "book-lost" }, shop.access_key);
const lost2 = await take({ ...b1, reference: "book-lost" }, shop.access_key);
ok(lost.code === "try_again" && lost2.pay_url && Object.values(stripe.sessions).filter((s) => s.metadata.payment_ref === lost2.payment_id).length === 1, "a lost answer while opening the page gives the same page, not a second one");
ok((await req(pay, `pay/${lost2.payment_id}/cancel`, {}, shop.access_key)).status === "expired" && !payOnPage(lost2.pay_url), "cancel closes the page");
const dash = await take({ ...b1, reference: "book-dash" }, shop.access_key);
const paidDash = payOnPage(dash.pay_url);
await req(pay, `pay/${dash.payment_id}`, null, shop.access_key, "GET");
const reD = { id: id("re"), payment_intent: paidDash.payment_intent, amount: 400, status: "succeeded", metadata: {} };
stripe.refunds[reD.id] = reD;
await stripeSends("refund.updated", m2.provider_account_id, reD);
ok((await req(pay, `pay/${dash.payment_id}`, null, shop.access_key, "GET")).refunded_amount === 400, "a refund made in Stripe's own dashboard is noticed");
await stripeSends("charge.dispute.created", m2.provider_account_id, { id: "dp_1", payment_intent: paidDash.payment_intent, status: "needs_response", reason: "fraudulent", amount: 1500, evidence_details: { due_by: 1800000000 } });
ok((await admin("home")).attention.disputes.length === 1, "a dispute shows on the admin page");
ok((await admin("refund", { payment_id: dash.payment_id, amount: 100, request_id: "x1" })).status === "succeeded", "the team can refund from the admin page");
ok((await admin("payments", { search: "book-dash" })).payments[0].refunded_amount === 500, "the payment list shows it");

// demo shop
await admin("demo_setup");
const ds = await req(demoShop, "demo-shop", { action: "shop" });
ok(ds.ready && ds.restaurants.length === 2, "the demo shop is set up from the admin page");
const dp = await req(demoShop, "demo-shop", { action: "buy", restaurant: "corner-books", item: "mug", price: 1 });
payOnPage(dp.pay_url);
ok(dp.amount === 1200 && (await req(demoShop, "demo-shop", { action: "status", payment_id: dp.payment_id })).status === "paid", "the demo shop sells a mug at its own price");
ok((await admin("home", { live: true })).merchants.length === 0 && (await admin("merchant_add", { live: true, name: "Real one", owner_email: "a@b.test" })).status === 503, "test and live are apart, and live waits for its key");

// ==== 3. PCD, plugged in =======================================================================================
await exec(`insert into integration_connections (brand_id, store_id, provider, mode, status, settings) values ('${BRAND}', null, 'PAYMENTS', 'SANDBOX', 'CONNECTED', '{"restaurants":{"${STORE}":"prime-29"}}');
  perform vault.create_secret('${app.access_key}', 'e2e-key', ''); perform vault.create_secret('${app.signing_secret}', 'e2e-sig', '');
  insert into integration_secret_refs (brand_id, store_id, provider, key, vault_secret_id, hint)
    select '${BRAND}', null, 'PAYMENTS', case name when 'e2e-key' then 'access_key' else 'signing_secret' end, id, '' from vault.secrets where name in ('e2e-key', 'e2e-sig');`);
const items = await sql<Any[]>(`select jsonb_agg(jsonb_build_object('catalog_item_id', id, 'quantity', 1)) from catalog_items where brand_id = '${BRAND}' and name in ('Truffle Fries', 'Lobster Mac & Cheese') and is_active and app.item_at_store(store_ids, '${STORE}')`);
await raw(`select set_config('request.jwt.claims', '{"role":"anon"}', false), set_config('request.headers', '{"x-brand-id":"${BRAND}"}', false);`);
const gus = await sql<string>(`public.create_guest_session('${BRAND}', 'Gus Guest', '(248) 555-0199', 'gus@guest.test', 'device-e2e') ->> 'token'`);
let k = 0;
const place = async (x: Any = {}) => (await db("place_order", { p_payload: { brand_id: BRAND, store_id: STORE, idempotency_key: `e2e-${++k}`, fulfillment_mode: "PICKUP", tip_percent: 18, guest_token: gus, items, ...x } })) as Any;
const order = (o: string) => sql(`select to_jsonb(x) from orders x where id = '${o}'`);
const st = async (ref: string) => (await db("checkout_status", { p_session_ref: ref })) as Any;

const o1 = await place();
const ref1 = o1.checkout.session_ref;
ok(o1.checkout.provider === "PAYMENTS" && o1.checkout.mode === "SANDBOX" && (await order(o1.id)).status === "PENDING_PAYMENT", "a PCD order waits for the payment service");
const c1 = await guest("create", ref1);
ok(c1.checkout_url?.startsWith("https://checkout.stripe.test/") && (await guest("create", ref1)).checkout_url === c1.checkout_url, "the app gets Stripe's page, and the same one again");
ok((await guest("verify", ref1)).state === "PENDING", "not paid yet: the order keeps waiting");
const sx = payOnPage(c1.checkout_url);
await stripeSends("checkout.session.completed", m1.provider_account_id, sessionEvent(sx));
const a1 = await order(o1.id);
ok(a1.status === "RECEIVED" && a1.total_cents === stripe.intents[sx.payment_intent].amount, "Stripe says paid → the kitchen gets the order, for the full amount");
ok((await st(ref1)).status === "PAID" && (await sql(`select method_label from payment_intents where order_id = '${o1.id}'`)) === "Visa ···· 4242", "the order shows the card");
await stripeSends("checkout.session.completed", m1.provider_account_id, sessionEvent(sx));
await guest("verify", ref1);
ok((await sql(`select count(*) from order_status_events where order_id = '${o1.id}' and to_status = 'RECEIVED'`)) === 1, "the order is released once");

// refund from PCD Kitchen
const csId = await sql<string>(`select id from payment_checkout_sessions where session_ref = '${ref1}'`);
const refundCall = (amount: number) =>
  sql(`select to_jsonb(app.refund_create('${BRAND}', '${STORE}', '${o1.id}', '${csId}', null, ${amount}, 'PARTIAL', 'FOOD_QUALITY', null, null, null))`);
const rf = await refundCall(300);
ok(rf.refund_method === "PAY_API" && rf.psp_refund_status === "PENDING", "a refund in PCD Kitchen goes to the card by itself");
await drain();
ok((await sql(`select psp_refund_status from order_refunds_and_disputes where id = '${rf.id}'`)) === "SUCCEEDED" && refundsOf(sx.payment_intent)[0].amount === 300, "Stripe refunds it and PCD Kitchen says so");
// a dispute, and how it ended, both reach PCD
const disputeSays = async (type: string, status: string) => {
  await stripeSends(type, m1.provider_account_id, { id: "dp_pcd", payment_intent: sx.payment_intent, status, reason: "fraudulent", amount: 300 });
  await drain();
  return await sql<string>("select string_agg(ok::text || ':' || summary, '|' order by created_at desc) from integration_runs where kind = 'DISPUTE'");
};
ok(/^false:A guest disputes/.test(await disputeSays("charge.dispute.created", "needs_response")), "PCD hears about a dispute");
ok(/^true:.*keeps the money/.test(await disputeSays("charge.dispute.closed", "won")), "PCD hears that the dispute was won");
stripe.refundStatus = "pending";
const rf2 = await refundCall(200);
await drain();
ok((await sql(`select psp_refund_status from order_refunds_and_disputes where id = '${rf2.id}'`)) === "PENDING", "a slow refund stays on its way");
const re2 = refundsOf(sx.payment_intent)[1];
re2.status = "failed";
await stripeSends("refund.failed", m1.provider_account_id, re2);
const f2 = await sql(`select to_jsonb(x) from order_refunds_and_disputes x where id = '${rf2.id}'`);
ok(f2.refund_method === "MANUAL" && !f2.resolved_at, "a refund the bank refuses is handed to staff");
stripe.refundStatus = "succeeded";

// the guest walks away, or time runs out
const o2 = await place();
const c2 = await guest("create", o2.checkout.session_ref);
await db("checkout_cancel", { p_session_ref: o2.checkout.session_ref });
await drain();
ok((await order(o2.id)).status === "CANCELLED" && (await st(o2.checkout.session_ref)).status === "CANCELLED" && !payOnPage(c2.checkout_url), "cancelling closes Stripe's page and the order");
const o3 = await place();
const c3 = await guest("create", o3.checkout.session_ref);
await exec(`update payment_checkout_sessions set expires_at = now() - interval '1 second' where session_ref = '${o3.checkout.session_ref}'; update pay.payments set expires_at = now() - interval '1 second' where reference = '${o3.checkout.session_ref}';`);
await minute();
ok((await st(o3.checkout.session_ref)).status === "EXPIRED" && (await order(o3.id)).status === "CANCELLED" && !payOnPage(c3.checkout_url), "time runs out on both sides together");
const o4 = await place();
const c4 = await guest("create", o4.checkout.session_ref);
const s4 = payOnPage(c4.checkout_url);
await exec(`update orders set status = 'CANCELLED' where id = '${o4.id}';`); // staff cancelled while the guest was paying
await stripeSends("checkout.session.completed", m1.provider_account_id, sessionEvent(s4));
await drain();
ok(refundsOf(s4.payment_intent).length === 1 && refundsOf(s4.payment_intent)[0].amount === stripe.intents[s4.payment_intent].amount, "paid for an order that was already cancelled: refunded in full, once");
const o5 = await place();
const c5 = await guest("create", o5.checkout.session_ref);
appDown = true;
payOnPage(c5.checkout_url);
await stripeSends("checkout.session.completed", m1.provider_account_id, { id: stripe.sessions[c5.checkout_url.split("/").pop()!].id, metadata: {} });
ok((await order(o5.id)).status === "PENDING_PAYMENT", "PCD was down when the update came");
appDown = false;
await guest("verify", o5.checkout.session_ref);
ok((await order(o5.id)).status === "RECEIVED", "coming back to the app checks again and releases the order");

// a table deposit
await exec(`update integration_connections set mode = 'SIMULATED', settings = settings || jsonb_build_object('slot_minutes', 15, 'lead_minutes', 60, 'days_ahead', 60, 'max_party', 10, 'deposit_cents_per_guest', 2500,
  'last_seating_before_close', 60, 'refund_window_hours', 24, 'service_hours', (select jsonb_object_agg(d::text, jsonb_build_array('17:00', '23:00')) from generate_series(0, 6) d))
  where store_id = '${STORE}' and provider = 'OPENTABLE';`);
const day = await sql<string>("select ((now() at time zone 'America/Detroit')::date + 9)::text");
const slots = (await db("reservation_availability", { p_store_id: STORE, p_date: day, p_party_size: 2 })).slots as Any[];
const rsv = await db("book_reservation", { p: { brand_id: BRAND, store_id: STORE, party_size: 2, start_at: slots.find((x) => x.available !== false).start_at ?? slots[0].start_at, idempotency_key: "e2e-table", guest_token: gus } }) as Any;
ok(rsv.status === "PENDING_PAYMENT" && rsv.checkout.provider === "PAYMENTS" && rsv.checkout.amount_cents === 5000, "a table deposit waits for the payment service");
const cd = await guest("create", rsv.checkout.session_ref);
const sd = payOnPage(cd.checkout_url);
await stripeSends("checkout.session.completed", m1.provider_account_id, sessionEvent(sd));
const table = () => sql(`select to_jsonb(r) from reservations r where id = '${rsv.id}'`);
ok((await table()).status === "CONFIRMED" && (await table()).deposit_status === "PAID", "deposit paid → the table is booked");
await db("cancel_reservation", { p_reservation_id: rsv.id, p_guest_token: gus });
ok((await table()).deposit_status === "REFUND_PENDING", "cancelled in time → the deposit is on its way back");
await drain();
ok((await table()).deposit_status === "REFUNDED" && refundsOf(sd.payment_intent)[0].amount === 5000, "Stripe refunds the deposit and the booking says so");

// forged updates
const forged = await pcdPay(new Request("https://db.test/functions/v1/pcd-pay?action=update", { method: "POST", headers: { "pay-signature": "t=1,v1=0" }, body: JSON.stringify({ type: "payment.paid", payment: { status: "paid", reference: o2.checkout.session_ref } }) }));
ok(forged.status === 401, "a forged update is refused");
ok((await req(pcdPay, "pcd-pay", { action: "refund", refund_id: rf.id })).status === 401, "only the database can ask PCD's plug for a refund");
await exec(`update integration_connections set mode = 'PRODUCTION' where brand_id = '${BRAND}' and provider = 'PAYMENTS';`);
const o6 = await place();
ok(/isn't available/.test((await guest("create", o6.checkout.session_ref)).error), "a test key can't be used for Live");
await exec(`update integration_connections set mode = 'SANDBOX' where brand_id = '${BRAND}' and provider = 'PAYMENTS';`);

// Toast's price, and the order in Toast
const g = () => crypto.randomUUID();
await exec(`update integration_connections set mode = 'SANDBOX', settings = settings || '{"dining_options":{"PICKUP":"${g()}"},"other_payment_guid":"${g()}"}' where brand_id = '${BRAND}' and provider = 'TOAST' and store_id is null;
  update pos_integrations set environment = 'SANDBOX' where brand_id = '${BRAND}';
  update stores set toast_restaurant_guid = '${g()}' where id = '${STORE}' and toast_restaurant_guid is null;
  update catalog_items set toast_item_guid = gen_random_uuid() where brand_id = '${BRAND}' and toast_item_guid is null;
  update menu_groups set toast_group_guid = gen_random_uuid() where brand_id = '${BRAND}' and toast_group_guid is null;
  update integration_connections set settings = settings || '{"checkout_attaches_payment":true}' where brand_id = '${BRAND}' and provider = 'TOAST_CHECKOUT';
  insert into integration_secret_refs (brand_id, store_id, provider, key, vault_secret_id, hint) select '${BRAND}', null, 'TOAST', x, vault.create_secret('v', 'e2e-' || x, ''), '' from unnest(array['client_id', 'client_secret']) x on conflict do nothing;`);
const o7 = await place(), row7 = await order(o7.id);
toast.price = row7.total_cents - row7.tip_cents + 150;
const c7 = await guest("create", o7.checkout.session_ref);
ok(toast.prices === 1 && /price changed/.test(c7.error) && (await order(o7.id)).status === "CANCELLED", "Toast has another price: the card is not charged");
const o8 = await place();
toast.price -= 150;
const c8 = await guest("create", o8.checkout.session_ref);
ok(!!c8.checkout_url, "Toast agrees: the guest can pay");
const s8 = payOnPage(c8.checkout_url);
await stripeSends("checkout.session.completed", m1.provider_account_id, sessionEvent(s8));
await drain();
const row8 = await order(o8.id), sent = toast.orders.at(-1)?.checks[0].payments?.[0];
ok(sent?.type === "OTHER" && Math.round((sent.amount + sent.tipAmount) * 100) === row8.total_cents && row8.pos_status === "ACCEPTED", "the paid order goes to Toast with the payment on it");
toast.pricesDown = true;
const o9 = await place();
ok(!!(await guest("create", o9.checkout.session_ref)).checkout_url, "Toast can't answer: the guest can still pay, and staff see a note");

// switching back
await exec(`update integration_connections set mode = 'OFF' where brand_id = '${BRAND}' and provider = 'PAYMENTS';`);
const o10 = await place();
ok(o10.checkout.provider === "TOAST_CHECKOUT" && o10.checkout.mode === "SIMULATED", "switched off: the Toast checkout (test mode) is back");
const rf3 = await refundCall(100);
await drain();
ok((await sql(`select psp_refund_status from order_refunds_and_disputes where id = '${rf3.id}'`)) === "SUCCEEDED", "older card payments can still be refunded after switching");

// one location on its own: its row only switches it on, everything else comes from the brand's row
await exec(`insert into integration_connections (brand_id, store_id, provider, mode, status, settings) values ('${BRAND}', '${STORE}', 'PAYMENTS', 'SANDBOX', 'CONNECTED', '{}');`);
const o11 = await place();
ok(o11.checkout.provider === "PAYMENTS" && !!(await guest("create", o11.checkout.session_ref)).checkout_url, "one location can take card payments while the rest are off");
await exec(`update integration_connections set mode = case when store_id is null then 'SANDBOX' else 'OFF' end where brand_id = '${BRAND}' and provider = 'PAYMENTS';`);
const o12 = await place();
ok(o12.checkout.provider === "TOAST_CHECKOUT", "one location can be off while the rest take card payments");

console.log(`\n${checks} checks`);
console.log("PAYMENTS E2E: ALL CHECKS PASSED");
await writer.close();
await psql.status;
