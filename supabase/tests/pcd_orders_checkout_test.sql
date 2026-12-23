-- =============================================================================
-- PCD orders + Toast hosted checkout gate (Prime Concepts Detroit, SIMULATED and SANDBOX).
-- Runs inside a transaction and ROLLS BACK. Every check raises on failure; a clean run ends with
-- "PCD ORDERS CHECKOUT: ALL CHECKS PASSED".
--   psql "$DATABASE_URL" -v ON_ERROR_STOP=1 -f supabase/tests/pcd_orders_checkout_test.sql
-- =============================================================================
\set ON_ERROR_STOP 1
\set QUIET 1
begin;

\set brand 'b0000000-0000-4000-8000-000000000003'
\set store 'e0000000-0000-4000-8000-000000000001'
\set store2 'e0000000-0000-4000-8000-000000000002'

create function pg_temp.ok(cond boolean, msg text) returns text language plpgsql as $$
begin
  if cond is not true then raise exception 'CHECK FAILED: %', msg; end if;
  return 'ok  ' || msg;
end $$;
create function pg_temp.as_user(uid uuid) returns void language sql as $$
  select set_config('request.jwt.claims', json_build_object('sub', uid, 'role', 'authenticated')::text, true),
         set_config('request.headers', '{"x-brand-id":"b0000000-0000-4000-8000-000000000003"}', true);
$$;
create function pg_temp.as_anon() returns void language sql as $$
  select set_config('request.jwt.claims', '{"role":"anon"}', true),
         set_config('request.headers', '{"x-brand-id":"b0000000-0000-4000-8000-000000000003"}', true);
$$;
create function pg_temp.item(p_name text) returns uuid language sql as $$
  select id from catalog_items where brand_id = 'b0000000-0000-4000-8000-000000000003' and name = p_name and is_active
     and app.item_at_store(store_ids, 'e0000000-0000-4000-8000-000000000001') limit 1 $$;
-- a pickup bag at Prime29: truffle fries + lobster mac
create function pg_temp.bag(p_key text, p_extra jsonb default '{}'::jsonb) returns jsonb language sql as $$
  select jsonb_build_object('brand_id', 'b0000000-0000-4000-8000-000000000003', 'store_id', 'e0000000-0000-4000-8000-000000000001',
    'idempotency_key', p_key, 'fulfillment_mode', 'PICKUP', 'tip_percent', 0,
    'items', jsonb_build_array(jsonb_build_object('catalog_item_id', pg_temp.item('Truffle Fries'), 'quantity', 1),
                               jsonb_build_object('catalog_item_id', pg_temp.item('Lobster Mac & Cheese'), 'quantity', 1))) || p_extra $$;
create function pg_temp.oid(p jsonb) returns uuid language sql as $$ select (p ->> 'id')::uuid $$;
create function pg_temp.ref(p jsonb) returns text language sql as $$ select p #>> '{checkout,session_ref}' $$;
create function pg_temp.expect_error(p_sql text, p_like text, p_msg text) returns text language plpgsql as $$
begin
  begin
    execute p_sql;
  exception when others then
    if sqlerrm ilike p_like then return 'ok  ' || p_msg; end if;
    raise exception 'CHECK FAILED: % (got: %)', p_msg, sqlerrm;
  end;
  raise exception 'CHECK FAILED: % (no error raised)', p_msg;
end $$;

-- ---------------------------------------------------------------------------
\echo '--- 0. people: a PCD member with points, Prime29 staff, a Pip''s manager'
insert into auth.users (instance_id, id, aud, role, email, encrypted_password, email_confirmed_at, raw_app_meta_data, raw_user_meta_data)
values ('00000000-0000-0000-0000-000000000000', 'a3000000-0000-4000-8000-000000000001', 'authenticated', 'authenticated', 'mia@pcd.test', '', now(), '{}', '{}'),
       ('00000000-0000-0000-0000-000000000000', 'a3000000-0000-4000-8000-000000000002', 'authenticated', 'authenticated', 'gm@pcd.test', '', now(), '{}', '{}'),
       ('00000000-0000-0000-0000-000000000000', 'a3000000-0000-4000-8000-000000000003', 'authenticated', 'authenticated', 'lead@pcd.test', '', now(), '{}', '{}'),
       ('00000000-0000-0000-0000-000000000000', 'a3000000-0000-4000-8000-000000000004', 'authenticated', 'authenticated', 'line@pcd.test', '', now(), '{}', '{}');
insert into operator_users (id, brand_id, auth_user_id, store_id, display_name, email, role) values
  ('d3000000-0000-4000-8000-000000000002', :'brand', 'a3000000-0000-4000-8000-000000000002', :'store', 'Gina Manager', 'gm@pcd.test', 'STORE_MANAGER'),
  ('d3000000-0000-4000-8000-000000000003', :'brand', 'a3000000-0000-4000-8000-000000000003', :'store', 'Leo Lead', 'lead@pcd.test', 'SHIFT_LEAD'),
  ('d3000000-0000-4000-8000-000000000004', :'brand', 'a3000000-0000-4000-8000-000000000004', :'store', 'Kai Line', 'line@pcd.test', 'KITCHEN_STAFF');
insert into customers (id, brand_id, auth_user_id, first_name, last_name, email, phone_10d, postal_code, referral_code, preferred_store_id)
values ('63000000-0000-4000-8000-000000000001', :'brand', 'a3000000-0000-4000-8000-000000000001', 'Mia', 'Member', 'mia@pcd.test',
        '2485550101', '48322', 'MIAPCD01', :'store');
select app.loyalty_post(:'brand', (app.ensure_loyalty_account(:'brand', '63000000-0000-4000-8000-000000000001')).id, null,
  'OPERATOR_ADJUST', 1000, 0, 'Test balance', null, 'test:mia:1000') is not null as seeded \gset
