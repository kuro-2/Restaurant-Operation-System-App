-- =============================================================================
-- PCD reservations: the cover rule, Toast deposit → OpenTable, refunds, the OpenTable state
-- machine and late-night (midnight-crossing) hours. Runs in a transaction and ROLLS BACK.
--   psql "$DATABASE_URL" -v ON_ERROR_STOP=1 -f supabase/tests/pcd_reservations_test.sql
-- A clean run ends with "PCD RESERVATIONS: ALL CHECKS PASSED".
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

-- the test night: three service days from now (store-local, 4 AM cut-off)
create function pg_temp.d() returns date language sql stable as $$
  select ((now() at time zone 'America/Detroit') - interval '4 hours')::date + 3 $$;
create function pg_temp.at(p_days integer, p_clock text) returns timestamptz language sql stable as $$
  select ((pg_temp.d() + p_days) + p_clock::time) at time zone 'America/Detroit' $$;
create function pg_temp.slot(p_avail jsonb, p_clock text, p_next_day boolean default false) returns jsonb language sql immutable as $$
  select value from jsonb_array_elements(p_avail -> 'slots') where value ->> 'time' = p_clock and (value ->> 'next_day')::boolean = p_next_day limit 1 $$;
create function pg_temp.ot(p_store uuid, p_patch jsonb) returns void language sql as $$
  update integration_connections set settings = settings || p_patch where store_id = p_store and provider = 'OPENTABLE' $$;
create function pg_temp.book(p_store text, p_party integer, p_at timestamptz, p_key text, p_token text default null, p_extra jsonb default '{}') returns text
language sql stable as $$
  select format('select public.book_reservation(%L::jsonb)', (jsonb_build_object('brand_id', 'b0000000-0000-4000-8000-000000000003',
    'store_id', p_store, 'party_size', p_party, 'start_at', p_at, 'idempotency_key', p_key) ||
    case when p_token is null then '{}'::jsonb else jsonb_build_object('guest_token', p_token) end || p_extra)::text) $$;
create function pg_temp.pay(p_reservation uuid) returns void language plpgsql as $$
declare cs payment_checkout_sessions;
begin
  select c.* into cs from payment_checkout_sessions c join reservations r on r.checkout_session_id = c.id where r.id = p_reservation;
  perform app.checkout_finalize(cs.id, true, jsonb_build_object('amount_cents', cs.amount_cents, 'payment_id', 'pay_' || substr(md5(cs.id::text), 1, 10),
    'card', jsonb_build_object('label', 'Visa ···· 4242')), null);
end $$;
create function pg_temp.r(p_id uuid) returns reservations language sql stable as $$ select * from reservations where id = p_id $$;
create function pg_temp.refunds(p_id uuid) returns integer language sql stable as $$
  select count(*)::int from order_refunds_and_disputes where reservation_id = p_id $$;

-- ---------------------------------------------------------------------------
-- setup: a member, a manager, two guests; two stores (simulated + live OpenTable)
-- ---------------------------------------------------------------------------
insert into auth.users (instance_id, id, aud, role, email) values
  ('00000000-0000-0000-0000-000000000000', 'a0000000-0000-4000-8000-0000000000c1', 'authenticated', 'authenticated', 'mia@pcd.test'),
  ('00000000-0000-0000-0000-000000000000', 'a0000000-0000-4000-8000-0000000000c2', 'authenticated', 'authenticated', 'host@pcd.test');
insert into customers (id, brand_id, auth_user_id, first_name, last_name, email, phone_10d) values
  ('c1000000-0000-4000-8000-0000000000c1', 'b0000000-0000-4000-8000-000000000003', 'a0000000-0000-4000-8000-0000000000c1', 'Mia', 'Member', 'mia@pcd.test', '3135550111');
insert into operator_users (brand_id, auth_user_id, store_id, display_name, email, role) values
  ('b0000000-0000-4000-8000-000000000003', 'a0000000-0000-4000-8000-0000000000c2', 'e0000000-0000-4000-8000-000000000001', 'Hana Host', 'host@pcd.test', 'STORE_MANAGER');

-- store A: simulated OpenTable, late-night service 17:00 → 02:00 every day
update integration_connections set mode = 'SIMULATED', settings = jsonb_build_object('rid', '', 'slot_minutes', 15, 'lead_minutes', 60, 'days_ahead', 60,
  'max_party', 10, 'deposit_cents_per_guest', 0, 'last_seating_before_close', 60, 'refund_window_hours', 24,
  'turn_times', jsonb_build_object('2', 90, '4', 105, '6', 120, '99', 150),
  'service_hours', (select jsonb_object_agg(d::text, jsonb_build_array('17:00', '02:00')) from generate_series(0, 6) d))
 where store_id = 'e0000000-0000-4000-8000-000000000001' and provider = 'OPENTABLE';
-- store B: live OpenTable (SANDBOX) and live Toast checkout (SANDBOX); nothing leaves the machine (pg_net is a stub)
update integration_connections set mode = 'SANDBOX', settings = jsonb_build_object('slot_minutes', 15, 'lead_minutes', 60, 'days_ahead', 60,
  'max_party', 10, 'deposit_cents_per_guest', 2500, 'last_seating_before_close', 60, 'refund_window_hours', 24,
  'service_hours', (select jsonb_object_agg(d::text, jsonb_build_array('17:00', '02:00')) from generate_series(0, 6) d))
 where store_id = 'e0000000-0000-4000-8000-000000000002' and provider = 'OPENTABLE';
