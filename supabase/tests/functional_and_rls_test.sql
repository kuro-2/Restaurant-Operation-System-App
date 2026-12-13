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

\echo 'ALL CHECKS PASSED'
rollback;