select id as reward_id from loyalty_rewards where brand_id = :'brand' and name = 'Chocolate Lava Cake' \gset
create function pg_temp.mia() returns loyalty_accounts language sql as $$
  select * from loyalty_accounts where customer_id = '63000000-0000-4000-8000-000000000001' $$;
select pg_temp.ok(pg_temp.item('Truffle Fries') is not null and pg_temp.item('Lobster Mac & Cheese') is not null and :'reward_id' <> '',
  'Prime29 menu and the lava cake reward are there');
select pg_temp.ok(app.connection_mode(:'brand', :'store', 'TOAST_CHECKOUT') = 'SIMULATED', 'PCD Toast checkout is SIMULATED');

-- ---------------------------------------------------------------------------
\echo '--- 1. guest: browse → quote → place → simulated pay → kitchen → completed'
select pg_temp.as_anon();
set local role anon;
select public.customer_boot(:'brand', :'store') as boot \gset
select public.create_guest_session(:'brand', 'Gus Guest', '(248) 555-0199', 'gus@guest.test', 'device-pcd-1') ->> 'token' as gtoken \gset
reset role;
select pg_temp.bag('pcd-guest-1', jsonb_build_object('guest_token', :'gtoken')) as gbag \gset
select pg_temp.ok(jsonb_array_length((:'boot')::jsonb -> 'items') > 5, 'anon browses the PCD menu');
select pg_temp.as_anon();
set local role anon;
select public.quote_cart(:'gbag') as gq \gset
select public.place_order(:'gbag') as g1 \gset
select public.place_order(:'gbag') as g1r \gset
reset role;
select pg_temp.ok(((:'gq')::jsonb ->> 'ok')::boolean and ((:'gq')::jsonb ->> 'total_cents')::int > 0, 'guest quote ok');
select pg_temp.ok((:'g1')::jsonb ->> 'status' = 'PENDING_PAYMENT', 'order waits for payment');
select pg_temp.ok((:'g1')::jsonb ->> 'payment_state' = 'AWAITING_PAYMENT', 'payment_state AWAITING_PAYMENT');
select pg_temp.ok((:'g1')::jsonb #>> '{checkout,mode}' = 'SIMULATED' and ((:'g1')::jsonb #>> '{checkout,amount_cents}')::int = ((:'gq')::jsonb ->> 'total_cents')::int,
  'simulated checkout for the full total');
select pg_temp.ok((:'g1')::jsonb ->> 'pos_status' = 'NOT_SENT', 'unpaid order not sent to the kitchen / Toast');
select pg_temp.ok(((:'g1r')::jsonb ->> 'idempotent_replay')::boolean and pg_temp.oid(:'g1r') = pg_temp.oid(:'g1'), 'replay returns the same order');
select pg_temp.ok(pg_temp.ref(:'g1r') = pg_temp.ref(:'g1') and (:'g1r')::jsonb #>> '{checkout,status}' in ('CREATED', 'OPEN')
  and (:'g1r')::jsonb ->> 'payment_state' = 'AWAITING_PAYMENT', 'replay carries the open checkout (never looks placed)');
select pg_temp.ok((select count(*) from orders where idempotency_key = 'pcd-guest-1') = 1, 'one order row for the key');