insert into integration_connections (brand_id, store_id, provider, mode, status, sync_interval_minutes, settings)
values ('b0000000-0000-4000-8000-000000000003', 'e0000000-0000-4000-8000-000000000002', 'TOAST_CHECKOUT', 'SANDBOX', 'CONNECTED', 3, '{"session_minutes":15}');

do $d$
begin
  perform set_config('t.ga', pg_temp.as_('anon', null, $$select public.create_guest_session('b0000000-0000-4000-8000-000000000003', 'Gina Guest', '(313) 555-0101', 'gina@pcd.test', null)$$) ->> 'token', false);
  perform set_config('t.gb', pg_temp.as_('anon', null, $$select public.create_guest_session('b0000000-0000-4000-8000-000000000003', 'Lou Live', '(313) 555-0102', 'lou@pcd.test', null)$$) ->> 'token', false);
end $d$;

\echo '--- 1. late-night hours (17:00 → 02:00) work for reservations and for the store'
do $$
declare a jsonb; e text; op uuid := 'a0000000-0000-4000-8000-0000000000c2';
begin
  a := pg_temp.as_('anon', null, format('select public.reservation_availability(%L, %L, 2)', 'e0000000-0000-4000-8000-000000000001', pg_temp.d()));
  perform pg_temp.ok(a -> 'slots' -> 0 ->> 'time' = '17:00', 'first table at 17:00');
  perform pg_temp.ok(pg_temp.slot(a, '00:30', true) is not null, 'a 12:30 AM table is offered on the same night');
  perform pg_temp.ok(pg_temp.slot(a, '01:00', true) is not null and pg_temp.slot(a, '01:15', true) is null, 'last seating 01:00 (an hour before 02:00 close)');
  perform pg_temp.ok((pg_temp.slot(a, '19:00') -> 'cover' ->> 'amount_cents')::int = 0, 'no cover configured → every slot shows $0 cover');
  e := pg_temp.err_('anon', null, pg_temp.book('e0000000-0000-4000-8000-000000000001', 2, pg_temp.at(1, '03:00'), 'k-3am', current_setting('t.ga')));
  perform pg_temp.ok(e ilike '%isn''t available%', '3 AM (after close) is refused: ' || coalesce(e, 'no error'));
  e := pg_temp.err_('anon', null, pg_temp.book('e0000000-0000-4000-8000-000000000001', 2, pg_temp.at(0, '19:07'), 'k-off-grid', current_setting('t.ga')));
  perform pg_temp.ok(e ilike '%isn''t available%', 'a time off the slot grid is refused');

  perform pg_temp.as_('authenticated', op, $q$select public.op_set_store_hours('e0000000-0000-4000-8000-000000000001',
    (select jsonb_agg(jsonb_build_object('day', d, 'opens', '17:00', 'closes', '02:00')) from generate_series(0, 6) d))$q$);
  perform pg_temp.ok(app.store_open_at('e0000000-0000-4000-8000-000000000001', pg_temp.at(0, '23:30')), 'store open at 11:30 PM');
  perform pg_temp.ok(app.store_open_at('e0000000-0000-4000-8000-000000000001', pg_temp.at(1, '01:30')), 'store still open at 1:30 AM (last night''s hours)');
  perform pg_temp.ok(not app.store_open_at('e0000000-0000-4000-8000-000000000001', pg_temp.at(1, '03:00')), 'store closed at 3 AM');
  perform pg_temp.ok(not app.store_open_at('e0000000-0000-4000-8000-000000000001', pg_temp.at(0, '16:00')), 'store closed at 4 PM');
  perform pg_temp.ok(app.store_state('e0000000-0000-4000-8000-000000000001') ? 'open_now'
                     and (app.store_state('e0000000-0000-4000-8000-000000000001') ->> 'closes_next_day')::boolean, 'store_state knows it closes the next day');
  e := pg_temp.err_('authenticated', op, $q$select public.op_set_store_hours('e0000000-0000-4000-8000-000000000001', '[{"day":1,"opens":"17:00","closes":"17:00"}]')$q$);
  perform pg_temp.ok(e ilike '%same time%', 'same open/close time refused');
  e := pg_temp.err_('authenticated', op, $q$select public.op_set_store_hours('e0000000-0000-4000-8000-000000000001', '[{"day":1,"opens":"17:00","closes":"09:00"}]')$q$);
  perform pg_temp.ok(e ilike '%06:00%', 'closing at 9 AM the next day is refused as a typo');
  e := pg_temp.err_('anon', null, $q$select public.op_set_store_hours('e0000000-0000-4000-8000-000000000001', '[]')$q$);
  perform pg_temp.ok(e ilike '%permission denied%', 'anon cannot set store hours');
end $$;

