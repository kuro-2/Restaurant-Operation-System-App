-- =============================================================================
-- PCD integration contracts (migration 20261222000400): OpenTable slot lock, event inquiries, guest ETA,
-- staff phone / walk-in bookings, store controls, dashboard, serving hours, late-night pickup slots,
-- voucher expiry and the cover-changed guard. Runs in a transaction and ROLLS BACK.
--   psql "$DATABASE_URL" -v ON_ERROR_STOP=1 -f supabase/tests/pcd_integration_test.sql
-- A clean run ends with "PCD INTEGRATION: ALL CHECKS PASSED".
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

create function pg_temp.d() returns date language sql stable as $$
  select ((now() at time zone 'America/Detroit') - interval '4 hours')::date + 3 $$;
create function pg_temp.at(p_days integer, p_clock text) returns timestamptz language sql stable as $$
  select ((pg_temp.d() + p_days) + p_clock::time) at time zone 'America/Detroit' $$;
create function pg_temp.ot(p_store uuid, p_patch jsonb) returns void language sql as $$
  update integration_connections set settings = settings || p_patch where store_id = p_store and provider = 'OPENTABLE' $$;
create function pg_temp.book(p_store text, p_party integer, p_at timestamptz, p_key text, p_token text default null, p_extra jsonb default '{}') returns text
language sql stable as $$
  select format('select public.book_reservation(%L::jsonb)', (jsonb_build_object('brand_id', 'b0000000-0000-4000-8000-000000000003',
    'store_id', p_store, 'party_size', p_party, 'start_at', p_at, 'idempotency_key', p_key) ||
    case when p_token is null then '{}'::jsonb else jsonb_build_object('guest_token', p_token) end || p_extra)::text) $$;
create function pg_temp.r(p_id uuid) returns reservations language sql stable as $$ select * from reservations where id = p_id $$;
create function pg_temp.cs(p_id uuid) returns payment_checkout_sessions language sql stable as $$
  select c.* from payment_checkout_sessions c join reservations r on r.checkout_session_id = c.id where r.id = p_id $$;
-- the Edge Function's verified payment (live checkout)
create function pg_temp.confirm(p_reservation uuid) returns jsonb language plpgsql as $$
declare cs payment_checkout_sessions := pg_temp.cs(p_reservation);
begin
  return pg_temp.as_('service_role', null, format('select public.checkout_confirm(%L, true, %L::jsonb)', cs.session_ref,
    jsonb_build_object('amount_cents', cs.amount_cents, 'payment_id', 'pay_' || substr(md5(cs.id::text), 1, 10))::text));
end $$;
create function pg_temp.last_call(p_action text, p_reservation uuid) returns jsonb language sql stable as $$
  select body from net.http_request_queue where body ->> 'action' = p_action and body ->> 'reservation_id' = p_reservation::text order by id desc limit 1 $$;
create function pg_temp.item(p_store uuid, p_name text) returns uuid language sql stable as $$
  select id from catalog_items where brand_id = 'b0000000-0000-4000-8000-000000000003' and name = p_name and is_active
     and app.item_at_store(store_ids, p_store) limit 1 $$;
create function pg_temp.bag(p_key text, p_token text, p_items jsonb, p_extra jsonb default '{}') returns text language sql stable as $$
  select format('select public.%s(%L::jsonb)', case when p_key is null then 'quote_cart' else 'place_order' end,
    (jsonb_build_object('brand_id', 'b0000000-0000-4000-8000-000000000003', 'store_id', 'e0000000-0000-4000-8000-000000000001',
      'fulfillment_mode', 'PICKUP', 'tip_percent', 0, 'items', p_items)
     || case when p_key is null then '{}'::jsonb else jsonb_build_object('idempotency_key', p_key) end
     || case when p_token is null then '{}'::jsonb else jsonb_build_object('guest_token', p_token) end || p_extra)::text) $$;

-- ---------------------------------------------------------------------------
-- people: a PCD member, Prime29 staff (manager / lead / kitchen), PCD HQ; Pip's manager comes from the seed
-- ---------------------------------------------------------------------------
insert into auth.users (instance_id, id, aud, role, email) values
  ('00000000-0000-0000-0000-000000000000', 'a4000000-0000-4000-8000-000000000001', 'authenticated', 'authenticated', 'ivy@pcd.test'),
  ('00000000-0000-0000-0000-000000000000', 'a4000000-0000-4000-8000-000000000002', 'authenticated', 'authenticated', 'gm29@pcd.test'),
  ('00000000-0000-0000-0000-000000000000', 'a4000000-0000-4000-8000-000000000003', 'authenticated', 'authenticated', 'lead29@pcd.test'),
  ('00000000-0000-0000-0000-000000000000', 'a4000000-0000-4000-8000-000000000004', 'authenticated', 'authenticated', 'line29@pcd.test'),
  ('00000000-0000-0000-0000-000000000000', 'a4000000-0000-4000-8000-000000000005', 'authenticated', 'authenticated', 'lead-sexy@pcd.test');
insert into customers (id, brand_id, auth_user_id, first_name, last_name, email, phone_10d) values
  ('64000000-0000-4000-8000-000000000001', 'b0000000-0000-4000-8000-000000000003', 'a4000000-0000-4000-8000-000000000001', 'Ivy', 'Member', 'ivy@pcd.test', '2485550141');
insert into operator_users (brand_id, auth_user_id, store_id, display_name, email, role) values
  ('b0000000-0000-4000-8000-000000000003', 'a4000000-0000-4000-8000-000000000002', 'e0000000-0000-4000-8000-000000000001', 'Gia Manager', 'gm29@pcd.test', 'STORE_MANAGER'),
  ('b0000000-0000-4000-8000-000000000003', 'a4000000-0000-4000-8000-000000000003', 'e0000000-0000-4000-8000-000000000001', 'Lu Lead', 'lead29@pcd.test', 'SHIFT_LEAD'),
  ('b0000000-0000-4000-8000-000000000003', 'a4000000-0000-4000-8000-000000000004', 'e0000000-0000-4000-8000-000000000001', 'Kip Line', 'line29@pcd.test', 'KITCHEN_STAFF'),
  ('b0000000-0000-4000-8000-000000000003', 'a4000000-0000-4000-8000-000000000005', 'e0000000-0000-4000-8000-000000000002', 'Sid Lead', 'lead-sexy@pcd.test', 'SHIFT_LEAD');