select pg_temp.as_anon();
set local role anon;
select public.checkout_simulate(pg_temp.ref(:'g1'), 'PAID') as g1paid \gset
select public.place_order(:'gbag') as g1r2 \gset
reset role;
select pg_temp.ok((:'g1paid')::jsonb ->> 'status' = 'PAID' and (:'g1paid')::jsonb #>> '{order,status}' = 'RECEIVED', 'simulated pay → RECEIVED');
select pg_temp.ok((select pos_status from orders where id = pg_temp.oid(:'g1')) = 'ACCEPTED', 'paid order written to Toast (simulator)');
select pg_temp.ok((select status from payment_intents where order_id = pg_temp.oid(:'g1') and provider = 'TOAST') = 'CAPTURED', 'Toast payment captured');
select pg_temp.ok((:'g1r2')::jsonb ->> 'payment_state' = 'PAID' and (:'g1r2')::jsonb #>> '{checkout,status}' = 'PAID', 'replay after payment shows PAID');

select pg_temp.as_user('a3000000-0000-4000-8000-000000000004');
set local role authenticated;
select public.op_advance_order(pg_temp.oid(:'g1'), 'PREPARING') ->> 'status' as k1 \gset
select public.op_advance_order(pg_temp.oid(:'g1'), 'READY') ->> 'status' as k2 \gset
select pg_temp.expect_error(format('select public.op_advance_order(%L, %L)', pg_temp.oid(:'g1'), 'CANCELLED'), 'FORBIDDEN%', 'kitchen staff cannot cancel') as x \gset
reset role;
select pg_temp.as_user('a3000000-0000-4000-8000-000000000002');
set local role authenticated;
select public.op_advance_order(pg_temp.oid(:'g1'), 'COMPLETED') ->> 'status' as k3 \gset
reset role;
select pg_temp.ok(:'k1' = 'PREPARING' and :'k2' = 'READY' and :'k3' = 'COMPLETED', 'kitchen: PREPARING → READY → COMPLETED');
select pg_temp.ok((select shadow_points_earned from orders where id = pg_temp.oid(:'g1')) > 0, 'guest earns shadow points');

-- ---------------------------------------------------------------------------
\echo '--- 2. member: reward hold lives as long as the checkout'
select pg_temp.bag('pcd-mia-1', jsonb_build_object('reward_id', :'reward_id')) as mbag \gset
select pg_temp.as_user('a3000000-0000-4000-8000-000000000001');
set local role authenticated;
select public.place_order(:'mbag') as m1 \gset
reset role;
select pg_temp.ok((:'m1')::jsonb ->> 'status' = 'PENDING_PAYMENT', 'member reward order waits for payment');
select pg_temp.ok((select loyalty_points_held from orders where id = pg_temp.oid(:'m1')) = 150, '150 points held for the lava cake');
select pg_temp.ok((pg_temp.mia()).points_held = 150 and (pg_temp.mia()).points_balance = 1000, 'hold reserved, balance untouched');
-- 11 minutes later (past the 10-minute hold TTL) the checkout is still open
update orders set placed_at = now() - interval '11 minutes' where id = pg_temp.oid(:'m1');
select app.sweep_loyalty_holds() as swept \gset
select pg_temp.ok(not exists (select 1 from loyalty_ledger_entries where idempotency_key = 'release:' || pg_temp.oid(:'m1')),
  'hold sweeper leaves the hold while the checkout is open');
select pg_temp.as_anon();
set local role anon;
select public.checkout_simulate(pg_temp.ref(:'m1'), 'PAID') as m1paid \gset
reset role;
select pg_temp.ok(exists (select 1 from loyalty_ledger_entries where idempotency_key = 'commit:' || pg_temp.oid(:'m1')), 'reward committed on payment');
select pg_temp.ok((pg_temp.mia()).points_balance = 850 and (pg_temp.mia()).points_held = 0, 'points spent: 1000 → 850 (no free reward)');
select pg_temp.as_user('a3000000-0000-4000-8000-000000000002');
set local role authenticated;
select public.op_advance_order(pg_temp.oid(:'m1'), 'READY') ->> 'status' as mk1 \gset
select public.op_advance_order(pg_temp.oid(:'m1'), 'COMPLETED') ->> 'status' as mk2 \gset
reset role;
select pg_temp.ok(:'mk2' = 'COMPLETED' and (select loyalty_points_earned from orders where id = pg_temp.oid(:'m1')) > 0
  and exists (select 1 from loyalty_ledger_entries where idempotency_key = 'earn:' || pg_temp.oid(:'m1')), 'member earns points on completion');

-- a hold released by a slow payment is re-spent when the payment lands
select pg_temp.bag('pcd-mia-2', jsonb_build_object('reward_id', :'reward_id')) as mbag2 \gset
select pg_temp.as_user('a3000000-0000-4000-8000-000000000001');
set local role authenticated;
select public.place_order(:'mbag2') as m2 \gset
reset role;
select (pg_temp.mia()).points_balance as bal_before \gset
select app.settle_reward_hold(pg_temp.oid(:'m2'), false) is null as released \gset
select pg_temp.as_anon();
set local role anon;
select public.checkout_simulate(pg_temp.ref(:'m2'), 'PAID') as m2paid \gset
reset role;
select pg_temp.ok((pg_temp.mia()).points_balance = :bal_before - 150 and (pg_temp.mia()).points_held = 0,
  'payment after a released hold still spends the points');

-- ---------------------------------------------------------------------------
\echo '--- 3. declined and expired checkouts give everything back'
update catalog_item_overlays set stock_status = 'QUANTITY', quantity = 1, updated_by_operator_id = null
 where store_id = :'store' and catalog_item_id = pg_temp.item('Truffle Fries');
insert into catalog_item_overlays (brand_id, store_id, catalog_item_id, stock_status, quantity)
select :'brand', :'store', pg_temp.item('Truffle Fries'), 'QUANTITY', 1
 where not exists (select 1 from catalog_item_overlays where store_id = :'store' and catalog_item_id = pg_temp.item('Truffle Fries'));
select pg_temp.bag('pcd-mia-3', jsonb_build_object('reward_id', :'reward_id')) as mbag3 \gset
select pg_temp.as_user('a3000000-0000-4000-8000-000000000001');
set local role authenticated;
select public.place_order(:'mbag3') as m3 \gset
reset role;
select pg_temp.ok((select stock_status from catalog_item_overlays where store_id = :'store' and catalog_item_id = pg_temp.item('Truffle Fries')) = 'OUT_OF_STOCK',
  'last truffle fries taken by the pending order');
select pg_temp.as_anon();
set local role anon;
select public.checkout_simulate(pg_temp.ref(:'m3'), 'DECLINED') as m3dec \gset
reset role;
select pg_temp.ok((:'m3dec')::jsonb ->> 'status' = 'FAILED' and (:'m3dec')::jsonb #>> '{order,status}' = 'CANCELLED', 'declined → FAILED, order cancelled');
select pg_temp.ok((select stock_status = 'QUANTITY' and quantity = 1 from catalog_item_overlays where store_id = :'store' and catalog_item_id = pg_temp.item('Truffle Fries')),
  'stock restored after decline (was sold out at zero)');
select pg_temp.ok(exists (select 1 from loyalty_ledger_entries where idempotency_key = 'release:' || pg_temp.oid(:'m3')) and (pg_temp.mia()).points_held = 0,
  'reward hold released after decline');
select pg_temp.ok((select status from payment_intents where order_id = pg_temp.oid(:'m3')) = 'FAILED', 'payment intent FAILED');

select pg_temp.bag('pcd-guest-exp', jsonb_build_object('guest_token', :'gtoken')) as ebag \gset
select pg_temp.as_anon();
set local role anon;
select public.place_order(:'ebag') as e1 \gset
reset role;
update payment_checkout_sessions set expires_at = now() - interval '1 minute' where session_ref = pg_temp.ref(:'e1');
select pg_temp.as_anon();
set local role anon;
select public.checkout_simulate(pg_temp.ref(:'e1'), 'PAID') as e1pay \gset
select public.place_order(:'ebag') as e1r \gset
reset role;
select pg_temp.ok((:'e1pay')::jsonb ->> 'status' = 'EXPIRED' and (:'e1pay')::jsonb #>> '{order,status}' = 'CANCELLED', 'expired checkout cannot be paid');
select pg_temp.ok((:'e1r')::jsonb ->> 'payment_state' = 'NOT_PAID' and (:'e1r')::jsonb #>> '{checkout,status}' = 'EXPIRED'
  and (:'e1r')::jsonb ->> 'status' = 'CANCELLED', 'replay of an expired order says not paid');
select pg_temp.ok((select stock_status = 'QUANTITY' and quantity = 1 from catalog_item_overlays where store_id = :'store' and catalog_item_id = pg_temp.item('Truffle Fries')),
  'stock back after expiry');
-- the sweeper expires simulated sessions too
select pg_temp.bag('pcd-guest-sweep', jsonb_build_object('guest_token', :'gtoken')) as sbag \gset
select pg_temp.as_anon();
set local role anon;
select public.place_order(:'sbag') as sw1 \gset
reset role;
update payment_checkout_sessions set expires_at = now() - interval '1 minute' where session_ref = pg_temp.ref(:'sw1');
select app.sweep_checkouts() >= 1 as swept2 \gset
select pg_temp.ok((select status from payment_checkout_sessions where session_ref = pg_temp.ref(:'sw1')) = 'EXPIRED'
  and (select status from orders where id = pg_temp.oid(:'sw1')) = 'CANCELLED', 'sweep_checkouts expires and cancels');
update catalog_item_overlays set stock_status = 'IN_STOCK' where store_id = :'store' and catalog_item_id = pg_temp.item('Truffle Fries');

-- ---------------------------------------------------------------------------
\echo '--- 4. checkout_simulate is only for test restaurants'
select pg_temp.bag('pcd-guest-sim', jsonb_build_object('guest_token', :'gtoken')) as simbag \gset
select pg_temp.bag('pcd-guest-live', jsonb_build_object('guest_token', :'gtoken')) as livebag \gset
select pg_temp.as_anon();
set local role anon;
select public.place_order(:'simbag') as sim1 \gset
reset role;
update brands set status = 'ACTIVE' where id = :'brand';
select pg_temp.as_anon();
set local role anon;
select pg_temp.expect_error(format('select public.checkout_simulate(%L, %L)', pg_temp.ref(:'sim1'), 'PAID'), '%not allowed for a live restaurant%',
  'live brand: simulated payment refused') as x \gset
select pg_temp.expect_error(format('select public.place_order(%L::jsonb)', :'livebag'),
  '%still in test mode%', 'live brand: no orders through the simulated checkout') as x \gset
reset role;
update brands set status = 'DEMO' where id = :'brand';
insert into integration_connections (brand_id, store_id, provider, mode, status, settings)
values (:'brand', :'store', 'TOAST_CHECKOUT', 'PRODUCTION', 'CONNECTED', '{"session_minutes":15}');
select pg_temp.as_anon();
set local role anon;
select pg_temp.expect_error(format('select public.checkout_simulate(%L, %L)', pg_temp.ref(:'sim1'), 'PAID'), '%switched off%',
  'store switched to PRODUCTION: old simulated session cannot be paid') as x \gset
reset role;
select pg_temp.ok((select status from payment_checkout_sessions where session_ref = pg_temp.ref(:'sim1')) in ('CREATED', 'OPEN'), 'session not marked paid');

-- ---------------------------------------------------------------------------
\echo '--- 5. live (SANDBOX) checkout: amount checks, late payment, refunds'
update integration_connections set mode = 'SANDBOX' where brand_id = :'brand' and store_id = :'store' and provider = 'TOAST_CHECKOUT';
select pg_temp.bag('pcd-live-1', jsonb_build_object('guest_token', :'gtoken')) as lb1 \gset
select pg_temp.bag('pcd-live-2', jsonb_build_object('guest_token', :'gtoken')) as lb2 \gset
select pg_temp.bag('pcd-live-3', jsonb_build_object('guest_token', :'gtoken')) as lb3 \gset
select pg_temp.bag('pcd-live-4', jsonb_build_object('guest_token', :'gtoken')) as lb4 \gset
select pg_temp.as_anon();
set local role anon;
select public.place_order(:'lb1') as l1 \gset
select pg_temp.expect_error(format('select public.checkout_simulate(%L, %L)', pg_temp.ref(:'l1'), 'PAID'), '%paid on the payment page%',
  'SANDBOX session cannot be simulated') as x \gset
select pg_temp.expect_error(format('select public.checkout_confirm(%L, true, %L::jsonb)', pg_temp.ref(:'l1'), '{"amount_cents":1}'), '%permission denied%',
  'anon cannot confirm a payment') as x \gset
reset role;
select pg_temp.ok((:'l1')::jsonb #>> '{checkout,mode}' = 'SANDBOX', 'live session created');
select ((:'l1')::jsonb #>> '{checkout,amount_cents}')::int as l1amt \gset
set local role service_role;
select public.checkout_set_page(pg_temp.ref(:'l1'), 'https://pay.toast.test/s/1', 'tps_1') as l1page \gset
select public.checkout_confirm(pg_temp.ref(:'l1'), true, '{"payment_id":"tp_noamt"}'::jsonb) as l1noamt \gset
select public.checkout_confirm(pg_temp.ref(:'l1'), true, jsonb_build_object('payment_id', 'tp_1', 'amount_cents', :l1amt + 300, 'tip_cents', 300)) as l1ok \gset
reset role;
select pg_temp.ok((:'l1noamt')::jsonb ->> 'status' = 'OPEN', 'confirmation without an amount is not accepted');
select pg_temp.ok((:'l1ok')::jsonb ->> 'status' = 'PAID' and (select status from orders where id = pg_temp.oid(:'l1')) = 'RECEIVED',
  'tip added on the Toast page still matches');

-- wrong amount → not finalized, refunded
select pg_temp.as_anon();
set local role anon;
select public.place_order(:'lb2') as l2 \gset
reset role;
set local role service_role;
select public.checkout_confirm(pg_temp.ref(:'l2'), true, '{"payment_id":"tp_2","amount_cents":500}'::jsonb) as l2bad \gset
reset role;
select pg_temp.ok((:'l2bad')::jsonb ->> 'status' = 'FAILED' and (select status from orders where id = pg_temp.oid(:'l2')) = 'CANCELLED',
  'amount mismatch does not finalize; order cancelled');
select pg_temp.ok(exists (select 1 from order_refunds_and_disputes where order_id = pg_temp.oid(:'l2') and reason_code = 'PAYMENT_MISMATCH'
  and refund_amount_cents = 500 and psp_refund_status = 'PENDING' and refund_method = 'MANUAL'), 'mismatched money queued for refund (manual, pending)');

-- late payment after expiry
select pg_temp.as_anon();
set local role anon;
select public.place_order(:'lb3') as l3 \gset
reset role;
select ((:'l3')::jsonb #>> '{checkout,amount_cents}')::int as l3amt \gset
update payment_checkout_sessions set expires_at = now() - interval '1 minute' where session_ref = pg_temp.ref(:'l3');
select app.sweep_checkouts() is not null as sw3 \gset
select pg_temp.ok((select status from orders where id = pg_temp.oid(:'l3')) = 'CANCELLED', 'unopened live checkout expires');
set local role service_role;
select public.checkout_confirm(pg_temp.ref(:'l3'), true, jsonb_build_object('payment_id', 'tp_3', 'amount_cents', :l3amt)) as l3late \gset
reset role;
select pg_temp.ok((:'l3late')::jsonb ->> 'status' = 'EXPIRED' and (:'l3late')::jsonb #>> '{late_payment,amount_cents}' = :'l3amt', 'late payment recorded');
select pg_temp.ok((:'l3late')::jsonb ->> 'message' like '%refunding it in full%', 'guest told the late payment is being refunded');
select id as l3refund from order_refunds_and_disputes where order_id = pg_temp.oid(:'l3') and reason_code = 'LATE_PAYMENT' \gset
select pg_temp.ok((select psp_refund_status = 'PENDING' and refund_method = 'MANUAL' and coalesce(psp_refund_ref, '') not like 'mock%'
  from order_refunds_and_disputes where id = :'l3refund'), 'late payment refund is PENDING (manual), not a mock success');
select pg_temp.ok((select status = 'REFUNDED' and captured_at is not null from payment_intents where order_id = pg_temp.oid(:'l3') and provider = 'TOAST'),
  'the late money is on the order record and marked for refund');
set local role service_role;
select public.checkout_confirm(pg_temp.ref(:'l3'), true, jsonb_build_object('payment_id', 'tp_3', 'amount_cents', :l3amt)) as l3again \gset
reset role;
select pg_temp.ok((select count(*) from order_refunds_and_disputes where order_id = pg_temp.oid(:'l3')) = 1, 'repeat confirmation does not refund twice');
select pg_temp.as_user('a3000000-0000-4000-8000-000000000003');
set local role authenticated;
select public.op_payment_issues(:'store') as issues \gset
select public.op_mark_toast_refund_done(:'l3refund', 'TR-998') as l3done \gset
reset role;
select pg_temp.ok(exists (select 1 from jsonb_array_elements((:'issues')::jsonb -> 'refunds_to_finish') r where r ->> 'id' = :'l3refund')
  and exists (select 1 from jsonb_array_elements((:'issues')::jsonb -> 'late_payments') l where l ->> 'session_ref' = pg_temp.ref(:'l3')),
  'staff see the late payment and the refund to finish');
select pg_temp.ok((:'l3done')::jsonb ->> 'psp_refund_status' = 'SUCCEEDED' and (:'l3done')::jsonb ->> 'psp_refund_ref' = 'TR-998'
  and (:'l3done')::jsonb ->> 'resolved_at' is not null, 'staff mark the Toast refund done → SUCCEEDED');

-- opened live page: one Toast re-check, then a grace period before it expires
select pg_temp.as_anon();
set local role anon;
select public.place_order(:'lb4') as l4 \gset
reset role;
set local role service_role;
select public.checkout_set_page(pg_temp.ref(:'l4'), 'https://pay.toast.test/s/4', 'tps_4') is not null as p4 \gset
reset role;
select pg_temp.as_anon();
set local role anon;
select public.checkout_cancel(pg_temp.ref(:'l4')) as l4c \gset
reset role;
select pg_temp.ok((:'l4c')::jsonb ->> 'status' = 'OPEN' and ((:'l4c')::jsonb ->> 'still_open')::boolean, 'closing an opened Toast page does not cancel it');
select count(*) as q0 from net.http_request_queue \gset
update payment_checkout_sessions set expires_at = now() - interval '1 minute', verify_requested_at = null where session_ref = pg_temp.ref(:'l4');
select app.sweep_checkouts() is not null as sw4 \gset
select pg_temp.ok((select status from payment_checkout_sessions where session_ref = pg_temp.ref(:'l4')) = 'OPEN'
  and (select count(*) from net.http_request_queue) = :q0 + 1
  and (select body ->> 'action' from net.http_request_queue order by id desc limit 1) = 'verify', 'expiring live page is re-checked with Toast first');
update payment_checkout_sessions set expires_at = now() - interval '11 minutes', verify_requested_at = now() - interval '1 minute' where session_ref = pg_temp.ref(:'l4');
select app.sweep_checkouts() is not null as sw5 \gset
select pg_temp.ok((select status from payment_checkout_sessions where session_ref = pg_temp.ref(:'l4')) = 'EXPIRED', 'then expires after the grace period');

-- refund through the checkout contract's refund path
update integration_connections set settings = settings || '{"refund_path":"/checkout/v1/sessions/{id}/refunds"}'
 where brand_id = :'brand' and store_id = :'store' and provider = 'TOAST_CHECKOUT';
select pg_temp.as_user('a3000000-0000-4000-8000-000000000003');
set local role authenticated;
select public.op_create_refund(pg_temp.oid(:'l1'), 'PARTIAL', 'ITEM_MISSING', 500, 'Missing side') as r1 \gset
reset role;
select pg_temp.ok((:'r1')::jsonb ->> 'refund_method' = 'TOAST_API' and (:'r1')::jsonb ->> 'psp_refund_status' = 'PENDING'
  and (select body ->> 'action' from net.http_request_queue order by id desc limit 1) = 'refund', 'refund sent to Toast and PENDING');
set local role service_role;
select public.checkout_refund_request(((:'r1')::jsonb ->> 'id')::uuid) as r1req \gset
select public.checkout_refund_result(((:'r1')::jsonb ->> 'id')::uuid, true, 'tr_77') as r1res \gset
reset role;
select pg_temp.ok((:'r1req')::jsonb ->> 'session_ref' = pg_temp.ref(:'l1') and ((:'r1req')::jsonb ->> 'amount_cents')::int = 500, 'refund request names the session and amount');
select pg_temp.ok((:'r1res')::jsonb ->> 'psp_refund_status' = 'SUCCEEDED' and (:'r1res')::jsonb ->> 'psp_refund_ref' = 'tr_77', 'Toast refund result → SUCCEEDED');
select pg_temp.as_user('a3000000-0000-4000-8000-000000000003');
set local role authenticated;
select public.op_create_refund(pg_temp.oid(:'l1'), 'PARTIAL', 'ITEM_MISSING', 600) as r2 \gset
reset role;
set local role service_role;
select public.checkout_refund_result(((:'r2')::jsonb ->> 'id')::uuid, false, null, 'Toast said no') as r2res \gset
reset role;
select pg_temp.ok((:'r2res')::jsonb ->> 'psp_refund_status' = 'PENDING' and (:'r2res')::jsonb ->> 'refund_method' = 'MANUAL',
  'failed Toast refund falls back to a manual refund, still PENDING');
update integration_connections set mode = 'SIMULATED', settings = '{"session_minutes":15}' where brand_id = :'brand' and store_id = :'store' and provider = 'TOAST_CHECKOUT';

-- ---------------------------------------------------------------------------
\echo '--- 6. refund rules and cancelling a paid order'
select pg_temp.as_user('a3000000-0000-4000-8000-000000000004');
set local role authenticated;
select pg_temp.expect_error(format('select public.op_create_refund(%L, %L, %L, 100)', pg_temp.oid(:'g1'), 'PARTIAL', 'ITEM_MISSING'), 'FORBIDDEN%',
  'kitchen staff cannot refund') as x \gset
reset role;
select pg_temp.as_user('a3000000-0000-4000-8000-000000000003');
set local role authenticated;
select public.op_create_refund(pg_temp.oid(:'g1'), 'PARTIAL', 'ITEM_MISSING', 300, 'Cold fries') as gr1 \gset
select pg_temp.expect_error(format('select public.op_create_refund(%L, %L, %L, 999999)', pg_temp.oid(:'g1'), 'PARTIAL', 'ITEM_MISSING'), '%more than%',
  'cannot refund more than was paid') as x \gset
select pg_temp.expect_error(format('select public.op_create_refund(%L, %L, %L, 100)', pg_temp.oid(:'sim1'), 'PARTIAL', 'ITEM_MISSING'), '%not paid yet%',
  'cannot refund an unpaid order') as x \gset
reset role;
select pg_temp.ok((:'gr1')::jsonb ->> 'refund_method' = 'SIMULATED' and (:'gr1')::jsonb ->> 'psp_refund_status' = 'SUCCEEDED'
  and (:'gr1')::jsonb ->> 'psp_refund_ref' like 'sim_re_%', 'simulated checkout refund settles at once (sim reference)');
select pg_temp.ok(not exists (select 1 from order_refunds_and_disputes where brand_id = :'brand' and psp_refund_ref like 'mock_re_%'), 'no mock refund references');

-- member pays a reward order, then the restaurant cancels it
select pg_temp.bag('pcd-mia-4', jsonb_build_object('reward_id', :'reward_id')) as mbag4 \gset
update catalog_item_overlays set stock_status = 'QUANTITY', quantity = 5, updated_by_operator_id = null
 where store_id = :'store' and catalog_item_id = pg_temp.item('Truffle Fries');
select pg_temp.as_user('a3000000-0000-4000-8000-000000000001');
set local role authenticated;
select public.place_order(:'mbag4') as m4 \gset
reset role;
select pg_temp.as_anon();
set local role anon;
select public.checkout_simulate(pg_temp.ref(:'m4'), 'PAID') is not null as m4p \gset
reset role;
select (pg_temp.mia()).points_balance as bal4 \gset
select pg_temp.ok((select quantity from catalog_item_overlays where store_id = :'store' and catalog_item_id = pg_temp.item('Truffle Fries')) = 4, 'paid order took 1 of 5');
select pg_temp.as_user('a3000000-0000-4000-8000-000000000003');
set local role authenticated;
select public.op_advance_order(pg_temp.oid(:'m4'), 'CANCELLED', 'Kitchen ran out') as m4c \gset
reset role;
select pg_temp.ok((:'m4c')::jsonb ->> 'status' = 'CANCELLED', 'shift lead cancels a paid order');
select pg_temp.ok(exists (select 1 from order_refunds_and_disputes where order_id = pg_temp.oid(:'m4') and reason_code = 'ORDER_CANCELLED'
  and refund_scope = 'FULL' and refund_amount_cents = (select total_cents from orders where id = pg_temp.oid(:'m4'))), 'full refund queued on cancel');
select pg_temp.ok((select quantity from catalog_item_overlays where store_id = :'store' and catalog_item_id = pg_temp.item('Truffle Fries')) = 5, 'stock restored on cancel');
select pg_temp.ok((pg_temp.mia()).points_balance = :bal4 + 150, 'reward points returned on cancel');
update catalog_item_overlays set stock_status = 'IN_STOCK' where store_id = :'store' and catalog_item_id = pg_temp.item('Truffle Fries');

-- staff cancel an order still waiting for payment
select pg_temp.as_user('a3000000-0000-4000-8000-000000000003');
set local role authenticated;
select public.op_advance_order(pg_temp.oid(:'sim1'), 'CANCELLED') ->> 'status' as simc \gset
reset role;
select pg_temp.ok(:'simc' = 'CANCELLED' and (select status from payment_checkout_sessions where session_ref = pg_temp.ref(:'sim1')) = 'CANCELLED',
  'cancelling an unpaid order closes its checkout');

-- full refund by the manager returns the redeemed points
select pg_temp.as_user('a3000000-0000-4000-8000-000000000002');
set local role authenticated;
select public.op_create_refund(pg_temp.oid(:'m1'), 'FULL', 'FOOD_QUALITY', null, 'Overcooked') as mfull \gset
reset role;
select pg_temp.ok((select status from orders where id = pg_temp.oid(:'m1')) = 'REFUNDED', 'full refund → REFUNDED');
select pg_temp.ok(exists (select 1 from loyalty_ledger_entries where idempotency_key = 'unredeem:' || pg_temp.oid(:'m1')), 'redeemed reward points returned on full refund');
select pg_temp.ok(exists (select 1 from loyalty_ledger_entries where order_id = pg_temp.oid(:'m1') and entry_type = 'REVERSE' and points_delta < 0),
  'earned points reversed on refund');

-- ---------------------------------------------------------------------------
\echo '--- 7. Toast checkout OFF: no fabricated card payment, pay at the counter is explicit'
insert into integration_connections (brand_id, store_id, provider, mode, status, settings)
values (:'brand', :'store2', 'TOAST_CHECKOUT', 'OFF', 'NOT_CONNECTED', '{}');
select jsonb_build_object('brand_id', :'brand', 'store_id', :'store2', 'guest_token', :'gtoken', 'fulfillment_mode', 'PICKUP', 'tip_percent', 0,
  'items', jsonb_build_array(jsonb_build_object('catalog_item_id', (select id from catalog_items where brand_id = :'brand' and is_active
     and app.item_at_store(store_ids, :'store2') and not exists (select 1 from catalog_item_modifier_groups m join modifier_groups g on g.id = m.modifier_group_id
       where m.catalog_item_id = catalog_items.id and g.min_selections > 0) order by base_price_cents limit 1), 'quantity', 1))) as offbag \gset
select pg_temp.as_anon();
set local role anon;
select pg_temp.expect_error(format('select public.place_order(%L::jsonb)', (:'offbag')::jsonb || '{"idempotency_key":"pcd-off-1"}'), '%not set up%',
  'no checkout and no pay-at-counter: refused') as x \gset
select pg_temp.expect_error(format('select public.place_order(%L::jsonb)', (:'offbag')::jsonb || '{"idempotency_key":"pcd-off-2","fulfillment_mode":"DELIVERY","payment":{"method":"PAY_AT_COUNTER"}}'),
  '%Delivery orders are paid online%', 'no pay-at-counter for delivery') as x \gset
select public.place_order((:'offbag')::jsonb || '{"idempotency_key":"pcd-off-3","payment":{"method":"PAY_AT_COUNTER"}}') as off3 \gset
reset role;
select pg_temp.ok((:'off3')::jsonb ->> 'status' = 'RECEIVED' and (:'off3')::jsonb ->> 'payment_state' = 'PAY_AT_COUNTER', 'pay at the counter → kitchen, PAY_AT_COUNTER');
select pg_temp.ok(not exists (select 1 from payment_intents where order_id = pg_temp.oid(:'off3') and status = 'CAPTURED')
  and exists (select 1 from payment_intents where order_id = pg_temp.oid(:'off3') and provider = 'IN_STORE' and status = 'REQUIRES_ACTION'),
  'no CAPTURED payment is invented');
select pg_temp.ok(public.toast_order_payload(pg_temp.oid(:'off3')) #> '{checks,0,payments}' is null, 'Toast check carries no fake tender');

-- ---------------------------------------------------------------------------
\echo '--- 7b. quotes: first-order offers and sold-out rewards'
select pg_temp.as_anon();
set local role anon;
select public.create_guest_session(:'brand', 'Gus Again', '248-555-0199', 'other@guest.test', 'device-pcd-2') ->> 'token' as gtoken2 \gset
select public.create_guest_session(:'brand', 'Nora New', '248-555-0177', 'nora@guest.test', 'device-pcd-3') ->> 'token' as gtoken3 \gset
reset role;
select pg_temp.bag('q-1', jsonb_build_object('guest_token', :'gtoken2', 'promo_code', 'WELCOME15')) as qb2 \gset
select pg_temp.bag('q-2', jsonb_build_object('guest_token', :'gtoken3', 'promo_code', 'WELCOME15')) as qb3 \gset
select pg_temp.bag('q-3', jsonb_build_object('reward_id', :'reward_id')) as qb4 \gset
select pg_temp.as_anon();
set local role anon;
select public.quote_cart(:'qb2') as q2 \gset
select public.quote_cart(:'qb3') as q3 \gset
reset role;
select pg_temp.ok(not exists (select 1 from jsonb_array_elements((:'q2')::jsonb -> 'applied_offers') a where a ->> 'code' = 'WELCOME15'),
  'returning guest (same phone) cannot reuse a first-order offer');
select pg_temp.ok(exists (select 1 from jsonb_array_elements((:'q3')::jsonb -> 'applied_offers') a where a ->> 'code' = 'WELCOME15'),
  'a brand-new guest gets the first-order offer');
insert into catalog_item_overlays (brand_id, store_id, catalog_item_id, stock_status)
values (:'brand', :'store', pg_temp.item('Chocolate Lava Cake'), 'OUT_OF_STOCK')
on conflict (brand_id, store_id, catalog_item_id) do update set stock_status = 'OUT_OF_STOCK';
select pg_temp.as_user('a3000000-0000-4000-8000-000000000001');
set local role authenticated;
select public.quote_cart(:'qb4') as q4 \gset
reset role;
select pg_temp.ok(((:'q4')::jsonb ->> 'reward_points')::int = 0
  and exists (select 1 from jsonb_array_elements_text((:'q4')::jsonb -> 'warnings') w where w like '%sold out%'), 'sold-out reward item is not added and no points are held');
update catalog_item_overlays set stock_status = 'IN_STOCK' where store_id = :'store' and catalog_item_id = pg_temp.item('Chocolate Lava Cake');

-- ---------------------------------------------------------------------------
\echo '--- 8. sales report: 4 AM business day, refunds subtracted once'
-- a 1:30 AM order belongs to the night before
insert into orders (brand_id, store_id, order_number, guest_session_id, fulfillment_mode, status, pos_status, promised_at, opened_date,
  quoted_ready_minutes, subtotal_cents, tax_cents, total_cents, idempotency_key, placed_at)
select :'brand', :'store', 9001, (select id from guest_sessions where brand_id = :'brand' order by created_at desc limit 1), 'PICKUP', 'COMPLETED', 'ACCEPTED',
  t, t, 10, 1000, 60, 1060, 'pcd-late-night', t
  from (select ((app.business_date(now(), 'America/Detroit') - 1)::timestamp + interval '1 day 1 hour 30 minutes') at time zone 'America/Detroit' as t) x;
select app.business_date(now(), 'America/Detroit') as bday \gset
select pg_temp.as_user('a3000000-0000-4000-8000-000000000002');
set local role authenticated;
select public.op_sales_report(:'store', (:'bday')::date - 2, (:'bday')::date) as rep \gset
reset role;
select pg_temp.as_user('a3000000-0000-4000-8000-000000000003');
set local role authenticated;
select pg_temp.expect_error(format('select public.op_sales_report(%L, current_date, current_date)', :'store'), 'FORBIDDEN%', 'shift lead cannot open the sales report') as x \gset
reset role;
select pg_temp.ok(exists (select 1 from jsonb_array_elements((:'rep')::jsonb -> 'by_day') d
   where (d ->> 'day')::date = (:'bday')::date - 1 and (d ->> 'total_cents')::int >= 1060), '1:30 AM order counted on the previous business day');
select pg_temp.ok(((:'rep')::jsonb #>> '{totals,total_cents}')::bigint =
  (select sum(total_cents) from orders where store_id = :'store' and status not in ('PENDING_PAYMENT', 'CANCELLED')
     and app.business_date(placed_at, 'America/Detroit') between (:'bday')::date - 2 and (:'bday')::date),
  'sales include paid and refunded orders, never unpaid or cancelled ones');
select pg_temp.ok(((:'rep')::jsonb #>> '{totals,net_cents}')::bigint = ((:'rep')::jsonb #>> '{totals,total_cents}')::bigint - ((:'rep')::jsonb #>> '{refunds,cents}')::bigint,
  'net = sales - refunds');
select pg_temp.ok(((:'rep')::jsonb #>> '{refunds,cents}')::bigint =
  (select sum(r.refund_amount_cents) from order_refunds_and_disputes r join orders o on o.id = r.order_id
    where r.store_id = :'store' and o.status <> 'CANCELLED' and r.refund_scope <> 'MAKE_GOOD_CREDIT' and r.psp_refund_status <> 'FAILED'),
  'refunds of cancelled orders are not subtracted again');
select pg_temp.ok(((:'rep')::jsonb #>> '{refunds,cancelled_order_refunds_cents}')::bigint > 0, 'refunds of cancelled orders shown separately');

-- ---------------------------------------------------------------------------
\echo '--- 9. tenant isolation'
select set_config('request.jwt.claims', json_build_object('sub', 'a0000000-0000-4000-8000-000000000002', 'role', 'authenticated')::text, true);
set local role authenticated;
select pg_temp.expect_error(format('select public.op_payment_issues(%L)', :'store'), 'FORBIDDEN%', 'Pip''s manager cannot see PCD payment issues') as x \gset
select pg_temp.expect_error(format('select public.op_mark_toast_refund_done(%L)', :'l3refund'), 'FORBIDDEN%', 'Pip''s manager cannot settle PCD refunds') as x \gset
select pg_temp.expect_error(format('select public.op_create_refund(%L, %L, %L, 100)', pg_temp.oid(:'g1'), 'PARTIAL', 'ITEM_MISSING'), 'FORBIDDEN%',
  'Pip''s manager cannot refund PCD orders') as x \gset
select count(*) as pips_sees_pcd_refunds from order_refunds_and_disputes where brand_id = :'brand' \gset
reset role;
select pg_temp.ok(:pips_sees_pcd_refunds = 0, 'Pip''s manager reads no PCD refunds');
select pg_temp.as_anon();
set local role anon;
select pg_temp.expect_error(format('select public.checkout_refund_result(%L, true, %L)', :'l3refund', 'x'), '%permission denied%', 'anon cannot report refunds') as x \gset
reset role;

\echo 'PCD ORDERS CHECKOUT: ALL CHECKS PASSED'
rollback;