\echo '--- 2. no cover → straight to OpenTable, no payment step'
do $$
declare b jsonb; b2 jsonb; m jsonb;
begin
  b := pg_temp.as_('anon', null, pg_temp.book('e0000000-0000-4000-8000-000000000001', 2, pg_temp.at(0, '19:00'), 'k-direct', current_setting('t.ga')));
  perform set_config('t.direct', b ->> 'id', false);
  perform pg_temp.ok(b ->> 'status' = 'CONFIRMED' and b ->> 'confirmation' is not null, 'guest booked and confirmed at once');
  perform pg_temp.ok(b -> 'checkout' = 'null'::jsonb and b -> 'deposit' = 'null'::jsonb and (b ->> 'deposit_cents')::int = 0, 'no checkout, no deposit');
  perform pg_temp.ok(b ->> 'status_label' = 'Confirmed' and (b ->> 'is_upcoming')::boolean and (b ->> 'can_cancel')::boolean, 'status_label / is_upcoming / can_cancel');
  b2 := pg_temp.as_('anon', null, pg_temp.book('e0000000-0000-4000-8000-000000000001', 2, pg_temp.at(0, '19:00'), 'k-direct', current_setting('t.ga')));
  perform pg_temp.ok((b2 ->> 'idempotent_replay')::boolean and b2 ->> 'id' = b ->> 'id', 'double tap replays the same booking');
  b := pg_temp.as_('anon', null, pg_temp.book('e0000000-0000-4000-8000-000000000001', 2, pg_temp.at(1, '00:30'), 'k-late', current_setting('t.ga')));
  perform pg_temp.ok(b ->> 'status' = 'CONFIRMED' and b ->> 'local_clock' = '00:30', '12:30 AM table booked');
  m := pg_temp.as_('anon', null, format('select public.my_reservations(%L, %L)', 'b0000000-0000-4000-8000-000000000003', current_setting('t.ga')));
  perform pg_temp.ok(jsonb_array_length(m) = 2, 'guest sees both bookings in My Reservations');
end $$;

\echo '--- 3. cover per guest: hold, pay on Toast, then OpenTable'
do $$
declare a jsonb; b jsonb; r reservations; l ot_sim_slot_locks; e text; mu uuid := 'a0000000-0000-4000-8000-0000000000c1'; op uuid := 'a0000000-0000-4000-8000-0000000000c2';
begin
  perform pg_temp.ot('e0000000-0000-4000-8000-000000000001', '{"deposit_cents_per_guest": 2500}');
  a := pg_temp.as_('anon', null, format('select public.reservation_availability(%L, %L, 2)', 'e0000000-0000-4000-8000-000000000001', pg_temp.d()));
  perform pg_temp.ok((pg_temp.slot(a, '19:15') -> 'cover' ->> 'amount_cents')::int = 5000 and pg_temp.slot(a, '19:15') -> 'cover' ->> 'label' = 'Table deposit',
    'availability shows the $50 cover before booking');
  perform pg_temp.ok(pg_temp.slot(a, '19:15') -> 'cover' ->> 'policy' like 'Cancel by %for a full refund.', 'and the refund policy in plain words');
  b := pg_temp.as_('authenticated', mu, pg_temp.book('e0000000-0000-4000-8000-000000000001', 2, pg_temp.at(0, '20:00'), 'k-m1'));
  perform set_config('t.m1', b ->> 'id', false);
  perform pg_temp.ok(b ->> 'status' = 'PENDING_PAYMENT' and (b -> 'checkout' ->> 'amount_cents')::int = 5000, 'member booking waits for a $50 deposit');
  perform pg_temp.ok(b -> 'deposit' ->> 'status' = 'DUE' and b ->> 'hold_expires_at' = b -> 'checkout' ->> 'expires_at', 'table held for the checkout lifetime');
  r := pg_temp.r((b ->> 'id')::uuid);
  select * into l from ot_sim_slot_locks where id = r.ot_slot_lock_id;
  perform pg_temp.ok(l.expires_at >= r.hold_expires_at + interval '4 minutes' and l.reservation_id = r.id, 'simulator slot lock outlives the checkout');
  perform pg_temp.ok(r.ot_reservation_id is null, 'nothing on OpenTable before payment');

  e := pg_temp.err_('authenticated', op, format('select public.op_update_reservation(%L, %L)', r.id, '{"status":"SEATED"}'));
  perform pg_temp.ok(e ilike '%deposit hasn''t been paid%', 'staff cannot seat an unpaid booking');
  e := pg_temp.err_('authenticated', op, format('select public.op_update_reservation(%L, %L)', r.id, '{"status":"CONFIRMED"}'));
  perform pg_temp.ok(e is not null, 'staff cannot confirm an unpaid booking');

  perform pg_temp.pay(r.id);
  r := pg_temp.r(r.id);
  perform pg_temp.ok(r.status = 'CONFIRMED' and r.deposit_status = 'PAID' and r.ot_confirmation_number is not null, 'paid → booked on OpenTable');
  perform pg_temp.ok((select used from ot_sim_slot_locks where id = r.ot_slot_lock_id), 'slot lock used by the booking');
  perform pg_temp.ok(pg_temp.as_('authenticated', mu, format('select public.get_reservation(%L)', r.id)) -> 'deposit' ->> 'status' = 'PAID', 'member sees deposit paid');
end $$;

\echo '--- 4. cover from a minimum party size'
do $$
declare c jsonb; a jsonb;
begin
  perform pg_temp.ot('e0000000-0000-4000-8000-000000000001', '{"deposit_cents_per_guest": 2500, "deposit_min_party": 6}');
  c := pg_temp.as_('anon', null, format('select public.reservation_cover(%L, 2, %L)', 'e0000000-0000-4000-8000-000000000001', pg_temp.at(0, '19:00')));
  perform pg_temp.ok((c ->> 'amount_cents')::int = 0 and c ->> 'kind' = 'NONE', 'party of 2 under the minimum: no cover');
  c := pg_temp.as_('anon', null, format('select public.reservation_cover(%L, 6, %L)', 'e0000000-0000-4000-8000-000000000001', pg_temp.at(0, '19:00')));
  perform pg_temp.ok((c ->> 'amount_cents')::int = 15000 and c ->> 'kind' = 'STORE' and c ->> 'summary' = '$150 for 6 guests ($25 each)', 'party of 6: $150 cover');
  a := pg_temp.as_('anon', null, format('select public.reservation_availability(%L, %L, 6)', 'e0000000-0000-4000-8000-000000000001', pg_temp.d()));
  perform pg_temp.ok((pg_temp.slot(a, '18:00') -> 'cover' ->> 'amount_cents')::int = 15000, 'availability shows it per slot');
