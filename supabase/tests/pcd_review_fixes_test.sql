-- =============================================================================
-- PCD review fixes (migration 20261222000500): one regression check per finding.
-- Runs in a transaction and ROLLS BACK.
--   psql "$DATABASE_URL" -v ON_ERROR_STOP=1 -f supabase/tests/pcd_review_fixes_test.sql
-- A clean run ends with "PCD REVIEW FIXES: ALL CHECKS PASSED".
-- =============================================================================
\set ON_ERROR_STOP 1

begin;

create function pg_temp.ok(cond boolean, msg text) returns void language plpgsql as $$
begin
  if cond is not true then raise exception 'CHECK FAILED: %', msg; end if;
  raise notice 'ok  %', msg;
end $$;

-- run SQL as a PostgREST caller (anon / authenticated / service_role) and return its jsonb
create function pg_temp.as_(p_role text, p_uid uuid, p_sql text) returns jsonb language plpgsql as $$
declare res jsonb;
begin
  perform set_config('request.jwt.claims', case when p_uid is null then json_build_object('role', p_role)::text
                                                else json_build_object('sub', p_uid, 'role', p_role)::text end, true);
  perform set_config('request.headers', '{"x-brand-id":"b0000000-0000-4000-8000-000000000003"}', true);
  execute format('set local role %I', p_role);
  execute p_sql into res;
  reset role;
  return res;
end $$;

-- same, but returns the error message (null when it worked)
create function pg_temp.err_(p_role text, p_uid uuid, p_sql text) returns text language plpgsql as $$
begin
  perform set_config('request.jwt.claims', case when p_uid is null then json_build_object('role', p_role)::text
                                                else json_build_object('sub', p_uid, 'role', p_role)::text end, true);
  perform set_config('request.headers', '{"x-brand-id":"b0000000-0000-4000-8000-000000000003"}', true);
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

create function pg_temp.brand() returns uuid language sql immutable as $$ select 'b0000000-0000-4000-8000-000000000003'::uuid $$;
create function pg_temp.sa() returns uuid language sql immutable as $$ select 'e0000000-0000-4000-8000-000000000001'::uuid $$;   -- Prime29
create function pg_temp.sb() returns uuid language sql immutable as $$ select 'e0000000-0000-4000-8000-000000000002'::uuid $$;   -- Sexy Steak
create function pg_temp.sc() returns uuid language sql immutable as $$ select 'e0000000-0000-4000-8000-000000000003'::uuid $$;   -- Aurora WB
create function pg_temp.u(p text) returns uuid language sql immutable as $$
  select case p when 'mgr' then 'a5000000-0000-4000-8000-000000000001' when 'lead' then 'a5000000-0000-4000-8000-000000000002'
                when 'line' then 'a5000000-0000-4000-8000-000000000003' when 'rachel' then 'a5000000-0000-4000-8000-000000000004'
                when 'mia' then 'a5000000-0000-4000-8000-000000000005' when 'zed' then 'a5000000-0000-4000-8000-000000000006' end::uuid $$;
-- three service days from now (store-local, 4 AM cut-off)
create function pg_temp.d() returns date language sql stable as $$
  select ((now() at time zone 'America/Detroit') - interval '4 hours')::date + 3 $$;
create function pg_temp.at(p_days integer, p_clock text) returns timestamptz language sql stable as $$
  select ((pg_temp.d() + p_days) + p_clock::time) at time zone 'America/Detroit' $$;
create function pg_temp.ot(p_store uuid, p_patch jsonb) returns void language sql as $$
  update integration_connections set settings = settings || p_patch where store_id = p_store and provider = 'OPENTABLE' $$;
create function pg_temp.book(p_store uuid, p_party integer, p_at timestamptz, p_key text, p_token text, p_extra jsonb default '{}') returns text
language sql stable as $$
  select format('select public.book_reservation(%L::jsonb)', (jsonb_build_object('brand_id', pg_temp.brand(), 'store_id', p_store,
    'party_size', p_party, 'start_at', p_at, 'idempotency_key', p_key, 'guest_token', p_token) || p_extra)::text) $$;
create function pg_temp.guest(p_name text, p_phone text, p_email text) returns text language sql as $$
  select pg_temp.as_('anon', null, format('select public.create_guest_session(%L, %L, %L, %L, null)', pg_temp.brand(), p_name, p_phone, p_email)) ->> 'token' $$;
create function pg_temp.pay(p_reservation uuid, p_amount integer default null) returns payment_checkout_sessions language plpgsql as $$
declare cs payment_checkout_sessions;
begin
  select c.* into cs from payment_checkout_sessions c join reservations r on r.checkout_session_id = c.id where r.id = p_reservation;
  return app.checkout_finalize(cs.id, true, jsonb_build_object('amount_cents', coalesce(p_amount, cs.amount_cents), 'payment_id', 'pay_' || substr(md5(cs.id::text), 1, 10)), null);
end $$;
create function pg_temp.r(p_id uuid) returns reservations language sql stable as $$ select * from reservations where id = p_id $$;
create function pg_temp.queued(p_fn text) returns integer language sql stable as $$
  select count(*)::int from net.http_request_queue where url like '%/' || p_fn $$;
-- a paid order straight on the board (no POS involved)
create function pg_temp.mkorder(p_store uuid, p_num integer, p_status text, p_promised_min integer, p_total integer default 5000,
  p_customer uuid default null) returns uuid language sql as $$
  insert into orders (brand_id, store_id, order_number, customer_id, guest_session_id, fulfillment_mode, status, pos_status, promised_at, opened_date,
    quoted_ready_minutes, subtotal_cents, tax_cents, total_cents, idempotency_key, guest_name, placed_at)
  values (pg_temp.brand(), p_store, p_num, p_customer,
    case when p_customer is null then (select id from guest_sessions where brand_id = pg_temp.brand() order by created_at limit 1) end,
    'PICKUP', p_status, 'NOT_SENT', now() + make_interval(mins => p_promised_min),
    now() + make_interval(mins => p_promised_min), 15, p_total, 0, p_total, 'rf-order-' || p_num, 'Guest ' || p_num, now() - make_interval(mins => p_num % 50))
  returning id $$;
create function pg_temp.paid(p_order uuid, p_amount integer) returns void language sql as $$
  insert into payment_intents (brand_id, order_id, provider, method_label, amount_cents, status, psp_reference, captured_at)
  values (pg_temp.brand(), p_order, 'MOCK', 'Demo card', p_amount, 'CAPTURED', 'mock_' || p_order, now()) $$;

-- ---------------------------------------------------------------------------
-- people: Prime29 manager / shift lead / line cook, Rachel (invited to The Cut), Mia and Zed (not invited)
-- ---------------------------------------------------------------------------
insert into auth.users (instance_id, id, aud, role, email) values
  ('00000000-0000-0000-0000-000000000000', 'a5000000-0000-4000-8000-000000000001', 'authenticated', 'authenticated', 'rf-mgr@pcd.test'),
  ('00000000-0000-0000-0000-000000000000', 'a5000000-0000-4000-8000-000000000002', 'authenticated', 'authenticated', 'rf-lead@pcd.test'),
  ('00000000-0000-0000-0000-000000000000', 'a5000000-0000-4000-8000-000000000003', 'authenticated', 'authenticated', 'rf-line@pcd.test'),
  ('00000000-0000-0000-0000-000000000000', 'a5000000-0000-4000-8000-000000000004', 'authenticated', 'authenticated', 'Rachel@PCD.test'),
  ('00000000-0000-0000-0000-000000000000', 'a5000000-0000-4000-8000-000000000005', 'authenticated', 'authenticated', 'rf-mia@pcd.test'),
  ('00000000-0000-0000-0000-000000000000', 'a5000000-0000-4000-8000-000000000006', 'authenticated', 'authenticated', 'rf-zed@pcd.test');