-- store A (Prime29): simulated OpenTable, the seeded service hours. Store B (Sexy Steak): live OpenTable + live Toast checkout
-- (SANDBOX; pg_net is a stub locally, so nothing leaves the machine).
update integration_connections set mode = 'SANDBOX', settings = settings || jsonb_build_object('deposit_cents_per_guest', 2500, 'refund_window_hours', 24)
 where store_id = 'e0000000-0000-4000-8000-000000000002' and provider = 'OPENTABLE';
insert into integration_connections (brand_id, store_id, provider, mode, status, sync_interval_minutes, settings)
values ('b0000000-0000-4000-8000-000000000003', 'e0000000-0000-4000-8000-000000000002', 'TOAST_CHECKOUT', 'SANDBOX', 'CONNECTED', 3, '{"session_minutes":15}');

do $d$
begin
  perform set_config('t.g', pg_temp.as_('anon', null, $$select public.create_guest_session('b0000000-0000-4000-8000-000000000003', 'Gil Guest', '(313) 555-0177', 'gil@pcd.test', null)$$) ->> 'token', false);
  perform set_config('t.g2', pg_temp.as_('anon', null, $$select public.create_guest_session('b0000000-0000-4000-8000-000000000003', 'Hal Hook', '(313) 555-0178', 'hal@pcd.test', null)$$) ->> 'token', false);
end $d$;

\echo '--- C2. OpenTable slot lock for covered live bookings'
do $$
declare a jsonb; b jsonb; r reservations; cs payment_checkout_sessions; call jsonb; e text; v_exp timestamptz := now() + interval '6 minutes';
begin
  a := pg_temp.as_('anon', null, format('select public.reservation_availability(%L, %L, 2)', 'e0000000-0000-4000-8000-000000000001', pg_temp.d()));
  perform pg_temp.ok((select bool_and(coalesce(x ->> 'token', '') like 'sim:%') from jsonb_array_elements(a -> 'slots') x), 'every simulated slot carries a token');

  b := pg_temp.as_('anon', null, pg_temp.book('e0000000-0000-4000-8000-000000000002', 2, pg_temp.at(0, '19:00'), 'c2-1', current_setting('t.g'),
    '{"slot_token":"OT-SLOT-ABC","expected_cover_cents":5000}'));
  r := pg_temp.r((b ->> 'id')::uuid);
  call := pg_temp.last_call('lock', r.id);
  perform pg_temp.ok(b ->> 'status' = 'PENDING_PAYMENT' and r.ot_slot_token = 'OT-SLOT-ABC' and r.ot_avail_token = 'OT-SLOT-ABC', 'live covered booking keeps the slot token');
  perform pg_temp.ok(call ->> 'slot_token' = 'OT-SLOT-ABC' and call ->> 'store_id' = r.store_id::text and call ->> 'brand_id' = r.brand_id::text,
    'and asks the opentable Edge Function to lock the slot {reservation_id, brand_id, store_id, slot_token}');
  perform pg_temp.ok(b ->> 'cover_label' = 'Table deposit' and b ->> 'refund_policy' like 'Cancel by %' and b -> 'eta' = 'null'::jsonb,
    'reservation_json: cover_label, refund_policy, eta');

  e := pg_temp.err_('anon', null, format('select public.opentable_lock_result(%L, true, %L, %L)', r.id, 'LOCK-1', v_exp));
  perform pg_temp.ok(e ilike '%permission denied%', 'anon cannot report lock results');
  e := pg_temp.err_('authenticated', 'a4000000-0000-4000-8000-000000000001', format('select public.opentable_lock_result(%L, true, %L, %L)', r.id, 'LOCK-1', v_exp));
  perform pg_temp.ok(e ilike '%permission denied%', 'a member cannot report lock results');
  b := pg_temp.as_('service_role', null, format('select public.opentable_lock_result(%L, true, %L, %L)', r.id, 'LOCK-1', v_exp));
  r := pg_temp.r(r.id);
  cs := pg_temp.cs(r.id);
  perform pg_temp.ok(r.ot_slot_token = 'LOCK-1' and r.ot_locked_at is not null and r.ot_lock_expires_at = v_exp, 'lock token stored in ot_slot_token');
  perform pg_temp.ok(cs.expires_at = v_exp and r.hold_expires_at = v_exp and (b ->> 'hold_expires_at')::timestamptz = v_exp,
    'checkout and hold capped to the 6-minute OpenTable lock');

  perform pg_temp.confirm(r.id);
  r := pg_temp.r(r.id);
  call := pg_temp.last_call('book', r.id);
  perform pg_temp.ok(r.status = 'REQUESTED' and r.deposit_status = 'PAID', 'paid → REQUESTED');
  perform pg_temp.ok(call ->> 'reservation_token' = 'LOCK-1' and call ->> 'slot_token' = 'OT-SLOT-ABC', 'book sends the lock token (and the slot token as fallback)');
  b := pg_temp.as_('service_role', null, format('select public.opentable_booking_result(%L, true, %L, %L, null)', r.id, 'OT-9001', 'C9001'));
  perform pg_temp.ok(b ->> 'status' = 'CONFIRMED' and b ->> 'confirmation' = 'C9001', 'OpenTable booked → CONFIRMED');
  b := pg_temp.as_('service_role', null, format('select public.opentable_booking_result(%L, false, null, null, %L)', r.id, 'late failure'));
  perform pg_temp.ok((pg_temp.r(r.id)).status = 'CONFIRMED', 'a late failure answer is ignored once CONFIRMED (only REQUESTED moves)');
  b := pg_temp.as_('service_role', null, format('select public.opentable_lock_result(%L, false, null, null, %L)', r.id, 'late'));
  perform pg_temp.ok((pg_temp.r(r.id)).status = 'CONFIRMED', 'a late lock answer is ignored once booked');

  -- the lock ran out before the guest paid: 'book' falls back to the slot token
  b := pg_temp.as_('anon', null, pg_temp.book('e0000000-0000-4000-8000-000000000002', 2, pg_temp.at(0, '20:00'), 'c2-2', current_setting('t.g'),
    '{"slot_token":"OT-SLOT-DEF"}'));
  perform pg_temp.as_('service_role', null, format('select public.opentable_lock_result(%L, true, %L, %L)', b ->> 'id', 'LOCK-2', now() + interval '10 minutes'));
  update reservations set ot_lock_expires_at = now() - interval '1 second' where id = (b ->> 'id')::uuid;
  perform pg_temp.confirm((b ->> 'id')::uuid);
  call := pg_temp.last_call('book', (b ->> 'id')::uuid);
  r := pg_temp.r((b ->> 'id')::uuid);
  perform pg_temp.ok(call ->> 'reservation_token' is null and call ->> 'slot_token' = 'OT-SLOT-DEF' and r.ot_slot_token = 'OT-SLOT-DEF' and r.ot_locked_at is null,
    'expired lock forgotten: book re-locks with the slot token');

  -- OpenTable could not hold the time: nothing was paid, the booking ends and the checkout closes
  b := pg_temp.as_('anon', null, pg_temp.book('e0000000-0000-4000-8000-000000000002', 2, pg_temp.at(0, '21:00'), 'c2-3', current_setting('t.g')));
  perform pg_temp.ok(pg_temp.last_call('lock', (b ->> 'id')::uuid) is not null and not (pg_temp.last_call('lock', (b ->> 'id')::uuid) ? 'slot_token'),
    'no slot token from the app: the lock call goes without one (the Edge looks the slot up)');
  b := pg_temp.as_('service_role', null, format('select public.opentable_lock_result(%L, false, null, null, %L)', b ->> 'id', 'OpenTable answered 409'));
  r := pg_temp.r((b ->> 'id')::uuid);
  perform pg_temp.ok(r.status = 'FAILED' and r.deposit_status = 'VOID' and (pg_temp.cs(r.id)).status = 'CANCELLED' and b ->> 'failure_reason' ilike '%taken%',
    'lock refused before payment → FAILED, checkout closed, nothing charged');
  perform pg_temp.ok((select count(*) from order_refunds_and_disputes where reservation_id = r.id) = 0, 'no refund needed');

  -- simulated bookings never call OpenTable
  b := pg_temp.as_('anon', null, pg_temp.book('e0000000-0000-4000-8000-000000000001', 2, pg_temp.at(0, '18:00'), 'c2-4', current_setting('t.g'),
    '{"slot_token":"sim:whatever"}'));
  perform pg_temp.ok(b ->> 'status' = 'CONFIRMED' and pg_temp.last_call('lock', (b ->> 'id')::uuid) is null and (pg_temp.r((b ->> 'id')::uuid)).ot_slot_token is null,
    'simulated: booked at once, no Edge call, token ignored');