end $$;

\echo '--- 5. date / weekday / time-window cover rules (late-night aware)'
do $$
declare c jsonb; d date := pg_temp.d();
begin
  perform pg_temp.ot('e0000000-0000-4000-8000-000000000001', jsonb_build_object('cover_rules', jsonb_build_array(
    jsonb_build_object('label', 'New Year''s Eve', 'annual', jsonb_build_array(to_char(d, 'MM-DD')), 'from', '17:00', 'to', '02:00', 'cents_per_guest', 7500),
    jsonb_build_object('label', 'Weekend', 'weekdays', jsonb_build_array(extract(dow from d)::int), 'cents_per_guest', 3000),
    jsonb_build_object('label', 'Big table', 'min_party', 8, 'cents_per_guest', 9000, 'refundable', false))));
  c := app.reservation_cover('b0000000-0000-4000-8000-000000000003', 'e0000000-0000-4000-8000-000000000001', 2, pg_temp.at(0, '21:00'), null);
  perform pg_temp.ok((c ->> 'amount_cents')::int = 15000 and c ->> 'label' = 'New Year''s Eve' and c ->> 'kind' = 'RULE', 'date rule: $75 × 2 on the night (highest rule wins)');
  c := app.reservation_cover('b0000000-0000-4000-8000-000000000003', 'e0000000-0000-4000-8000-000000000001', 2, pg_temp.at(1, '00:30'), null);
  perform pg_temp.ok(c ->> 'label' = 'New Year''s Eve', '12:30 AM still belongs to that night');
  c := app.reservation_cover('b0000000-0000-4000-8000-000000000003', 'e0000000-0000-4000-8000-000000000001', 2, pg_temp.at(1, '21:00'), null);
  perform pg_temp.ok((c ->> 'amount_cents')::int = 0, 'the next night has no cover');
  c := app.reservation_cover('b0000000-0000-4000-8000-000000000003', 'e0000000-0000-4000-8000-000000000001', 8, pg_temp.at(1, '21:00'), null);
  perform pg_temp.ok((c ->> 'amount_cents')::int = 72000 and not (c ->> 'refundable')::boolean and c ->> 'policy' like '%can''t be refunded%',
    'min-party rule: party of 8, non-refundable, says so');
  perform pg_temp.ok(app.reservation_cover('b0000000-0000-4000-8000-000000000003', 'e0000000-0000-4000-8000-000000000001', 2, pg_temp.at(1, '12:00'), null) ->> 'kind' = 'NONE',
    'weekday rule only on its weekday');
end $$;

\echo '--- 6. ticketed event (Socials) priced per guest'
do $$
declare c jsonb; a jsonb; b jsonb; e text;
begin
  perform pg_temp.ot('e0000000-0000-4000-8000-000000000001', jsonb_build_object('events', jsonb_build_array(
    jsonb_build_object('id', 'jazz', 'title', 'Jazz Night', 'date', to_char(pg_temp.d(), 'YYYY-MM-DD'), 'from', '19:00', 'to', '23:00',
                       'cents_per_guest', 4000, 'refundable', false))));
  c := pg_temp.as_('anon', null, format('select public.reservation_cover(%L, 3, %L, %L)', 'e0000000-0000-4000-8000-000000000001', pg_temp.at(0, '20:00'), 'jazz'));
  perform pg_temp.ok((c ->> 'amount_cents')::int = 12000 and c ->> 'kind' = 'EVENT' and c ->> 'label' = 'Jazz Night' and not (c ->> 'refundable')::boolean,
    'event ticket: $40 × 3, non-refundable');
  a := pg_temp.as_('anon', null, format('select public.reservation_availability(%L, %L, 3)', 'e0000000-0000-4000-8000-000000000001', pg_temp.d()));
  perform pg_temp.ok(a -> 'events' -> 0 ->> 'id' = 'jazz' and (a -> 'events' -> 0 ->> 'cents_per_guest')::int = 4000, 'availability lists the night''s event');
  e := pg_temp.err_('anon', null, format('select public.reservation_cover(%L, 3, %L, %L)', 'e0000000-0000-4000-8000-000000000001', pg_temp.at(0, '18:00'), 'jazz'));
  perform pg_temp.ok(e ilike '%during Jazz Night%', 'event booking outside its hours refused');
  e := pg_temp.err_('anon', null, format('select public.reservation_cover(%L, 3, %L, %L)', 'e0000000-0000-4000-8000-000000000001', pg_temp.at(0, '20:00'), 'nope'));
  perform pg_temp.ok(e ilike '%isn''t taking bookings%', 'unknown event refused');
  b := pg_temp.as_('anon', null, pg_temp.book('e0000000-0000-4000-8000-000000000001', 3, pg_temp.at(0, '20:00'), 'k-jazz', current_setting('t.ga'), '{"event_id":"jazz"}'));
  perform pg_temp.ok(b ->> 'status' = 'PENDING_PAYMENT' and (b -> 'deposit' ->> 'amount_cents')::int = 12000 and b ->> 'event_id' = 'jazz'
    and b -> 'deposit' ->> 'label' = 'Jazz Night', 'event booking waits for the $120 ticket payment');
  perform pg_temp.ot('e0000000-0000-4000-8000-000000000001', '{"cover_rules": [], "events": [], "deposit_min_party": 1}');
