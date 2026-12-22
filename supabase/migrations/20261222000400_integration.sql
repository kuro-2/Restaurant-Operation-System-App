-- =============================================================================
-- Integration pass: the contracts the apps, the Edge Functions and the restaurant app code against.
--
--  C2  OpenTable slot lock for covered bookings in SANDBOX / PRODUCTION
--        book_reservation (cover > 0, live) asks the opentable Edge Function to 'lock' the slot
--        {reservation_id, brand_id, store_id, slot_token}; the Edge reports with
--        public.opentable_lock_result(...) (service role) which keeps the lock token in
--        reservations.ot_slot_token and caps the checkout (and the hold) to the lock's expiry.
--        'book' then sends that token (reservation_token) while the lock is valid, else the slot token.
--        Availability slots carry 'token'; book_reservation accepts payload.slot_token.
--        opentable_booking_result only moves a REQUESTED booking (a staff walk-in already SEATED just gets
--        its OpenTable id attached).
--  C3  Private-event inquiries: event_inquiries + submit_event_inquiry / op_event_inquiries / op_update_event_inquiry.
--  C4  reservation_guest_eta: "running late / on my way" from the guest; reservation_json.eta.
--  C5  op_create_reservation: staff phone / walk-in bookings, never charged a cover.
--  C6  op_store_controls: the rush controls + slot capacity for kitchen staff and up (read only).
--  C7  op_dashboard: 4 AM business day, only paid / accepted orders, money for managers only,
--      payment_issues_count and deposits_due.
--  C8  quote / place_order: items outside their serving hours are refused; a scheduled order for a time the
--      restaurant is open is accepted while it is closed now; pickup slots follow hours past midnight.
--  C9  my_vouchers.expires_at; book_reservation refuses a booking whose cover changed since the guest saw it
--      (payload.expected_cover_cents); reservation_json.cover_label / refund_policy.
--  SIMULATED OpenTable failure hook: OPENTABLE setting "sim_fail_next_book": true makes the next simulated
--  booking fail once (it is switched off again), so the "paid but OpenTable failed" refund path can be tried.
-- =============================================================================

-- ---------------------------------------------------------------------------
-- 1. columns
-- ---------------------------------------------------------------------------
alter table reservations add column if not exists ot_slot_token text;          -- token sent to OpenTable 'book' (lock token once locked)
alter table reservations add column if not exists ot_avail_token text;         -- the availability slot token the guest picked
alter table reservations add column if not exists ot_locked_at timestamptz;    -- set by opentable_lock_result
alter table reservations add column if not exists ot_lock_expires_at timestamptz;
alter table reservations add column if not exists eta_minutes integer;
alter table reservations add column if not exists eta_at timestamptz;
alter table reservations add column if not exists guest_note text;
alter table reservations drop constraint if exists reservations_eta_minutes_check;
alter table reservations add constraint reservations_eta_minutes_check check (eta_minutes is null or eta_minutes between 0 and 90);
comment on column reservations.ot_slot_token is 'OpenTable token for the booking call: the slot token from availability, replaced by the lock''s reservation token by opentable_lock_result';

alter table privacy_erasure_and_audit_logs drop constraint if exists privacy_erasure_and_audit_logs_event_domain_check;
alter table privacy_erasure_and_audit_logs add constraint privacy_erasure_and_audit_logs_event_domain_check check (event_domain in (
  'GDPR_CCPA_ERASURE', 'OPERATOR_STOCK_86', 'OPERATOR_REFUND', 'PROMO_APPROVAL', 'LOYALTY_ADJUST', 'THEME_PUBLISH', 'FRAUD_BLOCK',
  'POS_FALLBACK_RETRY', 'MENU_CHANGE', 'TEAM_CHANGE', 'APP_CONFIG_SAVED', 'INTEGRATION_CHANGE', 'RESERVATION_CHANGE', 'PAYMENT_EVENT',
  'EVENT_INQUIRY'));

alter table loyalty_vouchers add column if not exists expires_at timestamptz;   -- null = does not expire
alter table loyalty_rewards add column if not exists voucher_valid_days integer;
alter table loyalty_rewards drop constraint if exists loyalty_rewards_voucher_valid_days_check;
alter table loyalty_rewards add constraint loyalty_rewards_voucher_valid_days_check check (voucher_valid_days is null or voucher_valid_days between 1 and 3650);

create or replace function app.voucher_expiry_trg() returns trigger
language plpgsql security definer set search_path = public, app as $$
begin
  if new.expires_at is null then
    select new.issued_at + make_interval(days => r.voucher_valid_days) into new.expires_at
      from loyalty_rewards r where r.id = new.reward_id and r.voucher_valid_days is not null;
  end if;
  return new;
end $$;
drop trigger if exists loyalty_vouchers_expiry on loyalty_vouchers;
create trigger loyalty_vouchers_expiry before insert on loyalty_vouchers for each row execute function app.voucher_expiry_trg();

-- ---------------------------------------------------------------------------
-- 2. the reservation as the apps see it (C4 eta, C9 cover_label / refund_policy)
-- ---------------------------------------------------------------------------
create or replace function app.reservation_json(r reservations) returns jsonb
language sql stable security definer set search_path = public, app as $$
  select jsonb_build_object('id', r.id, 'store_id', r.store_id, 'store_name', s.name, 'status', r.status, 'source', r.source,
    'status_label', app.rsv_status_label(r.status),
    'is_upcoming', r.status in ('PENDING_PAYMENT', 'REQUESTED', 'CONFIRMED', 'ARRIVED', 'LATE', 'SEATED')
                   and r.start_at + make_interval(mins => r.duration_minutes) > now(),
    'can_cancel', r.status in ('PENDING_PAYMENT', 'REQUESTED', 'CONFIRMED', 'LATE') and r.start_at > now(),
    'party_size', r.party_size, 'start_at', r.start_at, 'local_time', to_char(r.start_at at time zone s.timezone, 'Dy, Mon FMDD · FMHH12:MI AM'),
    'local_date', to_char(r.start_at at time zone s.timezone, 'YYYY-MM-DD'), 'local_clock', to_char(r.start_at at time zone s.timezone, 'HH24:MI'),
    'duration_minutes', r.duration_minutes, 'first_name', r.first_name, 'last_name', r.last_name, 'email', r.email, 'phone', r.phone_10d,
    'occasion', r.occasion, 'seating_preference', r.seating_preference, 'special_request', r.special_request, 'dietary', r.dietary,
    'table_label', r.table_label, 'deposit_cents', r.deposit_cents, 'confirmation', r.ot_confirmation_number,
    'failure_reason', r.failure_reason, 'cancel_reason', r.cancel_reason, 'updated_at', r.updated_at,
    'event_id', r.event_id, 'hold_expires_at', r.hold_expires_at,
    'deposit', case when r.deposit_cents > 0 then jsonb_build_object('amount_cents', r.deposit_cents,
        'status', case when r.deposit_status in ('REFUND_PENDING', 'REFUNDED') then
                         case when f.psp_refund_status in ('SUCCEEDED', 'NOT_APPLICABLE') then 'REFUNDED' else 'REFUND_PENDING' end
                       else r.deposit_status end,
        'label', r.cover_label, 'kind', r.cover_kind, 'refundable', r.deposit_refundable, 'refundable_until', r.deposit_refundable_until,
        'policy', app.rsv_policy_text(r.deposit_cents, r.deposit_refundable, r.deposit_refundable_until, r.deposit_refund_window_hours, s.timezone),
        'refund', case when f.id is not null then jsonb_build_object('id', f.id, 'status', f.psp_refund_status, 'amount_cents', f.refund_amount_cents,
                    'reason', f.reason_code, 'method', f.refund_method, 'created_at', f.created_at) end) end,
    'checkout', (select app.checkout_json(cs) from payment_checkout_sessions cs where cs.id = r.checkout_session_id))
    || jsonb_build_object(
    'cover_label', case when r.deposit_cents > 0 or r.cover_kind = 'WAIVED_BY_STAFF' then r.cover_label end,
    'refund_policy', app.rsv_policy_text(r.deposit_cents, r.deposit_refundable, r.deposit_refundable_until, r.deposit_refund_window_hours, s.timezone),
    'eta', case when r.eta_minutes is not null then jsonb_build_object('minutes', r.eta_minutes, 'at', r.eta_at, 'note', r.guest_note) end)
  from stores s
  left join lateral (select * from order_refunds_and_disputes x where x.reservation_id = r.id order by x.created_at desc limit 1) f on true
 where s.id = r.store_id;
$$;