end $$;

\echo '--- C9. the cover the guest saw must still be the cover'
do $$
declare b jsonb; e text;
begin
  perform pg_temp.ot('e0000000-0000-4000-8000-000000000001', '{"deposit_cents_per_guest": 2000}');
  e := pg_temp.err_('anon', null, pg_temp.book('e0000000-0000-4000-8000-000000000001', 2, pg_temp.at(0, '18:30'), 'c9-1', current_setting('t.g'),
    '{"expected_cover_cents":0}'));
  perform pg_temp.ok(e = 'The deposit for this time changed to $40. Please check and book again.', 'cover went up since the guest looked: refused (' || coalesce(e, '') || ')');
  perform pg_temp.ok(not exists (select 1 from reservations where idempotency_key = 'c9-1'), 'nothing booked');
  b := pg_temp.as_('anon', null, pg_temp.book('e0000000-0000-4000-8000-000000000001', 2, pg_temp.at(0, '18:30'), 'c9-2', current_setting('t.g'),
    '{"expected_cover_cents":4000}'));
  perform pg_temp.ok(b ->> 'status' = 'PENDING_PAYMENT' and b ->> 'cover_label' = 'Table deposit', 'matching expected cover books');
  perform pg_temp.ot('e0000000-0000-4000-8000-000000000001', '{"deposit_cents_per_guest": 0}');
  e := pg_temp.err_('anon', null, pg_temp.book('e0000000-0000-4000-8000-000000000001', 2, pg_temp.at(0, '19:30'), 'c9-3', current_setting('t.g'),
    '{"expected_cover_cents":4000}'));
  perform pg_temp.ok(e ilike '%changed to $0%', 'cover dropped: also asked to check again');
end $$;

\echo '--- C4. guest ETA ("on my way" / "running late")'
do $$
declare b jsonb; r reservations; e text; mu uuid := 'a4000000-0000-4000-8000-000000000001'; lead uuid := 'a4000000-0000-4000-8000-000000000003';
begin
  b := pg_temp.as_('authenticated', mu, pg_temp.book('e0000000-0000-4000-8000-000000000001', 2, pg_temp.at(0, '19:00'), 'c4-1'));
  perform set_config('t.c4', b ->> 'id', false);
  e := pg_temp.err_('authenticated', mu, format('select public.reservation_guest_eta(%L, null, 15)', b ->> 'id'));
  perform pg_temp.ok(e ilike '%from 3 hours before%', 'too early to say you are late (3 days ahead)');
  -- time passes: the table was 5 minutes ago
  update reservations set start_at = now() - interval '5 minutes' where id = (b ->> 'id')::uuid;
  e := pg_temp.err_('authenticated', mu, format('select public.reservation_guest_eta(%L, null, 91)', b ->> 'id'));
  perform pg_temp.ok(e ilike '%between 0 and 90%', 'more than 90 minutes refused');
  e := pg_temp.err_('authenticated', 'a4000000-0000-4000-8000-000000000002', format('select public.reservation_guest_eta(%L, null, 5)', b ->> 'id'));
  perform pg_temp.ok(e ilike '%not found%', 'someone else cannot post an ETA');
  e := pg_temp.err_('anon', null, format('select public.reservation_guest_eta(%L, %L, 5)', b ->> 'id', current_setting('t.g')));
  perform pg_temp.ok(e ilike '%not found%', 'another guest token cannot either');
  b := pg_temp.as_('authenticated', mu, format('select public.reservation_guest_eta(%L, null, 5)', b ->> 'id'));
  perform pg_temp.ok(b ->> 'status' = 'CONFIRMED' and (b -> 'eta' ->> 'minutes')::int = 5 and b -> 'eta' ->> 'note' = 'About 5 minutes away',
    '5 minutes: noted, still CONFIRMED');
  b := pg_temp.as_('authenticated', mu, format('select public.reservation_guest_eta(%L, null, 15)', b ->> 'id'));
  perform pg_temp.ok(b ->> 'status' = 'LATE' and b ->> 'status_label' = 'Running late' and (b -> 'eta' ->> 'at')::timestamptz > now() + interval '14 minutes',
    '15 minutes after the start → LATE with the expected arrival');
  b := pg_temp.as_('authenticated', mu, format('select public.reservation_guest_eta(%L, null, 0)', b ->> 'id'));
  perform pg_temp.ok(b ->> 'status' = 'LATE' and b -> 'eta' ->> 'note' = 'On my way', '"on my way" keeps it LATE');
  perform pg_temp.ok(pg_temp.as_('authenticated', lead, format('select public.op_reservations(%L, %L)', 'e0000000-0000-4000-8000-000000000001',
      ((now() at time zone 'America/Detroit') - interval '4 hours')::date)) -> 'reservations'
      @> jsonb_build_array(jsonb_build_object('id', b ->> 'id', 'eta', jsonb_build_object('minutes', 0, 'note', 'On my way'))), 'host stand sees the ETA');
  perform pg_temp.ok(exists (select 1 from outbox_events where aggregate_id = (b ->> 'id')::uuid and event_type = 'reservation.guest_eta'), 'staff notification queued');
  update reservations set start_at = now() - interval '61 minutes' where id = (b ->> 'id')::uuid;
  e := pg_temp.err_('authenticated', mu, format('select public.reservation_guest_eta(%L, null, 5)', b ->> 'id'));
  perform pg_temp.ok(e ilike '%has passed%', 'an hour after the start: call the restaurant');