end $$;

\echo '--- 7. paid, then OpenTable fails → deposit refunded automatically (simulator)'
do $$
declare b jsonb; r reservations; tbl uuid; f order_refunds_and_disputes;
begin
  b := pg_temp.as_('anon', null, pg_temp.book('e0000000-0000-4000-8000-000000000001', 8, pg_temp.at(0, '18:00'), 'k-fail', current_setting('t.ga')));
  r := pg_temp.r((b ->> 'id')::uuid);
  perform pg_temp.ok(r.status = 'PENDING_PAYMENT' and r.deposit_cents = 20000, 'party of 8 held, $200 deposit due');
  -- the table goes elsewhere behind our back (lock lost)
  select table_id into tbl from ot_sim_slot_locks where id = r.ot_slot_lock_id;
  update ot_sim_slot_locks set expires_at = now() - interval '1 second' where id = r.ot_slot_lock_id;
  insert into ot_sim_reservations (store_id, table_id, party_size, start_at, end_at, state, guest, origin)
  values (r.store_id, tbl, 8, r.start_at, r.start_at + interval '150 minutes', 'Booked', '{"firstName":"Walk"}', 'Phone');
  perform pg_temp.pay(r.id);
  r := pg_temp.r(r.id);
  select * into f from order_refunds_and_disputes where reservation_id = r.id;
  perform pg_temp.ok(r.status = 'FAILED' and r.failure_reason ilike '%taken%', 'booking failed after payment');
  perform pg_temp.ok(f.id is not null and f.reason_code = 'BOOKING_FAILED' and f.refund_amount_cents = 20000 and f.checkout_session_id = r.checkout_session_id,
    'full $200 refund queued against the Toast checkout');
  perform pg_temp.ok(r.deposit_status in ('REFUND_PENDING', 'REFUNDED')
    and pg_temp.as_('anon', null, format('select public.get_reservation(%L, %L)', r.id, current_setting('t.ga'))) -> 'deposit' -> 'refund' ->> 'id' = f.id::text,
    'guest sees the refund on the booking');
  perform pg_temp.ok(pg_temp.refunds(r.id) = 1, 'exactly one refund');
end $$;

