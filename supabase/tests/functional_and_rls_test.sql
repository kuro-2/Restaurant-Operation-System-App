-- =============================================================================
-- Functional + security gate (Phase 1 "RLS Gate" from the master plan).
-- Runs entirely inside a transaction and ROLLS BACK, so it is safe against the live project.
--   psql "$DATABASE_URL" -v ON_ERROR_STOP=1 -f supabase/tests/functional_and_rls_test.sql
-- Every check raises an exception on failure; a clean run ends with "ALL CHECKS PASSED".
-- =============================================================================
\set ON_ERROR_STOP 1
\set QUIET 1
begin;

create function pg_temp.ok(cond boolean, msg text) returns text language plpgsql as $$
begin
  if cond is not true then raise exception 'CHECK FAILED: %', msg; end if;
  return 'ok  ' || msg;
end $$;

-- impersonation helpers (mirror what PostgREST sets per request)
create function pg_temp.as_user(uid uuid) returns void language sql as $$
  select set_config('request.jwt.claims', json_build_object('sub', uid, 'role', 'authenticated')::text, true),
         set_config('request.headers', '{"x-brand-id":"b0000000-0000-4000-8000-000000000001"}', true);
$$;
create function pg_temp.as_anon(brand uuid) returns void language sql as $$
  select set_config('request.jwt.claims', '{"role":"anon"}', true),
         set_config('request.headers', json_build_object('x-brand-id', brand)::text, true);
$$;

\echo '--- 1. anonymous catalog browsing is brand-scoped'
select pg_temp.as_anon('b0000000-0000-4000-8000-000000000001');
set local role anon;
select count(*) filter (where brand_id = 'b0000000-0000-4000-8000-000000000001') as pips_items,
       count(*) filter (where brand_id <> 'b0000000-0000-4000-8000-000000000001') as other_items
  from catalog_items \gset
select public.customer_boot('b0000000-0000-4000-8000-000000000001', 'c0000000-0000-4000-8000-000000000001') as boot \gset
reset role;
select pg_temp.ok(:pips_items >= 13, 'anon sees Pip''s menu (' || :pips_items || ' items)');
select pg_temp.ok(:other_items = 0, 'anon cannot see Burger Bros items through RLS');
select pg_temp.ok(not has_table_privilege('anon', 'public.orders', 'select'), 'anon has no direct access to orders');
select pg_temp.ok(not has_table_privilege('anon', 'public.customers', 'select'), 'anon has no direct access to customers');
select pg_temp.ok(jsonb_array_length((:'boot')::jsonb -> 'items') = 12, 'customer_boot returns 12 public items');
select pg_temp.ok(not exists (select 1 from jsonb_array_elements((:'boot')::jsonb -> 'items') i where i ->> 'name' = 'Pip''s Secret Melt'),
  'secret menu hidden from anonymous users');