end $$;

\echo '--- C5. staff phone and walk-in bookings'
do $$
declare b jsonb; b2 jsonb; e text; lead uuid := 'a4000000-0000-4000-8000-000000000003'; line uuid := 'a4000000-0000-4000-8000-000000000004';
  sql text;
begin
  perform pg_temp.ot('e0000000-0000-4000-8000-000000000001', '{"deposit_cents_per_guest": 2500}');
  sql := format('select public.op_create_reservation(%L, %L::jsonb)', 'e0000000-0000-4000-8000-000000000001',
    jsonb_build_object('name', 'Ivy Member', 'phone', '(248) 555-0141', 'party_size', 4, 'start_at', pg_temp.at(0, '18:15'), 'source', 'PHONE',
      'notes', 'Window please', 'idempotency_key', 'phone-1')::text);
  e := pg_temp.err_('authenticated', line, sql);
  perform pg_temp.ok(e ilike 'FORBIDDEN%', 'kitchen staff cannot take bookings');
  e := pg_temp.err_('anon', null, sql);
  perform pg_temp.ok(e ilike '%permission denied%', 'anon cannot take bookings');
  b := pg_temp.as_('authenticated', lead, sql);
  perform pg_temp.ok(b ->> 'status' = 'CONFIRMED' and b ->> 'source' = 'PHONE' and b ->> 'confirmation' is not null and b ->> 'table_label' is not null,
    'phone booking booked on (simulated) OpenTable');
  perform pg_temp.ok((b ->> 'deposit_cents')::int = 0 and b -> 'deposit' = 'null'::jsonb and b -> 'checkout' = 'null'::jsonb
    and (pg_temp.r((b ->> 'id')::uuid)).cover_kind = 'WAIVED_BY_STAFF' and (pg_temp.r((b ->> 'id')::uuid)).deposit_status = 'NONE'
    and b ->> 'cover_label' = 'Table deposit', 'the $100 cover is waived, never charged');
  perform pg_temp.ok((pg_temp.r((b ->> 'id')::uuid)).customer_id = '64000000-0000-4000-8000-000000000001', 'linked to the member by phone');
  b2 := pg_temp.as_('authenticated', lead, sql);
  perform pg_temp.ok((b2 ->> 'idempotent_replay')::boolean and b2 ->> 'id' = b ->> 'id', 'double tap replays');

  b := pg_temp.as_('authenticated', lead, format('select public.op_create_reservation(%L, %L::jsonb)', 'e0000000-0000-4000-8000-000000000001',
    jsonb_build_object('name', 'Walk In', 'party_size', 2, 'source', 'WALK_IN', 'table_label', 'Bar 3')::text));
  perform pg_temp.ok(b ->> 'status' = 'SEATED' and b ->> 'table_label' = 'Bar 3' and b ->> 'source' = 'WALK_IN', 'walk-in seated at once at Bar 3');
  perform pg_temp.ok((select state from ot_sim_reservations where ot_reservation_id = (pg_temp.r((b ->> 'id')::uuid)).ot_reservation_id) = 'Seated',
    'and seated on the (simulated) OpenTable floor');

  e := pg_temp.err_('authenticated', lead, format('select public.op_create_reservation(%L, %L::jsonb)', 'e0000000-0000-4000-8000-000000000001',
    jsonb_build_object('name', 'No Phone', 'party_size', 2, 'start_at', pg_temp.at(0, '18:00'), 'source', 'PHONE')::text));
  perform pg_temp.ok(e ilike '%phone number%', 'phone booking needs a phone number');
  e := pg_temp.err_('authenticated', lead, format('select public.op_create_reservation(%L, %L::jsonb)', 'e0000000-0000-4000-8000-000000000001',
    jsonb_build_object('name', 'Big', 'phone', '2485550100', 'party_size', 0, 'start_at', pg_temp.at(0, '18:00'))::text));
  perform pg_temp.ok(e ilike '%between 1 and 50%', 'party size checked');
  e := pg_temp.err_('authenticated', lead, format('select public.op_create_reservation(%L, %L::jsonb)', 'e0000000-0000-4000-8000-000000000001',
    jsonb_build_object('name', 'Past', 'phone', '2485550100', 'party_size', 2, 'start_at', now() - interval '2 hours')::text));
  perform pg_temp.ok(e ilike '%passed%', 'a phone booking in the past refused');
  e := pg_temp.err_('authenticated', 'a4000000-0000-4000-8000-000000000005', format('select public.op_create_reservation(%L, %L::jsonb)',
    'e0000000-0000-4000-8000-000000000001', jsonb_build_object('name', 'X', 'phone', '2485550100', 'party_size', 2, 'start_at', pg_temp.at(0, '18:00'))::text));
  perform pg_temp.ok(e ilike 'FORBIDDEN%', 'a lead of another restaurant cannot book here');
  perform pg_temp.ot('e0000000-0000-4000-8000-000000000001', '{"deposit_cents_per_guest": 0}');
end $$;