\echo '--- 8. live OpenTable: pay → REQUESTED → OpenTable says no → refund; cancelled while REQUESTED stays cancelled; sync race merges'
do $$
declare a jsonb; b jsonb; r reservations; f order_refunds_and_disputes; n integer;
begin
  a := pg_temp.as_('anon', null, format('select public.reservation_availability(%L, %L, 2)', 'e0000000-0000-4000-8000-000000000002', pg_temp.d()));
  perform pg_temp.ok((a ->> 'use_function')::boolean and a ->> 'cover_rpc' = 'reservation_cover' and (a ->> 'deposit_cents_per_guest')::int = 2500,
    'live availability points the app at the cover quote');
  b := pg_temp.as_('anon', null, pg_temp.book('e0000000-0000-4000-8000-000000000002', 2, pg_temp.at(0, '19:00'), 'k-live1', current_setting('t.gb')));
  perform pg_temp.ok(b ->> 'status' = 'PENDING_PAYMENT' and b -> 'checkout' ->> 'mode' = 'SANDBOX', 'live deposit goes to the Toast hosted checkout');
  perform pg_temp.pay((b ->> 'id')::uuid);
  r := pg_temp.r((b ->> 'id')::uuid);
  perform pg_temp.ok(r.status = 'REQUESTED' and r.deposit_status = 'PAID', 'paid → sent to OpenTable (REQUESTED)');
  perform pg_temp.ok(exists (select 1 from net.http_request_queue where body ->> 'action' = 'book' and body ->> 'reservation_id' = r.id::text), 'book call queued');
  perform pg_temp.as_('service_role', null, format('select public.opentable_booking_result(%L, false, null, null, %L)', r.id, 'OpenTable answered 409'));
  r := pg_temp.r(r.id);
  select * into f from order_refunds_and_disputes where reservation_id = r.id;
  perform pg_temp.ok(r.status = 'FAILED' and r.deposit_status = 'REFUND_PENDING', 'OpenTable refused → FAILED, refund pending');
  perform pg_temp.ok(f.reason_code = 'BOOKING_FAILED' and f.psp_refund_status = 'PENDING' and f.refund_amount_cents = 5000, 'live refund row PENDING for Toast');
  perform pg_temp.as_('service_role', null, format('select public.opentable_booking_result(%L, true, %L, %L, null)', r.id, 'OT-LATE', '999'));
  perform pg_temp.ok((pg_temp.r(r.id)).status = 'FAILED', 'a late "booked" answer cannot revive a failed booking');

  perform pg_temp.ot('e0000000-0000-4000-8000-000000000002', '{"deposit_cents_per_guest": 0}');
  b := pg_temp.as_('anon', null, pg_temp.book('e0000000-0000-4000-8000-000000000002', 2, pg_temp.at(0, '20:00'), 'k-live2', current_setting('t.gb')));
  perform pg_temp.ok(b ->> 'status' = 'REQUESTED' and b ->> 'status_label' = 'Requested' and (b ->> 'is_upcoming')::boolean, 'no cover live: REQUESTED at once, shown as upcoming');
  b := pg_temp.as_('anon', null, format('select public.cancel_reservation(%L, %L)', b ->> 'id', current_setting('t.gb')));
  perform pg_temp.ok(b ->> 'status' = 'CANCELLED', 'guest cancels while OpenTable is still booking');
  perform pg_temp.as_('service_role', null, format('select public.opentable_booking_result(%L, true, %L, %L, null)', b ->> 'id', 'OT-LIVE-1', '555111'));
  r := pg_temp.r((b ->> 'id')::uuid);
  perform pg_temp.ok(r.status = 'CANCELLED' and r.ot_reservation_id = 'OT-LIVE-1', 'late OpenTable success does not bring it back');
  perform pg_temp.ok(exists (select 1 from net.http_request_queue where body ->> 'action' = 'cancel' and body ->> 'reservation_id' = r.id::text),
    'and the OpenTable booking is cancelled there too');

  b := pg_temp.as_('anon', null, pg_temp.book('e0000000-0000-4000-8000-000000000002', 2, pg_temp.at(0, '21:00'), 'k-live3', current_setting('t.gb')));
  perform pg_temp.as_('service_role', null, format('select public.opentable_ingest(%L, %L::jsonb)', 'e0000000-0000-4000-8000-000000000002',
    jsonb_build_array(jsonb_build_object('id', 'OT-LIVE-2', 'confirmationNumber', '777', 'version', 1, 'state', 'Booked', 'partySize', 2,
      'dateTime', pg_temp.at(0, '21:00'), 'guest', jsonb_build_object('firstName', 'Lou', 'email', 'LOU@pcd.test')))::text));
  select count(*) into n from reservations where ot_reservation_id = 'OT-LIVE-2';
  r := pg_temp.r((b ->> 'id')::uuid);
  perform pg_temp.ok(n = 1 and r.ot_reservation_id = 'OT-LIVE-2' and r.status = 'CONFIRMED', 'sync merged into the app booking (no duplicate)');
  perform pg_temp.as_('service_role', null, format('select public.opentable_booking_result(%L, true, %L, %L, null)', r.id, 'OT-LIVE-2', '777'));
  perform pg_temp.ok((select count(*) from reservations where ot_reservation_id = 'OT-LIVE-2') = 1, 'booking answer after the sync still one row');
  perform pg_temp.ok(pg_temp.err_('anon', null, format('select public.opentable_booking_result(%L, true, %L, %L, null)', r.id, 'X', 'Y')) ilike '%permission denied%',
    'anon cannot post OpenTable results');

  -- OpenTable never answers: after 15 minutes the request is failed instead of hanging forever
  b := pg_temp.as_('anon', null, pg_temp.book('e0000000-0000-4000-8000-000000000002', 4, pg_temp.at(0, '18:00'), 'k-live4', current_setting('t.gb')));
  set local session_replication_role = replica;   -- skip the touch trigger to age the row
  update reservations set updated_at = now() - interval '20 minutes' where id = (b ->> 'id')::uuid;
  set local session_replication_role = origin;
  perform app.opentable_sync('e0000000-0000-4000-8000-000000000002');
  r := pg_temp.r((b ->> 'id')::uuid);
  perform pg_temp.ok(r.status = 'FAILED' and r.failure_reason ilike '%didn''t confirm%', 'unanswered OpenTable request times out to FAILED');
end $$;

\echo '--- 9. checkout expiry releases the held table; double booking blocked'
do $$
declare a jsonb; b jsonb; b2 jsonb; r reservations; e text; mu uuid := 'a0000000-0000-4000-8000-0000000000c1';
begin
  b := pg_temp.as_('anon', null, pg_temp.book('e0000000-0000-4000-8000-000000000001', 8, pg_temp.at(0, '22:00'), 'k-exp', current_setting('t.ga')));
  r := pg_temp.r((b ->> 'id')::uuid);
  a := pg_temp.as_('anon', null, format('select public.reservation_availability(%L, %L, 8)', 'e0000000-0000-4000-8000-000000000001', pg_temp.d()));
  perform pg_temp.ok(not (pg_temp.slot(a, '22:00') ->> 'available')::boolean, 'held table not offered to others');
  e := pg_temp.err_('authenticated', mu, pg_temp.book('e0000000-0000-4000-8000-000000000001', 8, pg_temp.at(0, '22:00'), 'k-steal'));
  perform pg_temp.ok(e ilike '%just taken%', 'second booking for the same held table refused');
  update payment_checkout_sessions set expires_at = now() - interval '1 minute' where id = r.checkout_session_id;
  perform app.sweep_checkouts();
  r := pg_temp.r(r.id);
  perform pg_temp.ok(r.status = 'CANCELLED' and r.cancel_reason = 'Deposit not paid' and r.deposit_status = 'VOID' and r.hold_expires_at is null, 'expired: cancelled, nothing charged');
  perform pg_temp.ok((select expires_at <= now() from ot_sim_slot_locks where id = r.ot_slot_lock_id), 'slot lock released');
  a := pg_temp.as_('anon', null, format('select public.reservation_availability(%L, %L, 8)', 'e0000000-0000-4000-8000-000000000001', pg_temp.d()));
  perform pg_temp.ok((pg_temp.slot(a, '22:00') ->> 'available')::boolean, 'table offered again');
  b2 := pg_temp.as_('anon', null, pg_temp.book('e0000000-0000-4000-8000-000000000001', 8, pg_temp.at(0, '22:00'), 'k-exp', current_setting('t.ga')));
  perform pg_temp.ok(b2 ->> 'id' <> b ->> 'id' and b2 ->> 'status' = 'PENDING_PAYMENT' and b2 ->> 'idempotent_replay' is null,
    'retrying with the same key books afresh instead of replaying the cancelled one');