-- ---------------------------------------------------------------------------
-- 3. availability: every slot carries a token (live slots get OpenTable's from the Edge Function)
-- ---------------------------------------------------------------------------
create or replace function public.reservation_availability(p_store_id uuid, p_date date, p_party_size integer) returns jsonb
language plpgsql stable security definer set search_path = public, app as $$
declare s stores; c integration_connections; st jsonb; maxp integer; ahead integer; slots jsonb; x jsonb; out jsonb := '[]'::jsonb; cv jsonb;
  today date;
begin
  select * into s from stores where id = p_store_id;
  if not found then raise exception 'Unknown location.'; end if;
  c := app.connection(s.brand_id, s.id, 'OPENTABLE');
  st := coalesce(c.settings, '{}'::jsonb);
  maxp := app.rsv_int(st, 'max_party', 10);
  ahead := app.rsv_int(st, 'days_ahead', 60);
  today := ((now() at time zone s.timezone) - interval '4 hours')::date;   -- before 4 AM it is still last night
  if c.id is null or c.mode = 'OFF' then
    return jsonb_build_object('mode', 'OFF', 'slots', '[]'::jsonb, 'phone', s.phone,
      'message', coalesce(st ->> 'off_message', 'Online reservations are not open for this restaurant. Please call us.'));
  end if;
  if p_party_size is null or p_party_size < 1 or p_party_size > maxp then
    return jsonb_build_object('mode', c.mode, 'slots', '[]'::jsonb, 'max_party', maxp,
      'message', 'For parties over ' || maxp || ' please send an event inquiry.');
  end if;
  if p_date is null or p_date < today or p_date > today + ahead then
    return jsonb_build_object('mode', c.mode, 'slots', '[]'::jsonb, 'message', 'Pick a date within the next ' || ahead || ' days.');
  end if;
  if c.mode <> 'SIMULATED' then
    return jsonb_build_object('mode', c.mode, 'use_function', true, 'max_party', maxp, 'date', p_date, 'party_size', p_party_size,
      'deposit_cents_per_guest', case when p_party_size >= app.rsv_int(st, 'deposit_min_party', 1) then app.rsv_int(st, 'deposit_cents_per_guest', 0) else 0 end,
      'has_cover_rules', jsonb_typeof(st -> 'cover_rules') = 'array' and jsonb_array_length(st -> 'cover_rules') > 0,
      'cover_rpc', 'reservation_cover', 'refund_window_hours', app.rsv_int(st, 'refund_window_hours', 24),
      'events', app.rsv_events_on(st, p_date));
  end if;
  slots := app.ot_sim_availability(s.id, p_date, p_party_size, st);
  for x in select value from jsonb_array_elements(slots) loop
    cv := app.reservation_cover(s.brand_id, s.id, p_party_size, (x ->> 'start_at')::timestamptz, null);
    -- the simulator's slot token (opaque to the app, which sends it back as slot_token)
    out := out || (x || jsonb_build_object('cover', cv - 'event_id' - 'party_size',
                                           'token', 'sim:' || extract(epoch from (x ->> 'start_at')::timestamptz)::bigint || ':' || p_party_size));
  end loop;
  return jsonb_build_object('mode', c.mode, 'date', p_date, 'party_size', p_party_size, 'slots', out,
    'deposit_cents_per_guest', case when p_party_size >= app.rsv_int(st, 'deposit_min_party', 1) then app.rsv_int(st, 'deposit_cents_per_guest', 0) else 0 end,
    'max_party', maxp, 'duration_minutes', app.turn_minutes(st, p_party_size),
    'refund_window_hours', app.rsv_int(st, 'refund_window_hours', 24), 'cover_rpc', 'reservation_cover',
    'events', app.rsv_events_on(st, p_date));
end $$;

-- ---------------------------------------------------------------------------
-- 4. OpenTable WRITE: the booking call carries the lock / slot token; simulator failure hook
-- ---------------------------------------------------------------------------
create or replace function app.ot_commit(p_reservation uuid) returns reservations
language plpgsql volatile security definer set search_path = public, app as $$
declare r reservations; c integration_connections; l ot_sim_slot_locks; ot ot_sim_reservations; req bigint; tbl uuid;
begin
  select * into r from reservations where id = p_reservation;
  perform app.rsv_lock_store(r.store_id);
  select * into r from reservations where id = p_reservation for update;
  if r.status not in ('PENDING_PAYMENT', 'REQUESTED') then return r; end if;
  c := app.connection(r.brand_id, r.store_id, 'OPENTABLE');
  if c.id is null or c.mode = 'OFF' then
    return app.reservation_mark_failed(r.id, 'Online reservations are closed for this restaurant. Please call us.');
  end if;
  if c.mode = 'SIMULATED' then
    if coalesce(c.settings ->> 'sim_fail_next_book', 'false') = 'true' then
      -- test hook: the simulated OpenTable refuses this one booking (switched off again at once)
      update integration_connections set settings = settings - 'sim_fail_next_book' where id = c.id;
      perform app.log_run(r.brand_id, r.store_id, 'OPENTABLE', 'BOOK', false, c.mode, 'Simulated OpenTable refused the booking (sim_fail_next_book).',
        jsonb_build_object('reservation_id', r.id));
      return app.reservation_mark_failed(r.id, 'We couldn''t book that time on OpenTable. Please pick another time.');
    end if;
    select * into l from ot_sim_slot_locks where id = r.ot_slot_lock_id;
    tbl := case when l.id is not null and not l.used and l.expires_at > now() then l.table_id
                else app.ot_sim_free_table(r.store_id, r.start_at, r.start_at + make_interval(mins => r.duration_minutes), r.party_size) end;
    if tbl is not null and exists (select 1 from ot_sim_reservations x where x.table_id = tbl and x.state in ('Pending', 'Booked', 'Arrived', 'Seated')
                                      and tstzrange(x.start_at, x.end_at) && tstzrange(r.start_at, r.start_at + make_interval(mins => r.duration_minutes))) then
      tbl := app.ot_sim_free_table(r.store_id, r.start_at, r.start_at + make_interval(mins => r.duration_minutes), r.party_size);
    end if;
    if tbl is null then
      perform app.log_run(r.brand_id, r.store_id, 'OPENTABLE', 'BOOK', false, c.mode, 'Slot no longer available.', jsonb_build_object('reservation_id', r.id));
      return app.reservation_mark_failed(r.id, 'That time was taken while you were booking. Please pick another.');
    end if;
    insert into ot_sim_reservations (store_id, table_id, party_size, start_at, end_at, state, guest, notes, origin)
    values (r.store_id, tbl, r.party_size, r.start_at, r.start_at + make_interval(mins => r.duration_minutes), 'Booked',
      jsonb_build_object('firstName', r.first_name, 'lastName', r.last_name, 'email', r.email, 'phone', r.phone_10d),
      nullif(concat_ws(' · ', r.occasion, r.seating_preference, r.special_request, r.dietary), ''), 'App')
    returning * into ot;
    update ot_sim_slot_locks set used = true where id = l.id;
    update reservations set status = 'CONFIRMED', ot_reservation_id = ot.ot_reservation_id, ot_confirmation_number = ot.confirmation_number,
      ot_version = ot.version, table_label = (select label from ot_sim_tables where id = ot.table_id), synced_at = now(), failure_reason = null,
      hold_expires_at = null
     where id = r.id returning * into r;
    perform app.log_run(r.brand_id, r.store_id, 'OPENTABLE', 'BOOK', true, c.mode,
      format('Booked party of %s (confirmation %s).', r.party_size, r.ot_confirmation_number),
      jsonb_build_object('reservation_id', r.id, 'ot_reservation_id', ot.ot_reservation_id));
    return r;
  end if;
  -- live: a lock that ran out is forgotten (its token is useless); the slot token from availability is sent instead
  if r.ot_locked_at is not null and r.ot_lock_expires_at is not null and r.ot_lock_expires_at <= now() then
    update reservations set ot_slot_token = ot_avail_token, ot_locked_at = null, ot_lock_expires_at = null where id = r.id returning * into r;
  end if;
  update reservations set status = case when r.status = 'PENDING_PAYMENT' then 'REQUESTED' else r.status end, hold_expires_at = null
   where id = r.id returning * into r;
  req := app.call_function('opentable', jsonb_strip_nulls(jsonb_build_object('action', 'book', 'reservation_id', r.id, 'brand_id', r.brand_id,
    'store_id', r.store_id,
    'reservation_token', case when r.ot_locked_at is not null then r.ot_slot_token end,
    'slot_token', coalesce(r.ot_avail_token, case when r.ot_locked_at is null then r.ot_slot_token end))));
  if req is null then
    perform app.log_run(r.brand_id, r.store_id, 'OPENTABLE', 'BOOK', false, c.mode, 'Edge Functions are not set up yet.');
    return app.reservation_mark_failed(r.id, 'Reservations are not connected yet. Please call the restaurant.');
  end if;
  return r;
end $$;

-- ---------------------------------------------------------------------------
-- 5. book_reservation: slot token, cover-changed guard, live slot lock while the deposit is paid
-- ---------------------------------------------------------------------------
-- Public: book a table. Signed-in members, or guests with a guest token.
--   p: {brand_id, store_id, party_size, start_at, idempotency_key, guest_token?, event_id?, first_name?, last_name?, email?, phone?,
--       occasion?, seating_preference?, special_request?, dietary?, slot_token?, expected_cover_cents?}
--   cover > 0 → PENDING_PAYMENT + checkout (pay on Toast, then OpenTable); cover = 0 → OpenTable now.
--   slot_token: the 'token' of the availability slot (live: OpenTable's slot token, used to lock and book).
--   expected_cover_cents: the cover the guest was shown; a different price now is refused (never charge a surprise).
--   Live (SANDBOX / PRODUCTION) with a cover: the opentable Edge Function is asked to lock the slot while the
--   guest pays; it answers through opentable_lock_result.
create or replace function public.book_reservation(p jsonb) returns jsonb
language plpgsql volatile security definer set search_path = public, app as $$
declare v_brand uuid := (p ->> 'brand_id')::uuid; s stores; c integration_connections; st jsonb; v_customer uuid; g guest_sessions; cu customers;
  r reservations; v_start timestamptz := (p ->> 'start_at')::timestamptz; v_party integer := (p ->> 'party_size')::int; dur integer;
  tbl uuid; lk ot_sim_slot_locks; dep integer; cs payment_checkout_sessions; v_key text := nullif(btrim(p ->> 'idempotency_key'), '');
  cv jsonb; err text; v_event text := nullif(btrim(coalesce(p ->> 'event_id', '')), '');
  v_token text := left(nullif(btrim(coalesce(p ->> 'slot_token', '')), ''), 2000); req bigint;
begin
  select * into s from stores where id = (p ->> 'store_id')::uuid and brand_id = v_brand;
  if not found then raise exception 'Pick a restaurant.'; end if;
  if v_key is not null then
    perform pg_advisory_xact_lock(hashtextextended('pcd-rsv:' || v_brand::text || ':' || v_key, 0));   -- double tap waits, then replays
    select * into r from reservations where brand_id = v_brand and idempotency_key = v_key for update;
    if found then
      if r.status in ('CANCELLED', 'FAILED') and r.deposit_status not in ('PAID', 'REFUND_PENDING') then
        -- that attempt is over (deposit not paid, or it failed): free the key and book afresh
        update reservations set idempotency_key = left(v_key, 200) || ':retired:' || r.id where id = r.id;
      else
        return app.reservation_json(r) || jsonb_build_object('idempotent_replay', true);
      end if;
    end if;
  end if;
  c := app.connection(v_brand, s.id, 'OPENTABLE');
  if c.id is null or c.mode = 'OFF' then raise exception 'Online reservations are not open for this restaurant. Please call us.'; end if;
  st := coalesce(c.settings, '{}'::jsonb);
  if v_party is null or v_party < 1 or v_party > app.rsv_int(st, 'max_party', 10) then
    raise exception 'Online bookings are for 1 to % guests.', app.rsv_int(st, 'max_party', 10);
  end if;
  if v_start is null or v_start < now() + make_interval(mins => app.rsv_int(st, 'lead_minutes', 60)) then
    raise exception 'Please pick a later time.';
  end if;
  err := app.rsv_slot_error(s.id, st, v_start, c.mode = 'SIMULATED');
  if err is not null then raise exception '%', err; end if;
  v_customer := app.current_customer_id(v_brand);
  if v_customer is null then
    g := app.guest_from_token(v_brand, p ->> 'guest_token');
    if g.id is null then raise exception 'Sign in or continue as a guest first.'; end if;
  else
    select * into cu from customers where id = v_customer;
  end if;
  if (select count(*) from reservations where brand_id = v_brand and start_at > now() and status in ('REQUESTED', 'CONFIRMED', 'PENDING_PAYMENT')
        and ((v_customer is not null and customer_id = v_customer) or (g.id is not null and guest_session_id = g.id))) >= 5 then
    raise exception 'You already have 5 upcoming reservations.';
  end if;

  cv := app.reservation_cover(v_brand, s.id, v_party, v_start, v_event);
  dep := (cv ->> 'amount_cents')::int;
  if p ? 'expected_cover_cents' and jsonb_typeof(p -> 'expected_cover_cents') <> 'null' then
    if coalesce(p ->> 'expected_cover_cents', '') !~ '^\s*\d{1,9}\s*$' or (p ->> 'expected_cover_cents')::int <> dep then
      raise exception 'The deposit for this time changed to %. Please check and book again.', app.rsv_money(dep);
    end if;
  end if;
  if dep > 0 and app.checkout_required(v_brand, s.id) is null then
    raise exception 'This booking needs a deposit, but payments are not set up yet. Please call us.';
  end if;
  dur := app.turn_minutes(st, v_party);

  perform app.rsv_lock_store(s.id);
  if c.mode = 'SIMULATED' then
    tbl := app.ot_sim_free_table(s.id, v_start, v_start + make_interval(mins => dur), v_party);
    if tbl is null then raise exception 'That time was just taken. Please pick another.'; end if;
    insert into ot_sim_slot_locks (store_id, table_id, party_size, start_at, end_at, expires_at)
    values (s.id, tbl, v_party, v_start, v_start + make_interval(mins => dur), now() + interval '15 minutes') returning * into lk;
  end if;

  insert into reservations (brand_id, store_id, customer_id, guest_session_id, first_name, last_name, email, phone_10d, party_size, start_at,
    duration_minutes, status, source, occasion, seating_preference, special_request, dietary, deposit_cents, ot_slot_lock_id, idempotency_key,
    deposit_status, cover_kind, cover_label, event_id, deposit_refundable, deposit_refund_window_hours, deposit_refundable_until,
    ot_slot_token, ot_avail_token)
  values (v_brand, s.id, v_customer, g.id,
    left(coalesce(nullif(btrim(p ->> 'first_name'), ''), cu.first_name, split_part(g.guest_name, ' ', 1), ''), 80),
    left(coalesce(nullif(btrim(p ->> 'last_name'), ''), cu.last_name, nullif(btrim(substr(g.guest_name, length(split_part(g.guest_name, ' ', 1)) + 1)), ''), ''), 80),
    left(coalesce(nullif(btrim(p ->> 'email'), ''), cu.email, g.guest_email), 200), coalesce(app.phone_10d(p ->> 'phone'), cu.phone_10d, g.guest_phone_10d),
    v_party, v_start, dur, case when dep > 0 then 'PENDING_PAYMENT' else 'REQUESTED' end, 'APP',
    left(nullif(btrim(p ->> 'occasion'), ''), 60), left(nullif(btrim(p ->> 'seating_preference'), ''), 60),
    left(nullif(btrim(p ->> 'special_request'), ''), 500), left(nullif(btrim(p ->> 'dietary'), ''), 200), dep, lk.id, v_key,
    case when dep > 0 then 'DUE' else 'NONE' end, cv ->> 'kind', cv ->> 'label', v_event,
    coalesce((cv ->> 'refundable')::boolean, true), (cv ->> 'refund_window_hours')::int, (cv ->> 'refundable_until')::timestamptz,
    case when c.mode <> 'SIMULATED' then v_token end, case when c.mode <> 'SIMULATED' then v_token end)
  returning * into r;
  update ot_sim_slot_locks set reservation_id = r.id where id = lk.id;

  if dep > 0 then
    cs := app.checkout_create(v_brand, s.id, 'RESERVATION_DEPOSIT', null, r.id, dep, v_customer, g.id);
    -- the table is held for as long as the checkout can be paid (plus a little time for Toast's answer)
    update reservations set checkout_session_id = cs.id, hold_expires_at = cs.expires_at where id = r.id returning * into r;
    update ot_sim_slot_locks set expires_at = cs.expires_at + interval '5 minutes' where id = lk.id;
    if c.mode <> 'SIMULATED' then
      -- live: hold the slot on OpenTable while the guest pays (answer: opentable_lock_result)
      req := app.call_function('opentable', jsonb_strip_nulls(jsonb_build_object('action', 'lock', 'reservation_id', r.id, 'brand_id', r.brand_id,
        'store_id', r.store_id, 'slot_token', v_token)));
      if req is null then
        perform app.log_run(r.brand_id, r.store_id, 'OPENTABLE', 'LOCK', false, c.mode, 'Edge Functions are not set up yet; the slot is not held on OpenTable.',
          jsonb_build_object('reservation_id', r.id));
      end if;
    end if;
    return app.reservation_json(r);
  end if;
  r := app.ot_commit(r.id);
  return app.reservation_json(r);
end $$;

-- The opentable Edge Function's answer to 'lock'. A held slot keeps its token for 'book' and the checkout (and the
-- table hold) may not outlive the lock. A refused lock while the deposit is still unpaid ends the booking (nothing
-- was charged); once paid, 'book' simply locks again.
create or replace function public.opentable_lock_result(p_reservation_id uuid, p_ok boolean, p_token text, p_expires_at timestamptz,
  p_error text default null) returns jsonb
language plpgsql volatile security definer set search_path = public, app as $$
declare r reservations; c integration_connections; v_token text := left(nullif(btrim(coalesce(p_token, '')), ''), 2000);
begin
  select * into r from reservations where id = p_reservation_id for update;
  if not found then raise exception 'Reservation not found.'; end if;
  c := app.connection(r.brand_id, r.store_id, 'OPENTABLE');
  if r.status not in ('PENDING_PAYMENT', 'REQUESTED') then
    perform app.log_run(r.brand_id, r.store_id, 'OPENTABLE', 'LOCK', coalesce(p_ok, false), c.mode,
      'Late OpenTable lock answer ignored (reservation is ' || lower(r.status) || ').', jsonb_build_object('reservation_id', r.id));
    return app.reservation_json(r);
  end if;
  if coalesce(p_ok, false) and v_token is not null then
    update reservations set ot_slot_token = v_token, ot_locked_at = now(), ot_lock_expires_at = p_expires_at,
      hold_expires_at = case when hold_expires_at is not null and p_expires_at is not null then least(hold_expires_at, p_expires_at) else hold_expires_at end
     where id = r.id returning * into r;
    if p_expires_at is not null and r.checkout_session_id is not null then
      update payment_checkout_sessions set expires_at = p_expires_at, updated_at = now()
       where id = r.checkout_session_id and status in ('CREATED', 'OPEN') and expires_at > p_expires_at;
    end if;
    perform app.log_run(r.brand_id, r.store_id, 'OPENTABLE', 'LOCK', true, c.mode,
      'Table held on OpenTable' || coalesce(' until ' || to_char(p_expires_at at time zone 'UTC', 'HH24:MI "UTC"'), '') || '.',
      jsonb_build_object('reservation_id', r.id));
  else
    perform app.log_run(r.brand_id, r.store_id, 'OPENTABLE', 'LOCK', false, c.mode,
      'OpenTable could not hold the table: ' || coalesce(left(p_error, 300), 'no token'), jsonb_build_object('reservation_id', r.id));
    if r.status = 'PENDING_PAYMENT' and r.deposit_status = 'DUE' then
      r := app.reservation_mark_failed(r.id, 'That time was just taken on OpenTable. Please pick another.');
    end if;
  end if;
  return app.reservation_json(r);
end $$;

-- ---------------------------------------------------------------------------
-- 6. C4 · the guest says "on my way" / "running late"
-- ---------------------------------------------------------------------------
-- Owner (signed in) or the guest token. From 3 hours before the table to 60 minutes after it; 0..90 minutes
-- (0 = on my way). Past the start time, 10 minutes or more marks the booking LATE for the host stand.
create or replace function public.reservation_guest_eta(p_reservation_id uuid, p_guest_token text, p_minutes integer) returns jsonb
language plpgsql volatile security definer set search_path = public, app as $$
declare r reservations; old reservations; g guest_sessions;
begin
  select * into r from reservations where id = p_reservation_id for update;
  if not found then raise exception 'Reservation not found.'; end if;
  g := app.guest_from_token(r.brand_id, p_guest_token);
  if not (coalesce(r.customer_id is not null and r.customer_id = app.current_customer_id(r.brand_id), false) or coalesce(g.id is not null and r.guest_session_id = g.id, false)) then
    raise exception 'Reservation not found.';
  end if;
  if p_minutes is null or p_minutes < 0 or p_minutes > 90 then raise exception 'Pick between 0 and 90 minutes.'; end if;
  if r.status not in ('REQUESTED', 'CONFIRMED', 'LATE') then
    raise exception 'This reservation is %, so the restaurant can''t be told from here. Please call them.', lower(app.rsv_status_label(r.status));
  end if;
  if now() < r.start_at - interval '3 hours' then
    raise exception 'You can let the restaurant know from 3 hours before your table.';
  end if;
  if now() > r.start_at + interval '60 minutes' then
    raise exception 'Your table time has passed. Please call the restaurant.';
  end if;
  old := r;
  update reservations set eta_minutes = p_minutes, eta_at = now() + make_interval(mins => p_minutes),
    guest_note = case when p_minutes = 0 then 'On my way' else 'About ' || p_minutes || ' minutes away' end,
    status = case when p_minutes >= 10 and start_at <= now() and status in ('REQUESTED', 'CONFIRMED') then 'LATE' else status end
   where id = r.id returning * into r;
  if r.status <> old.status and app.connection_mode(r.brand_id, r.store_id, 'OPENTABLE') = 'SIMULATED' then
    perform app.ot_write_change(r, 'update');
  end if;
  perform app.outbox(r.brand_id, 'RESERVATION', r.id, 'reservation.events', 'reservation.guest_eta',
    jsonb_build_object('store_id', r.store_id, 'minutes', p_minutes, 'eta_at', r.eta_at, 'status', r.status));
  return app.reservation_json(r);
end $$;

-- ---------------------------------------------------------------------------
-- 7. C5 · staff phone / walk-in bookings (never charged a cover)
-- ---------------------------------------------------------------------------
--   p: {name, phone, email?, party_size, start_at, source 'PHONE'|'WALK_IN', notes?, table_label?, idempotency_key?}
--   PHONE   → booked on OpenTable like a no-cover app booking (simulated: CONFIRMED at once; live: REQUESTED →
--             opentable_booking_result). With OpenTable off it is CONFIRMED in the book only.
--   WALK_IN → SEATED at once (simulated OpenTable: put on a free table and seated there; live: the host seats
--             walk-ins in OpenTable GuestCenter and the sync brings them back, so nothing is sent).
--   A cover that would have applied is recorded as cover_kind 'WAIVED_BY_STAFF' (deposit NONE, $0).
create or replace function public.op_create_reservation(p_store_id uuid, p jsonb) returns jsonb
language plpgsql volatile security definer set search_path = public, app as $$
declare s stores; op operator_users; c integration_connections; st jsonb; r reservations; cv jsonb;
  v_src text := upper(coalesce(nullif(btrim(p ->> 'source'), ''), 'PHONE')); v_name text := left(nullif(btrim(coalesce(p ->> 'name', '')), ''), 160);
  v_raw_phone text := nullif(btrim(coalesce(p ->> 'phone', '')), ''); v_phone text; v_email text := lower(nullif(btrim(coalesce(p ->> 'email', '')), ''));
  v_party integer; v_start timestamptz; v_key text := left(nullif(btrim(coalesce(p ->> 'idempotency_key', '')), ''), 200); v_cust uuid;
  v_table text := left(nullif(btrim(coalesce(p ->> 'table_label', '')), ''), 40); v_first text; v_last text; dur integer;
begin
  select * into s from stores where id = p_store_id;
  if not found then raise exception 'Unknown location.'; end if;
  op := app.require_operator(s.brand_id, s.id, 'SHIFT_LEAD');
  if jsonb_typeof(p) is distinct from 'object' then raise exception 'Add the booking details.'; end if;
  if v_src not in ('PHONE', 'WALK_IN') then raise exception 'Pick phone or walk-in.'; end if;
  if v_name is null then raise exception 'Add the guest''s name.'; end if;
  v_phone := app.phone_10d(v_raw_phone);
  if v_raw_phone is not null and v_phone is null then raise exception 'Use a 10-digit phone number.'; end if;
  if v_src = 'PHONE' and v_phone is null then raise exception 'Add the guest''s phone number.'; end if;
  if v_email is not null and v_email !~ '^[^@\s]+@[^@\s]+\.[^@\s]+$' then raise exception 'That email doesn''t look right.'; end if;
  if coalesce(p ->> 'party_size', '') !~ '^\s*\d{1,3}\s*$' or (p ->> 'party_size')::int not between 1 and 50 then
    raise exception 'Party size must be between 1 and 50.';
  end if;
  v_party := (p ->> 'party_size')::int;
  begin
    v_start := nullif(btrim(coalesce(p ->> 'start_at', '')), '')::timestamptz;
  exception when others then
    raise exception 'Pick a time.';
  end;
  if v_src = 'WALK_IN' then v_start := coalesce(v_start, now()); end if;
  if v_start is null then raise exception 'Pick a time.'; end if;
  if v_src = 'PHONE' and v_start < now() - interval '15 minutes' then raise exception 'That time has already passed.'; end if;
  if v_start > now() + interval '366 days' then raise exception 'Pick a date within the next year.'; end if;

  if v_key is not null then
    perform pg_advisory_xact_lock(hashtextextended('pcd-rsv:' || s.brand_id::text || ':' || v_key, 0));
    select * into r from reservations where brand_id = s.brand_id and idempotency_key = v_key;
    if found then return app.reservation_json(r) || jsonb_build_object('idempotent_replay', true); end if;
  end if;

  c := app.connection(s.brand_id, s.id, 'OPENTABLE');
  st := coalesce(c.settings, '{}'::jsonb);
  dur := app.turn_minutes(st, v_party);
  begin
    cv := app.reservation_cover(s.brand_id, s.id, v_party, v_start, null);
  exception when others then
    cv := null;
  end;
  v_first := split_part(v_name, ' ', 1);
  v_last := nullif(btrim(substr(v_name, length(v_first) + 1)), '');
  select id into v_cust from customers
   where brand_id = s.brand_id and not is_anonymized
     and ((v_phone is not null and phone_10d = v_phone) or (v_email is not null and lower(email) = v_email))
   order by (v_phone is not null and phone_10d = v_phone) desc, created_at limit 1;

  insert into reservations (brand_id, store_id, customer_id, first_name, last_name, email, phone_10d, party_size, start_at, duration_minutes,
    status, source, special_request, table_label, deposit_cents, deposit_status, cover_kind, cover_label, idempotency_key)
  values (s.brand_id, s.id, v_cust, left(v_first, 80), left(coalesce(v_last, ''), 80), v_email, v_phone, v_party, v_start, dur,
    'REQUESTED', v_src, left(nullif(btrim(coalesce(p ->> 'notes', '')), ''), 500), v_table, 0, 'NONE',
    case when coalesce((cv ->> 'amount_cents')::int, 0) > 0 then 'WAIVED_BY_STAFF' end,
    case when coalesce((cv ->> 'amount_cents')::int, 0) > 0 then coalesce(cv ->> 'label', 'Cover') end, v_key)
  returning * into r;

  if v_src = 'PHONE' then
    if c.id is null or c.mode = 'OFF' then
      update reservations set status = 'CONFIRMED' where id = r.id returning * into r;
    else
      perform app.rsv_lock_store(s.id);
      r := app.ot_commit(r.id);
      if r.status = 'FAILED' and c.mode = 'SIMULATED' then
        raise exception '%', coalesce(r.failure_reason, 'That time is full.');
      end if;
    end if;
  else
    if c.mode = 'SIMULATED'
       and app.ot_sim_free_table(s.id, v_start, v_start + make_interval(mins => dur), v_party) is not null then
      r := app.ot_commit(r.id);
    end if;
    update reservations set status = 'SEATED', failure_reason = null, table_label = coalesce(v_table, table_label)
     where id = r.id returning * into r;
    if r.ot_reservation_id is not null then perform app.ot_write_change(r, 'update'); end if;
  end if;
  if v_table is not null and r.table_label is distinct from v_table then
    update reservations set table_label = v_table where id = r.id returning * into r;
  end if;
  perform app.audit(s.brand_id, 'RESERVATION_CHANGE', 'OPERATOR', op.id, 'reservations', r.id, 'INTERNAL',
    jsonb_build_object('action', 'staff_booking', 'source', v_src, 'party_size', v_party, 'cover_waived', r.cover_kind = 'WAIVED_BY_STAFF'));
  select * into r from reservations where id = r.id;
  return app.reservation_json(r);
end $$;

-- ---------------------------------------------------------------------------
-- 8. C6 · rush controls + capacity, readable by kitchen staff
-- ---------------------------------------------------------------------------
create or replace function public.op_store_controls(p_store_id uuid) returns jsonb
language plpgsql stable security definer set search_path = public, app as $$
declare s stores; op operator_users; rules store_capacity_throttling_rules; st jsonb;
begin
  select * into s from stores where id = p_store_id;
  if not found then raise exception 'Unknown location.'; end if;
  op := app.require_operator(s.brand_id, s.id, 'KITCHEN_STAFF');
  select * into rules from store_capacity_throttling_rules where store_id = s.id and is_active;
  st := app.store_state(s.id);
  return jsonb_build_object('store_id', s.id,
    'is_open', s.is_open, 'snooze_until', case when s.snooze_until > now() then s.snooze_until end, 'busy_extra_minutes', s.busy_extra_minutes,
    'is_manually_paused', s.is_manually_paused, 'base_prep_minutes', s.base_prep_minutes,
    'max_orders_per_slot', rules.max_orders_per_slot, 'max_points_per_slot', rules.max_complexity_points_per_slot,
    'slot_minutes', coalesce(rules.slot_duration_min, 15), 'curbside_only', coalesce(rules.applies_to_curbside_only, false),
    'accepting', (st ->> 'accepting')::boolean, 'reason', st ->> 'reason', 'open_now', (st ->> 'open_now')::boolean,
    'closes_next_day', coalesce((st ->> 'closes_next_day')::boolean, false), 'eta_minutes', (st ->> 'eta_minutes')::int,
    'hours_today', st ->> 'hours_today',
    'role', op.role,
    'can_change_controls', app.role_rank(op.role) >= app.role_rank('SHIFT_LEAD'),
    'can_change_capacity', app.role_rank(op.role) >= app.role_rank('STORE_MANAGER'));
end $$;

-- ---------------------------------------------------------------------------
-- 9. C7 · dashboard: today = the 4 AM business day; only paid / accepted orders; money for managers only
-- ---------------------------------------------------------------------------
create or replace function public.op_dashboard(p_store_id uuid) returns jsonb
language plpgsql stable security definer set search_path = public, app as $$
declare s stores; op operator_users; v_day date; day_start timestamptz; day_end timestamptz; v_money boolean;
begin
  select * into s from stores where id = p_store_id;
  if not found then raise exception 'Unknown location.'; end if;
  op := app.require_operator(s.brand_id, s.id, 'CURBSIDE_RUNNER');
  v_money := app.role_rank(op.role) >= app.role_rank('STORE_MANAGER');
  v_day := app.business_date(now(), s.timezone);
  day_start := (v_day::timestamp + interval '4 hours') at time zone s.timezone;
  day_end := ((v_day + 1)::timestamp + interval '4 hours') at time zone s.timezone;
  return jsonb_build_object(
    'store', jsonb_build_object('id', s.id, 'name', s.name, 'is_open', s.is_open, 'snooze_until', s.snooze_until,
      'busy_extra_minutes', s.busy_extra_minutes, 'base_prep_minutes', s.base_prep_minutes, 'is_training_mode', s.is_training_mode,
      'tax_rate_bps', s.tax_rate_bps, 'modes', s.fulfillment_modes, 'timezone', s.timezone),
    'state', app.store_state(s.id),
    'me', jsonb_build_object('role', op.role, 'name', op.display_name),
    'business_date', v_day, 'business_day_starts', '04:00', 'sales_visible', v_money,
    'today', (select jsonb_build_object('business_date', v_day,
        'orders', count(*) filter (where status not in ('PENDING_PAYMENT', 'CANCELLED')),
        'sales_cents', case when v_money then coalesce(sum(total_cents) filter (where status not in ('PENDING_PAYMENT', 'CANCELLED', 'REFUNDED')), 0) end,
        'avg_ticket_cents', case when v_money then coalesce(avg(total_cents) filter (where status not in ('PENDING_PAYMENT', 'CANCELLED', 'REFUNDED')), 0)::int end,
        'completed', count(*) filter (where status = 'COMPLETED'),
        'cancelled', count(*) filter (where status = 'CANCELLED'))
      from orders where store_id = s.id and placed_at >= day_start and placed_at < day_end),
    'counts', (select jsonb_build_object(
        'new', count(*) filter (where status = 'RECEIVED'), 'cooking', count(*) filter (where status = 'PREPARING'),
        'ready', count(*) filter (where status = 'READY'), 'failed_pos', count(*) filter (where status = 'FAILED_POS_HANDOFF'),
        'curbside_waiting', count(*) filter (where arrived_at is not null and status in ('RECEIVED', 'PREPARING', 'READY')),
        'awaiting_payment', count(*) filter (where status = 'PENDING_PAYMENT'))
      from orders where store_id = s.id and placed_at > now() - interval '2 days'),
    'payment_issues_count',
      (select count(*) from order_refunds_and_disputes r where r.store_id = s.id and r.resolved_at is null and r.refund_scope <> 'MAKE_GOOD_CREDIT')
      + (select count(*) from payment_checkout_sessions cs where cs.store_id = s.id and cs.late_paid_at > now() - interval '30 days' and cs.refund_id is null)
      + (select count(*) from payment_checkout_sessions cs where cs.store_id = s.id and cs.status = 'FAILED' and cs.late_paid_at is null
           and cs.late_amount_cents is not null and cs.updated_at > now() - interval '30 days' and cs.refund_id is null),
    'deposits_due', (select count(*) from reservations r where r.store_id = s.id and r.status = 'PENDING_PAYMENT' and r.start_at > now()),
    'reservations_today', (select count(*) from reservations r where r.store_id = s.id and r.start_at >= day_start and r.start_at < day_end
                             and r.status in ('REQUESTED', 'CONFIRMED', 'ARRIVED', 'LATE', 'SEATED', 'COMPLETED')),
    'open_tickets', (select count(*) from customer_support_tickets where store_id = s.id and status in ('OPEN', 'ESCALATED')),
    'sold_out', (select coalesce(jsonb_agg(ci.name), '[]'::jsonb) from catalog_item_overlays ov join catalog_items ci on ci.id = ov.catalog_item_id
                 where ov.store_id = s.id and ov.stock_status = 'OUT_OF_STOCK'),
    'top_items', (select coalesce(jsonb_agg(x), '[]'::jsonb) from (
        select oi.item_name as name, sum(oi.quantity)::int as qty from order_items oi join orders o on o.id = oi.order_id
         where o.store_id = s.id and o.placed_at > now() - interval '7 days' and o.status not in ('PENDING_PAYMENT', 'CANCELLED')
         group by oi.item_name order by 2 desc limit 5) x));
end $$;

-- ---------------------------------------------------------------------------
-- 10. C8 · quote / place_order: serving hours per item; scheduled orders for open hours
-- ---------------------------------------------------------------------------
-- "X is served 11 AM–3 PM." from the item's Toast serving times (app.menu_hours_label)
create or replace function app.item_hours_error(p_store uuid, p_item uuid, p_name text) returns text
language sql stable security definer set search_path = public, app as $$
  select p_name || ' is ' || coalesce(case when l like 'Served %' then 'served ' || substr(l, 8) else lower(left(l, 1)) || substr(l, 2) end,
                                      'not served at this time') || '.'
    from (select (select app.menu_hours_label(ov.availability_jsonb) from catalog_item_overlays ov
                   where ov.store_id = p_store and ov.catalog_item_id = p_item) as l) x;
$$;

CREATE OR REPLACE FUNCTION app.quote_internal(p_payload jsonb, p_customer uuid, p_guest uuid)
 RETURNS jsonb
 LANGUAGE plpgsql
 STABLE SECURITY DEFINER
 SET search_path TO 'public', 'app', 'extensions'
AS $function$
declare
  v_brand uuid := (p_payload ->> 'brand_id')::uuid;
  v_store uuid := (p_payload ->> 'store_id')::uuid;
  v_mode text := coalesce(p_payload ->> 'fulfillment_mode', 'PICKUP');
  s stores; st jsonb; rules store_capacity_throttling_rules; prog loyalty_programs;
  it jsonb; ci catalog_items; ov catalog_item_overlays; ev jsonb; allowed uuid[];
  lines jsonb := '[]'::jsonb; errors jsonb := '[]'::jsonb; warnings jsonb := '[]'::jsonb;
  qty integer; unit integer; mods integer; line_total integer; subtotal integer := 0; points integer := 0;
  promo promotional_campaigns; discount integer := 0; discount_label text := null; promo_id uuid := null;
  auto_promo promotional_campaigns; free_item catalog_items; threshold jsonb := null;
  reward loyalty_rewards; reward_item catalog_items; acct loyalty_accounts; reward_points integer := 0;
  tax integer; tip integer := 0; delivery_fee integer := 0; total integer; zone delivery_zones;
  sched timestamptz; promised timestamptz; eta integer; load record; slot_start timestamptz; slot_min integer;
  upsell jsonb := null; ur item_upsell_rules; ui catalog_items; used integer;
  v_tier text; ctx jsonb; why text; ao promotional_campaigns; d integer; best_d integer := 0; best promotional_campaigns;
  applied jsonb := '[]'::jsonb; free_delivery boolean := false; offer_discount integer := 0;
  v_redeem integer := coalesce((p_payload ->> 'redeem_points')::int, 0); points_value integer := 0; points_used integer := 0;
  avail integer := 0; earn jsonb; max_pts_value integer; gs guest_sessions;
begin
  select * into s from stores where brand_id = v_brand and id = v_store;
  if not found then return jsonb_build_object('ok', false, 'errors', jsonb_build_array('Pick a store first.')); end if;
  st := app.store_state(s.id);
  sched := nullif(p_payload ->> 'scheduled_for', '')::timestamptz;
  if not (st ->> 'accepting')::boolean then
    -- closed right now, but the order is for a time the restaurant is open (and ordering is on, not paused / snoozed past it)
    if sched is not null and s.is_open and not s.is_manually_paused and (s.snooze_until is null or s.snooze_until <= sched)
       and app.store_open_at(s.id, sched) then
      null;
    else
      errors := errors || to_jsonb(st ->> 'reason');
    end if;
  elsif sched is not null and not app.store_open_at(s.id, sched) then
    errors := errors || to_jsonb('The restaurant is closed at that time. Please pick another time.'::text);
  end if;
  if not (v_mode = any(s.fulfillment_modes)) then
    errors := errors || to_jsonb('This store does not offer ' || lower(replace(v_mode, '_', ' ')) || '.');
  end if;
  select * into prog from loyalty_programs where brand_id = v_brand and is_active;
  if p_customer is not null then
    select * into acct from loyalty_accounts where brand_id = v_brand and customer_id = p_customer;
  end if;
  v_tier := coalesce(acct.tier, case when prog.id is not null then app.tier_for(prog, 0) end);
  if p_customer is null and p_guest is not null then select * into gs from guest_sessions where id = p_guest; end if;

  -- lines ------------------------------------------------------------------------
  if jsonb_array_length(coalesce(p_payload -> 'items', '[]'::jsonb)) = 0 then
    errors := errors || to_jsonb('Your bag is empty.'::text);
  end if;
  for it in select value from jsonb_array_elements(coalesce(p_payload -> 'items', '[]'::jsonb)) loop
    qty := coalesce((it ->> 'quantity')::int, 1);
    select * into ci from catalog_items where brand_id = v_brand and id = (it ->> 'catalog_item_id')::uuid and is_active;
    if not found then errors := errors || to_jsonb('An item in your bag is no longer on the menu.'::text); continue; end if;
    if not app.item_at_store(ci.store_ids, s.id) then errors := errors || to_jsonb(ci.name || ' is not served at this restaurant.'); continue; end if;
    if qty < 1 or qty > 50 then
      errors := errors || to_jsonb(ci.name || ': quantity must be 1–50 (use Catering for larger orders).'); continue;
    end if;
    select * into ov from catalog_item_overlays where brand_id = v_brand and store_id = s.id and catalog_item_id = ci.id;
    if found then
      if not ov.is_visible then errors := errors || to_jsonb(ci.name || ' is not available here.'); continue; end if;
      if ov.stock_status = 'OUT_OF_STOCK' then errors := errors || to_jsonb(ci.name || ' is sold out.'); continue; end if;
      if ov.stock_status = 'QUANTITY' and ov.quantity < qty then
        errors := errors || to_jsonb(ci.name || ': only ' || ov.quantity || ' left.'); continue;
      end if;
      if ov.is_secret_menu and not app.is_secret_tier(v_brand, acct.tier) then
        errors := errors || to_jsonb(ci.name || ' is for members of a higher level.'); continue;
      end if;
      -- Toast serving times (brunch, lunch, late night): checked for the time the food is wanted
      if not app.item_available_at(s.id, ci.id, coalesce(sched, now())) then
        errors := errors || to_jsonb(app.item_hours_error(s.id, ci.id, ci.name)); continue;
      end if;
    end if;
    unit := coalesce(ov.price_override_cents, ci.base_price_cents);
    select array_agg(modifier_group_id order by sort_order) into allowed
      from catalog_item_modifier_groups where brand_id = v_brand and catalog_item_id = ci.id;
    ev := app.eval_selections(v_brand, allowed, it -> 'selections', 1, '{}');
    if ev ? 'error' then errors := errors || to_jsonb(ci.name || ': ' || (ev ->> 'error')); continue; end if;
    mods := (ev ->> 'total')::int;
    line_total := (unit + mods) * qty;
    subtotal := subtotal + line_total;
    points := points + ci.prep_complexity_points * qty;
    lines := lines || jsonb_build_object('catalog_item_id', ci.id, 'name', ci.name, 'art_key', ci.art_key,
      'quantity', qty, 'unit_price_cents', unit, 'modifiers_total_cents', mods, 'line_total_cents', line_total,
      'selections', coalesce(it -> 'selections', '[]'::jsonb), 'summary', ev ->> 'summary',
      'special_instructions', it ->> 'special_instructions', 'complexity', ci.prep_complexity_points, 'calories', ci.calories,
      'group_id', ci.menu_group_id, 'image_url', ci.image_url,
      'is_reward', false, 'is_promo_free_item', false);
  end loop;

  -- context every offer condition is checked against -----------------------------
  ctx := jsonb_build_object('mode', v_mode, 'local_ts', (coalesce(nullif(p_payload ->> 'scheduled_for', '')::timestamptz, now()) at time zone s.timezone),
    'tier', v_tier, 'is_member', p_customer is not null, 'store_id', s.id,
    'first_order', case when p_customer is not null
                        then not exists (select 1 from orders where customer_id = p_customer and status not in ('CANCELLED', 'PENDING_PAYMENT'))
                        else app.guest_order_count(v_brand, gs.guest_phone_10d, gs.guest_email) = 0 end,
    'item_count', (select coalesce(sum((x ->> 'quantity')::int), 0) from jsonb_array_elements(lines) x));

  -- promo code -------------------------------------------------------------------
  if coalesce(trim(p_payload ->> 'promo_code'), '') <> '' then
    select * into promo from promotional_campaigns
     where brand_id = v_brand and upper(code) = upper(trim(p_payload ->> 'promo_code'))
       and is_active and hq_approved and starts_at <= now() and (ends_at is null or ends_at > now())
       and (store_id is null or store_id = s.id);
    if not found then
      warnings := warnings || to_jsonb('That code is not valid or has expired.'::text);
    elsif subtotal < promo.min_subtotal_cents then
      warnings := warnings || to_jsonb('Add ' || app.fmt_cents(promo.min_subtotal_cents - subtotal) || ' more to use ' || upper(promo.code) || '.');
    else
      if promo.max_redemptions_per_customer > 0 and (p_customer is not null or gs.id is not null) then
        used := app.promo_uses(v_brand, promo.id, p_customer, gs.guest_phone_10d, gs.guest_email);
        if used >= promo.max_redemptions_per_customer then
          warnings := warnings || to_jsonb('You have already used ' || upper(promo.code) || '.');
          promo := null;
        end if;
      end if;
      if promo.id is not null then
        why := app.conditions_fail(promo.conditions_jsonb, ctx);
        if why is not null then
          warnings := warnings || to_jsonb(upper(promo.code) || ': ' || why);
        elsif promo.kind not in ('PERCENT_OFF', 'AMOUNT_OFF', 'BOGO', 'FREE_DELIVERY') then
          warnings := warnings || to_jsonb(upper(promo.code) || ' is applied automatically when it qualifies.');
        else
          discount := app.offer_discount(promo, lines, subtotal, 0);
          if promo.kind = 'FREE_DELIVERY' then free_delivery := true; end if;
          if discount = 0 and promo.kind <> 'FREE_DELIVERY' then
            warnings := warnings || to_jsonb(upper(promo.code) || ' does not apply to the items in your bag.');
          else
            discount_label := upper(promo.code) || ' · ' || promo.title;
            promo_id := promo.id;
            applied := applied || jsonb_build_object('id', promo.id, 'title', promo.title, 'kind', promo.kind, 'discount_cents', discount, 'code', promo.code);
          end if;
        end if;
      end if;
    end if;
  end if;

  -- offers that apply themselves: the best single one (when no code was used), plus stackable ones
  for ao in select * from promotional_campaigns c
             where c.brand_id = v_brand and c.code is null and c.auto_apply and c.is_active and c.hq_approved
               and c.kind in ('PERCENT_OFF', 'AMOUNT_OFF', 'BOGO', 'FREE_DELIVERY')
               and c.starts_at <= now() and (c.ends_at is null or c.ends_at > now()) and (c.store_id is null or c.store_id = s.id)
             order by c.sort_order loop
    continue when subtotal < ao.min_subtotal_cents or app.conditions_fail(ao.conditions_jsonb, ctx) is not null;
    if ao.max_redemptions_per_customer > 0 and (p_customer is not null or gs.id is not null)
       and app.promo_uses(v_brand, ao.id, p_customer, gs.guest_phone_10d, gs.guest_email) >= ao.max_redemptions_per_customer then
      continue;
    end if;
    if ao.kind = 'FREE_DELIVERY' then
      if v_mode = 'DELIVERY' and not free_delivery then
        free_delivery := true;
        applied := applied || jsonb_build_object('id', ao.id, 'title', ao.title, 'kind', ao.kind, 'discount_cents', 0);
      end if;
      continue;
    end if;
    d := app.offer_discount(ao, lines, subtotal, 0);
    continue when d = 0;
    if ao.stackable then
      offer_discount := offer_discount + d;
      applied := applied || jsonb_build_object('id', ao.id, 'title', ao.title, 'kind', ao.kind, 'discount_cents', d);
    elsif promo_id is null and d > best_d then
      best_d := d; best := ao;
    end if;
  end loop;
  if best.id is not null then
    discount := best_d; promo_id := best.id; discount_label := best.title;
    applied := applied || jsonb_build_object('id', best.id, 'title', best.title, 'kind', best.kind, 'discount_cents', best_d);
  end if;
  discount := least(discount + offer_discount, subtotal);
  if discount_label is null and offer_discount > 0 then discount_label := 'Offers'; end if;

  -- auto threshold free item ("free fries bar" with true progress) -----------------
  select * into auto_promo from promotional_campaigns
   where brand_id = v_brand and kind = 'THRESHOLD_FREE_ITEM' and code is null and is_active and hq_approved
     and starts_at <= now() and (ends_at is null or ends_at > now()) and (store_id is null or store_id = s.id)
     and app.conditions_fail(conditions_jsonb, ctx) is null
   order by min_subtotal_cents limit 1;
  if found and auto_promo.free_item_id is not null then
    select * into free_item from catalog_items where id = auto_promo.free_item_id;
    threshold := jsonb_build_object('threshold_cents', auto_promo.min_subtotal_cents,
      'remaining_cents', greatest(auto_promo.min_subtotal_cents - subtotal, 0),
      'reward_name', free_item.name, 'title', auto_promo.title, 'unlocked', subtotal >= auto_promo.min_subtotal_cents);
    if subtotal >= auto_promo.min_subtotal_cents and subtotal > 0 then
      lines := lines || jsonb_build_object('catalog_item_id', free_item.id, 'name', free_item.name, 'art_key', free_item.art_key,
        'quantity', 1, 'unit_price_cents', 0, 'modifiers_total_cents', 0, 'line_total_cents', 0, 'selections', '[]'::jsonb,
        'summary', auto_promo.title, 'complexity', free_item.prep_complexity_points, 'calories', free_item.calories,
        'is_reward', false, 'is_promo_free_item', true);
    end if;
  end if;

  -- loyalty reward (free menu item, points held at checkout) -----------------------
  if (p_payload ->> 'reward_id') is not null then
    select * into reward from loyalty_rewards where brand_id = v_brand and id = (p_payload ->> 'reward_id')::uuid and is_active;
    if not found then warnings := warnings || to_jsonb('That reward is not available.'::text);
    elsif p_customer is null then warnings := warnings || to_jsonb('Sign in to use rewards.'::text);
    else
      if acct.id is null or (acct.points_balance - acct.points_held) < reward.points_cost then
        warnings := warnings || to_jsonb('Not enough points for ' || reward.name || '.');
      elsif app.tier_rank(v_brand, acct.tier) < app.tier_rank(v_brand, reward.required_tier) then
        warnings := warnings || to_jsonb(reward.name || ' is for ' || coalesce(app.tier_info(prog, reward.required_tier) ->> 'name', reward.required_tier) || ' members.');
      elsif reward.store_ids is not null and cardinality(reward.store_ids) > 0 and not (s.id = any(reward.store_ids)) then
        warnings := warnings || to_jsonb(reward.name || ' is not offered at this location.');
      elsif reward.reward_type = 'EXPERIENCE' then
        warnings := warnings || to_jsonb(reward.name || ' is redeemed in the Rewards tab, not in the bag.');
      elsif reward.reward_type = 'FREE_ITEM' and not exists (select 1 from catalog_items ri where ri.id = reward.reward_item_id and ri.is_active
                                                                and app.item_at_store(ri.store_ids, s.id)) then
        warnings := warnings || to_jsonb(reward.name || ' is not offered at this location.');
      elsif reward.reward_type = 'FREE_ITEM' and exists (select 1 from catalog_item_overlays ro where ro.store_id = s.id and ro.catalog_item_id = reward.reward_item_id
                                                           and (not ro.is_visible or ro.stock_status = 'OUT_OF_STOCK'
                                                                or (ro.stock_status = 'QUANTITY' and ro.quantity < 1 + coalesce((select sum((l ->> 'quantity')::int) from jsonb_array_elements(lines) l
                                                                     where (l ->> 'catalog_item_id')::uuid = reward.reward_item_id), 0)))) then
        warnings := warnings || to_jsonb(reward.name || ' is sold out right now. Your points are safe.');
      elsif reward.reward_type = 'FREE_ITEM' then
        select * into reward_item from catalog_items where id = reward.reward_item_id;
        reward_points := reward.points_cost;
        lines := lines || jsonb_build_object('catalog_item_id', reward_item.id, 'name', reward_item.name, 'art_key', reward_item.art_key,
          'quantity', 1, 'unit_price_cents', 0, 'modifiers_total_cents', 0, 'line_total_cents', 0, 'selections', '[]'::jsonb,
          'summary', reward.name || ' (' || reward.points_cost || ' ' || coalesce(prog.points_label, 'pts') || ')', 'complexity', reward_item.prep_complexity_points,
          'calories', reward_item.calories, 'is_reward', true, 'is_promo_free_item', false, 'reward_id', reward.id, 'image_url', reward_item.image_url);
      else
        d := case reward.reward_type when 'DOLLARS_OFF' then reward.amount_off_cents
                                     else round((subtotal - discount) * reward.percent_off / 100.0)::int end;
        d := least(d, subtotal - discount);
        if d <= 0 then
          warnings := warnings || to_jsonb('Add something to your bag to use ' || reward.name || '.');
        else
          reward_points := reward.points_cost;
          discount := discount + d;
          discount_label := coalesce(discount_label || ' + ', '') || reward.name;
          applied := applied || jsonb_build_object('id', reward.id, 'title', reward.name, 'kind', 'REWARD_' || reward.reward_type, 'discount_cents', d);
        end if;
      end if;
    end if;
  end if;

  -- points paid as dollars ----------------------------------------------------------
  if v_redeem > 0 then
    if p_customer is null or acct.id is null then
      warnings := warnings || to_jsonb('Sign in to pay with points.'::text);
    elsif coalesce(prog.redeem_points_per_dollar, 0) = 0 then
      warnings := warnings || to_jsonb('Paying with points is not on right now.'::text);
    elsif v_redeem < prog.min_redeem_points then
      warnings := warnings || to_jsonb('Use at least ' || prog.min_redeem_points || ' ' || prog.points_label || '.');
    else
      avail := acct.points_balance - acct.points_held - reward_points;
      v_redeem := least(v_redeem, greatest(avail, 0));
      max_pts_value := floor((subtotal - discount) * prog.max_redeem_percent / 100.0)::int;
      points_value := least(floor(v_redeem * 100.0 / prog.redeem_points_per_dollar)::int, max_pts_value);
      points_used := ceil(points_value * prog.redeem_points_per_dollar / 100.0)::int;
      if points_value <= 0 or points_used < prog.min_redeem_points then
        warnings := warnings || to_jsonb('Not enough ' || prog.points_label || ' to pay with them on this order.');
        points_value := 0; points_used := 0;
      else
        reward_points := reward_points + points_used;
        discount := discount + points_value;
        applied := applied || jsonb_build_object('id', null, 'title', points_used || ' ' || prog.points_label, 'kind', 'POINTS', 'discount_cents', points_value);
      end if;
    end if;
  end if;

  -- delivery (PostGIS ST_Covers pin validation) ----------------------------------
  if v_mode = 'DELIVERY' then
    if (p_payload #>> '{delivery,lat}') is null then
      errors := errors || to_jsonb('Add a delivery address.'::text);
    else
      select * into zone from delivery_zones z
       where z.store_id = s.id and z.is_active
         and st_covers(z.area, st_setsrid(st_makepoint((p_payload #>> '{delivery,lng}')::float8, (p_payload #>> '{delivery,lat}')::float8), 4326)::geography)
       limit 1;
      if not found then errors := errors || to_jsonb('Sorry, that address is outside our delivery area.'::text);
      else delivery_fee := case when free_delivery then 0 else zone.delivery_fee_cents end; end if;
    end if;
  end if;

  -- schedule & capacity ------------------------------------------------------------
  select * into rules from store_capacity_throttling_rules where store_id = s.id and is_active;
  slot_min := coalesce(rules.slot_duration_min, 15);
  eta := (st ->> 'eta_minutes')::int;
  sched := nullif(p_payload ->> 'scheduled_for', '')::timestamptz;
  if sched is not null then
    if sched > now() + make_interval(days => s.max_future_schedule_days) then
      errors := errors || to_jsonb('You can schedule up to ' || s.max_future_schedule_days || ' days ahead. Use Catering for later.');
    elsif sched < now() + make_interval(mins => eta - 1) then
      errors := errors || to_jsonb('That time is too soon. Pick ASAP or a later time.'::text);
    end if;
    promised := sched;
  else
    promised := now() + make_interval(mins => eta);
  end if;
  if rules.id is not null and (not rules.applies_to_curbside_only or v_mode = 'CURBSIDE') then
    slot_start := to_timestamp(floor(extract(epoch from promised) / (slot_min * 60)) * slot_min * 60);
    select * into load from app.slot_load(s.id, slot_start, slot_min, rules.applies_to_curbside_only);
    if load.orders_count >= rules.max_orders_per_slot or load.points + points > rules.max_complexity_points_per_slot then
      if sched is not null then
        errors := errors || to_jsonb('That time is full so your food is not rushed. Pick another time.'::text);
      else
        -- ASAP: auto-step to the next slot with room (+5/+10/+15 min pacing)
        for i in 1..6 loop
          promised := promised + make_interval(secs => rules.auto_eta_step_sec);
          slot_start := to_timestamp(floor(extract(epoch from promised) / (slot_min * 60)) * slot_min * 60);
          select * into load from app.slot_load(s.id, slot_start, slot_min, rules.applies_to_curbside_only);
          exit when load.orders_count < rules.max_orders_per_slot and load.points + points <= rules.max_complexity_points_per_slot;
        end loop;
        eta := ceil(extract(epoch from promised - now()) / 60.0)::int;
        warnings := warnings || to_jsonb('The kitchen is busy. Ready in about ' || eta || ' minutes.');
      end if;
    end if;
  end if;

  -- totals -------------------------------------------------------------------------
  discount := least(discount, subtotal);
  tax := round((subtotal - discount) * s.tax_rate_bps / 10000.0)::int;
  if (p_payload ->> 'tip_cents') is not null then tip := greatest((p_payload ->> 'tip_cents')::int, 0);
  elsif (p_payload ->> 'tip_percent') is not null then tip := round(subtotal * (p_payload ->> 'tip_percent')::numeric / 100.0)::int;
  end if;
  total := subtotal - discount + tax + tip + delivery_fee;
  earn := app.loyalty_points_for(v_brand, p_customer, s.id, v_mode, lines, subtotal, discount, total - tip, coalesce(sched, now()));

  -- cart-aware upsell (dynamic threshold nudge, else pairing) ----------------------
  for ur in select * from item_upsell_rules where brand_id = v_brand and is_active order by rule_type loop
    select * into ui from catalog_items where id = ur.suggest_item_id and is_active;
    continue when not found;
    continue when exists (select 1 from jsonb_array_elements(lines) l where (l ->> 'catalog_item_id')::uuid = ui.id and not (l ->> 'is_promo_free_item')::boolean);
    if ur.rule_type = 'GAP_THRESHOLD' and threshold is not null and not (threshold ->> 'unlocked')::boolean
       and ui.base_price_cents >= (threshold ->> 'remaining_cents')::int then
      upsell := jsonb_build_object('rule_id', ur.id, 'item_id', ui.id, 'item_name', ui.name, 'price_cents', ui.base_price_cents, 'message', ur.message);
      exit;
    elsif ur.rule_type = 'PAIRING' and exists (select 1 from jsonb_array_elements(lines) l where (l ->> 'catalog_item_id')::uuid = ur.trigger_item_id) then
      upsell := jsonb_build_object('rule_id', ur.id, 'item_id', ui.id, 'item_name', ui.name, 'price_cents', ui.base_price_cents, 'message', ur.message);
      exit;
    end if;
  end loop;

  return jsonb_build_object(
    'ok', jsonb_array_length(errors) = 0,
    'errors', errors, 'warnings', warnings, 'lines', lines,
    'subtotal_cents', subtotal, 'discount_cents', discount, 'discount_label', discount_label, 'promo_campaign_id', promo_id,
    'tax_cents', tax, 'tax_rate_bps', s.tax_rate_bps, 'tip_cents', tip, 'delivery_fee_cents', delivery_fee,
    'service_fee_cents', 0, 'total_cents', total,
    'reward_points', reward_points, 'reward_id', reward.id,
    'earn_points_estimate', coalesce((earn ->> 'points')::int, 0), 'earn', earn,
    'applied_offers', applied, 'free_delivery', free_delivery, 'points_redeemed', points_used, 'points_discount_cents', points_value,
    'points_available', case when acct.id is null then null else acct.points_balance - acct.points_held end, 'tier', v_tier,
    'complexity_points', points, 'eta_minutes', eta, 'promised_at', promised, 'is_scheduled', sched is not null,
    'threshold', threshold, 'upsell', upsell, 'store_state', st, 'quoted_at', now());
end $function$

;

-- Pickup times for a day. Hours that close after midnight run on into the next morning (next_day = true);
-- on the first day the rest of last night's hours (after midnight) come first.
create or replace function public.get_pickup_slots(p_store_id uuid, p_day_offset integer default 0) returns jsonb
language plpgsql stable security definer set search_path = public, app as $$
declare s stores; rules store_capacity_throttling_rules; st jsonb; slot_min integer; cap integer; local_day date; earliest timestamptz;
  w tstzrange; wins tstzrange[] := '{}'; t timestamptz; out jsonb := '[]'::jsonb; load record; n integer := 0; v_off integer := coalesce(p_day_offset, 0);
begin
  select * into s from stores where id = p_store_id;
  if not found then raise exception 'Store not found'; end if;
  if v_off < 0 or v_off > s.max_future_schedule_days then raise exception 'You can schedule up to % days ahead.', s.max_future_schedule_days; end if;
  st := app.store_state(s.id);
  select * into rules from store_capacity_throttling_rules where store_id = s.id and is_active;
  slot_min := coalesce(rules.slot_duration_min, 15);
  cap := coalesce(rules.max_orders_per_slot, 999);
  local_day := (now() at time zone s.timezone)::date + v_off;
  earliest := now() + make_interval(mins => coalesce((st ->> 'eta_minutes')::int, 15) + 5);
  if v_off = 0 then
    w := app.store_hours_window(s.id, local_day - 1);
    if w is not null and (upper(w) at time zone s.timezone)::date = local_day then wins := wins || w; end if;
  end if;
  w := app.store_hours_window(s.id, local_day);
  if w is not null then wins := wins || w; end if;
  foreach w in array wins loop
    t := greatest(lower(w), earliest);
    t := to_timestamp(ceil(extract(epoch from t) / (slot_min * 60)) * slot_min * 60);
    while t <= upper(w) and n < 120 loop
      select * into load from app.slot_load(s.id, t, slot_min, coalesce(rules.applies_to_curbside_only, false));
      out := out || jsonb_build_object('starts_at', t, 'label', to_char(t at time zone s.timezone, 'HH12:MI AM'),
        'orders', load.orders_count, 'capacity', cap,
        'full', load.orders_count >= cap or load.points >= coalesce(rules.max_complexity_points_per_slot, 9999),
        'next_day', (t at time zone s.timezone)::date > local_day);
      t := t + make_interval(mins => slot_min);
      n := n + 1;
    end loop;
  end loop;
  return jsonb_build_object('asap', case when v_off = 0 and (st ->> 'accepting')::boolean then st -> 'eta_minutes' else null end,
    'state', st, 'slots', out, 'day', local_day);
end $$;

-- ---------------------------------------------------------------------------
-- 11. C9 · vouchers carry their expiry
-- ---------------------------------------------------------------------------
create or replace function public.my_vouchers(p_brand_id uuid) returns jsonb
language sql stable security definer set search_path = public, app as $$
  select coalesce(jsonb_agg(jsonb_build_object('code', v.code, 'reward', r.name, 'status', v.status, 'issued_at', v.issued_at, 'used_at', v.used_at,
           'expires_at', v.expires_at, 'is_expired', v.status = 'ISSUED' and v.expires_at is not null and v.expires_at <= now(),
           'description', r.description, 'image_url', r.image_url) order by v.issued_at desc), '[]'::jsonb)
    from loyalty_vouchers v join loyalty_rewards r on r.id = v.reward_id
   where v.brand_id = p_brand_id and v.customer_id = app.current_customer_id(p_brand_id);
$$;

create or replace function public.op_use_voucher(p_brand_id uuid, p_code text) returns jsonb
language plpgsql volatile security definer set search_path = public, app as $$
declare op operator_users; v loyalty_vouchers; c customers; r loyalty_rewards;
begin
  op := app.require_operator(p_brand_id, null, 'SHIFT_LEAD');
  select * into v from loyalty_vouchers where brand_id = p_brand_id and code = upper(btrim(p_code)) for update;
  if not found then raise exception 'No voucher with that code.'; end if;
  if v.status <> 'ISSUED' then raise exception 'That voucher was already %.', lower(v.status); end if;
  if v.expires_at is not null and v.expires_at <= now() then
    raise exception 'That voucher expired on %.', to_char(v.expires_at, 'Mon FMDD, YYYY');
  end if;
  update loyalty_vouchers set status = 'USED', used_at = now(), used_by_operator_id = op.id where id = v.id returning * into v;
  select * into c from customers where id = v.customer_id; select * into r from loyalty_rewards where id = v.reward_id;
  return jsonb_build_object('code', v.code, 'reward', r.name, 'guest', trim(coalesce(c.first_name, '') || ' ' || coalesce(c.last_name, '')), 'used_at', v.used_at,
    'expires_at', v.expires_at);
end $$;

-- ---------------------------------------------------------------------------
-- 12. C3 · private-event inquiries
-- ---------------------------------------------------------------------------
create table if not exists event_inquiries (
  id uuid primary key default gen_random_uuid(),
  brand_id uuid not null references brands(id) on delete cascade,
  store_id uuid,
  customer_id uuid,
  reference text not null,
  status text not null default 'NEW' check (status in ('NEW', 'CONTACTED', 'BOOKED', 'CLOSED')),
  occasion text,
  venue text,
  event_date date,
  guests integer check (guests is null or guests between 1 and 5000),
  guests_text text,
  time_of_day text,
  name text not null,
  email text not null,
  phone_10d text,
  reach_by text not null default 'EMAIL' check (reach_by in ('EMAIL', 'PHONE', 'TEXT')),
  notes text,
  idempotency_key text,
  staff_notes jsonb not null default '[]'::jsonb,
  handled_by_operator_id uuid,
  contacted_at timestamptz,
  closed_at timestamptz,
  created_at timestamptz not null default now(),
  updated_at timestamptz not null default now(),
  unique (brand_id, id),
  unique (brand_id, reference),
  unique (brand_id, idempotency_key),
  constraint event_inquiries_brand_store_fk foreign key (brand_id, store_id) references stores (brand_id, id) on delete set null (store_id),
  constraint event_inquiries_brand_customer_fk foreign key (brand_id, customer_id) references customers (brand_id, id) on delete set null (customer_id)
);
create index if not exists event_inquiries_brand_status_idx on event_inquiries (brand_id, status, created_at desc);
create index if not exists event_inquiries_email_idx on event_inquiries (brand_id, lower(email), created_at desc);
call enable_brand_rls('event_inquiries');     -- ENABLE + FORCE + worker brand policy
drop policy if exists event_inquiries_read on event_inquiries;
create policy event_inquiries_read on event_inquiries for select using (app.is_operator(brand_id, store_id, 'SHIFT_LEAD'));
revoke all on event_inquiries from anon;
revoke insert, update, delete, truncate on event_inquiries from authenticated;
drop trigger if exists event_inquiries_touch on event_inquiries;
create trigger event_inquiries_touch before update on event_inquiries for each row execute function app.touch_updated_at();

create or replace function app.event_inquiry_json(e event_inquiries) returns jsonb
language sql stable security definer set search_path = public, app as $$
  select jsonb_build_object('id', e.id, 'reference', e.reference, 'status', e.status, 'brand_id', e.brand_id, 'store_id', e.store_id,
    'store_name', (select name from stores where id = e.store_id), 'occasion', e.occasion, 'venue', e.venue, 'date', e.event_date,
    'guests', e.guests, 'guests_text', e.guests_text, 'time_of_day', e.time_of_day, 'name', e.name, 'email', e.email, 'phone', e.phone_10d,
    'reach_by', e.reach_by, 'notes', e.notes, 'is_member', e.customer_id is not null, 'staff_notes', e.staff_notes,
    'contacted_at', e.contacted_at, 'closed_at', e.closed_at, 'created_at', e.created_at, 'updated_at', e.updated_at);
$$;

-- Guest app: "Plan a private event". Anyone may send one (no sign-in needed); idempotent on idempotency_key;
-- at most 5 a day from one email address.
--   p: {brand_id, store_id?, occasion, venue, date ('YYYY-MM-DD' or ''), guests, time_of_day, name, email, phone,
--       reach_by ('Email' | 'Phone' | 'Text'), notes, idempotency_key}
create or replace function public.submit_event_inquiry(p jsonb) returns jsonb
language plpgsql volatile security definer set search_path = public, app as $$
declare v_brand uuid; b brands; s stores; e event_inquiries; v_key text; v_name text; v_email text; v_raw_phone text; v_phone text;
  v_reach text; v_date date; v_raw_date text; v_guests integer; v_raw_guests text; v_ref text; v_cust uuid; i integer := 0;
begin
  if jsonb_typeof(p) is distinct from 'object' then raise exception 'Add your event details.'; end if;
  begin v_brand := nullif(p ->> 'brand_id', '')::uuid; exception when others then v_brand := null; end;
  select * into b from brands where id = v_brand;
  if not found then raise exception 'Pick a restaurant.'; end if;
  if nullif(btrim(coalesce(p ->> 'store_id', '')), '') is not null then
    begin
      select * into s from stores where id = (p ->> 'store_id')::uuid and brand_id = v_brand;
    exception when others then s := null;
    end;
    if s.id is null then raise exception 'Pick a restaurant.'; end if;
  end if;
  v_key := left(nullif(btrim(coalesce(p ->> 'idempotency_key', '')), ''), 200);
  if v_key is not null then
    perform pg_advisory_xact_lock(hashtextextended('pcd-inq:' || v_brand::text || ':' || v_key, 0));
    select * into e from event_inquiries where brand_id = v_brand and idempotency_key = v_key;
    if found then
      return jsonb_build_object('id', e.id, 'reference', e.reference, 'status', e.status, 'idempotent_replay', true,
        'message', 'Thanks! We have your inquiry (' || e.reference || ').');
    end if;
  end if;
  v_name := left(nullif(btrim(coalesce(p ->> 'name', '')), ''), 120);
  if v_name is null then raise exception 'Add your name.'; end if;
  v_email := lower(left(nullif(btrim(coalesce(p ->> 'email', '')), ''), 200));
  if v_email is null or v_email !~ '^[^@\s]+@[^@\s]+\.[^@\s]+$' then raise exception 'Add a valid email.'; end if;
  v_raw_phone := nullif(btrim(coalesce(p ->> 'phone', '')), '');
  v_phone := app.phone_10d(v_raw_phone);
  if v_raw_phone is not null and v_phone is null then raise exception 'Add a valid 10-digit phone number.'; end if;
  v_reach := upper(coalesce(nullif(btrim(coalesce(p ->> 'reach_by', '')), ''), 'EMAIL'));
  if v_reach not in ('EMAIL', 'PHONE', 'TEXT') then raise exception 'Pick how we should reach you: email, phone or text.'; end if;
  if v_reach in ('PHONE', 'TEXT') and v_phone is null then
    raise exception 'Add a phone number so we can % you.', case when v_reach = 'TEXT' then 'text' else 'call' end;
  end if;
  v_raw_date := nullif(btrim(coalesce(p ->> 'date', '')), '');
  if v_raw_date is not null then
    if v_raw_date !~ '^\d{4}-\d{2}-\d{2}$' then raise exception 'Pick a valid date.'; end if;
    begin v_date := v_raw_date::date; exception when others then raise exception 'Pick a valid date.'; end;
    if v_date < (now() at time zone coalesce(s.timezone, b.default_timezone, 'America/Detroit'))::date then
      raise exception 'Pick a date in the future.';
    end if;
    if v_date > (now() at time zone 'UTC')::date + 1100 then raise exception 'Pick a date within the next 3 years.'; end if;
  end if;
  v_raw_guests := left(nullif(btrim(coalesce(p ->> 'guests', '')), ''), 40);
  if v_raw_guests is not null then
    if v_raw_guests !~ '\d' then raise exception 'Guests should be a number, like 40.'; end if;
    v_guests := substring(v_raw_guests from '\d{1,6}')::int;
    if v_guests < 1 or v_guests > 5000 then raise exception 'Guests must be between 1 and 5000.'; end if;
  end if;
  if (select count(*) from event_inquiries where brand_id = v_brand and lower(email) = v_email and created_at > now() - interval '1 day') >= 5 then
    raise exception 'You''ve sent 5 inquiries today. We''ll be in touch soon, or give us a call.';
  end if;
  v_cust := app.current_customer_id(v_brand);
  loop
    v_ref := 'EV-' || (10000 + floor(random() * 90000))::int::text;
    exit when not exists (select 1 from event_inquiries where brand_id = v_brand and reference = v_ref);
    i := i + 1;
    if i > 50 then v_ref := 'EV-' || upper(substr(md5(gen_random_uuid()::text), 1, 8)); exit; end if;
  end loop;
  insert into event_inquiries (brand_id, store_id, customer_id, reference, occasion, venue, event_date, guests, guests_text, time_of_day,
    name, email, phone_10d, reach_by, notes, idempotency_key)
  values (v_brand, s.id, v_cust, v_ref, left(nullif(btrim(coalesce(p ->> 'occasion', '')), ''), 80), left(nullif(btrim(coalesce(p ->> 'venue', '')), ''), 120),
    v_date, v_guests, v_raw_guests, left(nullif(btrim(coalesce(p ->> 'time_of_day', '')), ''), 40), v_name, v_email, v_phone, v_reach,
    left(nullif(btrim(coalesce(p ->> 'notes', '')), ''), 2000), v_key)
  returning * into e;
  -- staff are told (email / push worker); the guest's member profile is refreshed in Guest 360
  perform app.outbox(v_brand, 'EVENT_INQUIRY', e.id, 'notifications.staff', 'event_inquiry.created',
    jsonb_build_object('reference', e.reference, 'store_id', e.store_id, 'occasion', e.occasion, 'venue', e.venue, 'date', e.event_date,
                       'guests', e.guests, 'name', e.name, 'email', e.email, 'phone', e.phone_10d, 'reach_by', e.reach_by));
  if v_cust is not null then perform app.g360_enqueue(v_brand, 'GUEST', v_cust); end if;
  return jsonb_build_object('id', e.id, 'reference', e.reference, 'status', e.status,
    'message', 'Thanks! Our events team will reach out within one business day. Your reference is ' || e.reference || '.');
end $$;

-- Restaurant app: the inquiries list (shift lead and up). A store-scoped operator sees their restaurant's
-- inquiries and the ones not tied to a restaurant yet.
create or replace function public.op_event_inquiries(p_brand_id uuid, p_store_id uuid default null, p_status text default null) returns jsonb
language plpgsql stable security definer set search_path = public, app as $$
declare op operator_users; v_status text := upper(nullif(btrim(coalesce(p_status, '')), ''));
begin
  op := app.require_operator(p_brand_id, p_store_id, 'SHIFT_LEAD');
  if v_status is not null and v_status not in ('NEW', 'CONTACTED', 'BOOKED', 'CLOSED', 'OPEN') then raise exception 'Unknown status.'; end if;
  return jsonb_build_object(
    'inquiries', (select coalesce(jsonb_agg(app.event_inquiry_json(e) order by e.created_at desc), '[]'::jsonb)
       from event_inquiries e
      where e.brand_id = p_brand_id
        and (p_store_id is null or e.store_id = p_store_id or e.store_id is null)
        and (op.store_id is null or e.store_id is null or e.store_id = op.store_id)
        and (v_status is null or e.status = v_status or (v_status = 'OPEN' and e.status in ('NEW', 'CONTACTED')))),
    'counts', (select jsonb_build_object('NEW', count(*) filter (where status = 'NEW'), 'CONTACTED', count(*) filter (where status = 'CONTACTED'),
                 'BOOKED', count(*) filter (where status = 'BOOKED'), 'CLOSED', count(*) filter (where status = 'CLOSED'))
       from event_inquiries e
      where e.brand_id = p_brand_id
        and (p_store_id is null or e.store_id = p_store_id or e.store_id is null)
        and (op.store_id is null or e.store_id is null or e.store_id = op.store_id)));
end $$;

-- NEW → CONTACTED → BOOKED / CLOSED (any order allowed, so a mistake can be undone), with an optional note.
create or replace function public.op_update_event_inquiry(p_id uuid, p_status text, p_note text default null) returns jsonb
language plpgsql volatile security definer set search_path = public, app as $$
declare e event_inquiries; op operator_users; v_status text := upper(nullif(btrim(coalesce(p_status, '')), '')); v_note text := left(nullif(btrim(coalesce(p_note, '')), ''), 1000);
  v_from text;
begin
  select * into e from event_inquiries where id = p_id for update;
  if not found then raise exception 'Inquiry not found.'; end if;
  op := app.require_operator(e.brand_id, e.store_id, 'SHIFT_LEAD');
  if op.store_id is not null and e.store_id is not null and e.store_id <> op.store_id then raise exception 'Inquiry not found.'; end if;
  v_status := coalesce(v_status, e.status);
  if v_status not in ('NEW', 'CONTACTED', 'BOOKED', 'CLOSED') then raise exception 'Unknown status.'; end if;
  v_from := e.status;
  if v_status = e.status and v_note is null then return app.event_inquiry_json(e); end if;
  update event_inquiries set status = v_status, handled_by_operator_id = op.id,
    contacted_at = coalesce(contacted_at, case when v_status in ('CONTACTED', 'BOOKED') then now() end),
    closed_at = case when v_status in ('BOOKED', 'CLOSED') then coalesce(closed_at, now()) else null end,
    staff_notes = staff_notes || jsonb_build_array(jsonb_strip_nulls(jsonb_build_object('at', now(), 'by', op.display_name,
      'from', v_from, 'to', v_status, 'note', v_note)))
   where id = e.id returning * into e;
  perform app.audit(e.brand_id, 'EVENT_INQUIRY', 'OPERATOR', op.id, 'event_inquiries', e.id, 'INTERNAL',
    jsonb_build_object('from_status', v_from, 'to_status', v_status, 'note', v_note));
  return app.event_inquiry_json(e);
end $$;

-- ---------------------------------------------------------------------------
-- 13. grants
-- ---------------------------------------------------------------------------
revoke execute on function app.voucher_expiry_trg(), app.item_hours_error(uuid, uuid, text), app.event_inquiry_json(event_inquiries),
  app.reservation_json(reservations), app.ot_commit(uuid), app.quote_internal(jsonb, uuid, uuid)
  from public, anon, authenticated;

revoke execute on function public.opentable_lock_result(uuid, boolean, text, timestamptz, text) from public, anon, authenticated;
grant execute on function public.opentable_lock_result(uuid, boolean, text, timestamptz, text) to service_role;

revoke execute on function public.reservation_guest_eta(uuid, text, integer), public.submit_event_inquiry(jsonb),
  public.reservation_availability(uuid, date, integer), public.book_reservation(jsonb), public.get_pickup_slots(uuid, integer),
  public.my_vouchers(uuid) from public;
grant execute on function public.reservation_guest_eta(uuid, text, integer), public.submit_event_inquiry(jsonb),
  public.reservation_availability(uuid, date, integer), public.book_reservation(jsonb), public.get_pickup_slots(uuid, integer),
  public.my_vouchers(uuid) to anon, authenticated;

revoke execute on function public.op_create_reservation(uuid, jsonb), public.op_store_controls(uuid), public.op_dashboard(uuid),
  public.op_event_inquiries(uuid, uuid, text), public.op_update_event_inquiry(uuid, text, text), public.op_use_voucher(uuid, text)
  from public, anon;
grant execute on function public.op_create_reservation(uuid, jsonb), public.op_store_controls(uuid), public.op_dashboard(uuid),
  public.op_event_inquiries(uuid, uuid, text), public.op_update_event_inquiry(uuid, text, text), public.op_use_voucher(uuid, text)
  to authenticated;

-- ---------------------------------------------------------------------------
-- 14. owner checks (+ get_order carries payment_state): a member's booking / order was readable (and a booking cancellable) by anyone who
--     knew its id, because 'r.customer_id = app.current_customer_id(...)' is NULL (not false) for a caller
--     without a customer profile and NOT (NULL OR false) skips the raise. Same bodies, NULL-safe checks.
-- ---------------------------------------------------------------------------
create or replace function public.get_order(p_order_id uuid, p_guest_token text default null) returns jsonb
language plpgsql stable security definer set search_path = public, app as $$
declare o orders; s stores; g guest_sessions;
begin
  select * into o from orders where id = p_order_id;
  if not found then raise exception 'Order not found'; end if;
  if not coalesce(o.customer_id is not null and o.customer_id = app.current_customer_id(o.brand_id), false) then
    g := app.guest_from_token(o.brand_id, p_guest_token);
    if g.id is null or g.id is distinct from o.guest_session_id then
      if not app.is_operator(o.brand_id, o.store_id) then raise exception 'Order not found'; end if;
    end if;
  end if;
  select * into s from stores where id = o.store_id;
  -- payment_state is part of the order contract the apps read (place_order already added it)
  return jsonb_build_object('payment_state', app.order_payment_state(o.id)) || jsonb_build_object(
    'id', o.id, 'order_number', o.order_number, 'status', o.status, 'pos_status', o.pos_status,
    'fulfillment_mode', o.fulfillment_mode, 'promised_at', o.promised_at, 'placed_at', o.placed_at, 'is_scheduled', o.is_scheduled,
    'quoted_ready_minutes', o.quoted_ready_minutes,
    'store', jsonb_build_object('id', s.id, 'name', s.name, 'address', s.address_line || ', ' || s.city, 'phone', s.phone, 'timezone', s.timezone),
    'subtotal_cents', o.subtotal_cents, 'discount_cents', o.discount_cents, 'tax_cents', o.tax_cents, 'tip_cents', o.tip_cents,
    'delivery_fee_cents', o.delivery_fee_cents, 'gift_card_applied_cents', o.gift_card_applied_cents, 'total_cents', o.total_cents,
    'loyalty_points_earned', o.loyalty_points_earned, 'shadow_points_earned', o.shadow_points_earned,
    'vehicle', o.vehicle_description, 'parking_spot', o.parking_spot, 'arrived_at', o.arrived_at,
    'guest_name', o.guest_name, 'external_id', o.external_id,
    'items', (select coalesce(jsonb_agg(jsonb_build_object('catalog_item_id', i.catalog_item_id, 'name', i.item_name, 'art_key', i.art_key,
        'quantity', i.quantity, 'line_total_cents', i.line_total_cents, 'summary', i.selections_summary,
        'selections', i.selections_jsonb, 'is_reward', i.is_reward, 'is_promo_free_item', i.is_promo_free_item) order by i.id), '[]'::jsonb)
      from order_items i where i.order_id = o.id),
    'events', (select coalesce(jsonb_agg(jsonb_build_object('to', e.to_status, 'at', e.created_at, 'note', e.note) order by e.created_at), '[]'::jsonb)
      from order_status_events e where e.order_id = o.id),
    'payments', (select coalesce(jsonb_agg(jsonb_build_object('label', p.method_label, 'amount_cents', p.amount_cents, 'status', p.status,
        'refunded_cents', p.refunded_cents)), '[]'::jsonb) from payment_intents p where p.order_id = o.id),
    'refunds', (select coalesce(jsonb_agg(jsonb_build_object('amount_cents', r.refund_amount_cents, 'reason', r.reason_code,
        'scope', r.refund_scope, 'psp', r.psp_refund_status, 'toast', r.toast_void_refund_status, 'at', r.created_at)), '[]'::jsonb)
      from order_refunds_and_disputes r where r.order_id = o.id),
    'ticket', (select jsonb_build_object('category', t.issue_category, 'status', t.status, 'resolution', t.resolution_type,
        'credit_cents', t.auto_credit_cents) from customer_support_tickets t where t.order_id = o.id order by t.created_at desc limit 1));
end $$;

create or replace function public.get_reservation(p_reservation_id uuid, p_guest_token text default null) returns jsonb
language plpgsql stable security definer set search_path = public, app as $$
declare r reservations; g guest_sessions;
begin
  select * into r from reservations where id = p_reservation_id;
  if not found then raise exception 'Reservation not found.'; end if;
  g := app.guest_from_token(r.brand_id, p_guest_token);
  if not (coalesce(r.customer_id is not null and r.customer_id = app.current_customer_id(r.brand_id), false)
          or coalesce(g.id is not null and r.guest_session_id = g.id, false) or app.is_operator(r.brand_id, r.store_id)) then
    raise exception 'Reservation not found.';
  end if;
  return app.reservation_json(r);
end $$;

-- Guest cancel. Refund per policy (free until refund_window_hours before the table).
create or replace function public.cancel_reservation(p_reservation_id uuid, p_guest_token text default null, p_reason text default null) returns jsonb
language plpgsql volatile security definer set search_path = public, app as $$
declare r reservations; g guest_sessions; money jsonb;
begin
  select * into r from reservations where id = p_reservation_id for update;
  if not found then raise exception 'Reservation not found.'; end if;
  g := app.guest_from_token(r.brand_id, p_guest_token);
  if not (coalesce(r.customer_id is not null and r.customer_id = app.current_customer_id(r.brand_id), false) or coalesce(g.id is not null and r.guest_session_id = g.id, false)) then
    raise exception 'Reservation not found.';
  end if;
  if r.status = 'CANCELLED' then return app.reservation_json(r) || jsonb_build_object('already_cancelled', true); end if;
  if r.status not in ('PENDING_PAYMENT', 'REQUESTED', 'CONFIRMED', 'LATE', 'FAILED') then raise exception 'This reservation can no longer be changed online.'; end if;
  if r.start_at < now() and r.status <> 'FAILED' then raise exception 'This reservation has started. Please call the restaurant.'; end if;
  update reservations set status = 'CANCELLED', cancel_reason = coalesce(left(nullif(btrim(p_reason), ''), 200), 'Cancelled by guest'), hold_expires_at = null
   where id = r.id returning * into r;
  update ot_sim_slot_locks set expires_at = least(expires_at, now()) where id = r.ot_slot_lock_id and not used;
  money := app.rsv_settle_deposit(r.id, 'GUEST');
  select * into r from reservations where id = r.id;
  perform app.ot_write_change(r, 'cancel');
  return app.reservation_json(r) || jsonb_build_object('refund', money, 'message', money ->> 'message');
end $$;