select pg_temp.ok(((:'boot')::jsonb #>> '{stores,0,state,accepting}')::boolean, 'Main St is accepting orders');

\echo '--- 2. guest checkout saga'
select pg_temp.as_anon('b0000000-0000-4000-8000-000000000001');
set local role anon;
select public.create_guest_session('b0000000-0000-4000-8000-000000000001', 'Gina Guest', '(555) 222-3333', 'gina@example.test', 'device-1') ->> 'token' as gtoken \gset
select public.quote_cart(jsonb_build_object('brand_id', 'b0000000-0000-4000-8000-000000000001', 'store_id', 'c0000000-0000-4000-8000-000000000001',
  'guest_token', :'gtoken', 'tip_percent', 15, 'items', jsonb_build_array(
    jsonb_build_object('catalog_item_id', '10000000-0000-4000-8000-000000000001', 'quantity', 2, 'selections', jsonb_build_array(
      jsonb_build_object('group_id', '20000000-0000-4000-8000-000000000001', 'option_id', '21000000-0000-4000-8000-000000000002', 'nested', jsonb_build_array(
        jsonb_build_object('group_id', '20000000-0000-4000-8000-000000000002', 'option_id', '21000000-0000-4000-8000-000000000004', 'nested', jsonb_build_array(
          jsonb_build_object('group_id', '20000000-0000-4000-8000-000000000003', 'option_id', '21000000-0000-4000-8000-000000000005'))))))),
    jsonb_build_object('catalog_item_id', '10000000-0000-4000-8000-000000000002', 'quantity', 1, 'selections', jsonb_build_array(
      jsonb_build_object('group_id', '20000000-0000-4000-8000-000000000008', 'option_id', '21000000-0000-4000-8000-000000000017'),
      jsonb_build_object('group_id', '20000000-0000-4000-8000-000000000008', 'option_id', '21000000-0000-4000-8000-000000000018'),
      jsonb_build_object('group_id', '20000000-0000-4000-8000-000000000008', 'option_id', '21000000-0000-4000-8000-000000000019')))))) as gquote \gset
reset role;
select pg_temp.ok(((:'gquote')::jsonb ->> 'ok')::boolean, 'guest quote ok: ' || coalesce((:'gquote')::jsonb ->> 'errors', ''));
-- 2x (649 + 250 double + 50 pepper jack) = 1898 ; chicken 599 + sauces 0+50+75 = 724 ; subtotal 2622 → free fries threshold met
select pg_temp.ok(((:'gquote')::jsonb ->> 'subtotal_cents')::int = 2622, 'nested + SEQUENCE_PRICE modifier pricing = $26.22 (got ' || ((:'gquote')::jsonb ->> 'subtotal_cents') || ')');
select pg_temp.ok(exists (select 1 from jsonb_array_elements((:'gquote')::jsonb -> 'lines') l where (l ->> 'is_promo_free_item')::boolean),
  'free fries auto-added over $15');
select pg_temp.ok(((:'gquote')::jsonb ->> 'tax_cents')::int > 0, 'tax computed');

select pg_temp.as_anon('b0000000-0000-4000-8000-000000000001');
set local role anon;
select public.place_order(jsonb_build_object('brand_id', 'b0000000-0000-4000-8000-000000000001', 'store_id', 'c0000000-0000-4000-8000-000000000001',
  'guest_token', :'gtoken', 'idempotency_key', 'test-guest-1', 'fulfillment_mode', 'CURBSIDE', 'vehicle', 'Blue Civic',
  'items', jsonb_build_array(jsonb_build_object('catalog_item_id', '10000000-0000-4000-8000-000000000003', 'quantity', 2, 'selections', jsonb_build_array(jsonb_build_object('group_id', '20000000-0000-4000-8000-000000000006', 'option_id', '21000000-0000-4000-8000-000000000013')))))) as gorder \gset
select public.place_order(jsonb_build_object('brand_id', 'b0000000-0000-4000-8000-000000000001', 'store_id', 'c0000000-0000-4000-8000-000000000001',
  'guest_token', :'gtoken', 'idempotency_key', 'test-guest-1',
  'items', jsonb_build_array(jsonb_build_object('catalog_item_id', '10000000-0000-4000-8000-000000000003', 'quantity', 2, 'selections', jsonb_build_array(jsonb_build_object('group_id', '20000000-0000-4000-8000-000000000006', 'option_id', '21000000-0000-4000-8000-000000000013')))))) as greplay \gset
select public.curbside_check_in(((:'gorder')::jsonb ->> 'id')::uuid, 'Blue Civic', '4', :'gtoken') as checkin \gset
reset role;
select pg_temp.ok((:'gorder')::jsonb ->> 'status' = 'RECEIVED', 'guest order RECEIVED');
select pg_temp.ok((:'gorder')::jsonb ->> 'pos_status' = 'ACCEPTED', 'mock Toast accepted guest order');
select pg_temp.ok(((:'greplay')::jsonb ->> 'idempotent_replay')::boolean and (:'greplay')::jsonb ->> 'id' = (:'gorder')::jsonb ->> 'id',
  'double-tap returns the same order (idempotency)');
select pg_temp.ok(((:'gorder')::jsonb ->> 'shadow_points_earned')::int > 0, 'guest accrues shadow points');
select pg_temp.ok((select opened_date = promised_at from orders where id = ((:'gorder')::jsonb ->> 'id')::uuid), 'openedDate = promisedDate');

\echo '--- 3. unmapped POS item lands in the rescue queue'
select pg_temp.as_anon('b0000000-0000-4000-8000-000000000001');
set local role anon;
select public.place_order(jsonb_build_object('brand_id', 'b0000000-0000-4000-8000-000000000001', 'store_id', 'c0000000-0000-4000-8000-000000000001',
  'guest_token', :'gtoken', 'idempotency_key', 'test-guest-salad',
  'items', jsonb_build_array(jsonb_build_object('catalog_item_id', '10000000-0000-4000-8000-000000000007', 'quantity', 1, 'selections',
    jsonb_build_array(jsonb_build_object('group_id', '20000000-0000-4000-8000-000000000011', 'option_id', '21000000-0000-4000-8000-000000000024')))))) as salad \gset
reset role;
select pg_temp.ok((:'salad')::jsonb ->> 'status' = 'FAILED_POS_HANDOFF', 'unmapped item → FAILED_POS_HANDOFF');

\echo '--- 4. member checkout with reward + promo + secret menu'
-- Member levels count earned points only (rewards_offers migration); the seed's 1,520 "migrated" points are an
-- OPERATOR_ADJUST, which never lifts a level. Alex earns his way to Gold here, through the normal ledger.
select app.loyalty_post(la.brand_id, la.id, null, 'BONUS', 1400, 0, 'Test: points earned up to Gold', null, 'test:alex:gold') ->> 'tier' as alex_tier
  from loyalty_accounts la join customers c on c.id = la.customer_id and c.brand_id = la.brand_id
 where c.auth_user_id = 'a0000000-0000-4000-8000-000000000010' and la.brand_id = 'b0000000-0000-4000-8000-000000000001' \gset
select pg_temp.ok(:'alex_tier' = 'GOLD', 'earning 1,500 lifetime points lifts Alex to Gold');
select pg_temp.as_user('a0000000-0000-4000-8000-000000000010');
set local role authenticated;
select public.my_profile('b0000000-0000-4000-8000-000000000001') as prof \gset
select public.customer_boot('b0000000-0000-4000-8000-000000000001', 'c0000000-0000-4000-8000-000000000001') as mboot \gset
select id as reward_id from loyalty_rewards where name = 'Free Seasoned Fries' \gset
select public.place_order(jsonb_build_object('brand_id', 'b0000000-0000-4000-8000-000000000001', 'store_id', 'c0000000-0000-4000-8000-000000000001',
  'idempotency_key', 'test-alex-1', 'promo_code', 'pip10', 'reward_id', :'reward_id', 'tip_percent', 10,
  'items', jsonb_build_array(
    jsonb_build_object('catalog_item_id', '10000000-0000-4000-8000-000000000009', 'quantity', 1),
    jsonb_build_object('catalog_item_id', '10000000-0000-4000-8000-000000000004', 'quantity', 1, 'selections', jsonb_build_array(
      jsonb_build_object('group_id', '20000000-0000-4000-8000-000000000006', 'option_id', '21000000-0000-4000-8000-000000000014', 'size', 'Large')))))) as morder \gset
select count(*) as alex_visible_orders from orders \gset
select count(*) as alex_visible_customers from customers \gset
reset role;
select pg_temp.ok((:'prof')::jsonb #>> '{loyalty,tier}' = 'GOLD', 'Alex is GOLD');
select pg_temp.ok(exists (select 1 from jsonb_array_elements((:'mboot')::jsonb -> 'items') i where i ->> 'name' = 'Pip''s Secret Melt'),
  'Gold member sees secret menu');
select pg_temp.ok((:'morder')::jsonb ->> 'pos_status' = 'ACCEPTED', 'member order accepted by POS');
select pg_temp.ok(((:'morder')::jsonb ->> 'discount_cents')::int > 0, 'PIP10 discount applied');
select pg_temp.ok(exists (select 1 from jsonb_array_elements((:'morder')::jsonb -> 'items') i where (i ->> 'is_reward')::boolean), 'reward item on order');
select pg_temp.ok((select count(*) from loyalty_ledger_entries where idempotency_key in ('hold:' || ((:'morder')::jsonb ->> 'id'), 'commit:' || ((:'morder')::jsonb ->> 'id'))) = 2,
  'loyalty HOLD_RESERVE then REDEEM_COMMIT');
select count(*) as alex_real_orders from orders o join customers c on c.id = o.customer_id
 where c.auth_user_id = 'a0000000-0000-4000-8000-000000000010' \gset
select pg_temp.ok(:alex_visible_orders = :alex_real_orders and (select count(*) from orders) > :alex_real_orders,
  'member sees only own orders (' || :alex_visible_orders || ' of ' || (select count(*) from orders) || ')');
select pg_temp.ok(:alex_visible_customers = 1, 'member sees only own customer row');

\echo '--- 5. new sign-up gets profile, loyalty account and 100 pt bonus'
insert into auth.users (instance_id, id, aud, role, email, encrypted_password, email_confirmed_at, raw_app_meta_data, raw_user_meta_data, created_at, updated_at)
values ('00000000-0000-0000-0000-000000000000', 'a0000000-0000-4000-8000-0000000000ff', 'authenticated', 'authenticated', 'new@pips.test', '', now(),
  '{}', '{"first_name":"Nia","last_name":"New","phone":"5553334444","postal_code":"10001","referral_code":"ALEXPIPS"}', now(), now());
select pg_temp.as_user('a0000000-0000-4000-8000-0000000000ff');
set local role authenticated;
select public.ensure_customer_profile('b0000000-0000-4000-8000-000000000001', p_guest_token => :'gtoken') as newprof \gset
reset role;
select pg_temp.ok(((:'newprof')::jsonb #>> '{loyalty,balance}')::int >= 100, 'sign-up bonus + claimed shadow points: ' || ((:'newprof')::jsonb #>> '{loyalty,balance}'));
select pg_temp.ok(exists (select 1 from customer_referrals where referral_code = 'ALEXPIPS'), 'referral recorded');

\echo '--- 6. kitchen lifecycle, refunds and role checks'
select pg_temp.as_user('a0000000-0000-4000-8000-000000000004');
set local role authenticated;
select public.op_dashboard('c0000000-0000-4000-8000-000000000001') as dash \gset
select public.op_orders('c0000000-0000-4000-8000-000000000001') as board \gset
select public.op_advance_order(((:'morder')::jsonb ->> 'id')::uuid, 'PREPARING') ->> 'status' as s1 \gset
select public.op_advance_order(((:'morder')::jsonb ->> 'id')::uuid, 'READY') ->> 'status' as s2 \gset
do $$ begin
  perform public.op_create_refund((select id from orders where idempotency_key = 'test-alex-1'), 'PARTIAL', 'ITEM_MISSING', 100);
  raise exception 'kitchen staff should not refund';
exception when others then
  if sqlerrm like 'kitchen staff should not refund' then raise; end if;
end $$;
reset role;
select pg_temp.ok(((:'dash')::jsonb #>> '{counts,new}')::int >= 2, 'kitchen dashboard counts new orders');
select pg_temp.ok(jsonb_array_length((:'board')::jsonb) >= 3, 'kitchen board lists active orders incl. rescue queue');
select pg_temp.ok(:'s1' = 'PREPARING' and :'s2' = 'READY', 'kitchen advances order to READY');

select pg_temp.as_user('a0000000-0000-4000-8000-000000000002');
set local role authenticated;
select public.op_advance_order(((:'morder')::jsonb ->> 'id')::uuid, 'COMPLETED') ->> 'status' as s3 \gset
select public.op_create_refund(((:'morder')::jsonb ->> 'id')::uuid, 'PARTIAL', 'ITEM_MISSING', 150, 'test') as refund \gset
select public.op_set_stock('c0000000-0000-4000-8000-000000000001', '10000000-0000-4000-8000-000000000002', 'OUT_OF_STOCK') as stock \gset
select public.op_set_store_controls('c0000000-0000-4000-8000-000000000001', p_busy_extra => 15) as ctl \gset
select public.op_pos_status('c0000000-0000-4000-8000-000000000001') as pos \gset
select public.op_retry_pos_handoff(((:'salad')::jsonb ->> 'id')::uuid) as retry \gset
select public.op_run_menu_sync('c0000000-0000-4000-8000-000000000001') as sync \gset
select public.op_menu('c0000000-0000-4000-8000-000000000001') as menu \gset
select public.op_tickets('c0000000-0000-4000-8000-000000000001') as tickets \gset
select public.op_store_admin('c0000000-0000-4000-8000-000000000001') as admin \gset
select public.op_orders('c0000000-0000-4000-8000-000000000001', 'HISTORY') as hist \gset
do $$ begin
  perform public.op_create_promo('c0000000-0000-4000-8000-000000000001', '{"title":"Best in town burgers","kind":"AMOUNT_OFF","amount_off_cents":100}');
  raise exception 'promo copy rule not enforced';
exception when others then
  if sqlerrm like 'promo copy rule not enforced' then raise; end if;
end $$;
reset role;
select pg_temp.ok(:'s3' = 'COMPLETED', 'manager completes order');
select pg_temp.ok(jsonb_array_length((:'menu')::jsonb -> 'items') = 13 and jsonb_array_length((:'menu')::jsonb -> 'promos') = 8, 'op_menu returns items + promos');
select pg_temp.ok((:'admin')::jsonb ? 'capacity' and (:'tickets')::jsonb ? 'refunds', 'store admin + tickets load');
select pg_temp.ok(exists (select 1 from jsonb_array_elements((:'hist')::jsonb) h
   where h ->> 'id' = (select id::text from orders where idempotency_key = 'test-alex-1')), 'history shows completed order');
select pg_temp.ok((select loyalty_points_earned from orders where idempotency_key = 'test-alex-1') > 0, 'points earned on completion');
select pg_temp.ok((select count(*) from order_refunds_and_disputes where order_id = ((:'morder')::jsonb ->> 'id')::uuid) = 1, 'dual refund row created');
select pg_temp.ok((select stock_status from catalog_item_overlays where store_id = 'c0000000-0000-4000-8000-000000000001'
  and catalog_item_id = '10000000-0000-4000-8000-000000000002') = 'OUT_OF_STOCK', 'item 86''d');
select pg_temp.ok((select busy_extra_minutes from stores where id = 'c0000000-0000-4000-8000-000000000001') = 15, 'busy +15 set');
select pg_temp.ok(((:'pos')::jsonb ->> 'unmapped_count')::int >= 1 or (:'pos')::jsonb ? 'unmapped', 'POS status reports unmapped items');

\echo '--- 7. cross-tenant isolation for operators'
select pg_temp.as_user('a0000000-0000-4000-8000-000000000006');
set local role authenticated;
select count(*) as bros_sees_pips_orders from orders where brand_id = 'b0000000-0000-4000-8000-000000000001' \gset
select count(*) as bros_sees_own_orders from orders \gset
do $$ begin
  perform public.op_dashboard('c0000000-0000-4000-8000-000000000001');
  raise exception 'cross-brand dashboard leak';
exception when others then
  if sqlerrm like 'cross-brand dashboard leak' then raise; end if;
end $$;
reset role;
select pg_temp.ok(:bros_sees_pips_orders = 0, 'Burger Bros owner sees zero Pip''s orders');
select pg_temp.ok(:bros_sees_own_orders = 1, 'Burger Bros owner sees own brand order');

\echo '--- 8. immutable ledgers'
select pg_temp.as_user('a0000000-0000-4000-8000-000000000001');
set local role authenticated;
do $$ begin
  update loyalty_ledger_entries set points_delta = 999999;
  raise exception 'ledger update allowed';
exception when insufficient_privilege then null; end $$;
reset role;
do $$ begin
  update loyalty_ledger_entries set points_delta = 1 where idempotency_key = 'seed:alex:bonus';
  raise exception 'ledger trigger missing';
exception when insufficient_privilege then null; end $$;
do $$ begin
  delete from gift_card_ledger_entries;
  raise exception 'gift card ledger delete allowed';
exception when insufficient_privilege then null; end $$;
select pg_temp.ok(true, 'loyalty / gift card ledgers reject UPDATE/DELETE (grants + triggers)');
select pg_temp.ok((select bool_and(relforcerowsecurity) from pg_class c join pg_namespace n on n.oid = c.relnamespace
  where n.nspname = 'public' and c.relkind = 'r'), 'FORCE RLS on every public table');
select pg_temp.ok((select count(*) from pg_roles where rolname in ('qsr_app_user', 'qsr_webhook_ingestor', 'qsr_outbox_worker') and not rolbypassrls) = 3,
  'service roles are NOBYPASSRLS');
select pg_temp.ok((select bool_and(c.relrowsecurity and c.relforcerowsecurity) from pg_class c join pg_namespace n on n.oid = c.relnamespace
  where n.nspname = 'public' and c.relname in ('brand_app_config', 'brand_app_config_history', 'loyalty_vouchers', 'integration_connections',
    'integration_secret_refs', 'integration_runs', 'toast_sim_catalogs', 'payment_checkout_sessions', 'reservations', 'ot_sim_tables',
    'ot_sim_reservations', 'ot_sim_slot_locks', 'integration_sync_state', 'guest360_outbox')), 'integration, checkout, reservation and config tables FORCE RLS');
-- worker roles only ever see the brand they set; nobody outside sees credentials, checkouts or bookings
set local role qsr_app_user;
select app.set_brand('b0000000-0000-4000-8000-000000000001') as worker_brand \gset
select count(*) filter (where brand_id <> 'b0000000-0000-4000-8000-000000000001') as worker_other_brand,
       count(*) as worker_own_brand from integration_connections \gset
select count(*) filter (where brand_id <> 'b0000000-0000-4000-8000-000000000001') as worker_other_items,
       count(*) as worker_items from catalog_items \gset
select count(*) as worker_overlays from catalog_item_overlays \gset
reset role;
select set_config('app.current_brand_id', '', true);
select pg_temp.as_anon('b0000000-0000-4000-8000-000000000003');
set local role anon;
select (select count(*) from integration_connections) + (select count(*) from integration_secret_refs) + (select count(*) from integration_runs)
     + (select count(*) from payment_checkout_sessions) + (select count(*) from reservations) + (select count(*) from guest360_outbox)
     + (select count(*) from toast_sim_catalogs) + (select count(*) from ot_sim_reservations) as anon_integration_rows \gset
reset role;
select pg_temp.as_user('a0000000-0000-4000-8000-000000000006');
set local role authenticated;
select (select count(*) from integration_connections where brand_id <> 'b0000000-0000-4000-8000-000000000002')
     + (select count(*) from reservations where brand_id <> 'b0000000-0000-4000-8000-000000000002')
     + (select count(*) from payment_checkout_sessions where brand_id <> 'b0000000-0000-4000-8000-000000000002') as bros_sees_other_integrations \gset
reset role;
select pg_temp.ok(:worker_other_brand = 0 and :worker_own_brand >= 0 and :worker_other_items = 0 and :worker_items >= 13 and :worker_overlays >= 0,
  'worker role (after app.set_brand) reads its own brand''s menu and connections, nothing else');
select pg_temp.ok(:anon_integration_rows = 0, 'anonymous callers see no connections, credentials, checkouts or bookings');
select pg_temp.ok(:bros_sees_other_integrations = 0, 'Burger Bros owner sees no PCD connections, checkouts or bookings');

\echo '--- 9. Toast loyalty contract'
set local role service_role;
select public.toast_loyalty_request('b0000000-0000-4000-8000-000000000001', '{"transactionType":"LOYALTY_INQUIRE","checkIdentifier":"NOPE"}') as tl404 \gset
select public.toast_loyalty_request('b0000000-0000-4000-8000-000000000001', '{"transactionType":"LOYALTY_SEARCH","searchCriteria":{"email":"alex@pips.test"}}') as tlsearch \gset
reset role;
select pg_temp.ok(((:'tl404')::jsonb ->> 'http_status')::int = 404 and (:'tl404')::jsonb #>> '{body,errorCode}' = 'ERROR_ACCOUNT_INVALID', 'unknown identifier → 404 ERROR_ACCOUNT_INVALID');
select pg_temp.ok(((:'tlsearch')::jsonb ->> 'http_status')::int = 200, 'loyalty search finds Alex');

\echo '--- 10. member issue report → automatic make-good credit'
select pg_temp.as_user('a0000000-0000-4000-8000-000000000010');
set local role authenticated;
select public.report_order_issue(((:'morder')::jsonb ->> 'id')::uuid, 'MISSING_ITEM', 'No shake') as issue \gset
reset role;
select pg_temp.ok((:'issue')::jsonb is not null, 'issue report accepted: ' || (:'issue')::jsonb::text);

\echo '--- 11. sales report: manager sees totals, shift lead is refused'
select pg_temp.as_user('a0000000-0000-4000-8000-000000000002');
set local role authenticated;
select public.op_sales_report('c0000000-0000-4000-8000-000000000001', current_date - 1, current_date + 1) as rep \gset
reset role;
select pg_temp.ok(((:'rep')::jsonb #>> '{totals,orders}')::int >= 1 and jsonb_typeof((:'rep')::jsonb -> 'top_items') = 'array', 'manager sales report includes today''s orders');
select pg_temp.as_user('a0000000-0000-4000-8000-000000000003');
set local role authenticated;
do $$ begin
  perform public.op_sales_report('c0000000-0000-4000-8000-000000000001', current_date - 1, current_date);
  raise exception 'shift lead should not see the sales report';
exception when others then
  if sqlerrm not like 'FORBIDDEN%' then raise; end if;
end $$;
reset role;
select pg_temp.ok(true, 'shift lead refused the sales report');

\echo '--- 12. review fixes: gift card PIN lockout, ticket credit caps, one report per order, promo approval'
select pg_temp.as_anon('b0000000-0000-4000-8000-000000000001');
set local role anon;
select public.check_gift_card('b0000000-0000-4000-8000-000000000001', '6050000000004242', '0000') as g1 \gset
select public.check_gift_card('b0000000-0000-4000-8000-000000000001', '6050000000004242', '0000') as g2 \gset
select public.check_gift_card('b0000000-0000-4000-8000-000000000001', '6050000000004242', '0000') as g3 \gset
select public.check_gift_card('b0000000-0000-4000-8000-000000000001', '6050000000004242', '0000') as g4 \gset
select public.check_gift_card('b0000000-0000-4000-8000-000000000001', '6050000000004242', '0000') as g5 \gset
select public.check_gift_card('b0000000-0000-4000-8000-000000000001', '6050000000004242', '1234') as g6 \gset
reset role;
select pg_temp.ok((:'g1')::jsonb ->> '__error' = 'Gift card number or PIN is not right.', 'wrong gift card PIN is refused');
select pg_temp.ok((:'g6')::jsonb ->> '__error' like 'Too many wrong PINs%', 'gift card locks after 5 wrong PINs (even with the right PIN)');
update gift_cards set pin_locked_until = null, pin_failed_attempts = 0 where card_last4 = '4242';

select pg_temp.as_user('a0000000-0000-4000-8000-000000000003');
set local role authenticated;
do $$ begin
  perform public.op_resolve_ticket((select id from customer_support_tickets order by created_at desc limit 1), 'MANAGER_CALLBACK', 5000);
  raise exception 'lead granted 5000 points';
exception when others then
  if sqlerrm not like 'FORBIDDEN%' then raise; end if;
end $$;
select public.op_resolve_ticket((select id from customer_support_tickets order by created_at desc limit 1), 'MANAGER_CALLBACK', 100) as closed \gset
reset role;
select pg_temp.ok((:'closed')::jsonb ->> 'status' = 'CLOSED', 'shift lead credits are capped; small credit closes the ticket');

select pg_temp.as_user('a0000000-0000-4000-8000-000000000010');
set local role authenticated;
do $$ begin
  perform public.report_order_issue((select order_id from customer_support_tickets order by created_at desc limit 1), 'WRONG_ITEM', 'again');
  raise exception 'second report accepted';
exception when others then
  if sqlerrm not like 'We already have a report%' then raise; end if;
end $$;
reset role;
select pg_temp.ok(true, 'a closed report cannot be reopened for more points');

select pg_temp.as_user('a0000000-0000-4000-8000-000000000002');
set local role authenticated;
do $$ begin
  perform public.op_toggle_promo('30000000-0000-4000-8000-000000000008', true);
  raise exception 'unapproved promo switched on';
exception when others then
  if sqlerrm not like 'HQ has to approve%' then raise; end if;
end $$;
reset role;
select pg_temp.ok(true, 'manager cannot switch on an offer HQ has not approved');

\echo '--- 13. menu setup: one method per restaurant, manual editor, menu API, photos'
-- Burger Bros (demo) is on the manual menu; Pip's is on the POS API method. (The menu_setup migration switches
-- Burger Bros only when the seed already exists; on a fresh build the seed comes after it, so set it here.)
update brands set menu_source = 'MANUAL', menu_source_changed_at = now() where slug = 'burger-bros' and menu_source <> 'MANUAL';
select pg_temp.as_user('a0000000-0000-4000-8000-000000000006');
set local role authenticated;
select public.op_menu_setup('c0000000-0000-4000-8000-000000000010') as bbsetup \gset
select public.op_save_menu_category('c0000000-0000-4000-8000-000000000010', '{"name":"Sides"}') ->> 'id' as bbcat \gset
select public.op_save_option_group('c0000000-0000-4000-8000-000000000010', '{"name":"Dip","min":0,"max":2,
  "options":[{"name":"Ranch","price_cents":0,"is_default":true},{"name":"Chipotle mayo","price_cents":75}]}') ->> 'id' as bbgrp \gset
select public.op_save_menu_item('c0000000-0000-4000-8000-000000000010', jsonb_build_object(
  'category_id', :'bbcat', 'name', 'Loaded Tots', 'description', 'Crispy tater tots with cheddar, chives and smoky bacon bits.',
  'price_cents', 649, 'calories', 540, 'allergens', jsonb_build_array('milk', 'tree nuts'), 'diet', '[]'::jsonb, 'spice', 1,
  'prep', 2, 'tag', 'New', 'art', 'fries', 'option_groups', jsonb_build_array(:'bbgrp'))) as bbitem \gset
do $$ begin
  perform public.op_save_menu_item('c0000000-0000-4000-8000-000000000010', '{"name":"X","description":"short","price_cents":1}'::jsonb);
  raise exception 'bad item accepted';
exception when others then if sqlerrm not like 'Name must be%' then raise; end if; end $$;
do $$ begin
  perform public.op_save_menu_item('c0000000-0000-4000-8000-000000000010', '{"name":"Wings","description":"Ten crispy wings","price_cents":899,"diet":["ch","vg"]}'::jsonb);
  raise exception 'vegan chicken accepted';
exception when others then if sqlerrm not like '%can''t be vegetarian or vegan%' then raise; end if; end $$;
do $$ begin
  perform public.op_save_menu_item('c0000000-0000-4000-8000-000000000010', '{"name":"Wings","description":"Ten crispy wings","price_cents":899,"allergens":["glitter"]}'::jsonb);
  raise exception 'unknown allergen accepted';
exception when others then if sqlerrm not like 'Unknown allergen%' then raise; end if; end $$;
do $$ begin
  perform public.op_save_menu_item('c0000000-0000-4000-8000-000000000010', '{"name":"Wings","description":"Ten crispy wings","price_cents":899,
    "image_url":"https://evil.example/x.jpg"}'::jsonb);
  raise exception 'outside photo accepted';
exception when others then if sqlerrm not like 'The photo must be uploaded%' then raise; end if; end $$;
do $$ begin
  perform public.op_remove_menu_category('c0000000-0000-4000-8000-000000000010', (select id from menu_groups where name = 'Sides'
    and brand_id = 'b0000000-0000-4000-8000-000000000002'));
  raise exception 'category with items removed';
exception when others then if sqlerrm not like 'Move or remove%' then raise; end if; end $$;
select app.can_edit_menu_folder('b0000000-0000-4000-8000-000000000002/abcdefgh12.jpg') as own_folder,
       app.can_edit_menu_folder('b0000000-0000-4000-8000-000000000001/abcdefgh12.jpg') as other_folder,
       app.can_edit_menu_folder('b0000000-0000-4000-8000-000000000002/../x.jpg') as bad_name \gset
do $$ begin
  perform public.op_save_menu_item('c0000000-0000-4000-8000-000000000001', '{"name":"Hack","description":"Not my restaurant","price_cents":1}'::jsonb);
  raise exception 'other brand edited';
exception when others then if sqlerrm not like 'FORBIDDEN%' then raise; end if; end $$;
reset role;
select pg_temp.ok((:'bbsetup')::jsonb ->> 'mode' = 'MANUAL' and ((:'bbsetup')::jsonb ->> 'can_edit')::boolean, 'Burger Bros owner sees the manual menu and can edit');
select pg_temp.ok((:'bbitem')::jsonb ->> 'name' = 'Loaded Tots' and (:'bbitem')::jsonb -> 'allergens' @> '["Dairy","Tree nut"]'::jsonb,
  'manual item saved; allergens stored in the customer filter''s spelling');
select pg_temp.ok((select count(*) from catalog_item_modifier_groups where catalog_item_id = ((:'bbitem')::jsonb ->> 'id')::uuid) = 1, 'item linked to its option group');
select pg_temp.ok(true, 'manual editor rejects bad names, vegan chicken, unknown allergens, outside photos, deleting a non-empty category');
select pg_temp.ok(:'own_folder'::boolean and not :'other_folder'::boolean and not :'bad_name'::boolean, 'photo uploads only into the owner''s own brand folder');
select pg_temp.ok(true, 'an owner cannot edit another restaurant''s menu');
select pg_temp.as_anon('b0000000-0000-4000-8000-000000000002');
set local role anon;
select public.customer_boot('b0000000-0000-4000-8000-000000000002', 'c0000000-0000-4000-8000-000000000010') as bbboot \gset
reset role;
select pg_temp.ok(exists (select 1 from jsonb_array_elements((:'bbboot')::jsonb -> 'items') i where i ->> 'name' = 'Loaded Tots'
  and i ->> 'description' like 'Crispy tater tots%' and (i -> 'modifier_group_ids') ? (:'bbgrp')), 'new manual item reaches the customer app with its options');

-- store staff cannot change the menu or the method
select pg_temp.as_user('a0000000-0000-4000-8000-000000000002');
set local role authenticated;
do $$ begin
  perform public.op_set_menu_source('c0000000-0000-4000-8000-000000000001', 'MANUAL');
  raise exception 'manager switched menu method';
exception when others then if sqlerrm not like 'FORBIDDEN%' then raise; end if; end $$;
reset role;
select pg_temp.ok(true, 'only Brand HQ can switch between API and manual');

-- Pip's uses the API: manual edits are refused, imports work
select pg_temp.as_user('a0000000-0000-4000-8000-000000000001');
set local role authenticated;
do $$ begin
  perform public.op_save_menu_category('c0000000-0000-4000-8000-000000000001', '{"name":"Snacks"}');
  raise exception 'manual edit allowed in API mode';
exception when others then if sqlerrm not like 'Your menu comes from your POS%' then raise; end if; end $$;
select public.op_create_menu_api_key('c0000000-0000-4000-8000-000000000001', 'Toast') ->> 'key' as mkey \gset
reset role;
select pg_temp.ok(true, 'manual editing is blocked while the API method is on');
select pg_temp.ok(not exists (select 1 from menu_api_keys where key_hash = :'mkey'), 'API keys are stored hashed');
select pg_temp.as_anon('b0000000-0000-4000-8000-000000000001');
set local role anon;
select public.menu_api_import('pipmenu_' || repeat('0', 48), '{}') as badkey \gset
select public.menu_api_import(:'mkey', '{"mode":"partial","categories":[{"id":"snk","name":"Snacks"}],
  "items":[{"id":"T-1","name":"Pretzel","category":"nope","price_cents":-5}]}') as badmenu \gset
select public.menu_api_import(:'mkey', '{"mode":"partial","categories":[{"id":"snk","name":"Snacks","sort":9}],
  "option_groups":[{"id":"salt","name":"Salt","min":1,"max":1,"options":[{"id":"s1","name":"Sea salt","default":true},{"id":"s2","name":"No salt"}]}],
  "items":[{"id":"T-PRETZEL","name":"Soft Pretzel","description":"Warm pretzel with mustard","category":"snk","price_cents":399,
            "allergens":["Gluten"],"diet":["vg"],"option_groups":["salt"],"image_url":"https://cdn.example.test/pretzel.jpg"}]}') as goodmenu \gset
reset role;
select pg_temp.ok((:'badkey')::jsonb ->> 'ok' = 'false', 'menu API refuses an unknown key');
select pg_temp.ok((:'badmenu')::jsonb ->> 'ok' = 'false' and jsonb_array_length((:'badmenu')::jsonb -> 'errors') >= 2
  and not exists (select 1 from catalog_items where pos_reference_code = 'T-1'), 'invalid import lists every problem and changes nothing');
select pg_temp.ok((:'goodmenu')::jsonb ->> 'ok' = 'true' and ((:'goodmenu')::jsonb ->> 'items_created')::int = 1, 'partial import adds the item: ' || (:'goodmenu')::text);
select pg_temp.ok((select dietary_tags @> '{v,vg}' and pos_reference_code = 'T-PRETZEL' from catalog_items where pos_reference_code = 'T-PRETZEL'),
  'imported item keeps its POS code (vegan also marks vegetarian)');
select pg_temp.ok((select count(*) from menu_import_runs where status = 'REJECTED') >= 1, 'rejected imports are logged for the owner');
set local role anon;
select public.menu_api_import(:'mkey', '{"mode":"full","categories":[{"id":"snk","name":"Snacks"}],
  "items":[{"id":"T-PRETZEL","name":"Soft Pretzel","description":"Warm pretzel","category":"snk","price_cents":449}]}') as fullmenu \gset
reset role;
select pg_temp.ok(((:'fullmenu')::jsonb ->> 'items_removed')::int >= 12
  and (select base_price_cents from catalog_items where pos_reference_code = 'T-PRETZEL') = 449, 'full import makes the POS the source of truth');

-- manual restaurants: imports switched off; orders skip the POS
select pg_temp.as_user('a0000000-0000-4000-8000-000000000006');
set local role authenticated;
select public.op_create_menu_api_key('c0000000-0000-4000-8000-000000000010', 'Test') ->> 'key' as bbkey \gset
reset role;
set local role anon;
select public.menu_api_import(:'bbkey', '{"categories":[],"items":[]}') as bbimport \gset
reset role;
select pg_temp.ok((:'bbimport')::jsonb #>> '{errors,0}' like 'This restaurant uses the manual menu%', 'menu API is off for a manual-menu restaurant');
update brands set menu_source = 'MANUAL' where id = 'b0000000-0000-4000-8000-000000000001';
select id as horder from orders where brand_id = 'b0000000-0000-4000-8000-000000000001' order by placed_at desc, id limit 1 \gset
select app.pos_handoff(:'horder') as handed \gset
select pg_temp.ok((select pos_status from orders where id = :'horder') = 'NOT_INTEGRATED',
  'manual-menu orders go straight to the kitchen board');

select pg_temp.as_user('a0000000-0000-4000-8000-000000000002');
set local role authenticated;
select public.op_update_item('c0000000-0000-4000-8000-000000000001', '10000000-0000-4000-8000-000000000003', '{"store_price_cents": 1234, "is_visible": true}') as upd \gset
do $$ begin
  perform public.op_update_item('c0000000-0000-4000-8000-000000000001', '10000000-0000-4000-8000-000000000003', '{"name": "Renamed"}');
  raise exception 'manager renamed an item';
exception when others then if sqlerrm not like 'Item details%' then raise; end if; end $$;
reset role;
select pg_temp.ok((select price_override_cents from catalog_item_overlays where store_id = 'c0000000-0000-4000-8000-000000000001'
  and catalog_item_id = '10000000-0000-4000-8000-000000000003') = 1234, 'a store can set its own price');
select pg_temp.ok(true, 'item details can only change through the chosen menu method');
\echo '--- 14. team invites and opening hours from the app'
select pg_temp.as_user('a0000000-0000-4000-8000-000000000002');
set local role authenticated;
select public.op_add_staff('c0000000-0000-4000-8000-000000000001', '{"email":"Alex@Pips.test","name":"Alex Kim","role":"KITCHEN_STAFF"}') as inv \gset
do $$ begin
  perform public.op_add_staff('c0000000-0000-4000-8000-000000000001', '{"email":"boss@pips.test","name":"New Boss","role":"STORE_MANAGER"}');
  raise exception 'manager made a manager';
exception when others then if sqlerrm not like 'FORBIDDEN%' then raise; end if; end $$;
do $$ begin
  perform public.op_set_store_hours('c0000000-0000-4000-8000-000000000001', '[{"day":1,"opens":"22:00","closes":"09:00"}]');
  raise exception 'backwards hours accepted';
exception when others then if sqlerrm not like 'Monday closes%' then raise; end if; end $$;  -- "before it opens" or, with late-night hours, "…the next morning"
select public.op_set_store_hours('c0000000-0000-4000-8000-000000000001',
  (select jsonb_agg(jsonb_build_object('day', d, 'opens', '00:00', 'closes', '23:59')) from generate_series(0, 6) d)) as hrs \gset
select public.op_team('c0000000-0000-4000-8000-000000000001') as team \gset
reset role;
select pg_temp.ok((:'inv')::jsonb ->> 'code' ~ '^[A-Z2-9]{4}-[A-Z2-9]{4}$', 'manager gets a one-time invite code');
select pg_temp.ok(true, 'a manager cannot create another manager');
select pg_temp.ok(((:'hrs')::jsonb ->> 'ok')::boolean and (select count(*) from store_hours where store_id = 'c0000000-0000-4000-8000-000000000001') = 7,
  'manager sets opening hours; backwards hours are refused');
select pg_temp.ok(exists (select 1 from jsonb_array_elements((:'team')::jsonb -> 'members') m where m ->> 'email' = 'alex@pips.test' and (m ->> 'pending')::boolean),
  'invited person shows as pending');
select pg_temp.ok(not exists (select 1 from operator_users where invite_code_hash = replace((:'inv')::jsonb ->> 'code', '-', '')), 'invite codes are stored hashed');

select pg_temp.as_user('a0000000-0000-4000-8000-000000000010');
set local role authenticated;
do $$ begin
  perform public.op_accept_invite('AAAA-AAAA');
  raise exception 'wrong code accepted';
exception when others then if sqlerrm not like 'That code doesn''t match%' then raise; end if; end $$;
select public.op_accept_invite(lower((:'inv')::jsonb ->> 'code')) as acc \gset
select public.operator_bootstrap() as alexboot \gset
reset role;
select pg_temp.ok((:'acc')::jsonb ->> 'role' = 'KITCHEN_STAFF' and jsonb_array_length((:'alexboot')::jsonb) = 1,
  'the invited person enters the code and gets kitchen access');
select pg_temp.as_user('a0000000-0000-4000-8000-000000000003');
set local role authenticated;
do $$ begin
  perform public.op_remove_staff('c0000000-0000-4000-8000-000000000001', (select id from operator_users where email = 'alex@pips.test'));
  raise exception 'shift lead removed staff';
exception when others then if sqlerrm not like 'FORBIDDEN%' then raise; end if; end $$;
reset role;
select pg_temp.as_user('a0000000-0000-4000-8000-000000000002');
set local role authenticated;
select public.op_remove_staff('c0000000-0000-4000-8000-000000000001', (select id from operator_users where email = 'alex@pips.test')) as rem \gset
reset role;
select pg_temp.ok(not (select is_active from operator_users where email = 'alex@pips.test'), 'only a manager can remove staff; removed staff lose access');
\echo 'ALL CHECKS PASSED'
rollback;