insert into operator_users (brand_id, auth_user_id, store_id, display_name, email, role) values
  (pg_temp.brand(), 'a5000000-0000-4000-8000-000000000001', pg_temp.sa(), 'Mo Manager', 'rf-mgr@pcd.test', 'STORE_MANAGER'),
  (pg_temp.brand(), 'a5000000-0000-4000-8000-000000000002', pg_temp.sa(), 'Lee Lead', 'rf-lead@pcd.test', 'SHIFT_LEAD'),
  (pg_temp.brand(), 'a5000000-0000-4000-8000-000000000003', pg_temp.sa(), 'Lin Line', 'rf-line@pcd.test', 'KITCHEN_STAFF');
insert into operator_users (brand_id, auth_user_id, store_id, display_name, email, role) values
  (pg_temp.brand(), 'a5000000-0000-4000-8000-000000000001', pg_temp.sb(), 'Mo Manager B', 'rf-mgr-b@pcd.test', 'STORE_MANAGER')
on conflict do nothing;
insert into customers (id, brand_id, auth_user_id, first_name, last_name, email, phone_10d) values
  ('c5000000-0000-4000-8000-000000000005', pg_temp.brand(), 'a5000000-0000-4000-8000-000000000005', 'Mia', 'Maybe', 'rf-mia@pcd.test', '3135550505');

-- store A (Prime29): simulated OpenTable, late-night 17:00 → 02:00, Toast hosted checkout in SANDBOX
update integration_connections set mode = 'SIMULATED', settings = jsonb_build_object('slot_minutes', 15, 'lead_minutes', 60, 'days_ahead', 60,
  'max_party', 10, 'deposit_cents_per_guest', 0, 'last_seating_before_close', 60, 'refund_window_hours', 24,
  'service_hours', (select jsonb_object_agg(d::text, jsonb_build_array('17:00', '02:00')) from generate_series(0, 6) d))
 where store_id = pg_temp.sa() and provider = 'OPENTABLE';
insert into integration_connections (brand_id, store_id, provider, mode, status, settings)
values (pg_temp.brand(), pg_temp.sa(), 'TOAST_CHECKOUT', 'SANDBOX', 'CONNECTED', '{"session_minutes":15}');
-- store B (Sexy Steak): live OpenTable (SANDBOX), $25 a guest deposit, live Toast checkout; pg_net is a local stub
update integration_connections set mode = 'SANDBOX', settings = jsonb_build_object('slot_minutes', 15, 'lead_minutes', 60, 'days_ahead', 60,
  'max_party', 10, 'deposit_cents_per_guest', 2500, 'last_seating_before_close', 60, 'refund_window_hours', 24,
  'service_hours', (select jsonb_object_agg(d::text, jsonb_build_array('17:00', '02:00')) from generate_series(0, 6) d))
 where store_id = pg_temp.sb() and provider = 'OPENTABLE';
insert into integration_connections (brand_id, store_id, provider, mode, status, settings)
values (pg_temp.brand(), pg_temp.sb(), 'TOAST_CHECKOUT', 'SANDBOX', 'CONNECTED', '{"session_minutes":15}');
-- store C (Aurora WB): OpenTable OFF, hosted checkout OFF (pay at the counter)
update integration_connections set mode = 'OFF' where store_id = pg_temp.sc() and provider = 'OPENTABLE';
insert into integration_connections (brand_id, store_id, provider, mode, status, settings)
values (pg_temp.brand(), pg_temp.sc(), 'TOAST_CHECKOUT', 'OFF', 'NOT_CONNECTED', '{}');

do $d$
begin
  perform set_config('t.g1', pg_temp.guest('Gwen Guest', '(313) 555-0601', 'gwen@pcd.test'), false);
  perform set_config('t.g2', pg_temp.guest('Liv Live', '(313) 555-0602', 'liv@pcd.test'), false);
end $d$;

\echo '--- F1. tip on the Toast page is counted once, and refunded with the order'
do $$
declare o jsonb; ref text; amt integer; cs jsonb; oid uuid; f order_refunds_and_disputes; item1 uuid; item2 uuid;
begin
  select id into item1 from catalog_items where brand_id = pg_temp.brand() and name = 'Truffle Fries' and is_active and app.item_at_store(store_ids, pg_temp.sa()) limit 1;
  select id into item2 from catalog_items where brand_id = pg_temp.brand() and name = 'Lobster Mac & Cheese' and is_active and app.item_at_store(store_ids, pg_temp.sa()) limit 1;
  o := pg_temp.as_('anon', null, format('select public.place_order(%L::jsonb)', jsonb_build_object('brand_id', pg_temp.brand(), 'store_id', pg_temp.sa(),
    'idempotency_key', 'rf-tip-1', 'fulfillment_mode', 'PICKUP', 'tip_percent', 0, 'guest_token', current_setting('t.g1'),
    'items', jsonb_build_array(jsonb_build_object('catalog_item_id', item1, 'quantity', 1), jsonb_build_object('catalog_item_id', item2, 'quantity', 1)))));
  oid := (o ->> 'id')::uuid; ref := o #>> '{checkout,session_ref}'; amt := (o #>> '{checkout,amount_cents}')::int;
  perform pg_temp.ok(o ->> 'status' = 'PENDING_PAYMENT' and amt > 0, 'live order waits for the Toast page');
  -- exactly what toast-checkout confirm() sends for a guest who added a $5 tip
  cs := pg_temp.as_('service_role', null, format('select public.checkout_confirm(%L, true, %L::jsonb)', ref,
    jsonb_build_object('payment_id', 'tp_tip', 'amount_cents', amt, 'tip_cents', 500, 'total_cents', amt + 500, 'overpaid_cents', 0)));
  perform pg_temp.ok(cs ->> 'status' = 'PAID' and (select status from orders where id = oid) = 'RECEIVED', 'tipped payment is accepted (tip not taken off twice)');
  perform pg_temp.ok((select amount_cents from payment_intents where order_id = oid and provider = 'TOAST') = amt + 500, 'the payment records amount + tip');
  perform app.cancel_order(oid, 'Kitchen closed early', 'SYSTEM', null);
  select * into f from order_refunds_and_disputes where order_id = oid order by created_at desc limit 1;
  perform pg_temp.ok(f.refund_amount_cents = amt + 500, 'cancelling the paid order refunds the tip too (' || f.refund_amount_cents || ')');

  -- underpaid with a tip: mismatch, and everything taken (amount + tip) goes back
  o := pg_temp.as_('anon', null, format('select public.place_order(%L::jsonb)', jsonb_build_object('brand_id', pg_temp.brand(), 'store_id', pg_temp.sa(),
    'idempotency_key', 'rf-tip-2', 'fulfillment_mode', 'PICKUP', 'tip_percent', 0, 'guest_token', current_setting('t.g1'),
    'items', jsonb_build_array(jsonb_build_object('catalog_item_id', item1, 'quantity', 1)))));
  oid := (o ->> 'id')::uuid; ref := o #>> '{checkout,session_ref}'; amt := (o #>> '{checkout,amount_cents}')::int;
  cs := pg_temp.as_('service_role', null, format('select public.checkout_confirm(%L, true, %L::jsonb)', ref,
    jsonb_build_object('payment_id', 'tp_short', 'amount_cents', amt - 100, 'tip_cents', 500, 'total_cents', amt + 400)));
  select * into f from order_refunds_and_disputes where order_id = oid;
  perform pg_temp.ok(cs ->> 'status' = 'FAILED' and f.reason_code = 'PAYMENT_MISMATCH' and f.refund_amount_cents = amt + 400,
    'a short payment is refunded in full, tip included');
end $$;

