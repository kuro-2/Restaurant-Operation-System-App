-- =============================================================================
-- PCD end-to-end customer journeys (Prime Concepts Detroit, SIMULATED Toast checkout / OpenTable / Nexora).
-- Acts only through the RPCs the guest app and the operator app call, switching between an anonymous guest,
-- a signed-up member and Prime29 staff (kitchen / shift lead / manager / HQ), plus a Pip's operator for isolation.
-- Direct table writes are limited to test set-up ("time passes", restaurant settings, a member bonus).
-- Runs inside a transaction and ROLLS BACK. Every check raises; a clean run ends with
-- "PCD E2E JOURNEYS: ALL CHECKS PASSED".
--   psql "$DATABASE_URL" -v ON_ERROR_STOP=1 -f supabase/tests/pcd_zz_e2e_journeys_test.sql
-- =============================================================================
\set ON_ERROR_STOP 1
\set QUIET 1
\pset tuples_only on
begin;

create function pg_temp.ok(cond boolean, msg text) returns void language plpgsql as $$
begin
  if cond is not true then raise exception 'CHECK FAILED: %', msg; end if;
  raise notice 'ok  %', msg;
end $$;
create function pg_temp.as_(p_role text, p_uid uuid, p_sql text) returns jsonb language plpgsql as $$
declare res jsonb;
begin
  perform set_config('request.jwt.claims', case when p_uid is null then json_build_object('role', p_role)::text
                                                else json_build_object('sub', p_uid, 'role', p_role)::text end, true);
  execute format('set local role %I', p_role);
  execute p_sql into res;
  reset role;
  return res;
end $$;
create function pg_temp.err_(p_role text, p_uid uuid, p_sql text) returns text language plpgsql as $$
begin
  perform set_config('request.jwt.claims', case when p_uid is null then json_build_object('role', p_role)::text
                                                else json_build_object('sub', p_uid, 'role', p_role)::text end, true);
  begin
    execute format('set local role %I', p_role);
    execute p_sql;
    reset role;
    return null;
  exception when others then
    reset role;
    return sqlerrm;
  end;
end $$;
-- counts rows a caller can SELECT straight from a table (RLS check)
create function pg_temp.visible(p_role text, p_uid uuid, p_sql text) returns integer language plpgsql as $$
declare n integer;
begin
  perform set_config('request.jwt.claims', json_build_object('sub', p_uid, 'role', p_role)::text, true);
  execute format('set local role %I', p_role);
  execute p_sql into n;
  reset role;
  return n;
end $$;

-- people (auth uid) --------------------------------------------------------
--   guest   : anon + guest token          nora : member (signs up below)
--   kip     : Prime29 KITCHEN_STAFF       lu   : Prime29 SHIFT_LEAD
--   gia     : Prime29 STORE_MANAGER       hal  : PCD BRAND_HQ_ADMIN
--   pip's   : seed a0..01 (HQ) / a0..02 (store manager) of Pip's
create function pg_temp.u(p_who text) returns uuid language sql immutable as $$
  select case p_who when 'nora' then 'a5000000-0000-4000-8000-000000000001' when 'kip' then 'a5000000-0000-4000-8000-000000000002'
                    when 'lu' then 'a5000000-0000-4000-8000-000000000003' when 'gia' then 'a5000000-0000-4000-8000-000000000004'
                    when 'hal' then 'a5000000-0000-4000-8000-000000000005' when 'pip_hq' then 'a0000000-0000-4000-8000-000000000001'
                    when 'pip_gm' then 'a0000000-0000-4000-8000-000000000002' end::uuid $$;
-- weekday offers (Wine Wednesday 2x) would change the points this test counts
update loyalty_programs set bonus_rules_jsonb = '[]'::jsonb where brand_id = 'b0000000-0000-4000-8000-000000000003';
create function pg_temp.brand() returns uuid language sql immutable as $$ select 'b0000000-0000-4000-8000-000000000003'::uuid $$;
create function pg_temp.prime() returns uuid language sql immutable as $$ select 'e0000000-0000-4000-8000-000000000001'::uuid $$;
create function pg_temp.item(p_name text) returns uuid language sql stable as $$
  select id from catalog_items where brand_id = pg_temp.brand() and name = p_name and is_active and app.item_at_store(store_ids, pg_temp.prime()) limit 1 $$;
create function pg_temp.opt(p_item text, p_group text, p_option text) returns jsonb language sql stable as $$
  select jsonb_build_object('group_id', mg.id, 'option_id', mo.id)
    from catalog_item_modifier_groups x join modifier_groups mg on mg.id = x.modifier_group_id
    join modifier_options mo on mo.modifier_group_id = mg.id
   where x.catalog_item_id = pg_temp.item(p_item) and mg.name = p_group and mo.name = p_option limit 1 $$;
create function pg_temp.line(p_item text, p_qty integer default 1, p_sel jsonb default '[]') returns jsonb language sql stable as $$
  select jsonb_build_object('catalog_item_id', pg_temp.item(p_item), 'quantity', p_qty, 'selections', p_sel) $$;
-- the bag the app sends (quote_cart when p_key is null, else place_order)
create function pg_temp.bag(p_key text, p_items jsonb, p_extra jsonb default '{}') returns text language sql stable as $$
  select format('select public.%s(%L::jsonb)', case when p_key is null then 'quote_cart' else 'place_order' end,
    (jsonb_build_object('brand_id', pg_temp.brand(), 'store_id', pg_temp.prime(), 'fulfillment_mode', 'PICKUP', 'tip_percent', 0, 'items', p_items)
     || case when p_key is null then '{}'::jsonb else jsonb_build_object('idempotency_key', p_key) end || p_extra)::text) $$;
create function pg_temp.pay(p_checkout jsonb, p_outcome text default 'PAID') returns jsonb language sql as $$
  select pg_temp.as_('anon', null, format('select public.checkout_simulate(%L, %L)', p_checkout ->> 'session_ref', p_outcome)) $$;
create function pg_temp.guest_order(p_id text) returns jsonb language sql as $$
  select pg_temp.as_('anon', null, format('select public.get_order(%L, %L)', p_id, current_setting('t.gtoken'))) $$;
create function pg_temp.advance(p_who text, p_id text, p_status text) returns jsonb language sql as $$
  select pg_temp.as_('authenticated', pg_temp.u(p_who), format('select public.op_advance_order(%L, %L)', p_id, p_status)) $$;
-- the reservation calendar: three service days out, a clock time on day d()+n in Detroit
create function pg_temp.d() returns date language sql stable as $$
  select ((now() at time zone 'America/Detroit') - interval '4 hours')::date + 3 $$;