end $$;

\echo '--- 10. guest cancel inside / outside the free-cancellation window'
do $$
declare b jsonb; c jsonb; r reservations; mu uuid := 'a0000000-0000-4000-8000-0000000000c1';
begin
  b := pg_temp.as_('authenticated', mu, pg_temp.book('e0000000-0000-4000-8000-000000000001', 2, pg_temp.at(0, '20:30'), 'k-in'));
  perform pg_temp.pay((b ->> 'id')::uuid);
  c := pg_temp.as_('authenticated', mu, format('select public.cancel_reservation(%L)', b ->> 'id'));
  r := pg_temp.r((b ->> 'id')::uuid);
  perform pg_temp.ok(c ->> 'status' = 'CANCELLED' and c -> 'refund' ->> 'deposit_status' in ('REFUNDED', 'REFUND_PENDING')
    and c ->> 'message' like 'Your $50 deposit%', 'cancel 3 days ahead: deposit refunded (' || coalesce(c ->> 'message', '') || ')');
  perform pg_temp.ok((select reason_code from order_refunds_and_disputes where reservation_id = r.id) = 'RESERVATION_CANCELLED', 'refund row recorded');
  perform pg_temp.ok((select state from ot_sim_reservations where ot_reservation_id = r.ot_reservation_id) = 'Cancelled', 'cancel written to OpenTable');

  perform pg_temp.ot('e0000000-0000-4000-8000-000000000001', '{"refund_window_hours": 720}');
  b := pg_temp.as_('authenticated', mu, pg_temp.book('e0000000-0000-4000-8000-000000000001', 2, pg_temp.at(0, '21:15'), 'k-out'));
  perform pg_temp.ok(b -> 'deposit' ->> 'policy' like 'It''s less than 720 hours away%', 'policy warns before paying that it is non-refundable now');
  perform pg_temp.pay((b ->> 'id')::uuid);
  c := pg_temp.as_('authenticated', mu, format('select public.cancel_reservation(%L)', b ->> 'id'));
  perform pg_temp.ok(c ->> 'status' = 'CANCELLED' and c -> 'refund' ->> 'deposit_status' = 'FORFEITED' and pg_temp.refunds((b ->> 'id')::uuid) = 0,
    'cancel inside the window: deposit kept, no refund');
  perform pg_temp.ot('e0000000-0000-4000-8000-000000000001', '{"refund_window_hours": 24}');
  perform pg_temp.ok(pg_temp.err_('authenticated', 'a0000000-0000-4000-8000-0000000000c2', format('select public.cancel_reservation(%L)', current_setting('t.direct')))
    ilike '%not found%', 'another user cannot cancel a guest''s booking');
end $$;

\echo '--- 11. restaurant cancel: refunds a paid deposit, closes an open checkout'
do $$
declare b jsonb; u jsonb; r reservations; e text; mu uuid := 'a0000000-0000-4000-8000-0000000000c1'; op uuid := 'a0000000-0000-4000-8000-0000000000c2';
begin
  b := pg_temp.as_('authenticated', mu, pg_temp.book('e0000000-0000-4000-8000-000000000001', 2, pg_temp.at(0, '19:30'), 'k-staff1'));
  perform pg_temp.pay((b ->> 'id')::uuid);
  e := pg_temp.err_('authenticated', op, format('select public.op_update_reservation(%L, %L)', b ->> 'id', '{"status":"CANCELLED","keep_deposit":true}'));
  perform pg_temp.ok(e ilike '%can still cancel for free%', 'cannot keep a deposit inside the free window');
  u := pg_temp.as_('authenticated', op, format('select public.op_update_reservation(%L, %L)', b ->> 'id', '{"status":"CANCELLED","reason":"Kitchen flood"}'));
  r := pg_temp.r((b ->> 'id')::uuid);
  perform pg_temp.ok(r.status = 'CANCELLED' and r.cancel_reason = 'Kitchen flood' and u -> 'refund' ->> 'deposit_status' in ('REFUNDED', 'REFUND_PENDING'),
    'staff cancel refunds the paid deposit');
  perform pg_temp.ok((select reason_code from order_refunds_and_disputes where reservation_id = r.id) = 'RESERVATION_CANCELLED', 'refund row recorded');

  b := pg_temp.as_('authenticated', mu, pg_temp.book('e0000000-0000-4000-8000-000000000001', 2, pg_temp.at(0, '23:00'), 'k-staff2'));
  u := pg_temp.as_('authenticated', op, format('select public.op_update_reservation(%L, %L)', b ->> 'id', '{"status":"CANCELLED"}'));
  r := pg_temp.r((b ->> 'id')::uuid);
  perform pg_temp.ok(r.status = 'CANCELLED' and r.deposit_status = 'VOID'
    and (select status from payment_checkout_sessions where id = r.checkout_session_id) = 'CANCELLED', 'staff cancel of an unpaid hold closes its checkout');
  perform pg_temp.ok(pg_temp.as_('authenticated', op, format('select public.op_reservations(%L, %L)', 'e0000000-0000-4000-8000-000000000001', pg_temp.d()))
    -> 'reservations' @> jsonb_build_array(jsonb_build_object('local_clock', '00:30')), 'the 12:30 AM booking shows on that night''s book');