\echo '--- C3. private-event inquiries'
do $$
declare a jsonb; a2 jsonb; l jsonb; u jsonb; e text; i integer; lead uuid := 'a4000000-0000-4000-8000-000000000003';
  p jsonb := jsonb_build_object('brand_id', 'b0000000-0000-4000-8000-000000000003', 'occasion', 'Birthday', 'venue', 'Prime29 private room',
    'date', to_char(pg_temp.d() + 30, 'YYYY-MM-DD'), 'guests', '40', 'time_of_day', 'Evening', 'name', 'Pat Planner', 'email', 'Pat@Events.test',
    'phone', '(248) 555-0190', 'reach_by', 'Phone', 'notes', 'Surprise party', 'idempotency_key', 'inq-1');
begin
  a := pg_temp.as_('anon', null, format('select public.submit_event_inquiry(%L::jsonb)', p::text));
  perform pg_temp.ok(a ->> 'reference' ~ '^EV-\d{5}$' and a ->> 'id' is not null, 'anon sends an inquiry and gets a reference ' || coalesce(a ->> 'reference', '?'));
  a2 := pg_temp.as_('anon', null, format('select public.submit_event_inquiry(%L::jsonb)', p::text));
  perform pg_temp.ok(a2 ->> 'id' = a ->> 'id' and (a2 ->> 'idempotent_replay')::boolean, 'resend with the same key replays');
  perform pg_temp.ok((select guests = 40 and email = 'pat@events.test' and phone_10d = '2485550190' and reach_by = 'PHONE' and status = 'NEW'
                        from event_inquiries where id = (a ->> 'id')::uuid), 'stored: 40 guests, email lower-cased, phone normalised');
  perform pg_temp.ok(exists (select 1 from outbox_events where aggregate_id = (a ->> 'id')::uuid and event_type = 'event_inquiry.created'), 'staff notified');
  e := pg_temp.err_('anon', null, format('select public.submit_event_inquiry(%L::jsonb)', (p || '{"email":"nope","idempotency_key":"inq-x"}')::text));
  perform pg_temp.ok(e ilike '%valid email%', 'bad email refused');
  e := pg_temp.err_('anon', null, format('select public.submit_event_inquiry(%L::jsonb)', (p || '{"phone":"","reach_by":"Text","idempotency_key":"inq-x"}')::text));
  perform pg_temp.ok(e ilike '%phone number so we can text%', 'text me needs a phone');
  e := pg_temp.err_('anon', null, format('select public.submit_event_inquiry(%L::jsonb)', (p || '{"phone":"12","idempotency_key":"inq-x"}')::text));
  perform pg_temp.ok(e ilike '%valid 10-digit phone%', 'bad phone refused');
  e := pg_temp.err_('anon', null, format('select public.submit_event_inquiry(%L::jsonb)', (p || '{"date":"2001-01-01","idempotency_key":"inq-x"}')::text));
  perform pg_temp.ok(e ilike '%future%', 'past date refused');
  a2 := pg_temp.as_('anon', null, format('select public.submit_event_inquiry(%L::jsonb)', (p || '{"date":"","guests":"","reach_by":"","idempotency_key":"inq-2"}')::text));
  perform pg_temp.ok((select event_date is null and guests is null and reach_by = 'EMAIL' from event_inquiries where id = (a2 ->> 'id')::uuid),
    'date and guests may be left open');
  for i in 3..5 loop
    perform pg_temp.as_('anon', null, format('select public.submit_event_inquiry(%L::jsonb)', (p || jsonb_build_object('idempotency_key', 'inq-' || i))::text));
  end loop;
  e := pg_temp.err_('anon', null, format('select public.submit_event_inquiry(%L::jsonb)', (p || '{"idempotency_key":"inq-6"}')::text));
  perform pg_temp.ok(e ilike '%5 inquiries today%', 'sixth inquiry from one email in a day refused');
  a2 := pg_temp.as_('authenticated', 'a4000000-0000-4000-8000-000000000001', format('select public.submit_event_inquiry(%L::jsonb)',
    (p || '{"email":"ivy@pcd.test","idempotency_key":"inq-ivy","store_id":"e0000000-0000-4000-8000-000000000002"}')::text));
  perform pg_temp.ok((select customer_id = '64000000-0000-4000-8000-000000000001' and store_id = 'e0000000-0000-4000-8000-000000000002'
                        from event_inquiries where id = (a2 ->> 'id')::uuid), 'a signed-in member''s inquiry is linked to them and to Sexy Steak');

  l := pg_temp.as_('authenticated', lead, format('select public.op_event_inquiries(%L)', 'b0000000-0000-4000-8000-000000000003'));
  perform pg_temp.ok(jsonb_array_length(l -> 'inquiries') = 5 and (l -> 'counts' ->> 'NEW')::int = 5,
    'Prime29 lead sees the 5 brand-wide inquiries, not Sexy Steak''s');
  l := pg_temp.as_('authenticated', 'a4000000-0000-4000-8000-000000000005', format('select public.op_event_inquiries(%L, %L)',
    'b0000000-0000-4000-8000-000000000003', 'e0000000-0000-4000-8000-000000000002'));
  perform pg_temp.ok(l -> 'inquiries' @> jsonb_build_array(jsonb_build_object('id', a2 ->> 'id', 'is_member', true)), 'Sexy Steak lead sees theirs');
  e := pg_temp.err_('authenticated', 'a4000000-0000-4000-8000-000000000004', format('select public.op_event_inquiries(%L)', 'b0000000-0000-4000-8000-000000000003'));
  perform pg_temp.ok(e ilike 'FORBIDDEN%', 'kitchen staff cannot read inquiries');
  e := pg_temp.err_('authenticated', 'a0000000-0000-4000-8000-000000000001', format('select public.op_event_inquiries(%L)', 'b0000000-0000-4000-8000-000000000003'));
  perform pg_temp.ok(e ilike 'FORBIDDEN%', 'Pip''s HQ cannot read PCD inquiries');
  u := pg_temp.as_('authenticated', lead, format('select public.op_update_event_inquiry(%L, %L, %L)', a ->> 'id', 'CONTACTED', 'Called Pat, sending menus'));
  perform pg_temp.ok(u ->> 'status' = 'CONTACTED' and u ->> 'contacted_at' is not null and u -> 'staff_notes' -> 0 ->> 'note' = 'Called Pat, sending menus'
    and u -> 'staff_notes' -> 0 ->> 'by' = 'Lu Lead', 'lead moves it to CONTACTED with a note');
  u := pg_temp.as_('authenticated', lead, format('select public.op_update_event_inquiry(%L, %L)', a ->> 'id', 'BOOKED'));
  perform pg_temp.ok(u ->> 'status' = 'BOOKED' and u ->> 'closed_at' is not null and jsonb_array_length(u -> 'staff_notes') = 2, 'then BOOKED');
  e := pg_temp.err_('authenticated', lead, format('select public.op_update_event_inquiry(%L, %L)', a ->> 'id', 'MAYBE'));
  perform pg_temp.ok(e ilike '%unknown status%', 'unknown status refused');
  e := pg_temp.err_('authenticated', lead, format('select public.op_update_event_inquiry(%L, %L)', a2 ->> 'id', 'CLOSED'));
  perform pg_temp.ok(e ilike '%FORBIDDEN%' or e ilike '%not found%', 'Prime29 lead cannot change Sexy Steak''s inquiry');
  l := pg_temp.as_('authenticated', lead, format('select public.op_event_inquiries(%L, null, %L)', 'b0000000-0000-4000-8000-000000000003', 'BOOKED'));
  perform pg_temp.ok(jsonb_array_length(l -> 'inquiries') = 1, 'filter by status');
  perform pg_temp.ok(relforcerowsecurity, 'event_inquiries has FORCE row level security') from pg_class where oid = 'public.event_inquiries'::regclass;
  e := pg_temp.err_('anon', null, 'select count(*) from event_inquiries');
  perform pg_temp.ok(e ilike '%permission denied%', 'anon cannot read the table');
  perform set_config('request.jwt.claims', json_build_object('sub', 'a4000000-0000-4000-8000-000000000001', 'role', 'authenticated')::text, true);
  set local role authenticated;
  select count(*) into i from event_inquiries;
  reset role;
  perform pg_temp.ok(i = 0, 'a member reads no inquiries directly (RLS)');