\echo '--- deposit paid with the wrong amount: refund pending, not "never paid"'
do $$
declare b jsonb; r reservations; j jsonb;
begin
  b := pg_temp.as_('anon', null, pg_temp.book(pg_temp.sb(), 2, pg_temp.at(0, '19:00'), 'rf-dep-mm', current_setting('t.g2'), '{"slot_token":"tok-mm"}'));
  perform pg_temp.ok(b ->> 'status' = 'PENDING_PAYMENT' and (b -> 'deposit' ->> 'amount_cents')::int = 5000, '$50 deposit due');
  perform pg_temp.pay((b ->> 'id')::uuid, 4000);
  r := pg_temp.r((b ->> 'id')::uuid);
  j := app.reservation_json(r);
  perform pg_temp.ok(r.status = 'CANCELLED' and r.cancel_reason = 'Payment amount didn''t match' and r.deposit_status = 'REFUND_PENDING'
    and j -> 'deposit' ->> 'status' = 'REFUND_PENDING' and (j #>> '{deposit,refund,amount_cents}')::int = 4000,
    'mismatched deposit: cancelled, $40 refund pending (not VOID)');
end $$;

\echo '--- F2. customer_boot says how each store takes money'
do $$
declare b jsonb; a jsonb; c jsonb;
begin
  b := pg_temp.as_('anon', null, format('select public.customer_boot(%L)', pg_temp.brand()));
  select value -> 'state' into a from jsonb_array_elements(b -> 'stores') where value ->> 'id' = pg_temp.sa()::text;
  select value -> 'state' into c from jsonb_array_elements(b -> 'stores') where value ->> 'id' = pg_temp.sc()::text;
  perform pg_temp.ok(a ->> 'checkout_mode' = 'SANDBOX' and (a ->> 'pay_at_counter')::boolean = false, 'Toast checkout store: SANDBOX, not pay at counter');
  perform pg_temp.ok(c ->> 'checkout_mode' = 'OFF' and (c ->> 'pay_at_counter')::boolean = true, 'checkout OFF + pickup: pay at the counter');
end $$;

\echo '--- F3. The Cut is by invitation only'
do $$
declare inv jsonb; l jsonb; p jsonb; e text; i integer;
begin
  inv := pg_temp.as_('authenticated', pg_temp.u('mgr'), format('select public.op_invite_member(%L, %L, %L)', pg_temp.brand(), ' RF-Zed@PCD.test ', 'Zed'));
  perform pg_temp.ok(inv ->> 'code' ~ '^[ABCDEFGHJKMNPQRSTUVWXYZ2-9]{6}$' and (inv ->> 'expires_at')::timestamptz between now() + interval '29 days' and now() + interval '31 days',
    'manager invites: 6-character code, no look-alikes, 30 days');
  l := pg_temp.as_('authenticated', pg_temp.u('mgr'), format('select public.op_member_invitations(%L)', pg_temp.brand()));
  perform pg_temp.ok(jsonb_array_length(l -> 'invitations') >= 2 and not (l::text ilike '%"code"%') and not (l::text ilike '%' || (inv ->> 'code') || '%'),
    'the invitation list never shows codes again');
  e := pg_temp.err_('authenticated', pg_temp.u('lead'), format('select public.op_invite_member(%L, %L)', pg_temp.brand(), 'x@pcd.test'));
  perform pg_temp.ok(e ilike 'FORBIDDEN%', 'a shift lead cannot invite');
  e := pg_temp.err_('anon', null, format('select public.op_member_invitations(%L)', pg_temp.brand()));
  perform pg_temp.ok(e ilike '%permission denied%', 'anon cannot list invitations');
  perform pg_temp.ok((select membership_status from customers where id = 'c5000000-0000-4000-8000-000000000005') = 'NONE', 'a new account is not a member');

  -- the seeded demo invitation: Rachel signs up and activates
  p := pg_temp.as_('authenticated', pg_temp.u('rachel'), $q$select public.activate_membership(' cut-2026 ')$q$);
  perform pg_temp.ok(p #>> '{membership,status}' = 'ACTIVE' and p #>> '{membership,since}' is not null and p ->> 'activation_error' is null,
    'invited email + code: membership ACTIVE');
  p := pg_temp.as_('authenticated', pg_temp.u('rachel'), $q$select public.activate_membership('CUT2026')$q$);
  perform pg_temp.ok(p #>> '{membership,status}' = 'ACTIVE', 'activating again is harmless');
  p := pg_temp.as_('authenticated', pg_temp.u('rachel'), format('select public.my_profile(%L)', pg_temp.brand()));
  perform pg_temp.ok(p #>> '{membership,status}' = 'ACTIVE', 'my_profile carries the membership');

  -- Zed's code works only for Zed's email; Mia can't borrow it
  p := pg_temp.as_('authenticated', pg_temp.u('mia'), format('select public.activate_membership(%L)', inv ->> 'code'));
  perform pg_temp.ok(p #>> '{membership,status}' = 'NONE' and p ->> 'activation_error' ilike '%doesn''t match%', 'another account can''t use someone''s code');
  for i in 1..4 loop
    p := pg_temp.as_('authenticated', pg_temp.u('mia'), $q$select public.activate_membership('WRONG1')$q$);
  end loop;
  e := pg_temp.err_('authenticated', pg_temp.u('mia'), format('select public.activate_membership(%L)', inv ->> 'code'));
  perform pg_temp.ok(e ilike 'Too many tries%', '5 wrong tries an hour, then locked out');
  p := pg_temp.as_('authenticated', pg_temp.u('zed'), format('select public.activate_membership(%L)', inv ->> 'code'));
  perform pg_temp.ok(p #>> '{membership,status}' = 'ACTIVE' and p ->> 'first_name' = 'Zed', 'Zed activates (profile created on the way)');
  delete from member_activation_attempts where auth_user_id = pg_temp.u('mia');
  p := pg_temp.as_('authenticated', pg_temp.u('mia'), $q$select public.activate_membership('CUT2026')$q$);
  perform pg_temp.ok(p #>> '{membership,status}' = 'NONE' and p ->> 'activation_error' is not null, 'Rachel''s used code does nothing for Mia');
  -- an expired invitation says so
  update member_invitations set expires_at = now() - interval '1 minute', used_at = null, customer_id = null
   where brand_id = pg_temp.brand() and email = 'rf-mia@pcd.test';
  insert into member_invitations (brand_id, email, code_hash, expires_at) values (pg_temp.brand(), 'rf-mia@pcd.test', app.member_code_hash('OLD777'), now() - interval '1 day');
  delete from member_activation_attempts where auth_user_id = pg_temp.u('mia');
  e := pg_temp.err_('authenticated', pg_temp.u('mia'), $q$select public.activate_membership('OLD777')$q$);
  perform pg_temp.ok(e ilike '%expired%', 'an expired invitation is refused with a clear reason');
  perform pg_temp.ok((select relforcerowsecurity from pg_class where oid = 'public.member_invitations'::regclass), 'member_invitations has FORCE RLS');
  e := pg_temp.err_('authenticated', pg_temp.u('mia'), 'select count(*) from member_invitations');
  perform pg_temp.ok(e ilike '%permission denied%', 'clients cannot read the invitation table');
end $$;

\echo '--- F4. kitchen board: most urgent first, up to 200, money only for managers'
do $$
declare a uuid; b uuid; c uuid; l jsonb; m jsonb; e jsonb; i integer;
begin
  update orders set status = 'COMPLETED' where store_id = pg_temp.sa() and status in ('RECEIVED', 'PREPARING', 'READY', 'FAILED_POS_HANDOFF');
  a := pg_temp.mkorder(pg_temp.sa(), 9101, 'RECEIVED', 30);
  b := pg_temp.mkorder(pg_temp.sa(), 9102, 'READY', -20);       -- waiting longest
  c := pg_temp.mkorder(pg_temp.sa(), 9103, 'FAILED_POS_HANDOFF', 5);
  l := pg_temp.as_('authenticated', pg_temp.u('line'), format('select public.op_orders(%L)', pg_temp.sa()));
  perform pg_temp.ok(jsonb_array_length(l) = 3 and l -> 0 ->> 'id' = b::text and l -> 1 ->> 'id' = c::text and l -> 2 ->> 'id' = a::text,
    'ACTIVE sorted by promise time, oldest first');
  perform pg_temp.ok(l -> 0 -> 'total_cents' = 'null'::jsonb and l -> 0 -> 'refunded_cents' = 'null'::jsonb, 'line cook sees no money');
  m := pg_temp.as_('authenticated', pg_temp.u('mgr'), format('select public.op_orders(%L)', pg_temp.sa()));
  perform pg_temp.ok((m -> 0 ->> 'total_cents')::int = 5000, 'manager sees the total');
  e := pg_temp.as_('authenticated', pg_temp.u('line'), format('select public.op_orders(%L, %L, 2, true)', pg_temp.sa(), 'ACTIVE'));
  perform pg_temp.ok(jsonb_array_length(e -> 'orders') = 2 and (e ->> 'has_more')::boolean and e -> 'orders' -> 0 ->> 'id' = b::text,
    'envelope: has_more when the limit cuts the list');
  e := pg_temp.as_('authenticated', pg_temp.u('line'), format('select public.op_orders(%L, %L, null, true)', pg_temp.sa(), 'ACTIVE'));
  perform pg_temp.ok((e ->> 'limit')::int = 200 and not (e ->> 'has_more')::boolean, 'ACTIVE defaults to the 200 maximum');
  for i in 1..205 loop perform pg_temp.mkorder(pg_temp.sa(), 9200 + i, 'RECEIVED', 60 + i); end loop;
  e := pg_temp.as_('authenticated', pg_temp.u('line'), format('select public.op_orders(%L, %L, 999, true)', pg_temp.sa(), 'ACTIVE'));
  perform pg_temp.ok(jsonb_array_length(e -> 'orders') = 200 and (e ->> 'has_more')::boolean and e -> 'orders' -> 0 ->> 'id' = b::text,
    'at most 200, and the oldest tickets are the ones kept');
  update orders set status = 'COMPLETED' where store_id = pg_temp.sa() and order_number between 9101 and 9500;
end $$;

\echo '--- F5. below a manager, $20 back per order in total'
do $$
declare o uuid; e text; r jsonb;
begin
  o := pg_temp.mkorder(pg_temp.sa(), 9601, 'COMPLETED', -60, 6000, 'c5000000-0000-4000-8000-000000000005');
  perform pg_temp.paid(o, 6000);
  r := pg_temp.as_('authenticated', pg_temp.u('lead'), format('select public.op_create_refund(%L, %L, %L, 1500)', o, 'PARTIAL', 'ITEM_MISSING'));
  perform pg_temp.ok((r ->> 'refund_amount_cents')::int = 1500, 'lead refunds $15');
  e := pg_temp.err_('authenticated', pg_temp.u('lead'), format('select public.op_create_refund(%L, %L, %L, 1000)', o, 'PARTIAL', 'ITEM_MISSING'));
  perform pg_temp.ok(e ilike 'FORBIDDEN%already refunded%', 'a second $10 would make $25: needs a manager (' || coalesce(e, 'no error') || ')');
  r := pg_temp.as_('authenticated', pg_temp.u('lead'), format('select public.op_create_refund(%L, %L, %L, 500)', o, 'PARTIAL', 'ITEM_MISSING'));
  perform pg_temp.ok((r ->> 'refund_amount_cents')::int = 500, 'up to $20 in total is fine');
  r := pg_temp.as_('authenticated', pg_temp.u('mgr'), format('select public.op_create_refund(%L, %L, %L, 1000)', o, 'PARTIAL', 'ITEM_MISSING'));
  perform pg_temp.ok((r ->> 'refund_amount_cents')::int = 1000, 'a manager can go further');
  e := pg_temp.err_('authenticated', pg_temp.u('lead'), format('select public.op_create_refund(%L, %L, %L, 2500)', o, 'MAKE_GOOD_CREDIT', 'FOOD_QUALITY'));
  perform pg_temp.ok(e ilike 'FORBIDDEN%', 'lead: make-good over 2,000 points refused');
  r := pg_temp.as_('authenticated', pg_temp.u('lead'), format('select public.op_create_refund(%L, %L, %L, 2000)', o, 'MAKE_GOOD_CREDIT', 'FOOD_QUALITY'));
  perform pg_temp.ok((r ->> 'refund_amount_cents')::int = 2000, 'lead: 2,000 points is fine');
end $$;

\echo '--- rescue lane: a failed-to-Toast order with nothing paid is just cancelled'
do $$
declare o uuid; r jsonb;
begin
  o := pg_temp.mkorder(pg_temp.sa(), 9701, 'FAILED_POS_HANDOFF', 10, 0);
  r := pg_temp.as_('authenticated', pg_temp.u('lead'), format('select public.op_auto_refund_failed(%L)', o));
  perform pg_temp.ok((select status from orders where id = o) = 'CANCELLED' and r -> 'refund' = 'null'::jsonb, 'cancelled, no refund needed');
end $$;

\echo '--- POS: no second Toast write while one is in flight or done'
do $$
declare o uuid; e text; q0 integer; r jsonb;
begin
  insert into integration_connections (brand_id, store_id, provider, mode, status, settings)
  values (pg_temp.brand(), pg_temp.sa(), 'TOAST', 'SANDBOX', 'CONNECTED', '{"dining_options":{"PICKUP":"dg-1"}}');
  o := pg_temp.mkorder(pg_temp.sa(), 9801, 'RECEIVED', 10);
  update orders set pos_status = 'SENT', pos_sent_at = now(), pos_attempts = 1 where id = o;
  q0 := pg_temp.queued('toast-orders');
  e := pg_temp.err_('authenticated', pg_temp.u('lead'), format('select public.op_retry_pos_handoff(%L)', o));
  perform pg_temp.ok(e ilike '%still on its way%', 'retry refused while the first write is in flight');
  perform pg_temp.ok(app.pos_handoff(o) and pg_temp.queued('toast-orders') = q0, 'a second handoff sends nothing');
  update orders set pos_sent_at = now() - interval '5 minutes' where id = o;
  r := pg_temp.as_('authenticated', pg_temp.u('lead'), format('select public.op_retry_pos_handoff(%L)', o));
  perform pg_temp.ok(pg_temp.queued('toast-orders') = q0 + 1 and (r ->> 'retry_ok')::boolean, 'a stale SENT can be retried once');
  e := pg_temp.err_('authenticated', pg_temp.u('lead'), format('select public.op_retry_pos_handoff(%L)', o));
  perform pg_temp.ok(e ilike '%still on its way%' and pg_temp.queued('toast-orders') = q0 + 1, 'and not twice');
  update orders set pos_status = 'ACCEPTED' where id = o;
  e := pg_temp.err_('authenticated', pg_temp.u('lead'), format('select public.op_retry_pos_handoff(%L)', o));
  perform pg_temp.ok(e ilike '%already in Toast%' and not exists (select 1 from orders where id = o and pos_attempts > 2), 'an accepted order is never resent');
  delete from integration_connections where store_id = pg_temp.sa() and provider = 'TOAST';
end $$;

\echo '--- F9. "rest of day" ends at 4 AM after the current business day; op_store_controls has brand_id'
do $$
declare st jsonb; c jsonb; v timestamptz;
begin
  st := pg_temp.as_('authenticated', pg_temp.u('lead'), format('select public.op_set_store_controls(%L, null, 999)', pg_temp.sa()));
  select snooze_until into v from stores where id = pg_temp.sa();
  perform pg_temp.ok(v = ((app.business_date(now(), 'America/Detroit') + 1) + time '04:00') at time zone 'America/Detroit'
    and v > now() and v <= now() + interval '24 hours', 'snooze 999 ends this business day (' || v || ')');
  c := pg_temp.as_('authenticated', pg_temp.u('line'), format('select public.op_store_controls(%L)', pg_temp.sa()));
  perform pg_temp.ok(c ->> 'brand_id' = pg_temp.brand()::text, 'op_store_controls carries brand_id');
  update stores set snooze_until = null where id = pg_temp.sa();
end $$;

\echo '--- F7. op_reservations defaults to the store''s business day'
do $$
declare r jsonb;
begin
  r := pg_temp.as_('authenticated', pg_temp.u('line'), format('select public.op_reservations(%L)', pg_temp.sa()));
  perform pg_temp.ok((r ->> 'date')::date = app.business_date(now(), 'America/Detroit') and r ->> 'timezone' = 'America/Detroit',
    'null p_from = the business date, with the timezone');
end $$;

\echo '--- F10. a 4:45 AM slot belongs to the night it is served in'
do $$
declare c jsonb;
begin
  perform pg_temp.ot(pg_temp.sa(), jsonb_build_object(
    'service_hours', (select jsonb_object_agg(d::text, jsonb_build_array('17:00', '06:00')) from generate_series(0, 6) d),
    'cover_rules', jsonb_build_array(jsonb_build_object('label', 'Big night', 'dates', jsonb_build_array(to_char(pg_temp.d(), 'YYYY-MM-DD')),
      'from', '17:00', 'to', '06:00', 'cents_per_guest', 10000))));
  c := app.reservation_cover(pg_temp.brand(), pg_temp.sa(), 2, pg_temp.at(1, '04:45'), null);
  perform pg_temp.ok((c ->> 'amount_cents')::int = 20000 and (c ->> 'service_date')::date = pg_temp.d(), '04:45 after a 06:00 close keeps the night''s cover');
  c := app.reservation_cover(pg_temp.brand(), pg_temp.sa(), 2, pg_temp.at(1, '18:00'), null);
  perform pg_temp.ok((c ->> 'amount_cents')::int = 0, 'the next evening is its own night');
  perform pg_temp.ot(pg_temp.sa(), jsonb_build_object('cover_rules', '[]'::jsonb,
    'service_hours', (select jsonb_object_agg(d::text, jsonb_build_array('17:00', '02:00')) from generate_series(0, 6) d)));
end $$;

\echo '--- ticketed events: can''t be skipped, can''t undercut the night, capacity holds'
do $$
declare c jsonb; b jsonb; e text; g3 text; g4 text;
begin
  perform pg_temp.ot(pg_temp.sa(), jsonb_build_object('events', jsonb_build_array(
    jsonb_build_object('id', 'gala', 'title', 'NYE Gala', 'date', to_char(pg_temp.d(), 'YYYY-MM-DD'), 'from', '17:00', 'to', '02:00', 'cents_per_guest', 15000))));
  c := app.reservation_cover(pg_temp.brand(), pg_temp.sa(), 2, pg_temp.at(0, '21:00'), null);
  perform pg_temp.ok((c ->> 'amount_cents')::int = 30000 and c ->> 'kind' = 'EVENT' and c ->> 'event_id' = 'gala', 'no event_id: the gala price is still charged');
  b := pg_temp.as_('anon', null, pg_temp.book(pg_temp.sa(), 2, pg_temp.at(0, '21:00'), 'rf-gala-skip', current_setting('t.g1')));
  perform pg_temp.ok(b ->> 'status' = 'PENDING_PAYMENT' and (b -> 'deposit' ->> 'amount_cents')::int = 30000 and b ->> 'event_id' = 'gala',
    'booking without event_id becomes a gala booking with its ticket due');

  -- a free event can't zero out the night's cover
  perform pg_temp.ot(pg_temp.sa(), jsonb_build_object(
    'cover_rules', jsonb_build_array(jsonb_build_object('label', 'NYE cover', 'dates', jsonb_build_array(to_char(pg_temp.d(), 'YYYY-MM-DD')), 'cents_per_guest', 10000)),
    'events', jsonb_build_array(
      jsonb_build_object('id', 'social', 'title', 'Bar social', 'date', to_char(pg_temp.d(), 'YYYY-MM-DD'), 'from', '17:00', 'to', '02:00', 'cents_per_guest', 0),
      jsonb_build_object('id', 'cheap', 'title', 'Cheap seats', 'date', to_char(pg_temp.d(), 'YYYY-MM-DD'), 'from', '17:00', 'to', '02:00',
                         'cents_per_guest', 4000, 'replaces_cover', false),
      jsonb_build_object('id', 'prix', 'title', 'Prix fixe', 'date', to_char(pg_temp.d(), 'YYYY-MM-DD'), 'from', '17:00', 'to', '02:00',
                         'cents_per_guest', 6000, 'replaces_cover', true))));
  c := app.reservation_cover(pg_temp.brand(), pg_temp.sa(), 2, pg_temp.at(0, '22:00'), 'social');
  perform pg_temp.ok((c ->> 'amount_cents')::int = 20000 and c ->> 'event_id' = 'social', 'free event: the night''s $100 cover still applies');
  c := app.reservation_cover(pg_temp.brand(), pg_temp.sa(), 2, pg_temp.at(0, '22:00'), 'cheap');
  perform pg_temp.ok((c ->> 'amount_cents')::int = 20000, 'event cheaper than the night: greatest wins');
  c := app.reservation_cover(pg_temp.brand(), pg_temp.sa(), 2, pg_temp.at(0, '22:00'), 'prix');
  perform pg_temp.ok((c ->> 'amount_cents')::int = 12000 and c ->> 'kind' = 'EVENT', 'replaces_cover: the event price is the cover');

  -- capacity: 4 seats
  perform pg_temp.ot(pg_temp.sa(), jsonb_build_object('cover_rules', '[]'::jsonb, 'events', jsonb_build_array(
    jsonb_build_object('id', 'tasting', 'title', 'Chef''s tasting', 'date', to_char(pg_temp.d() + 1, 'YYYY-MM-DD'), 'from', '18:00', 'to', '22:00',
                       'cents_per_guest', 1000, 'capacity', 4))));
  g3 := pg_temp.guest('Cap One', '(313) 555-0603', 'cap1@pcd.test');
  g4 := pg_temp.guest('Cap Two', '(313) 555-0604', 'cap2@pcd.test');
  b := pg_temp.as_('anon', null, pg_temp.book(pg_temp.sa(), 3, pg_temp.at(1, '19:00'), 'rf-cap-1', g3, '{"event_id":"tasting"}'));
  perform pg_temp.ok(b ->> 'status' = 'PENDING_PAYMENT', '3 of 4 tasting seats booked');
  e := pg_temp.err_('anon', null, pg_temp.book(pg_temp.sa(), 2, pg_temp.at(1, '19:30'), 'rf-cap-2', g4, '{"event_id":"tasting"}'));
  perform pg_temp.ok(e ilike 'Only 1 seat is left for Chef''s tasting%', 'over capacity refused: ' || coalesce(e, 'no error'));
  e := pg_temp.err_('anon', null, pg_temp.book(pg_temp.sa(), 2, pg_temp.at(1, '19:30'), 'rf-cap-3', g4));
  perform pg_temp.ok(e ilike 'Only 1 seat is left%', 'leaving event_id out doesn''t get round it');
  b := pg_temp.as_('anon', null, pg_temp.book(pg_temp.sa(), 1, pg_temp.at(1, '19:30'), 'rf-cap-4', g4, '{"event_id":"tasting"}'));
  perform pg_temp.ok(b ->> 'status' = 'PENDING_PAYMENT', 'the last seat can be booked');
  perform pg_temp.ot(pg_temp.sa(), '{"events": []}');
end $$;

\echo '--- F8. a FAILED live booking that OpenTable did make is cancelled there, never re-added'
do $$
declare b jsonb; rid uuid; n0 integer; ing jsonb; r reservations; q0 integer;
begin
  b := pg_temp.as_('anon', null, pg_temp.book(pg_temp.sb(), 2, pg_temp.at(0, '20:00'), 'rf-f8', current_setting('t.g2'), '{"slot_token":"tok-f8"}'));
  rid := (b ->> 'id')::uuid;
  perform pg_temp.pay(rid);
  perform pg_temp.ok((pg_temp.r(rid)).status = 'REQUESTED', 'paid → sent to OpenTable');
  perform pg_temp.as_('service_role', null, format('select public.opentable_booking_result(%L, false, null, null, %L)', rid, 'OpenTable answered 504.'));
  perform pg_temp.ok((pg_temp.r(rid)).status = 'FAILED' and (pg_temp.r(rid)).deposit_status in ('REFUND_PENDING', 'REFUNDED'), 'reported failed: deposit refunded');
  select count(*) into n0 from reservations where store_id = pg_temp.sb();
  q0 := pg_temp.queued('opentable');
  ing := pg_temp.as_('service_role', null, format('select public.opentable_ingest(%L, %L::jsonb)', pg_temp.sb(), jsonb_build_array(jsonb_build_object(
    'id', 'ot-f8', 'confirmationNumber', 'C808', 'version', 1, 'state', 'Booked', 'partySize', 2, 'dateTime', pg_temp.at(0, '20:00'),
    'partner_reference', rid, 'guest', jsonb_build_object('firstName', 'Liv', 'lastName', 'Live', 'email', 'other@pcd.test')))));
  r := pg_temp.r(rid);
  perform pg_temp.ok((select count(*) from reservations where store_id = pg_temp.sb()) = n0 and r.status = 'FAILED' and r.ot_reservation_id = 'ot-f8',
    'matched by partner_reference: no new CONFIRMED row, the FAILED booking gets the OpenTable id');
  perform pg_temp.ok(pg_temp.queued('opentable') = q0 + 1 and exists (select 1 from net.http_request_queue where url like '%/opentable'
    and body ->> 'action' = 'cancel' and body ->> 'reservation_id' = rid::text), 'and it is cancelled on OpenTable');
  perform pg_temp.ok((select count(*) from order_refunds_and_disputes where reservation_id = rid) = 1, 'the deposit is refunded once');

  -- no partner_reference (older record): the same guest / time / party still merges into the failed booking
  b := pg_temp.as_('anon', null, pg_temp.book(pg_temp.sb(), 2, pg_temp.at(0, '21:00'), 'rf-f8b', current_setting('t.g2'), '{"slot_token":"tok-f8b"}'));
  rid := (b ->> 'id')::uuid;
  perform pg_temp.pay(rid);
  perform app.reservation_mark_failed(rid, 'OpenTable didn''t confirm this in time.');
  select count(*) into n0 from reservations where store_id = pg_temp.sb();
  perform pg_temp.as_('service_role', null, format('select public.opentable_ingest(%L, %L::jsonb)', pg_temp.sb(), jsonb_build_array(jsonb_build_object(
    'id', 'ot-f8b', 'version', 1, 'state', 'Booked', 'partySize', 2, 'dateTime', pg_temp.at(0, '21:00'),
    'guest', jsonb_build_object('firstName', 'Liv', 'email', 'liv@pcd.test', 'phone', '3135550602')))));
  perform pg_temp.ok((select count(*) from reservations where store_id = pg_temp.sb()) = n0 and (pg_temp.r(rid)).ot_reservation_id = 'ot-f8b'
    and (pg_temp.r(rid)).status = 'FAILED', 'heuristic match merges into the failed booking too');
end $$;

\echo '--- OpenTable-sync cancel: the restaurant''s cancel refunds; only the guest''s follows the policy'
do $$
declare b jsonb; rid uuid; r reservations; g5 text;
begin
  g5 := pg_temp.guest('Olive Ot', '(313) 555-0605', 'olive@pcd.test');
  b := pg_temp.as_('anon', null, pg_temp.book(pg_temp.sb(), 2, pg_temp.at(1, '19:00'), 'rf-otc-1', g5, '{"slot_token":"tok-c1"}'));
  rid := (b ->> 'id')::uuid;
  perform pg_temp.pay(rid);
  perform pg_temp.as_('service_role', null, format('select public.opentable_booking_result(%L, true, %L, %L, null)', rid, 'ot-c1', 'C1'));
  update reservations set deposit_refundable_until = now() - interval '1 hour' where id = rid;   -- past the free-cancel window
  perform pg_temp.as_('service_role', null, format('select public.opentable_ingest(%L, %L::jsonb)', pg_temp.sb(), jsonb_build_array(jsonb_build_object(
    'id', 'ot-c1', 'version', 5, 'state', 'Cancelled', 'partySize', 2, 'dateTime', pg_temp.at(1, '19:00')))));
  r := pg_temp.r(rid);
  perform pg_temp.ok(r.status = 'CANCELLED' and r.deposit_status in ('REFUND_PENDING', 'REFUNDED') and r.cancel_reason = 'Cancelled on OpenTable',
    'cancelled in OpenTable by the restaurant: deposit refunded, not forfeited');

  b := pg_temp.as_('anon', null, pg_temp.book(pg_temp.sb(), 2, pg_temp.at(1, '20:00'), 'rf-otc-2', g5, '{"slot_token":"tok-c2"}'));
  rid := (b ->> 'id')::uuid;
  perform pg_temp.pay(rid);
  perform pg_temp.as_('service_role', null, format('select public.opentable_booking_result(%L, true, %L, %L, null)', rid, 'ot-c2', 'C2'));
  update reservations set deposit_refundable_until = now() - interval '1 hour' where id = rid;
  perform pg_temp.as_('service_role', null, format('select public.opentable_ingest(%L, %L::jsonb)', pg_temp.sb(), jsonb_build_array(jsonb_build_object(
    'id', 'ot-c2', 'version', 5, 'state', 'Cancelled', 'cancelledBy', 'Guest', 'partySize', 2, 'dateTime', pg_temp.at(1, '20:00')))));
  r := pg_temp.r(rid);
  perform pg_temp.ok(r.status = 'CANCELLED' and r.deposit_status = 'FORFEITED' and r.cancel_reason = 'Cancelled by the guest on OpenTable',
    'the guest cancelled late on OpenTable: the policy keeps the deposit');
end $$;

\echo '--- F6. staff see whether OpenTable was told'
do $$
declare u jsonb; w jsonb; s jsonb; q0 integer; rid uuid;
begin
  -- live store: a seat change is not written to OpenTable; a cancel is
  w := pg_temp.as_('authenticated', pg_temp.u('mgr'), format('select public.op_create_reservation(%L, %L::jsonb)', pg_temp.sb(),
    jsonb_build_object('name', 'Walt Walkin', 'party_size', 2, 'source', 'WALK_IN')));
  rid := (w ->> 'id')::uuid;
  perform pg_temp.ok(w ->> 'status' = 'SEATED' and (w ->> 'sent_to_opentable')::boolean and exists (select 1 from net.http_request_queue
    where url like '%/opentable' and body ->> 'action' = 'book' and body ->> 'reservation_id' = rid::text and (body ->> 'staff_booking')::boolean),
    'live walk-in is sent to OpenTable (book, staff_booking)');
  perform pg_temp.as_('service_role', null, format('select public.opentable_booking_result(%L, true, %L, %L, null)', rid, 'ot-walk', 'W1'));
  perform pg_temp.ok((pg_temp.r(rid)).status = 'SEATED' and (pg_temp.r(rid)).ot_reservation_id = 'ot-walk', 'OpenTable''s answer attaches its id, still seated');
  u := pg_temp.as_('authenticated', pg_temp.u('mgr'), format('select public.op_update_reservation(%L, %L)', rid, '{"table_label":"T9"}'));
  perform pg_temp.ok((u ->> 'sent_to_opentable')::boolean = false, 'live table change: sent_to_opentable false');
  u := pg_temp.as_('authenticated', pg_temp.u('mgr'), format('select public.op_update_reservation(%L, %L)', rid, '{"status":"COMPLETED"}'));
  perform pg_temp.ok((u ->> 'sent_to_opentable')::boolean = false and u ->> 'status' = 'COMPLETED', 'live status change: not sent, and it says so');
  -- simulated store: every change is written
  w := pg_temp.as_('authenticated', pg_temp.u('lead'), format('select public.op_create_reservation(%L, %L::jsonb)', pg_temp.sa(),
    jsonb_build_object('name', 'Pam Phone', 'phone', '3135550699', 'party_size', 2, 'source', 'PHONE', 'start_at', pg_temp.at(2, '19:00'))));
  perform pg_temp.ok(w ->> 'status' = 'CONFIRMED' and (w ->> 'sent_to_opentable')::boolean, 'simulated phone booking is on OpenTable');
  u := pg_temp.as_('authenticated', pg_temp.u('lead'), format('select public.op_update_reservation(%L, %L)', w ->> 'id', '{"status":"ARRIVED"}'));
  perform pg_temp.ok((u ->> 'sent_to_opentable')::boolean, 'simulated: the change is written');
  -- sync answers in words
  s := pg_temp.as_('authenticated', pg_temp.u('lead'), format('select public.op_sync_opentable(%L)', pg_temp.sa()));
  perform pg_temp.ok((s ->> 'ok')::boolean and s ->> 'message' like 'Synced with OpenTable:%', 'simulated sync: ' || (s ->> 'message'));
  s := pg_temp.as_('authenticated', pg_temp.u('mgr'), format('select public.op_sync_opentable(%L)', pg_temp.sb()));
  perform pg_temp.ok((s ->> 'ok')::boolean and (s ->> 'queued')::boolean and s ->> 'message' like 'Sync started.%', 'live sync: ' || (s ->> 'message'));
  insert into operator_users (brand_id, auth_user_id, store_id, display_name, email, role)
  values (pg_temp.brand(), pg_temp.u('mgr'), pg_temp.sc(), 'Mo Manager C', 'rf-mgr-c@pcd.test', 'STORE_MANAGER');
  s := pg_temp.as_('authenticated', pg_temp.u('mgr'), format('select public.op_sync_opentable(%L)', pg_temp.sc()));
  perform pg_temp.ok(not (s ->> 'ok')::boolean and (s ->> 'skipped')::boolean and s ->> 'message' ilike '%isn''t switched on%', 'OpenTable off: says so');
end $$;

\echo '--- security: only the client allow-list is executable by anon / authenticated'
do $$
declare
  anon_ok text[] := array['app_config', 'app_config_by_slug', 'book_reservation', 'brand_by_slug', 'cancel_reservation', 'check_gift_card',
    'checkout_cancel', 'checkout_simulate', 'checkout_status', 'create_group_order', 'create_guest_session', 'curbside_check_in',
    'customer_boot', 'get_group_order', 'get_my_orders', 'get_order', 'get_pickup_slots', 'get_reservation', 'join_group_order',
    'lock_group_order', 'menu_api_import', 'my_reservations', 'my_vouchers', 'place_order', 'quote_cart', 'report_order_issue',
    'reservation_availability', 'reservation_cover', 'reservation_guest_eta', 'set_group_items', 'submit_event_inquiry'];
  auth_extra text[] := array['activate_membership', 'claim_shadow_points', 'ensure_customer_profile', 'issue_wallet_pass', 'my_profile',
    'operator_bootstrap', 'record_consent', 'redeem_reward_voucher', 'request_account_erasure', 'update_my_profile',
    'op_accept_invite', 'op_add_reward', 'op_add_staff', 'op_adjust_points', 'op_advance_order', 'op_app_config', 'op_app_config_history',
    'op_auto_refund_failed', 'op_courier_seal', 'op_create_menu_api_key', 'op_create_promo', 'op_create_refund', 'op_create_reservation',
    'op_customers', 'op_dashboard', 'op_event_inquiries', 'op_fallback_print', 'op_generate_settlement', 'op_guest360_backfill',
    'op_guest360_push_now', 'op_integrations', 'op_invite_member', 'op_issue_gift_card', 'op_loyalty_settings', 'op_mark_toast_refund_done',
    'op_member_invitations', 'op_menu', 'op_menu_setup', 'op_offers', 'op_orders', 'op_payment_issues', 'op_pos_settings', 'op_pos_status',
    'op_publish_theme', 'op_remove_menu_category', 'op_remove_menu_item', 'op_remove_option_group', 'op_remove_staff',
    'op_reorder_menu_categories', 'op_reservations', 'op_resolve_ticket', 'op_restore_app_config', 'op_restore_menu_item',
    'op_retry_pos_handoff', 'op_review_promo', 'op_revoke_menu_api_key', 'op_run_menu_sync', 'op_sales_report', 'op_save_app_config',
    'op_save_integration', 'op_save_loyalty', 'op_save_menu_category', 'op_save_menu_item', 'op_save_offer', 'op_save_option_group',
    'op_save_reward', 'op_set_capacity', 'op_set_integration_secret', 'op_set_menu_source', 'op_set_stock', 'op_set_store_controls',
    'op_set_store_hours', 'op_store_admin', 'op_store_controls', 'op_sync_opentable', 'op_sync_toast_menu', 'op_team', 'op_tickets',
    'op_toggle_promo', 'op_update_event_inquiry', 'op_update_item', 'op_update_loyalty', 'op_update_reservation', 'op_use_voucher'];
  extra_anon text; extra_auth text; missing text; e text;
begin
  select string_agg(p.proname, ', ' order by p.proname) into extra_anon from pg_proc p join pg_namespace n on n.oid = p.pronamespace
   where n.nspname = 'public' and has_function_privilege('anon', p.oid, 'execute') and not (p.proname = any(anon_ok));
  perform pg_temp.ok(extra_anon is null, 'anon can execute only the allow-list (extra: ' || coalesce(extra_anon, 'none') || ')');
  select string_agg(p.proname, ', ' order by p.proname) into extra_auth from pg_proc p join pg_namespace n on n.oid = p.pronamespace
   where n.nspname = 'public' and has_function_privilege('authenticated', p.oid, 'execute')
     and not (p.proname = any(anon_ok) or p.proname = any(auth_extra));
  perform pg_temp.ok(extra_auth is null, 'authenticated can execute only the allow-list (extra: ' || coalesce(extra_auth, 'none') || ')');
  select string_agg(x, ', ') into missing from unnest(anon_ok || auth_extra) x
   where not exists (select 1 from pg_proc p join pg_namespace n on n.oid = p.pronamespace where n.nspname = 'public' and p.proname = x
                       and has_function_privilege('authenticated', p.oid, 'execute'));
  perform pg_temp.ok(missing is null, 'every client RPC is still callable (missing: ' || coalesce(missing, 'none') || ')');
  perform pg_temp.ok(not has_function_privilege('authenticated', 'public.toast_loyalty_request(uuid, jsonb)', 'execute')
    and not has_function_privilege('authenticated', 'public.ingest_toast_webhook(uuid, jsonb, integer, boolean, timestamptz)', 'execute')
    and has_function_privilege('service_role', 'public.toast_loyalty_request(uuid, jsonb)', 'execute'), 'Toast loyalty proxy and webhook ingest: service role only');
  e := pg_temp.err_('authenticated', pg_temp.u('mia'), format('select public.toast_loyalty_request(%L, %L::jsonb)', pg_temp.brand(), '{"type":"SEARCH"}'));
  perform pg_temp.ok(e ilike '%permission denied%', 'a signed-in user is refused by the database');
  perform pg_temp.ok(not has_function_privilege('anon', 'public.opentable_ingest(uuid, jsonb, timestamptz)', 'execute')
    and not has_function_privilege('authenticated', 'public.checkout_confirm(text, boolean, jsonb, text)', 'execute'), 'Edge-only RPCs stay closed');
end $$;

\echo '--- abuse: guest sessions'
do $$
declare e text; i integer;
begin
  for i in 1..3 loop perform pg_temp.guest('Pat Phone', '(248) 555-0700', null); end loop;
  e := pg_temp.err_('anon', null, format('select public.create_guest_session(%L, %L, %L)', pg_temp.brand(), 'Pat Again', '248-555-0700'));
  perform pg_temp.ok(e ilike 'Too many guest check-ins with this phone%', 'a 4th guest session for one phone in a day is refused');
  insert into guest_sessions (brand_id, token_hash, guest_name, guest_phone_10d)
  select pg_temp.brand(), md5('bulk' || g), 'Bulk ' || g, lpad((2485550000 + g)::text, 10, '0') from generate_series(1, 60) g;
  e := pg_temp.err_('anon', null, format('select public.create_guest_session(%L, %L, %L)', pg_temp.brand(), 'No Device', '248-555-0801'));
  perform pg_temp.ok(e ilike 'Lots of people are checking in%', 'over 60 a minute without a device id: refused');
  e := pg_temp.err_('anon', null, format('select public.create_guest_session(%L, %L, %L, null, %L)', pg_temp.brand(), 'Has Device', '248-555-0802', 'device-rf-1'));
  perform pg_temp.ok(e is null, 'a guest with a device id still gets in');
  delete from guest_sessions where guest_name like 'Bulk %';
end $$;

\echo '--- abuse: bookings across guest sessions, and new sessions crowding one half hour'
do $$
declare t1 text; t2 text; b jsonb; e text; i integer; tok text;
begin
  t1 := pg_temp.guest('Rhea Repeat', '(586) 555-0901', 'rhea@pcd.test');
  for i in 0..2 loop
    b := pg_temp.as_('anon', null, pg_temp.book(pg_temp.sa(), 2, pg_temp.at(2 + i, '18:00'), 'rf-cap-s1-' || i, t1));
    perform pg_temp.ok(b ->> 'status' = 'CONFIRMED', 'session 1 booking ' || (i + 1));
  end loop;
  t2 := pg_temp.guest('Rhea Again', '(586) 555-0901', 'other-rhea@pcd.test');
  e := pg_temp.err_('anon', null, pg_temp.book(pg_temp.sa(), 2, pg_temp.at(6, '18:00'), 'rf-cap-s2', t2));
  perform pg_temp.ok(e ilike 'You already have 3 upcoming reservations%', 'a fresh session with the same phone can''t add a 4th');
  t2 := pg_temp.guest('Rhea Mail', '(586) 555-0902', 'RHEA@pcd.test');
  e := pg_temp.err_('anon', null, pg_temp.book(pg_temp.sa(), 2, pg_temp.at(6, '18:00'), 'rf-cap-s3', t2));
  perform pg_temp.ok(e ilike 'You already have 3 upcoming reservations%', 'nor one with the same email');

  for i in 1..4 loop
    tok := pg_temp.guest('Bot ' || i, '(734) 555-01' || lpad(i::text, 2, '0'), null);
    b := pg_temp.as_('anon', null, pg_temp.book(pg_temp.sa(), 2, pg_temp.at(7, case when i % 2 = 0 then '19:00' else '19:15' end), 'rf-bot-' || i, tok));
    perform pg_temp.ok(b ->> 'status' = 'CONFIRMED', 'new-session booking ' || i || ' in the 7:00 half hour');
  end loop;
  tok := pg_temp.guest('Bot 5', '(734) 555-0105', null);
  e := pg_temp.err_('anon', null, pg_temp.book(pg_temp.sa(), 2, pg_temp.at(7, '19:15'), 'rf-bot-5', tok));
  perform pg_temp.ok(e ilike 'Lots of people are booking this time%', 'a 5th brand-new session in that half hour is refused');
  b := pg_temp.as_('anon', null, pg_temp.book(pg_temp.sa(), 2, pg_temp.at(7, '20:00'), 'rf-bot-6', tok));
  perform pg_temp.ok(b ->> 'status' = 'CONFIRMED', 'another half hour is fine');
  b := pg_temp.as_('authenticated', pg_temp.u('mia'), format('select public.book_reservation(%L::jsonb)', jsonb_build_object('brand_id', pg_temp.brand(),
    'store_id', pg_temp.sa(), 'party_size', 2, 'start_at', pg_temp.at(7, '19:15'), 'idempotency_key', 'rf-member-1')));
  perform pg_temp.ok(b ->> 'status' = 'CONFIRMED', 'a signed-in member is not held back by the guest limit');
end $$;

\echo '--- abuse: event inquiries are held past 20 per 10 minutes; staff get one digest'
do $$
declare a jsonb; a2 jsonb; ob outbox_events; n integer; p jsonb;
begin
  delete from outbox_events where brand_id = pg_temp.brand() and event_type = 'event_inquiry.created';
  p := jsonb_build_object('brand_id', pg_temp.brand(), 'store_id', pg_temp.sa(), 'name', 'Ivy Inquiry', 'occasion', 'Birthday', 'guests', '30');
  a := pg_temp.as_('anon', null, format('select public.submit_event_inquiry(%L::jsonb)', (p || '{"email":"ivy1@pcd.test","idempotency_key":"rf-inq-1"}')::text));
  a2 := pg_temp.as_('anon', null, format('select public.submit_event_inquiry(%L::jsonb)', (p || '{"email":"ivy2@pcd.test","idempotency_key":"rf-inq-2"}')::text));
  select count(*) into n from outbox_events where brand_id = pg_temp.brand() and event_type = 'event_inquiry.created';
  select * into ob from outbox_events where brand_id = pg_temp.brand() and event_type = 'event_inquiry.created';
  perform pg_temp.ok(n = 1 and (ob.payload_jsonb ->> 'count')::int = 2 and ob.payload_jsonb -> 'references' ? (a2 ->> 'reference'),
    'two inquiries in 10 minutes: one staff notification listing both');
  update outbox_events set status = 'PUBLISHED', published_at = now() where id = ob.id;
  a2 := pg_temp.as_('anon', null, format('select public.submit_event_inquiry(%L::jsonb)', (p || '{"email":"ivy3@pcd.test","idempotency_key":"rf-inq-3"}')::text));
  select count(*) into n from outbox_events where brand_id = pg_temp.brand() and event_type = 'event_inquiry.created';
  perform pg_temp.ok(n = 1 and (select notified_at from event_inquiries where id = (a2 ->> 'id')::uuid) is null, 'already sent: the next one waits for the next digest');
  update outbox_events set created_at = now() - interval '11 minutes' where id = ob.id;
  update event_inquiries set created_at = now() - interval '11 minutes' where brand_id = pg_temp.brand();
  a := pg_temp.as_('anon', null, format('select public.submit_event_inquiry(%L::jsonb)', (p || '{"email":"ivy4@pcd.test","idempotency_key":"rf-inq-4"}')::text));
  select * into ob from outbox_events where brand_id = pg_temp.brand() and event_type = 'event_inquiry.created' and status = 'PENDING';
  perform pg_temp.ok((ob.payload_jsonb ->> 'count')::int = 2 and ob.payload_jsonb -> 'references' ? (a2 ->> 'reference'),
    'the next digest carries the one that waited');

  insert into event_inquiries (brand_id, reference, name, email, notified_at)
  select pg_temp.brand(), 'EV-RF' || g, 'Flood ' || g, 'flood' || g || '@spam.test', now() from generate_series(1, 20) g;
  select count(*) into n from outbox_events where brand_id = pg_temp.brand() and event_type = 'event_inquiry.created';
  a := pg_temp.as_('anon', null, format('select public.submit_event_inquiry(%L::jsonb)', (p || '{"email":"spam21@spam.test","idempotency_key":"rf-inq-21"}')::text));
  perform pg_temp.ok(a ->> 'status' = 'NEW' and (select status from event_inquiries where id = (a ->> 'id')::uuid) = 'HELD'
    and (select count(*) from outbox_events where brand_id = pg_temp.brand() and event_type = 'event_inquiry.created') = n
    and (select (payload_jsonb ->> 'count')::int from outbox_events where id = ob.id) = 2,
    'over 20 in 10 minutes: stored as HELD, no staff notification');
  a2 := pg_temp.as_('authenticated', pg_temp.u('lead'), format('select public.op_event_inquiries(%L, null, %L)', pg_temp.brand(), 'HELD'));
  perform pg_temp.ok(jsonb_array_length(a2 -> 'inquiries') = 1 and (a2 #>> '{counts,HELD}')::int = 1, 'staff can find held inquiries');
end $$;

\echo 'PCD REVIEW FIXES: ALL CHECKS PASSED'
rollback;