create function pg_temp.at(p_days integer, p_clock text) returns timestamptz language sql stable as $$
  select ((pg_temp.d() + p_days) + p_clock::time) at time zone 'America/Detroit' $$;
create function pg_temp.slot(p_avail jsonb, p_at timestamptz) returns jsonb language sql immutable as $$
  select s from jsonb_array_elements(p_avail -> 'slots') s where (s ->> 'start_at')::timestamptz = p_at limit 1 $$;
create function pg_temp.ot(p_patch jsonb) returns void language sql as $$
  update integration_connections set settings = settings || p_patch where store_id = pg_temp.prime() and provider = 'OPENTABLE' $$;
create function pg_temp.book_sql(p jsonb) returns text language sql immutable as $$
  select format('select public.book_reservation(%L::jsonb)', (jsonb_build_object('brand_id', 'b0000000-0000-4000-8000-000000000003',
    'store_id', 'e0000000-0000-4000-8000-000000000001') || p)::text) $$;
create function pg_temp.r(p_id text) returns reservations language sql stable as $$ select * from reservations where id = p_id::uuid $$;
create function pg_temp.member() returns loyalty_accounts language sql stable as $$
  select a.* from loyalty_accounts a join customers c on c.id = a.customer_id where c.auth_user_id = pg_temp.u('nora') and c.brand_id = pg_temp.brand() $$;

\echo '=== 0. the restaurant: PCD in SIMULATED mode, Prime29 staff on shift'
insert into auth.users (instance_id, id, aud, role, email, encrypted_password, email_confirmed_at, raw_app_meta_data, raw_user_meta_data) values
  ('00000000-0000-0000-0000-000000000000', 'a5000000-0000-4000-8000-000000000001', 'authenticated', 'authenticated', 'nora@pcd.test', '', now(), '{}',
   '{"first_name":"Nora","last_name":"Newman"}'),
  ('00000000-0000-0000-0000-000000000000', 'a5000000-0000-4000-8000-000000000002', 'authenticated', 'authenticated', 'kip@pcd.test', '', now(), '{}', '{}'),
  ('00000000-0000-0000-0000-000000000000', 'a5000000-0000-4000-8000-000000000003', 'authenticated', 'authenticated', 'lu@pcd.test', '', now(), '{}', '{}'),
  ('00000000-0000-0000-0000-000000000000', 'a5000000-0000-4000-8000-000000000004', 'authenticated', 'authenticated', 'gia@pcd.test', '', now(), '{}', '{}'),
  ('00000000-0000-0000-0000-000000000000', 'a5000000-0000-4000-8000-000000000005', 'authenticated', 'authenticated', 'hal@pcd.test', '', now(), '{}', '{}');
insert into operator_users (brand_id, auth_user_id, store_id, display_name, email, role) values
  ('b0000000-0000-4000-8000-000000000003', 'a5000000-0000-4000-8000-000000000002', 'e0000000-0000-4000-8000-000000000001', 'Kip Line', 'kip@pcd.test', 'KITCHEN_STAFF'),
  ('b0000000-0000-4000-8000-000000000003', 'a5000000-0000-4000-8000-000000000003', 'e0000000-0000-4000-8000-000000000001', 'Lu Lead', 'lu@pcd.test', 'SHIFT_LEAD'),
  ('b0000000-0000-4000-8000-000000000003', 'a5000000-0000-4000-8000-000000000004', 'e0000000-0000-4000-8000-000000000001', 'Gia Manager', 'gia@pcd.test', 'STORE_MANAGER'),
  ('b0000000-0000-4000-8000-000000000003', 'a5000000-0000-4000-8000-000000000005', null, 'Hal HQ', 'hal@pcd.test', 'BRAND_HQ_ADMIN');
do $$
begin
  perform pg_temp.ok(app.connection_mode(pg_temp.brand(), pg_temp.prime(), 'TOAST_CHECKOUT') = 'SIMULATED'
    and app.connection_mode(pg_temp.brand(), pg_temp.prime(), 'OPENTABLE') = 'SIMULATED'
    and app.connection_mode(pg_temp.brand(), pg_temp.prime(), 'NEXORA') = 'SIMULATED', 'Toast checkout, OpenTable and Nexora are all simulated');
  perform pg_temp.ok((select status from brands where id = pg_temp.brand()) = 'DEMO', 'PCD is a demo brand (simulated payments allowed)');
  perform pg_temp.ok(pg_temp.item('16 oz Ribeye au Poivre') is not null and pg_temp.opt('16 oz Ribeye au Poivre', 'Temperature', 'Medium Rare') is not null,
    'Prime29 menu with steak modifiers is loaded');
  -- no cover on ordinary nights at Prime29 (the seed default), 24 h free cancellation
  perform pg_temp.ot('{"deposit_cents_per_guest": 0, "refund_window_hours": 24, "cover_rules": [], "events": []}');
end $$;

\echo '=== J1. guest orders a steak with modifiers, pays on Toast, follows it through the kitchen'
do $$
declare boot jsonb; q jsonb; o jsonb; s jsonb; g jsonb; id text; st text;
  sel jsonb := jsonb_build_array(pg_temp.opt('16 oz Ribeye au Poivre', 'Temperature', 'Medium Rare'),
                                 pg_temp.opt('16 oz Ribeye au Poivre', 'Choose a side', 'Grilled Asparagus'),
                                 pg_temp.opt('16 oz Ribeye au Poivre', 'Make it', 'Truffle butter'));
  items jsonb;