end $$;

\echo '--- C6. rush controls readable by kitchen staff'
do $$
declare c jsonb; e text;
begin
  update stores set busy_extra_minutes = 15 where id = 'e0000000-0000-4000-8000-000000000001';
  c := pg_temp.as_('authenticated', 'a4000000-0000-4000-8000-000000000004', format('select public.op_store_controls(%L)', 'e0000000-0000-4000-8000-000000000001'));
  perform pg_temp.ok(c ?& array['is_open', 'snooze_until', 'busy_extra_minutes', 'max_orders_per_slot', 'max_points_per_slot', 'curbside_only', 'accepting', 'closes_next_day'],
    'op_store_controls returns the contract fields');
  perform pg_temp.ok((c ->> 'busy_extra_minutes')::int = 15 and (c ->> 'max_orders_per_slot')::int = 12 and (c ->> 'max_points_per_slot')::int = 60
    and not (c ->> 'can_change_controls')::boolean and not (c ->> 'can_change_capacity')::boolean, 'kitchen sees the values, read-only');
  e := pg_temp.err_('authenticated', 'a4000000-0000-4000-8000-000000000001', format('select public.op_store_controls(%L)', 'e0000000-0000-4000-8000-000000000001'));
  perform pg_temp.ok(e ilike 'FORBIDDEN%', 'a member cannot');
  e := pg_temp.err_('anon', null, format('select public.op_store_controls(%L)', 'e0000000-0000-4000-8000-000000000001'));
  perform pg_temp.ok(e ilike '%permission denied%', 'anon cannot');
  update stores set busy_extra_minutes = 0 where id = 'e0000000-0000-4000-8000-000000000001';
end $$;