end $$;

\echo '--- 12. OpenTable sync can never resurrect a cancelled booking'
do $$
declare r reservations; c jsonb; v integer;
begin
  c := pg_temp.as_('anon', null, format('select public.cancel_reservation(%L, %L)', current_setting('t.direct'), current_setting('t.ga')));
  r := pg_temp.r(current_setting('t.direct')::uuid);
  perform pg_temp.ok(r.status = 'CANCELLED' and (select state from ot_sim_reservations where ot_reservation_id = r.ot_reservation_id) = 'Cancelled', 'cancelled here and on OpenTable');
  -- OpenTable (wrongly) still says Booked, with a newer version
  update ot_sim_reservations set state = 'Booked', version = version + 10, updated_at = now() where ot_reservation_id = r.ot_reservation_id;
  perform app.opentable_sync('e0000000-0000-4000-8000-000000000001');
  r := pg_temp.r(r.id);
  perform pg_temp.ok(r.status = 'CANCELLED', 'sync left it CANCELLED');
  perform pg_temp.ok((select state from ot_sim_reservations where ot_reservation_id = r.ot_reservation_id) = 'Cancelled', 'and sent the cancel to OpenTable again');
  select ot_version into v from reservations where id = current_setting('t.m1')::uuid;
  perform pg_temp.as_('service_role', null, format('select public.opentable_ingest(%L, %L::jsonb)', 'e0000000-0000-4000-8000-000000000001',
    jsonb_build_array(jsonb_build_object('id', (select ot_reservation_id from reservations where id = current_setting('t.m1')::uuid), 'version', v + 50,
      'state', 'Mystery State', 'partySize', 2, 'dateTime', pg_temp.at(0, '20:00')))::text));
  perform pg_temp.ok((pg_temp.r(current_setting('t.m1')::uuid)).status = 'CONFIRMED', 'unknown OpenTable state keeps our status (not forced to CONFIRMED)');
  perform pg_temp.ok(app.ot_state_to_status('Canceled by restaurant') = 'CANCELLED' and app.ot_state_to_status('Partially Seated') = 'SEATED'
    and app.ot_state_to_status('Assumed Finished') = 'COMPLETED' and app.ot_state_to_status('No Show') = 'NO_SHOW' and app.ot_state_to_status('Pending') = 'REQUESTED',
    'OpenTable state spellings mapped');
end $$;

\echo '--- 13. staff state machine and permissions'
do $$
declare e text; u jsonb; mu uuid := 'a0000000-0000-4000-8000-0000000000c1'; op uuid := 'a0000000-0000-4000-8000-0000000000c2'; m1 text := current_setting('t.m1');
begin
  e := pg_temp.err_('authenticated', op, format('select public.op_update_reservation(%L, %L)', current_setting('t.direct'), '{"status":"SEATED"}'));
  perform pg_temp.ok(e ilike '%cancelled%', 'a cancelled booking cannot be seated');
  e := pg_temp.err_('authenticated', op, format('select public.op_update_reservation(%L, %L)', m1, '{"party_size":0}'));
  perform pg_temp.ok(e ilike '%between 1 and 50%', 'party size 0 refused');
  e := pg_temp.err_('authenticated', op, format('select public.op_update_reservation(%L, %L)', m1, '{"status":"COMPLETED"}'));
  perform pg_temp.ok(e ilike '%can''t be marked%', 'confirmed → visited without seating refused');
  u := pg_temp.as_('authenticated', op, format('select public.op_update_reservation(%L, %L)', m1, '{"status":"SEATED","table_label":"T5"}'));
  perform pg_temp.ok(u ->> 'status' = 'SEATED' and u ->> 'table_label' = 'T5', 'paid booking seated');
  u := pg_temp.as_('authenticated', op, format('select public.op_update_reservation(%L, %L)', m1, '{"status":"COMPLETED"}'));
  perform pg_temp.ok(u ->> 'status' = 'COMPLETED' and u ->> 'status_label' = 'Visited', 'then visited');
  e := pg_temp.err_('anon', null, format('select public.op_update_reservation(%L, %L)', m1, '{"status":"SEATED"}'));
  perform pg_temp.ok(e ilike '%permission denied%', 'anon cannot change reservations');
  e := pg_temp.err_('authenticated', mu, format('select public.op_update_reservation(%L, %L)', m1, '{"status":"SEATED"}'));
  perform pg_temp.ok(e ilike '%FORBIDDEN%', 'a member cannot change reservations');
  e := pg_temp.err_('authenticated', mu, format('select public.op_reservations(%L)', 'e0000000-0000-4000-8000-000000000001'));
  perform pg_temp.ok(e ilike '%FORBIDDEN%', 'a member cannot read the reservation book');
  e := pg_temp.err_('authenticated', mu, format('select public.get_reservation(%L)', current_setting('t.direct')));
  perform pg_temp.ok(e ilike '%not found%', 'a member cannot read a guest''s booking');
  perform pg_temp.ok(relforcerowsecurity, 'reservations has FORCE row level security') from pg_class where oid = 'public.reservations'::regclass;
end $$;

rollback;
\echo 'PCD RESERVATIONS: ALL CHECKS PASSED'