begin
  boot := pg_temp.as_('anon', null, format('select public.customer_boot(%L, %L)', pg_temp.brand(), pg_temp.prime()));
  perform pg_temp.ok(boot -> 'items' @> jsonb_build_array(jsonb_build_object('name', '16 oz Ribeye au Poivre', 'price_cents', 6800, 'available_now', true)),
    'anon browses Prime29: the ribeye is on the menu at $68');
  perform set_config('t.gtoken', pg_temp.as_('anon', null, format('select public.create_guest_session(%L, %L, %L, %L, %L)',
    pg_temp.brand(), 'Gabe Guest', '(313) 555-0142', 'gabe@guest.test', 'e2e-device-1')) ->> 'token', false);
  items := jsonb_build_array(pg_temp.line('16 oz Ribeye au Poivre', 1, sel), pg_temp.line('Truffle Fries'));
  q := pg_temp.as_('anon', null, pg_temp.bag(null, items, jsonb_build_object('guest_token', current_setting('t.gtoken'))));
  perform pg_temp.ok((q ->> 'ok')::boolean and (q ->> 'subtotal_cents')::int = 6800 + 200 + 700 + 1200,
    'quote: ribeye $68 + asparagus $2 + truffle butter $7 + fries $12 = $89 (' || (q ->> 'subtotal_cents') || ')');
  perform pg_temp.ok(not (pg_temp.as_('anon', null, pg_temp.bag(null, jsonb_build_array(pg_temp.line('16 oz Ribeye au Poivre')),
    jsonb_build_object('guest_token', current_setting('t.gtoken')))) ->> 'ok')::boolean, 'a steak without a temperature is refused');

  o := pg_temp.as_('anon', null, pg_temp.bag('e2e-j1', items, jsonb_build_object('guest_token', current_setting('t.gtoken'))));
  id := o ->> 'id';
  perform set_config('t.j1', id, false);
  perform pg_temp.ok(o ->> 'status' = 'PENDING_PAYMENT' and o ->> 'payment_state' = 'AWAITING_PAYMENT' and o #>> '{checkout,mode}' = 'SIMULATED'
    and (o #>> '{checkout,amount_cents}')::int = (q ->> 'total_cents')::int, 'placed: Toast hosted checkout opened for the full total');
  g := pg_temp.guest_order(id);
  perform pg_temp.ok(g ->> 'status' = 'PENDING_PAYMENT' and g -> 'items' @> '[{"name": "16 oz Ribeye au Poivre"}]' and g ->> 'items' ilike '%Medium Rare%', 'guest sees it waiting for payment, steak "Medium Rare"');

  s := pg_temp.pay(o -> 'checkout');
  perform pg_temp.ok(s ->> 'status' = 'PAID' and s #>> '{order,status}' = 'RECEIVED' and s #>> '{order,payment_state}' = 'PAID', 'paid on (simulated) Toast → RECEIVED');
  g := pg_temp.guest_order(id);
  perform pg_temp.ok(g ->> 'status' = 'RECEIVED' and g ->> 'pos_status' = 'ACCEPTED', 'guest sees RECEIVED; the ticket reached Toast');
  perform pg_temp.ok(pg_temp.as_('authenticated', pg_temp.u('kip'), format('select public.op_orders(%L)', pg_temp.prime()))
    @> jsonb_build_array(jsonb_build_object('id', id)), 'the kitchen screen shows the ticket');
  foreach st in array array['PREPARING', 'READY', 'COMPLETED'] loop
    perform pg_temp.ok(pg_temp.advance('kip', id, st) ->> 'status' = st, 'kitchen → ' || st);
    g := pg_temp.guest_order(id);
    perform pg_temp.ok(g ->> 'status' = st, 'guest app shows ' || st);
  end loop;
  perform pg_temp.ok((select array_agg(e ->> 'to' order by ord) from jsonb_array_elements(g -> 'events') with ordinality as t(e, ord))
    @> array['RECEIVED', 'PREPARING', 'READY', 'COMPLETED'], 'order timeline has every step');
  perform pg_temp.ok((select shadow_points_earned from orders o2 where o2.id = current_setting('t.j1')::uuid) > 0, 'guest banks shadow points to claim on sign-up');
end $$;

\echo '=== J2. member signs up, earns with a tier multiplier, redeems points and a reward, reorders'
do $$
declare p jsonb; acct loyalty_accounts; o jsonb; q jsonb; e jsonb; pts jsonb; bal integer; mine jsonb; r jsonb; reward uuid; ro jsonb;
begin
  p := pg_temp.as_('authenticated', pg_temp.u('nora'), format('select public.ensure_customer_profile(%L, %L, %L, %L)',
    pg_temp.brand(), 'Nora', 'Newman', '(248) 555-0123'));
  acct := pg_temp.member();
  perform set_config('t.nora_customer', acct.customer_id::text, false);
  perform pg_temp.ok(acct.points_balance = 50 and acct.tier = 'MEMBER'
    and exists (select 1 from loyalty_ledger_entries where loyalty_account_id = acct.id and entry_type = 'SIGNUP_BONUS' and points_delta = 50),
    'sign-up: The Cut Rewards account with the 50-point welcome bonus');
  perform pg_temp.ok(pg_temp.as_('authenticated', pg_temp.u('nora'), format('select public.ensure_customer_profile(%L)', pg_temp.brand())) is not null
    and (pg_temp.member()).points_balance = 50, 'opening the app again does not pay the bonus twice');

  -- first order at MEMBER level
  o := pg_temp.as_('authenticated', pg_temp.u('nora'), pg_temp.bag('e2e-j2-1', jsonb_build_array(pg_temp.line('Truffle Fries'), pg_temp.line('Lobster Mac & Cheese'))));
  perform pg_temp.pay(o -> 'checkout');
  perform pg_temp.advance('lu', o ->> 'id', 'READY');
  perform pg_temp.advance('lu', o ->> 'id', 'COMPLETED');
  perform pg_temp.ok((pg_temp.member()).points_balance = 50 + 31, 'first $31 order earns 31 points at Member level');

  -- an HQ promotion lifts her to Gold (set-up), then a Gold order earns 1.25x
  perform app.loyalty_post(pg_temp.brand(), acct.id, null, 'BONUS', 500, 0, 'Holiday double-up promotion', null, 'e2e:nora:bonus');
  perform pg_temp.ok((pg_temp.member()).tier = 'GOLD', 'member reaches Gold (500 lifetime points)');
  bal := (pg_temp.member()).points_balance;
  o := pg_temp.as_('authenticated', pg_temp.u('nora'), pg_temp.bag('e2e-j2-2', jsonb_build_array(pg_temp.line('Seafood Tower'))));
  perform pg_temp.pay(o -> 'checkout');
  perform pg_temp.advance('lu', o ->> 'id', 'READY');
  perform pg_temp.advance('lu', o ->> 'id', 'COMPLETED');
  pts := app.loyalty_points_for_order((o ->> 'id')::uuid);
  perform pg_temp.ok((pts ->> 'multiplier')::numeric = 1.25 and (pts ->> 'tier') = 'GOLD'
    and (select loyalty_points_earned from orders where id = (o ->> 'id')::uuid) = (pts ->> 'points')::int
    and (pts ->> 'points')::int >= floor(89 * 1.25), 'Gold earns 1.25x: $89 tower → ' || (pts ->> 'points') || ' points');
  perform pg_temp.ok((pg_temp.member()).points_balance = bal + (pts ->> 'points')::int, 'points posted to her balance');

  -- next order: the lava-cake reward (150) and 100 points off ($10)
  select id into reward from loyalty_rewards where brand_id = pg_temp.brand() and name = 'Chocolate Lava Cake';
  bal := (pg_temp.member()).points_balance;
  q := pg_temp.as_('authenticated', pg_temp.u('nora'), pg_temp.bag(null, jsonb_build_array(pg_temp.line('16 oz Ribeye au Poivre', 1, jsonb_build_array(
         pg_temp.opt('16 oz Ribeye au Poivre', 'Temperature', 'Medium'), pg_temp.opt('16 oz Ribeye au Poivre', 'Choose a side', 'Whipped Potatoes')))),
       jsonb_build_object('reward_id', reward, 'redeem_points', 100)));
  perform pg_temp.ok((q ->> 'ok')::boolean and (q ->> 'points_redeemed')::int = 100 and (q ->> 'points_discount_cents')::int = 1000,
    'quote: 100 points take $10 off');
  perform pg_temp.ok(q -> 'lines' @> '[{"is_reward": true}]' or q -> 'items' @> '[{"is_reward": true}]', 'quote: the lava cake is on the bag as a reward');
  o := pg_temp.as_('authenticated', pg_temp.u('nora'), pg_temp.bag('e2e-j2-3', jsonb_build_array(pg_temp.line('16 oz Ribeye au Poivre', 1, jsonb_build_array(
         pg_temp.opt('16 oz Ribeye au Poivre', 'Temperature', 'Medium'), pg_temp.opt('16 oz Ribeye au Poivre', 'Choose a side', 'Whipped Potatoes')))),
       jsonb_build_object('reward_id', reward, 'redeem_points', 100)));
  perform pg_temp.ok((pg_temp.member()).points_held = 250 and (pg_temp.member()).points_balance = bal, 'checkout open: 250 points held, none spent yet');
  perform pg_temp.pay(o -> 'checkout');
  perform pg_temp.ok((pg_temp.member()).points_balance = bal - 250 and (pg_temp.member()).points_held = 0, 'paid: 250 points spent');
  perform pg_temp.ok((select count(*) from order_items where order_id = (o ->> 'id')::uuid and is_reward and item_name = 'Chocolate Lava Cake') = 1,
    'the free lava cake is on the ticket');
  perform set_config('t.j2', o ->> 'id', false);

  -- reorder from history: same steak, same choices, no free cake
  mine := pg_temp.as_('authenticated', pg_temp.u('nora'), format('select public.get_my_orders(%L)', pg_temp.brand()));
  select x into r from jsonb_array_elements(mine) x where x ->> 'id' = o ->> 'id';
  perform pg_temp.ok(jsonb_array_length(mine) = 3 and jsonb_array_length(r -> 'reorder_items') = 1
    and r -> 'reorder_items' -> 0 ->> 'catalog_item_id' = pg_temp.item('16 oz Ribeye au Poivre')::text
    and jsonb_array_length(r -> 'reorder_items' -> 0 -> 'selections') = 2, 'order history: reorder_items = the steak with its 2 choices (reward left out)');
  ro := pg_temp.as_('authenticated', pg_temp.u('nora'), pg_temp.bag('e2e-j2-4', r -> 'reorder_items'));
  perform pg_temp.ok(ro ->> 'status' = 'PENDING_PAYMENT' and (ro ->> 'subtotal_cents')::int = 6800, 'reorder placed from history ($68)');
  perform pg_temp.ok(pg_temp.pay(ro -> 'checkout') #>> '{order,status}' = 'RECEIVED', 'and paid');
end $$;

\echo '=== J3. declined card, then the same bag paid'
do $$
declare items jsonb := jsonb_build_array(pg_temp.line('Beef Tartare'), pg_temp.line('Jumbo Shrimp Cocktail'));
  o jsonb; s jsonb; g jsonb; o2 jsonb;
begin
  o := pg_temp.as_('anon', null, pg_temp.bag('e2e-j3-1', items, jsonb_build_object('guest_token', current_setting('t.gtoken'))));
  s := pg_temp.pay(o -> 'checkout', 'DECLINED');
  g := pg_temp.guest_order(o ->> 'id');
  perform pg_temp.ok(s ->> 'status' = 'FAILED' and g ->> 'status' = 'CANCELLED' and g ->> 'pos_status' = 'NOT_SENT', 'card declined: order cancelled, never sent to the kitchen');
  perform pg_temp.ok(pg_temp.as_('anon', null, format('select public.place_order(%L::jsonb)', (jsonb_build_object('brand_id', pg_temp.brand(), 'store_id', pg_temp.prime(),
    'fulfillment_mode', 'PICKUP', 'tip_percent', 0, 'items', items, 'idempotency_key', 'e2e-j3-1', 'guest_token', current_setting('t.gtoken')))::text)) ->> 'id' = o ->> 'id',
    'tapping again with the old key shows the same (declined) order');
  o2 := pg_temp.as_('anon', null, pg_temp.bag('e2e-j3-2', items, jsonb_build_object('guest_token', current_setting('t.gtoken'))));
  perform pg_temp.ok(o2 ->> 'id' <> o ->> 'id' and o2 ->> 'status' = 'PENDING_PAYMENT' and o2 ->> 'subtotal_cents' = o ->> 'subtotal_cents',
    'try again: a fresh checkout for the same bag');
  s := pg_temp.pay(o2 -> 'checkout');
  perform pg_temp.ok(s #>> '{order,status}' = 'RECEIVED' and pg_temp.guest_order(o2 ->> 'id') ->> 'payment_state' = 'PAID', 'second card works → RECEIVED, PAID');
  perform set_config('t.j3', o2 ->> 'id', false);
end $$;

\echo '=== J4. no-cover table: booked straight on OpenTable, member runs late, staff seat and finish'
do $$
declare a jsonb; sl jsonb; b jsonb; r jsonb; e text;
begin
  a := pg_temp.as_('authenticated', pg_temp.u('nora'), format('select public.reservation_availability(%L, %L, 2)', pg_temp.prime(), pg_temp.d()));
  sl := pg_temp.slot(a, pg_temp.at(0, '19:00'));
  perform pg_temp.ok((sl ->> 'available')::boolean is not false and sl ->> 'token' is not null and (sl -> 'cover' ->> 'amount_cents')::int = 0,
    '7 PM is open, no cover, with a slot token');
  b := pg_temp.as_('authenticated', pg_temp.u('nora'), pg_temp.book_sql(jsonb_build_object('party_size', 2, 'start_at', pg_temp.at(0, '19:00'),
    'slot_token', sl ->> 'token', 'expected_cover_cents', 0, 'occasion', 'Anniversary', 'idempotency_key', 'e2e-j4')));
  perform set_config('t.j4', b ->> 'id', false);
  perform pg_temp.ok(b ->> 'status' = 'CONFIRMED' and b -> 'deposit' = 'null'::jsonb and b -> 'checkout' = 'null'::jsonb and b ->> 'confirmation' is not null,
    'booked straight on OpenTable: CONFIRMED, nothing to pay');
  perform pg_temp.ok(pg_temp.as_('authenticated', pg_temp.u('nora'), format('select public.my_reservations(%L)', pg_temp.brand())) :: text like '%' || (b ->> 'id') || '%',
    'shows under My reservations');
  e := pg_temp.err_('authenticated', pg_temp.u('nora'), format('select public.reservation_guest_eta(%L, null, 10)', b ->> 'id'));
  perform pg_temp.ok(e ilike '%3 hours before%', 'running-late button not offered days ahead');
  -- the evening arrives: the table was 10 minutes ago
  update reservations set start_at = now() - interval '10 minutes' where id = (b ->> 'id')::uuid;
  r := pg_temp.as_('authenticated', pg_temp.u('nora'), format('select public.reservation_guest_eta(%L, null, 15)', b ->> 'id'));
  perform pg_temp.ok(r ->> 'status' = 'LATE' and (r -> 'eta' ->> 'minutes')::int = 15, 'member: "15 minutes away" → LATE');
  perform pg_temp.ok(pg_temp.as_('authenticated', pg_temp.u('lu'), format('select public.op_reservations(%L, %L)', pg_temp.prime(),
      ((now() at time zone 'America/Detroit') - interval '4 hours')::date)) -> 'reservations'
    @> jsonb_build_array(jsonb_build_object('id', b ->> 'id', 'status', 'LATE', 'eta', jsonb_build_object('minutes', 15))), 'host stand sees LATE with the ETA');
  r := pg_temp.as_('authenticated', pg_temp.u('lu'), format('select public.op_update_reservation(%L, %L)', b ->> 'id', '{"status":"SEATED","table_label":"T6"}'));
  perform pg_temp.ok(r ->> 'status' = 'SEATED' and r ->> 'table_label' = 'T6', 'lead seats them at T6');
  r := pg_temp.as_('authenticated', pg_temp.u('lu'), format('select public.op_update_reservation(%L, %L)', b ->> 'id', '{"status":"COMPLETED"}'));
  perform pg_temp.ok(r ->> 'status' = 'COMPLETED' and not (r ->> 'is_upcoming')::boolean, 'then visited');
  perform pg_temp.ok(pg_temp.as_('authenticated', pg_temp.u('nora'), format('select public.get_reservation(%L)', b ->> 'id')) ->> 'status_label' = 'Visited',
    'member sees "Visited"');
end $$;

\echo '=== J5. New Year''s Eve cover: hold + Toast checkout → CONFIRMED, then cancel with a refund'
do $$
declare a jsonb; sl jsonb; b jsonb; s jsonb; c jsonb; f order_refunds_and_disputes; e text;
begin
  perform pg_temp.ot(jsonb_build_object('cover_rules', jsonb_build_array(jsonb_build_object('label', 'New Year''s Eve',
    'annual', jsonb_build_array(to_char(pg_temp.d() + 1, 'MM-DD')), 'from', '17:00', 'to', '02:00', 'cents_per_guest', 7500))));
  a := pg_temp.as_('authenticated', pg_temp.u('nora'), format('select public.reservation_availability(%L, %L, 2)', pg_temp.prime(), pg_temp.d() + 1));
  sl := pg_temp.slot(a, pg_temp.at(1, '20:00'));
  perform pg_temp.ok((sl -> 'cover' ->> 'amount_cents')::int = 15000 and sl -> 'cover' ->> 'label' = 'New Year''s Eve' and (sl -> 'cover' ->> 'refundable')::boolean,
    'NYE 8 PM: $75 × 2 cover, refundable — shown before booking');
  e := pg_temp.err_('authenticated', pg_temp.u('nora'), pg_temp.book_sql(jsonb_build_object('party_size', 2, 'start_at', pg_temp.at(1, '20:00'),
    'expected_cover_cents', 0, 'idempotency_key', 'e2e-j5-stale')));
  perform pg_temp.ok(e = 'The deposit for this time changed to $150. Please check and book again.', 'a stale screen (no cover) is stopped before paying');
  b := pg_temp.as_('authenticated', pg_temp.u('nora'), pg_temp.book_sql(jsonb_build_object('party_size', 2, 'start_at', pg_temp.at(1, '20:00'),
    'slot_token', sl ->> 'token', 'expected_cover_cents', 15000, 'idempotency_key', 'e2e-j5')));
  perform set_config('t.j5', b ->> 'id', false);
  perform pg_temp.ok(b ->> 'status' = 'PENDING_PAYMENT' and b ->> 'hold_expires_at' is not null and b -> 'deposit' ->> 'status' = 'DUE'
    and (b -> 'checkout' ->> 'amount_cents')::int = 15000 and b ->> 'cover_label' = 'New Year''s Eve', 'table held, $150 Toast checkout open');
  s := pg_temp.pay(b -> 'checkout');
  b := pg_temp.as_('authenticated', pg_temp.u('nora'), format('select public.get_reservation(%L)', b ->> 'id'));
  perform pg_temp.ok(s ->> 'status' = 'PAID' and b ->> 'status' = 'CONFIRMED' and b -> 'deposit' ->> 'status' = 'PAID' and b ->> 'confirmation' is not null,
    'paid → booked on OpenTable → CONFIRMED');
  perform pg_temp.ok((b ->> 'can_cancel')::boolean and (b -> 'deposit' ->> 'refundable_until')::timestamptz > now(), 'still inside the free-cancellation window');
  c := pg_temp.as_('authenticated', pg_temp.u('nora'), format('select public.cancel_reservation(%L, null, %L)', b ->> 'id', 'Plans changed'));
  select * into f from order_refunds_and_disputes where reservation_id = (b ->> 'id')::uuid;
  perform pg_temp.ok(c ->> 'status' = 'CANCELLED' and f.refund_amount_cents = 15000 and f.reason_code = 'RESERVATION_CANCELLED' and f.psp_refund_status = 'SUCCEEDED',
    'cancelled: the full $150 refunded on the Toast checkout (simulated: SUCCEEDED at once)');
  perform pg_temp.ok((pg_temp.r(b ->> 'id')).deposit_status = 'REFUNDED'
    and pg_temp.as_('authenticated', pg_temp.u('nora'), format('select public.get_reservation(%L)', b ->> 'id')) -> 'deposit' -> 'refund' ->> 'id' = f.id::text,
    'member sees the refund on the booking');
end $$;

\echo '=== J6. cover paid, then OpenTable fails → FAILED and refunded automatically'
do $$
declare b jsonb; s jsonb; f order_refunds_and_disputes;
begin
  perform pg_temp.ot('{"sim_fail_next_book": true}');
  b := pg_temp.as_('anon', null, pg_temp.book_sql(jsonb_build_object('party_size', 2, 'start_at', pg_temp.at(1, '20:00'), 'expected_cover_cents', 15000,
    'guest_token', current_setting('t.gtoken'), 'idempotency_key', 'e2e-j6')));
  perform pg_temp.ok(b ->> 'status' = 'PENDING_PAYMENT', 'guest holds a NYE table');
  s := pg_temp.pay(b -> 'checkout');
  b := pg_temp.as_('anon', null, format('select public.get_reservation(%L, %L)', b ->> 'id', current_setting('t.gtoken')));
  select * into f from order_refunds_and_disputes where reservation_id = (b ->> 'id')::uuid;
  perform pg_temp.ok(s ->> 'status' = 'PAID' and b ->> 'status' = 'FAILED' and b ->> 'failure_reason' ilike '%OpenTable%', 'paid, but OpenTable said no → FAILED');
  perform pg_temp.ok(f.reason_code = 'BOOKING_FAILED' and f.refund_amount_cents = 15000 and f.psp_refund_status = 'SUCCEEDED' and b -> 'deposit' ->> 'status' = 'REFUNDED',
    'the $150 was refunded automatically, nobody had to act');
  perform pg_temp.ok((select count(*) from order_refunds_and_disputes where reservation_id = (b ->> 'id')::uuid) = 1, 'exactly one refund');
  perform pg_temp.ot('{"cover_rules": []}');
end $$;

\echo '=== J7. ticketed event: Wine & Steak Dinner'
do $$
declare a jsonb; b jsonb; e text;
begin
  perform pg_temp.ot(jsonb_build_object('events', jsonb_build_array(jsonb_build_object('id', 'wine-steak', 'title', 'Wine & Steak Dinner',
    'date', to_char(pg_temp.d() + 2, 'YYYY-MM-DD'), 'from', '18:00', 'to', '22:00', 'cents_per_guest', 9500, 'refundable', false))));
  a := pg_temp.as_('authenticated', pg_temp.u('nora'), format('select public.reservation_availability(%L, %L, 2)', pg_temp.prime(), pg_temp.d() + 2));
  perform pg_temp.ok(a -> 'events' @> '[{"id":"wine-steak","cents_per_guest":9500}]', 'the dinner is listed with its ticket price');
  e := pg_temp.err_('authenticated', pg_temp.u('nora'), pg_temp.book_sql(jsonb_build_object('party_size', 2, 'start_at', pg_temp.at(2, '17:00'),
    'event_id', 'wine-steak', 'idempotency_key', 'e2e-j7-early')));
  perform pg_temp.ok(e ilike '%during Wine & Steak Dinner%', 'tickets only for the event''s hours');
  b := pg_temp.as_('authenticated', pg_temp.u('nora'), pg_temp.book_sql(jsonb_build_object('party_size', 2, 'start_at', pg_temp.at(2, '19:00'),
    'event_id', 'wine-steak', 'expected_cover_cents', 19000, 'idempotency_key', 'e2e-j7')));
  perform pg_temp.ok(b ->> 'status' = 'PENDING_PAYMENT' and b -> 'deposit' ->> 'kind' = 'EVENT' and (b -> 'deposit' ->> 'amount_cents')::int = 19000
    and not (b -> 'deposit' ->> 'refundable')::boolean and b ->> 'refund_policy' ilike '%can''t be refunded%', '2 tickets: $190, non-refundable, said up front');
  perform pg_temp.pay(b -> 'checkout');
  b := pg_temp.as_('authenticated', pg_temp.u('nora'), format('select public.get_reservation(%L)', b ->> 'id'));
  perform pg_temp.ok(b ->> 'status' = 'CONFIRMED' and b -> 'deposit' ->> 'status' = 'PAID' and b ->> 'event_id' = 'wine-steak', 'tickets paid → CONFIRMED');
  perform set_config('t.j7', b ->> 'id', false);
  perform pg_temp.ot('{"events": []}');
end $$;

\echo '=== J8. private-event inquiry → staff follow up'
do $$
declare i jsonb; l jsonb; u jsonb;
begin
  i := pg_temp.as_('anon', null, format('select public.submit_event_inquiry(%L::jsonb)', jsonb_build_object('brand_id', pg_temp.brand(),
    'store_id', pg_temp.prime(), 'occasion', 'Rehearsal dinner', 'venue', 'Prime29 private room', 'date', to_char(pg_temp.d() + 60, 'YYYY-MM-DD'),
    'guests', '35', 'time_of_day', 'Evening', 'name', 'Rita Planner', 'email', 'rita@wedding.test', 'phone', '(248) 555-0166',
    'reach_by', 'Text', 'notes', 'Need a projector', 'idempotency_key', 'e2e-j8')::text));
  perform set_config('t.j8', i ->> 'id', false);
  perform pg_temp.ok(i ->> 'reference' ~ '^EV-\d{5}$', 'guest gets reference ' || (i ->> 'reference'));
  l := pg_temp.as_('authenticated', pg_temp.u('lu'), format('select public.op_event_inquiries(%L, %L, %L)', pg_temp.brand(), pg_temp.prime(), 'NEW'));
  perform pg_temp.ok(l -> 'inquiries' @> jsonb_build_array(jsonb_build_object('id', i ->> 'id', 'reference', i ->> 'reference', 'status', 'NEW', 'guests', 35)),
    'shift lead sees it in New');
  u := pg_temp.as_('authenticated', pg_temp.u('lu'), format('select public.op_update_event_inquiry(%L, %L, %L)', i ->> 'id', 'CONTACTED', 'Texted Rita, menus sent'));
  perform pg_temp.ok(u ->> 'status' = 'CONTACTED' and u -> 'staff_notes' -> 0 ->> 'note' = 'Texted Rita, menus sent', 'moved to Contacted with a note');
  perform pg_temp.ok(pg_temp.err_('authenticated', pg_temp.u('kip'), format('select public.op_event_inquiries(%L)', pg_temp.brand())) ilike 'FORBIDDEN%',
    'kitchen staff do not see guest contact details');
end $$;

\echo '=== J9. staff phone booking and a walk-in'
do $$
declare b jsonb; w jsonb; list jsonb;
begin
  perform pg_temp.ot('{"deposit_cents_per_guest": 2500}');   -- a cover night: staff bookings still never charge
  b := pg_temp.as_('authenticated', pg_temp.u('lu'), format('select public.op_create_reservation(%L, %L::jsonb)', pg_temp.prime(),
    jsonb_build_object('name', 'Nora Newman', 'phone', '248-555-0123', 'party_size', 4, 'start_at', pg_temp.at(0, '18:30'), 'source', 'PHONE',
      'notes', 'Birthday, window please')::text));
  perform pg_temp.ok(b ->> 'status' = 'CONFIRMED' and b ->> 'source' = 'PHONE' and b -> 'deposit' = 'null'::jsonb and b -> 'checkout' = 'null'::jsonb
    and (pg_temp.r(b ->> 'id')).cover_kind = 'WAIVED_BY_STAFF', 'phone booking: CONFIRMED on OpenTable, $100 cover waived');
  perform pg_temp.ok((pg_temp.r(b ->> 'id')).customer_id = current_setting('t.nora_customer')::uuid
    and pg_temp.as_('authenticated', pg_temp.u('nora'), format('select public.my_reservations(%L)', pg_temp.brand()))::text like '%' || (b ->> 'id') || '%',
    'matched to Nora by phone: it shows in her app');
  w := pg_temp.as_('authenticated', pg_temp.u('lu'), format('select public.op_create_reservation(%L, %L::jsonb)', pg_temp.prime(),
    jsonb_build_object('name', 'Walk-in Wes', 'party_size', 2, 'source', 'WALK_IN')::text));
  perform pg_temp.ok(w ->> 'status' = 'SEATED' and w ->> 'table_label' is not null, 'walk-in seated at ' || coalesce(w ->> 'table_label', '?'));
  list := pg_temp.as_('authenticated', pg_temp.u('lu'), format('select public.op_reservations(%L, %L)', pg_temp.prime(),
    ((now() at time zone 'America/Detroit') - interval '4 hours')::date));
  perform pg_temp.ok(list -> 'reservations' @> jsonb_build_array(jsonb_build_object('id', w ->> 'id', 'status', 'SEATED')), 'walk-in on tonight''s list');
  perform pg_temp.ot('{"deposit_cents_per_guest": 0}');
end $$;

\echo '=== J10. kitchen 86s the lobster mac, then it is back'
do $$
declare boot jsonb; q jsonb; e text; mac uuid := pg_temp.item('Lobster Mac & Cheese');
begin
  perform pg_temp.as_('authenticated', pg_temp.u('lu'), format('select public.op_set_stock(%L, %L, %L)', pg_temp.prime(), mac, 'OUT_OF_STOCK'));
  boot := pg_temp.as_('anon', null, format('select public.customer_boot(%L, %L)', pg_temp.brand(), pg_temp.prime()));
  perform pg_temp.ok((select x ->> 'stock_status' from jsonb_array_elements(boot -> 'items') x where x ->> 'id' = mac::text) = 'OUT_OF_STOCK',
    'menu shows the lobster mac sold out');
  q := pg_temp.as_('anon', null, pg_temp.bag(null, jsonb_build_array(pg_temp.line('Lobster Mac & Cheese')), jsonb_build_object('guest_token', current_setting('t.gtoken'))));
  perform pg_temp.ok(not (q ->> 'ok')::boolean and q ->> 'errors' ilike '%Lobster Mac%', 'bag refuses it: ' || (q ->> 'errors'));
  e := pg_temp.err_('anon', null, pg_temp.bag('e2e-j10-1', jsonb_build_array(pg_temp.line('Lobster Mac & Cheese')), jsonb_build_object('guest_token', current_setting('t.gtoken'))));
  perform pg_temp.ok(e ilike '%Lobster Mac%', 'and so does checkout');
  perform pg_temp.ok(pg_temp.err_('authenticated', pg_temp.u('nora'), format('select public.op_set_stock(%L, %L, %L)', pg_temp.prime(), mac, 'IN_STOCK')) ilike 'FORBIDDEN%',
    'a guest cannot touch stock');
  perform pg_temp.as_('authenticated', pg_temp.u('lu'), format('select public.op_set_stock(%L, %L, %L)', pg_temp.prime(), mac, 'IN_STOCK'));
  q := pg_temp.as_('anon', null, pg_temp.bag(null, jsonb_build_array(pg_temp.line('Lobster Mac & Cheese')), jsonb_build_object('guest_token', current_setting('t.gtoken'))));
  perform pg_temp.ok((q ->> 'ok')::boolean, 'back in stock: orderable again');
end $$;

\echo '=== J11. staff refunds and the payment-issues list'
do $$
declare r jsonb; e text; pi jsonb; g jsonb; d jsonb;
begin
  e := pg_temp.err_('authenticated', pg_temp.u('lu'), format('select public.op_create_refund(%L, %L, %L, %s)', current_setting('t.j1'), 'PARTIAL', 'FOOD_QUALITY', 2500));
  perform pg_temp.ok(e ilike 'FORBIDDEN%', 'a $25 refund needs a manager');
  r := pg_temp.as_('authenticated', pg_temp.u('lu'), format('select public.op_create_refund(%L, %L, %L, %s, %L)', current_setting('t.j1'), 'PARTIAL', 'ITEM_MISSING', 1200, 'Fries missing'));
  perform pg_temp.ok((r ->> 'refund_amount_cents')::int = 1200, 'lead refunds the missing $12 fries');
  pi := pg_temp.as_('authenticated', pg_temp.u('lu'), format('select public.op_payment_issues(%L)', pg_temp.prime()));
  if r ->> 'resolved_at' is null then
    perform pg_temp.ok(pi -> 'refunds_to_finish' @> jsonb_build_array(jsonb_build_object('id', r ->> 'id')), 'refund waiting for Toast is on the payment-issues list');
    perform pg_temp.as_('authenticated', pg_temp.u('lu'), format('select public.op_mark_toast_refund_done(%L, %L)', r ->> 'id', 'TOAST-RF-1'));
    pi := pg_temp.as_('authenticated', pg_temp.u('lu'), format('select public.op_payment_issues(%L)', pg_temp.prime()));
  end if;
  perform pg_temp.ok(not (pi -> 'refunds_to_finish' @> jsonb_build_array(jsonb_build_object('id', r ->> 'id'))), 'finished refund is off the list');
  g := pg_temp.guest_order(current_setting('t.j1'));
  perform pg_temp.ok(g -> 'refunds' @> '[{"amount_cents": 1200}]' and g ->> 'status' = 'COMPLETED', 'guest sees the $12 refund, order stays completed');

  r := pg_temp.as_('authenticated', pg_temp.u('gia'), format('select public.op_create_refund(%L, %L, %L, null, %L)', current_setting('t.j3'), 'FULL', 'FOOD_QUALITY', 'Cold'));
  g := pg_temp.guest_order(current_setting('t.j3'));
  perform pg_temp.ok(g ->> 'status' = 'REFUNDED' and g ->> 'payment_state' = 'REFUNDED', 'manager refunds a whole order → REFUNDED');
  perform pg_temp.ok(pg_temp.err_('authenticated', pg_temp.u('gia'), format('select public.op_create_refund(%L, %L, %L, 100)', current_setting('t.j3'), 'PARTIAL', 'FOOD_QUALITY'))
    ilike '%Nothing paid is left%', 'cannot refund it twice');
  d := pg_temp.as_('authenticated', pg_temp.u('gia'), format('select public.op_dashboard(%L)', pg_temp.prime()));
  pi := pg_temp.as_('authenticated', pg_temp.u('gia'), format('select public.op_payment_issues(%L)', pg_temp.prime()));
  perform pg_temp.ok((d ->> 'payment_issues_count')::int = jsonb_array_length(pi -> 'refunds_to_finish')
      + (select count(*) from jsonb_array_elements(pi -> 'late_payments') x where x ->> 'refund_id' is null)
      + (select count(*) from jsonb_array_elements(pi -> 'amount_mismatches') x where x ->> 'refund_id' is null), 'dashboard payment-issue badge matches the list');
  perform pg_temp.ok((d #>> '{today,orders}')::int >= 5 and (d #>> '{today,sales_cents}')::int > 0, 'manager dashboard: today''s paid orders and sales');
  perform pg_temp.ok(pg_temp.as_('authenticated', pg_temp.u('kip'), format('select public.op_dashboard(%L)', pg_temp.prime())) #> '{today,sales_cents}' = 'null'::jsonb,
    'kitchen dashboard hides money');
end $$;

\echo '=== J12. Guest 360 (Nexora) outbox has the guest, the orders and the reservations'
do $$
declare cust uuid := current_setting('t.nora_customer')::uuid; unpaid jsonb;
begin
  perform pg_temp.ok(exists (select 1 from guest360_outbox where brand_id = pg_temp.brand() and kind = 'GUEST' and entity_id = cust), 'Nora''s guest profile queued');
  perform pg_temp.ok((select count(distinct entity_id) from guest360_outbox where kind = 'ORDER'
                       and entity_id in (current_setting('t.j1')::uuid, current_setting('t.j2')::uuid, current_setting('t.j3')::uuid)) = 3,
    'paid orders (guest and member) queued');
  perform pg_temp.ok((select count(distinct entity_id) from guest360_outbox where kind = 'RESERVATION'
                       and entity_id in (current_setting('t.j4')::uuid, current_setting('t.j5')::uuid, current_setting('t.j7')::uuid)) = 3,
    'reservations queued (no-cover, NYE, event)');
  unpaid := pg_temp.as_('anon', null, pg_temp.bag('e2e-j12', jsonb_build_array(pg_temp.line('Truffle Fries')), jsonb_build_object('guest_token', current_setting('t.gtoken'))));
  perform pg_temp.ok(not exists (select 1 from guest360_outbox where kind = 'ORDER' and entity_id = (unpaid ->> 'id')::uuid), 'an unpaid order is not sent');
  perform pg_temp.ok(not exists (select 1 from guest360_outbox o join brands b on b.id = o.brand_id where o.entity_id = cust and b.id <> pg_temp.brand()),
    'nothing filed under another brand');
end $$;

\echo '=== J13. a Pip''s operator cannot see PCD'
do $$
declare e text; w text; pip uuid;
begin
  foreach w in array array['pip_hq', 'pip_gm'] loop
    pip := pg_temp.u(w);
    e := pg_temp.err_('authenticated', pip, format('select public.op_orders(%L)', pg_temp.prime()));
    perform pg_temp.ok(e ilike 'FORBIDDEN%', w || ': op_orders on Prime29 refused');
    e := pg_temp.err_('authenticated', pip, format('select public.op_reservations(%L)', pg_temp.prime()));
    perform pg_temp.ok(e ilike 'FORBIDDEN%', w || ': op_reservations refused');
    e := pg_temp.err_('authenticated', pip, format('select public.op_event_inquiries(%L)', pg_temp.brand()));
    perform pg_temp.ok(e ilike 'FORBIDDEN%', w || ': op_event_inquiries refused');
    e := pg_temp.err_('authenticated', pip, format('select public.op_dashboard(%L)', pg_temp.prime()));
    perform pg_temp.ok(e ilike 'FORBIDDEN%', w || ': op_dashboard refused');
    e := pg_temp.err_('authenticated', pip, format('select public.get_order(%L)', current_setting('t.j1')));
    perform pg_temp.ok(e ilike '%not found%', w || ': a PCD order id reads as not found');
    e := pg_temp.err_('authenticated', pip, format('select public.get_reservation(%L)', current_setting('t.j5')));
    perform pg_temp.ok(e ilike '%not found%', w || ': a PCD reservation id reads as not found');
    e := pg_temp.err_('authenticated', pip, format('select public.op_update_event_inquiry(%L, %L)', current_setting('t.j8'), 'CLOSED'));
    perform pg_temp.ok(e ilike 'FORBIDDEN%' or e ilike '%not found%', w || ': cannot change a PCD inquiry');
    perform pg_temp.ok(pg_temp.visible('authenticated', pip, format('select count(*) from orders where brand_id = %L', pg_temp.brand())) = 0
      and pg_temp.visible('authenticated', pip, format('select count(*) from reservations where brand_id = %L', pg_temp.brand())) = 0
      and pg_temp.visible('authenticated', pip, format('select count(*) from event_inquiries where brand_id = %L', pg_temp.brand())) = 0,
      w || ': direct table reads return no PCD rows (RLS)');
  end loop;
  perform pg_temp.ok((select status from event_inquiries where id = current_setting('t.j8')::uuid) = 'CONTACTED', 'the inquiry is untouched');
  perform pg_temp.ok(pg_temp.visible('authenticated', pg_temp.u('hal'), format('select count(*) from event_inquiries where brand_id = %L', pg_temp.brand())) >= 1,
    'PCD HQ can read its own inquiries');
end $$;

\echo 'PCD E2E JOURNEYS: ALL CHECKS PASSED'
rollback;