\echo '--- C7. dashboard: business day, paid orders only, money for managers'
do $$
declare o jsonb; k jsonb; m jsonb; k0 jsonb; pi jsonb; items jsonb;
begin
  items := jsonb_build_array(jsonb_build_object('catalog_item_id', pg_temp.item('e0000000-0000-4000-8000-000000000001', 'Truffle Fries'), 'quantity', 2));
  k0 := pg_temp.as_('authenticated', 'a4000000-0000-4000-8000-000000000004', format('select public.op_dashboard(%L)', 'e0000000-0000-4000-8000-000000000001'));
  o := pg_temp.as_('anon', null, pg_temp.bag('c7-1', current_setting('t.g'), items));
  k := pg_temp.as_('authenticated', 'a4000000-0000-4000-8000-000000000004', format('select public.op_dashboard(%L)', 'e0000000-0000-4000-8000-000000000001'));
  perform pg_temp.ok(o ->> 'status' = 'PENDING_PAYMENT' and (k #>> '{today,orders}')::int = (k0 #>> '{today,orders}')::int
    and (k #>> '{counts,awaiting_payment}')::int = (k0 #>> '{counts,awaiting_payment}')::int + 1, 'an unpaid order is not counted as an order');
  perform pg_temp.as_('anon', null, format('select public.checkout_simulate(%L)', o #>> '{checkout,session_ref}'));
  k := pg_temp.as_('authenticated', 'a4000000-0000-4000-8000-000000000004', format('select public.op_dashboard(%L)', 'e0000000-0000-4000-8000-000000000001'));
  m := pg_temp.as_('authenticated', 'a4000000-0000-4000-8000-000000000002', format('select public.op_dashboard(%L)', 'e0000000-0000-4000-8000-000000000001'));
  perform pg_temp.ok((k #>> '{today,orders}')::int = (k0 #>> '{today,orders}')::int + 1, 'paid → counted');
  perform pg_temp.ok(k #> '{today,sales_cents}' = 'null'::jsonb and k #> '{today,avg_ticket_cents}' = 'null'::jsonb and not (k ->> 'sales_visible')::boolean,
    'kitchen staff see no money');
  perform pg_temp.ok((m #>> '{today,sales_cents}')::int >= (o ->> 'total_cents')::int and (m ->> 'sales_visible')::boolean, 'the manager sees sales');
  perform pg_temp.ok(m ->> 'business_date' = app.business_date(now(), 'America/Detroit')::text and m ->> 'business_day_starts' = '04:00', '4 AM business day');
  pi := pg_temp.as_('authenticated', 'a4000000-0000-4000-8000-000000000002', format('select public.op_payment_issues(%L)', 'e0000000-0000-4000-8000-000000000001'));
  perform pg_temp.ok((m ->> 'payment_issues_count')::int = jsonb_array_length(pi -> 'refunds_to_finish')
      + (select count(*) from jsonb_array_elements(pi -> 'late_payments') x where x ->> 'refund_id' is null)
      + (select count(*) from jsonb_array_elements(pi -> 'amount_mismatches') x where x ->> 'refund_id' is null),
    'payment_issues_count matches op_payment_issues (' || (m ->> 'payment_issues_count') || ')');
  perform pg_temp.ok((m ->> 'deposits_due')::int = (select count(*) from reservations where store_id = 'e0000000-0000-4000-8000-000000000001'
                       and status = 'PENDING_PAYMENT' and start_at > now()) and (m ->> 'deposits_due')::int >= 1, 'deposits_due counts held tables');
end $$;

\echo '--- C8. serving hours, scheduled orders while closed, pickup slots past midnight'
do $$
declare q jsonb; s jsonb; fries uuid := pg_temp.item('e0000000-0000-4000-8000-000000000001', 'Truffle Fries');
  cake uuid := pg_temp.item('e0000000-0000-4000-8000-000000000001', 'Chocolate Lava Cake');
  lt timestamp := now() at time zone 'America/Detroit'; v_from time; v_to time;
  days jsonb := '["MONDAY","TUESDAY","WEDNESDAY","THURSDAY","FRIDAY","SATURDAY","SUNDAY"]';
  items jsonb; store uuid := 'e0000000-0000-4000-8000-000000000001';
begin
  -- the lava cake is only served in a 2-hour window starting 3 hours from now
  v_from := (lt + interval '3 hours')::time; v_to := (lt + interval '5 hours')::time;
  insert into catalog_item_overlays (brand_id, store_id, catalog_item_id, availability_jsonb)
  values ('b0000000-0000-4000-8000-000000000003', store, cake, jsonb_build_array(jsonb_build_object('days', days,
          'timeRanges', jsonb_build_array(jsonb_build_object('start', to_char(v_from, 'HH24:MI'), 'end', to_char(v_to, 'HH24:MI'))))))
  on conflict (brand_id, store_id, catalog_item_id) do update set availability_jsonb = excluded.availability_jsonb;
  items := jsonb_build_array(jsonb_build_object('catalog_item_id', cake, 'quantity', 1), jsonb_build_object('catalog_item_id', fries, 'quantity', 1));
  q := pg_temp.as_('anon', null, pg_temp.bag(null, current_setting('t.g'), items));
  perform pg_temp.ok(not (q ->> 'ok')::boolean and q -> 'errors' ? ('Chocolate Lava Cake is served ' || replace(replace(to_char(v_from, 'FMHH12:MI AM'), ':00 ', ' ') ||
      '–' || replace(to_char(v_to, 'FMHH12:MI AM'), ':00 ', ' '), ':00 ', ' ') || '.'), 'ASAP: "Chocolate Lava Cake is served <hours>." (' || (q ->> 'errors') || ')');
  perform pg_temp.ok(pg_temp.err_('anon', null, pg_temp.bag('c8-1', current_setting('t.g'), items)) ilike '%Chocolate Lava Cake is served%', 'place_order refuses it too');
  q := pg_temp.as_('anon', null, pg_temp.bag(null, current_setting('t.g'), items, jsonb_build_object('scheduled_for', now() + interval '4 hours')));
  perform pg_temp.ok((q ->> 'ok')::boolean, 'scheduled inside its serving time: fine (' || (q ->> 'errors') || ')');

  -- the restaurant is closed now and opens in 2 hours (for 4 hours)
  update store_hours set opens_at = (lt + interval '2 hours')::time, closes_at = (lt + interval '6 hours')::time where store_id = store;
  items := jsonb_build_array(jsonb_build_object('catalog_item_id', fries, 'quantity', 1));
  q := pg_temp.as_('anon', null, pg_temp.bag(null, current_setting('t.g'), items));
  perform pg_temp.ok(not (q ->> 'ok')::boolean and q -> 'errors' ? 'Closed now.', 'ASAP while closed: refused');
  q := pg_temp.as_('anon', null, pg_temp.bag(null, current_setting('t.g'), items, jsonb_build_object('scheduled_for', now() + interval '3 hours')));
  perform pg_temp.ok((q ->> 'ok')::boolean, 'scheduled for when it is open: accepted while closed now (' || (q ->> 'errors') || ')');
  s := pg_temp.as_('anon', null, pg_temp.bag('c8-2', current_setting('t.g'), items, jsonb_build_object('scheduled_for', now() + interval '3 hours')));
  perform pg_temp.ok(s ->> 'status' = 'PENDING_PAYMENT' and (s ->> 'is_scheduled')::boolean is not false, 'and placed');
  q := pg_temp.as_('anon', null, pg_temp.bag(null, current_setting('t.g'), items, jsonb_build_object('scheduled_for', now() + interval '7 hours')));
  perform pg_temp.ok(not (q ->> 'ok')::boolean and q -> 'errors' ? 'Closed now.', 'scheduled after closing: refused');
  update store_hours set opens_at = '00:00', closes_at = '23:59' where store_id = store;
  q := pg_temp.as_('anon', null, pg_temp.bag(null, current_setting('t.g'), items, jsonb_build_object('scheduled_for',
        (((now() at time zone 'America/Detroit')::date + 1) + time '23:59:30') at time zone 'America/Detroit')));
  perform pg_temp.ok(not (q ->> 'ok')::boolean and q -> 'errors' ? 'The restaurant is closed at that time. Please pick another time.',
    'open now, but scheduled for a closed minute: refused');

  -- 8 PM → 2 AM every day: tomorrow's slots run past midnight
  update store_hours set opens_at = '20:00', closes_at = '02:00' where store_id = store;
  s := pg_temp.as_('anon', null, format('select public.get_pickup_slots(%L, 1)', store));
  perform pg_temp.ok(jsonb_array_length(s -> 'slots') = 25 and s -> 'slots' -> 0 ->> 'label' = '08:00 PM'
    and s -> 'slots' -> 24 ->> 'label' = '02:00 AM' and (s -> 'slots' -> 24 ->> 'next_day')::boolean and not (s -> 'slots' -> 0 ->> 'next_day')::boolean,
    'tomorrow: 8 PM to 2 AM the next morning (' || jsonb_array_length(s -> 'slots') || ' slots)');
  perform pg_temp.ok(app.store_open_at(store, ((s -> 'slots' -> 20 ->> 'starts_at')::timestamptz)), 'a 1 AM slot is inside the hours');
  update store_hours set opens_at = '00:00', closes_at = '23:59' where store_id = store;
  delete from catalog_item_overlays where store_id = store and catalog_item_id = cake;
end $$;

\echo '--- C9. vouchers carry their expiry'
do $$
declare v jsonb; rw uuid; e text;
begin
  select id into rw from loyalty_rewards where brand_id = 'b0000000-0000-4000-8000-000000000003' and name = 'Chef’s Table for Two';
  update loyalty_rewards set voucher_valid_days = 30 where id = rw;
  insert into loyalty_vouchers (brand_id, customer_id, reward_id, code, points_cost) values
    ('b0000000-0000-4000-8000-000000000003', '64000000-0000-4000-8000-000000000001', rw, 'TEST-0001', 1500);
  insert into loyalty_vouchers (brand_id, customer_id, reward_id, code, points_cost, issued_at, expires_at) values
    ('b0000000-0000-4000-8000-000000000003', '64000000-0000-4000-8000-000000000001', rw, 'TEST-0002', 1500, now() - interval '40 days', now() - interval '10 days');
  v := pg_temp.as_('authenticated', 'a4000000-0000-4000-8000-000000000001', format('select public.my_vouchers(%L)', 'b0000000-0000-4000-8000-000000000003'));
  perform pg_temp.ok((select (x ->> 'expires_at')::timestamptz between now() + interval '29 days' and now() + interval '31 days' and not (x ->> 'is_expired')::boolean
                        from jsonb_array_elements(v) x where x ->> 'code' = 'TEST-0001'), 'my_vouchers: expires_at 30 days out');
  perform pg_temp.ok((select (x ->> 'is_expired')::boolean from jsonb_array_elements(v) x where x ->> 'code' = 'TEST-0002'), 'old voucher shows expired');
  e := pg_temp.err_('authenticated', 'a4000000-0000-4000-8000-000000000003', format('select public.op_use_voucher(%L, %L)', 'b0000000-0000-4000-8000-000000000003', 'test-0002'));
  perform pg_temp.ok(e ilike '%expired%', 'staff cannot use an expired voucher');
  v := pg_temp.as_('authenticated', 'a4000000-0000-4000-8000-000000000003', format('select public.op_use_voucher(%L, %L)', 'b0000000-0000-4000-8000-000000000003', 'test-0001'));
  perform pg_temp.ok(v ->> 'reward' = 'Chef’s Table for Two', 'a valid one is used');
end $$;

\echo '--- simulator failure hook'
do $$
declare b jsonb;
begin
  perform pg_temp.ot('e0000000-0000-4000-8000-000000000001', '{"sim_fail_next_book": true}');
  b := pg_temp.as_('anon', null, pg_temp.book('e0000000-0000-4000-8000-000000000001', 2, pg_temp.at(1, '18:00'), 'hook-1', current_setting('t.g2')));
  perform pg_temp.ok(b ->> 'status' = 'FAILED' and b ->> 'failure_reason' ilike '%OpenTable%', 'sim_fail_next_book: the next booking fails');
  perform pg_temp.ok(not ((select settings from integration_connections where store_id = 'e0000000-0000-4000-8000-000000000001' and provider = 'OPENTABLE') ? 'sim_fail_next_book'),
    'and the hook switches itself off');
  b := pg_temp.as_('anon', null, pg_temp.book('e0000000-0000-4000-8000-000000000001', 2, pg_temp.at(1, '18:00'), 'hook-2', current_setting('t.g2')));
  perform pg_temp.ok(b ->> 'status' = 'CONFIRMED', 'the one after books normally');
end $$;

\echo '--- owner checks are NULL-safe (a member''s booking / order is not readable by id alone)'
do $$
declare b jsonb; o jsonb; e text; mu uuid := 'a4000000-0000-4000-8000-000000000001';
begin
  b := pg_temp.as_('authenticated', mu, pg_temp.book('e0000000-0000-4000-8000-000000000001', 2, pg_temp.at(2, '18:00'), 'own-1'));
  e := pg_temp.err_('anon', null, format('select public.get_reservation(%L)', b ->> 'id'));
  perform pg_temp.ok(e ilike '%not found%', 'anon without a token cannot read a member''s booking');
  e := pg_temp.err_('anon', null, format('select public.get_reservation(%L, %L)', b ->> 'id', current_setting('t.g')));
  perform pg_temp.ok(e ilike '%not found%', 'nor with someone else''s guest token');
  e := pg_temp.err_('authenticated', 'a0000000-0000-4000-8000-000000000010', format('select public.cancel_reservation(%L)', b ->> 'id'));
  perform pg_temp.ok(e ilike '%not found%', 'a signed-in user of another brand cannot cancel it');
  e := pg_temp.err_('anon', null, format('select public.cancel_reservation(%L)', b ->> 'id'));
  perform pg_temp.ok(e ilike '%not found%' and (pg_temp.r((b ->> 'id')::uuid)).status = 'CONFIRMED', 'anon cannot cancel it');
  perform pg_temp.ok(pg_temp.as_('authenticated', mu, format('select public.get_reservation(%L)', b ->> 'id')) ->> 'id' = b ->> 'id', 'the member still can');
  o := pg_temp.as_('authenticated', mu, pg_temp.bag('own-o1', null, jsonb_build_array(jsonb_build_object('catalog_item_id',
         pg_temp.item('e0000000-0000-4000-8000-000000000001', 'Truffle Fries'), 'quantity', 1))));
  e := pg_temp.err_('anon', null, format('select public.get_order(%L)', o ->> 'id'));
  perform pg_temp.ok(e ilike '%not found%', 'anon cannot read a member''s order by id');
  e := pg_temp.err_('authenticated', 'a0000000-0000-4000-8000-000000000010', format('select public.get_order(%L)', o ->> 'id'));
  perform pg_temp.ok(e ilike '%not found%', 'nor a user without a PCD profile');
  perform pg_temp.ok(pg_temp.as_('authenticated', mu, format('select public.get_order(%L)', o ->> 'id')) ->> 'id' = o ->> 'id', 'the member reads their own order');
  perform pg_temp.ok(pg_temp.as_('authenticated', mu, format('select public.get_order(%L)', o ->> 'id')) ->> 'payment_state' = 'AWAITING_PAYMENT',
    'get_order carries payment_state');
end $$;

\echo 'PCD INTEGRATION: ALL CHECKS PASSED'
rollback;
