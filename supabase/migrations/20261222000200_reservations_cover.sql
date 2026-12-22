-- =============================================================================
-- Reservations: the owner's COVER RULE, the OpenTable state machine and late-night hours.
--
-- COVER RULE (decided by the owner)
--   One function, app.reservation_cover(brand, store, party, slot_at, event_id), prices a booking from
--   the store's OPENTABLE connection settings:
--     deposit_cents_per_guest  integer  store cover per guest (existing)
--     deposit_min_party        integer  the store cover only applies at or above this party size (default 1)
--     deposit_label            text     what the guest sees (default "Table deposit")
--     refund_window_hours      integer  free cancellation until this many hours before the table (default 24)
--     cover_rules  [{label, cents_per_guest, dates:["2026-12-31"], annual:["12-31","02-14"], weekdays:[5,6],
--                    from:"17:00", to:"02:00", min_party, refundable, refund_window_hours, active}]
--                  dates / weekdays are SERVICE days (4 AM cut-off: a 1 AM table belongs to the night before);
--                  from / to may cross midnight. The highest matching per-guest price wins.
--     events       [{id, title, label, date:"2026-12-31", from, to, cents_per_guest, refundable,
--                    refund_window_hours, active}]   ticketed nights (Socials, galas). Booked with event_id.
--   cover > 0  ⇒ the slot is held for the whole checkout lifetime, the guest pays on the Toast hosted checkout
--                (RESERVATION_DEPOSIT session), and OpenTable is booked only after PAID. If OpenTable then
--                fails, the deposit refund is queued automatically. Expiry / cancel releases the hold.
--   cover = 0  ⇒ straight to OpenTable, no payment step.
--
-- RESERVATION STATUSES returned to the apps (reservations.status)
--   PENDING_PAYMENT  waiting for the deposit; the table is held until checkout.expires_at (hold_expires_at)
--   REQUESTED        sent to OpenTable, waiting for its answer (live mode is asynchronous). There is NO 'PENDING'.
--   CONFIRMED        booked on OpenTable (confirmation number set)
--   ARRIVED / LATE / SEATED   on the floor today
--   COMPLETED        visited
--   CANCELLED        cancelled by the guest, the restaurant, OpenTable, or because the deposit was not paid
--   NO_SHOW          did not come
--   FAILED           could not be booked (failure_reason says why; any paid deposit is refunded)
--   reservation_json also returns status_label (guest-facing words), is_upcoming, can_cancel and a deposit
--   object {amount_cents, status, label, kind, refundable, refundable_until, policy, refund}.
-- DEPOSIT STATUSES (reservations.deposit_status)
--   NONE · DUE (checkout open) · PAID · REFUND_PENDING · REFUNDED · FORFEITED (kept per policy) · VOID (never paid)
--
-- Refunds reuse the orders/checkout refund model (20261222000100): app.refund_checkout(session, …) writes one
-- order_refunds_and_disputes row per checkout (auto_key 'checkout:<session>', reservation_id set,
-- reason BOOKING_FAILED / RESERVATION_CANCELLED / LATE_PAYMENT). SIMULATED settles at once; live refunds stay
-- PENDING until toast-checkout (refund_path) or staff (op_mark_toast_refund_done) settle them.
-- =============================================================================

-- ---------------------------------------------------------------------------
-- 1. columns, constraints, tenant isolation
-- ---------------------------------------------------------------------------
alter table reservations add column if not exists deposit_status text not null default 'NONE';
alter table reservations add column if not exists cover_kind text;
alter table reservations add column if not exists cover_label text;
alter table reservations add column if not exists event_id text;
alter table reservations add column if not exists deposit_refundable boolean not null default true;
alter table reservations add column if not exists deposit_refund_window_hours integer;
alter table reservations add column if not exists deposit_refundable_until timestamptz;
alter table reservations add column if not exists hold_expires_at timestamptz;

alter table reservations drop constraint if exists reservations_deposit_status_check;
alter table reservations add constraint reservations_deposit_status_check
  check (deposit_status in ('NONE', 'DUE', 'PAID', 'REFUND_PENDING', 'REFUNDED', 'FORFEITED', 'VOID'));
alter table reservations drop constraint if exists reservations_deposit_cents_check;
alter table reservations add constraint reservations_deposit_cents_check check (deposit_cents >= 0);

-- existing rows: derive the deposit state from their checkout
update reservations r set deposit_status = case cs.status when 'PAID' then 'PAID' when 'CREATED' then 'DUE' when 'OPEN' then 'DUE' else 'VOID' end
  from payment_checkout_sessions cs
 where cs.id = r.checkout_session_id and r.deposit_cents > 0 and r.deposit_status = 'NONE';

comment on column reservations.status is
  'PENDING_PAYMENT (deposit due, table held) · REQUESTED (sent to OpenTable, awaiting answer; never "PENDING") · CONFIRMED · ARRIVED · LATE · SEATED · COMPLETED · CANCELLED · NO_SHOW · FAILED';
comment on column reservations.deposit_status is 'NONE · DUE · PAID · REFUND_PENDING · REFUNDED · FORFEITED · VOID';

do $$
begin
  if not exists (select 1 from pg_constraint where conname = 'reservations_brand_id_id_key') then
    alter table reservations add constraint reservations_brand_id_id_key unique (brand_id, id);
  end if;
  if not exists (select 1 from pg_constraint where conname = 'reservations_brand_store_fk') then
    alter table reservations add constraint reservations_brand_store_fk foreign key (brand_id, store_id) references stores (brand_id, id) on delete cascade;
  end if;
  if not exists (select 1 from pg_constraint where conname = 'reservations_brand_customer_fk') then
    alter table reservations add constraint reservations_brand_customer_fk foreign key (brand_id, customer_id)
      references customers (brand_id, id) on delete set null (customer_id);
  end if;
end $$;

call enable_brand_rls('reservations');          -- ENABLE + FORCE, worker policy (reads stay on reservations_read)
alter table ot_sim_tables force row level security;
alter table ot_sim_reservations force row level security;
alter table ot_sim_slot_locks force row level security;

-- the simulator can never put two live bookings on one table at once
create extension if not exists btree_gist with schema extensions;
do $$
begin
  if not exists (select 1 from pg_constraint where conname = 'ot_sim_reservations_no_overlap') then
    alter table ot_sim_reservations add constraint ot_sim_reservations_no_overlap
      exclude using gist (table_id with =, tstzrange(start_at, end_at) with &&)
      where (table_id is not null and state in ('Pending', 'Booked', 'Arrived', 'Seated'));
  end if;
exception when others then
  raise notice 'ot_sim_reservations_no_overlap not added: %', sqlerrm;   -- advisory locks still serialise bookings
end $$;

alter table ot_sim_slot_locks add column if not exists reservation_id uuid;

-- ---------------------------------------------------------------------------
-- 2. small helpers
-- ---------------------------------------------------------------------------
-- a non-negative integer setting, or the default when missing / not a number
create or replace function app.rsv_int(p jsonb, k text, d integer) returns integer
language sql immutable as $$
  select case when coalesce(p ->> k, '') ~ '^\s*\d{1,9}\s*$' then (p ->> k)::int else d end;
$$;

create or replace function app.rsv_is_clock(p text) returns boolean
language sql immutable as $$ select coalesce(p, '') ~ '^([01]?\d|2[0-3]):[0-5]\d$' $$;

-- is a local clock time inside [from, to)? The window may cross midnight (17:00 → 02:00).
create or replace function app.rsv_time_in(p_t time, p_from text, p_to text) returns boolean
language sql immutable as $$
  select case
    when not app.rsv_is_clock(p_from) and not app.rsv_is_clock(p_to) then true
    when not app.rsv_is_clock(p_to) then p_t >= p_from::time
    when not app.rsv_is_clock(p_from) then p_t < p_to::time
    when p_from::time < p_to::time then p_t >= p_from::time and p_t < p_to::time
    else p_t >= p_from::time or p_t < p_to::time end;
$$;

-- does a rule / event apply on this service day?
create or replace function app.rsv_day_match(p jsonb, d date) returns boolean
language sql immutable as $$
  select (jsonb_typeof(p -> 'dates') is distinct from 'array' or (p -> 'dates') ? to_char(d, 'YYYY-MM-DD'))
     and (jsonb_typeof(p -> 'annual') is distinct from 'array' or (p -> 'annual') ? to_char(d, 'MM-DD'))
     and (jsonb_typeof(p -> 'weekdays') is distinct from 'array' or (p -> 'weekdays') @> to_jsonb(extract(dow from d)::int)
          or (p -> 'weekdays') ? (extract(dow from d)::int)::text)
     and (p ->> 'date' is null or p ->> 'date' = to_char(d, 'YYYY-MM-DD'));
$$;

-- $25 / $25.50
create or replace function app.rsv_money(p integer) returns text
language sql immutable as $$
  select case when coalesce(p, 0) % 100 = 0 then '$' || (coalesce(p, 0) / 100)::text else app.fmt_cents(p) end;
$$;

-- the cancellation promise, in plain words
create or replace function app.rsv_policy_text(p_amount integer, p_refundable boolean, p_until timestamptz, p_window integer, p_tz text)
returns text language sql stable as $$
  select case
    when coalesce(p_amount, 0) <= 0 then null
    when not coalesce(p_refundable, true) then 'This can''t be refunded if you cancel. If we ever have to cancel, you get it all back.'
    when p_until is null or p_until > now() then
      'Cancel by ' || to_char(p_until at time zone p_tz, 'Dy, Mon FMDD "at" FMHH12:MI AM') || ' for a full refund.'
    else 'It''s less than ' || coalesce(p_window, 24) || ' hours away, so this can''t be refunded if you cancel.' end;
$$;

create or replace function app.rsv_status_label(p_status text) returns text
language sql immutable as $$
  select case p_status
    when 'PENDING_PAYMENT' then 'Deposit due' when 'REQUESTED' then 'Requested' when 'CONFIRMED' then 'Confirmed'
    when 'ARRIVED' then 'Arrived' when 'LATE' then 'Running late' when 'SEATED' then 'Seated' when 'COMPLETED' then 'Visited'
    when 'CANCELLED' then 'Cancelled' when 'NO_SHOW' then 'Missed' when 'FAILED' then 'Didn''t go through' else initcap(lower(p_status)) end;
$$;

-- one booking at a time per restaurant (double-booking guard for the simulator and the local hold)
create or replace function app.rsv_lock_store(p_store uuid) returns void
language sql volatile as $$ select pg_advisory_xact_lock(hashtextextended('pcd-ot:' || p_store::text, 0)) $$;

-- ---------------------------------------------------------------------------
-- 3. hours that cross midnight (store hours and reservation service hours)
-- ---------------------------------------------------------------------------
-- The opening window of a store's local day: closes <= opens means it closes the next morning.
create or replace function app.store_hours_window(p_store uuid, p_local_day date) returns tstzrange
language plpgsql stable security definer set search_path = public, app as $$
declare s stores; h store_hours;
begin
  select * into s from stores where id = p_store;
  select * into h from store_hours where store_id = p_store and day_of_week = extract(dow from p_local_day)::int;
  if s.id is null or h.id is null then return null; end if;
  return tstzrange((p_local_day + h.opens_at) at time zone s.timezone,
                   ((case when h.closes_at <= h.opens_at then p_local_day + 1 else p_local_day end) + h.closes_at) at time zone s.timezone, '[]');
end $$;

-- Is the store open at this moment? Checks today's window and last night's (for 17:00–02:00 venues).
create or replace function app.store_open_at(p_store uuid, p_at timestamptz) returns boolean
language plpgsql stable security definer set search_path = public, app as $$
declare s stores; d date; w tstzrange;
begin
  select * into s from stores where id = p_store;
  if not found then return false; end if;
  d := (p_at at time zone s.timezone)::date;
  w := app.store_hours_window(p_store, d);
  if w is not null and w @> p_at then return true; end if;
  w := app.store_hours_window(p_store, d - 1);
  return w is not null and w @> p_at;
end $$;

-- Reservation service window of a service day: OPENTABLE service_hours, else store hours.
create or replace function app.rsv_service_window(p_store uuid, p_settings jsonb, p_day date, out opens_at timestamptz, out closes_at timestamptz)
language plpgsql stable security definer set search_path = public, app as $$
declare s stores; h store_hours; sh jsonb := p_settings -> 'service_hours' -> (extract(dow from p_day)::int)::text; o time; c time;
begin
  select * into s from stores where id = p_store;
  if jsonb_typeof(sh) = 'array' and jsonb_array_length(sh) = 2 and app.rsv_is_clock(sh ->> 0) and app.rsv_is_clock(sh ->> 1) then
    o := (sh ->> 0)::time; c := (sh ->> 1)::time;
  elsif coalesce(p_settings, '{}'::jsonb) ? 'service_hours' then
    return;   -- service hours are set and this day has none: closed for reservations
  else
    select * into h from store_hours where store_id = p_store and day_of_week = extract(dow from p_day)::int;
    if not found then return; end if;
    o := h.opens_at; c := h.closes_at;
  end if;
  opens_at := (p_day + o) at time zone s.timezone;
  closes_at := ((case when c <= o then p_day + 1 else p_day end) + c) at time zone s.timezone;
end $$;

-- READ (simulated): open times on a service day for a party. Slots run past midnight for late-night venues.
create or replace function app.ot_sim_availability(p_store uuid, p_date date, p_party integer, p_settings jsonb) returns jsonb
language plpgsql stable security definer set search_path = public, app as $$
declare s stores; w record; slot integer := greatest(5, app.rsv_int(p_settings, 'slot_minutes', 15));
  lead integer := app.rsv_int(p_settings, 'lead_minutes', 60); last_seat integer := app.rsv_int(p_settings, 'last_seating_before_close', 60);
  dur integer := app.turn_minutes(p_settings, p_party); out jsonb := '[]'::jsonb; st timestamptz; lt timestamp; n integer := 0;
begin
  select * into s from stores where id = p_store;
  select * into w from app.rsv_service_window(p_store, p_settings, p_date);
  if w.opens_at is null then return out; end if;
  st := w.opens_at;
  while st <= w.closes_at - make_interval(mins => last_seat) and n < 300 loop
    lt := st at time zone s.timezone;
    out := out || jsonb_build_object('time', to_char(lt, 'HH24:MI'), 'label', to_char(lt, 'FMHH12:MI AM'), 'start_at', st,
      'next_day', lt::date > p_date,
      'available', st > now() + make_interval(mins => lead) and app.ot_sim_free_table(p_store, st, st + make_interval(mins => dur), p_party) is not null);
    st := st + make_interval(mins => slot);
    n := n + 1;
  end loop;
  return out;
end $$;

-- Is this start time one the restaurant offers? null = fine, else the reason (shown to the guest).
create or replace function app.rsv_slot_error(p_store uuid, p_settings jsonb, p_start timestamptz, p_grid boolean) returns text
language plpgsql stable security definer set search_path = public, app as $$
declare s stores; d date; dd date; w record; slot integer := greatest(5, app.rsv_int(p_settings, 'slot_minutes', 15));
  last_seat integer := app.rsv_int(p_settings, 'last_seating_before_close', 60); today date;
begin
  select * into s from stores where id = p_store;
  d := (p_start at time zone s.timezone)::date;
  today := (now() at time zone s.timezone)::date;
  foreach dd in array array[d, d - 1] loop
    select * into w from app.rsv_service_window(p_store, p_settings, dd);
    continue when w.opens_at is null;
    if p_start >= w.opens_at and p_start <= w.closes_at - make_interval(mins => last_seat)
       and (not p_grid or (extract(epoch from p_start - w.opens_at)::bigint % (slot * 60)) = 0) then
      if dd > today + app.rsv_int(p_settings, 'days_ahead', 60) then
        return 'Pick a date within the next ' || app.rsv_int(p_settings, 'days_ahead', 60) || ' days.';
      end if;
      return null;
    end if;
  end loop;
  return 'That time isn''t available. Please pick one of the times shown.';
end $$;

-- store state: open-now now understands late-night hours
create or replace function app.store_state(p_store uuid) returns jsonb
language plpgsql stable security definer set search_path = public, app as $$
declare s stores; h store_hours; local_ts timestamp; open_now boolean := false; reason text := null;
  load_now integer := 0; rules store_capacity_throttling_rules; eta integer;
begin
  select * into s from stores where id = p_store;
  if not found then return jsonb_build_object('accepting', false, 'reason', 'Store not found'); end if;
  local_ts := now() at time zone s.timezone;
  select * into h from store_hours where store_id = s.id and day_of_week = extract(dow from local_ts)::int;
  open_now := app.store_open_at(s.id, now());
  if not s.is_open then reason := 'Online ordering is off right now.';
  elsif s.snooze_until is not null and s.snooze_until > now() then reason := 'Back soon. Ordering resumes at ' || to_char(s.snooze_until at time zone s.timezone, 'HH12:MI AM') || '.';
  elsif s.is_manually_paused then reason := 'Paused for a moment. Back soon.';
  elsif not open_now then reason := 'Closed now.';
  end if;

  select * into rules from store_capacity_throttling_rules where store_id = s.id and is_active;
  select count(*) into load_now from orders o
   where o.store_id = s.id and o.status in ('RECEIVED', 'PREPARING')
     and o.promised_at between now() - interval '15 minutes' and now() + interval '30 minutes';
  eta := s.base_prep_minutes + s.busy_extra_minutes;
  if rules.id is not null and load_now >= ceil(rules.max_orders_per_slot * 0.8) then
    -- dynamic pacing: step quoted ETA out +5/+10/+15 before the kitchen falls behind
    eta := eta + least(3, 1 + (load_now - ceil(rules.max_orders_per_slot * 0.8))::int) * (rules.auto_eta_step_sec / 60);
  end if;
  return jsonb_build_object(
    'accepting', reason is null,
    'reason', reason,
    'eta_minutes', eta,
    'busy_extra_minutes', s.busy_extra_minutes,
    'snooze_until', s.snooze_until,
    'is_open', s.is_open,
    'open_now', open_now,
    'is_training_mode', s.is_training_mode,
    'hours_today', case when h.id is null then null else to_char(h.opens_at, 'HH24:MI') || '–' || to_char(h.closes_at, 'HH24:MI') end,
    'closes_next_day', h.id is not null and h.closes_at <= h.opens_at,
    'active_orders', load_now);
end $$;

-- Opening hours. A day without hours is closed. Closing earlier than opening means the next morning
-- (a 17:00–02:00 venue); the night's sales still count to that day (4 AM business-day cut-off).
create or replace function public.op_set_store_hours(p_store_id uuid, p_hours jsonb) returns jsonb
language plpgsql volatile security definer set search_path = public, app as $$
declare s stores; op operator_users; h jsonb; d integer; seen integer[] := '{}';
  days text[] := array['Sunday', 'Monday', 'Tuesday', 'Wednesday', 'Thursday', 'Friday', 'Saturday'];
begin
  select * into s from stores where id = p_store_id;
  if not found then raise exception 'Unknown location.'; end if;
  op := app.require_operator(s.brand_id, s.id, 'STORE_MANAGER');
  if jsonb_typeof(p_hours) <> 'array' then raise exception 'Hours must be a list of days.'; end if;
  for h in select value from jsonb_array_elements(p_hours) loop
    if coalesce(h ->> 'day', '') !~ '^[0-6]$' then raise exception 'Unknown day.'; end if;
    d := (h ->> 'day')::int;
    if d = any(seen) then raise exception 'A day is listed twice.'; end if;
    seen := seen || d;
    if coalesce(h ->> 'opens', '') !~ '^([01]\d|2[0-3]):[0-5]\d$' or coalesce(h ->> 'closes', '') !~ '^([01]\d|2[0-3]):[0-5]\d$' then
      raise exception 'Use times like 09:00 and 22:30.';
    end if;
    if (h ->> 'opens')::time = (h ->> 'closes')::time then
      raise exception '% opens and closes at the same time. For all day, use 00:00 to 23:59.', days[d + 1];
    end if;
    if (h ->> 'closes')::time < (h ->> 'opens')::time and (h ->> 'closes')::time > time '06:00' then
      raise exception '% closes at % the next morning. Late-night hours can run until 06:00 at the latest.', days[d + 1], h ->> 'closes';
    end if;
  end loop;
  delete from store_hours where store_id = s.id;
  insert into store_hours (brand_id, store_id, day_of_week, opens_at, closes_at)
  select s.brand_id, s.id, (x ->> 'day')::int, (x ->> 'opens')::time, (x ->> 'closes')::time from jsonb_array_elements(p_hours) x;
  return jsonb_build_object('ok', true, 'state', app.store_state(s.id));
end $$;

-- ---------------------------------------------------------------------------
-- 4. THE COVER RULE
-- ---------------------------------------------------------------------------
create or replace function app.reservation_cover(p_brand uuid, p_store uuid, p_party integer, p_slot_at timestamptz, p_event_id text default null)
returns jsonb language plpgsql stable security definer set search_path = public, app as $$
declare s stores; st jsonb; loc timestamp; d date; t time; party integer := greatest(coalesce(p_party, 1), 1);
  per integer := 0; v_label text; v_kind text := 'NONE'; v_refundable boolean := true; base_win integer; win integer;
  ev jsonb; rule jsonb; rp integer; total integer; v_until timestamptz; v_event text := nullif(btrim(coalesce(p_event_id, '')), '');
begin
  select * into s from stores where id = p_store and brand_id = p_brand;
  if not found then raise exception 'Pick a restaurant.'; end if;
  st := coalesce((app.connection(s.brand_id, s.id, 'OPENTABLE')).settings, '{}'::jsonb);
  base_win := least(app.rsv_int(st, 'refund_window_hours', 24), 720);
  win := base_win;
  loc := p_slot_at at time zone s.timezone;
  d := (loc - interval '4 hours')::date;          -- service day: 1 AM belongs to the night before
  t := loc::time;

  if v_event is not null then
    select value into ev from jsonb_array_elements(case when jsonb_typeof(st -> 'events') = 'array' then st -> 'events' else '[]'::jsonb end)
     where value ->> 'id' = v_event limit 1;
    if ev is null or ev ->> 'active' = 'false' then raise exception 'That event isn''t taking bookings any more.'; end if;
    if not app.rsv_day_match(ev, d) or not app.rsv_time_in(t, ev ->> 'from', ev ->> 'to') then
      raise exception 'Please pick a time during %.', coalesce(nullif(ev ->> 'title', ''), 'the event');
    end if;
    per := app.rsv_int(ev, 'cents_per_guest', 0);
    v_label := coalesce(nullif(ev ->> 'label', ''), nullif(ev ->> 'title', ''), 'Event ticket');
    v_kind := 'EVENT';
    v_refundable := coalesce(ev ->> 'refundable', 'true') <> 'false';
    win := least(app.rsv_int(ev, 'refund_window_hours', base_win), 720);
  else
    if party >= app.rsv_int(st, 'deposit_min_party', 1) then
      per := app.rsv_int(st, 'deposit_cents_per_guest', 0);
      if per > 0 then v_label := coalesce(nullif(st ->> 'deposit_label', ''), 'Table deposit'); v_kind := 'STORE'; end if;
    end if;
    for rule in select value from jsonb_array_elements(case when jsonb_typeof(st -> 'cover_rules') = 'array' then st -> 'cover_rules' else '[]'::jsonb end) loop
      continue when jsonb_typeof(rule) <> 'object' or rule ->> 'active' = 'false';
      continue when party < app.rsv_int(rule, 'min_party', 1);
      continue when not app.rsv_day_match(rule, d) or not app.rsv_time_in(t, rule ->> 'from', rule ->> 'to');
      rp := app.rsv_int(rule, 'cents_per_guest', 0);
      if rp > per then
        per := rp; v_kind := 'RULE';
        v_label := coalesce(nullif(rule ->> 'label', ''), 'Special night');
        v_refundable := coalesce(rule ->> 'refundable', 'true') <> 'false';
        win := least(app.rsv_int(rule, 'refund_window_hours', base_win), 720);
      end if;
    end loop;
  end if;

  per := least(per, 100000);                       -- at most $1,000 a guest (keeps totals inside integer cents)
  total := per * party;
  if total <= 0 then
    return jsonb_build_object('amount_cents', 0, 'per_guest_cents', 0, 'party_size', party,
      'kind', case when v_kind = 'EVENT' then 'EVENT' else 'NONE' end, 'label', case when v_kind = 'EVENT' then v_label end,
      'event_id', v_event, 'refundable', true, 'refund_window_hours', win, 'refundable_until', null, 'policy', null, 'summary', null);
  end if;
  v_until := case when v_refundable then p_slot_at - make_interval(hours => win) end;
  return jsonb_build_object('amount_cents', total, 'per_guest_cents', per, 'party_size', party, 'kind', v_kind, 'label', v_label,
    'event_id', v_event, 'refundable', v_refundable, 'refund_window_hours', win, 'refundable_until', v_until,
    'policy', app.rsv_policy_text(total, v_refundable, v_until, win, s.timezone),
    'summary', app.rsv_money(total) || ' for ' || party || case when party = 1 then ' guest' else ' guests' end
               || case when party > 1 then ' (' || app.rsv_money(per) || ' each)' else '' end);
end $$;

-- Public quote for one slot (live OpenTable slots come from the Edge Function, so the app asks here).
create or replace function public.reservation_cover(p_store_id uuid, p_party_size integer, p_start_at timestamptz, p_event_id text default null)
returns jsonb language plpgsql stable security definer set search_path = public, app as $$
declare s stores; c integration_connections; maxp integer;
begin
  select * into s from stores where id = p_store_id;
  if not found then raise exception 'Unknown location.'; end if;
  c := app.connection(s.brand_id, s.id, 'OPENTABLE');
  maxp := app.rsv_int(c.settings, 'max_party', 10);
  if p_party_size is null or p_party_size < 1 or p_party_size > maxp then raise exception 'Online bookings are for 1 to % guests.', maxp; end if;
  if p_start_at is null then raise exception 'Pick a time.'; end if;
  return app.reservation_cover(s.brand_id, s.id, p_party_size, p_start_at, p_event_id);
end $$;

-- the ticketed events of a service day (for the date picker)
create or replace function app.rsv_events_on(p_settings jsonb, p_day date) returns jsonb
language sql immutable as $$
  select coalesce(jsonb_agg(jsonb_build_object('id', e ->> 'id', 'title', e ->> 'title', 'label', coalesce(e ->> 'label', e ->> 'title'),
           'cents_per_guest', app.rsv_int(e, 'cents_per_guest', 0), 'from', e ->> 'from', 'to', e ->> 'to',
           'refundable', coalesce(e ->> 'refundable', 'true') <> 'false')), '[]'::jsonb)
    from jsonb_array_elements(case when jsonb_typeof(p_settings -> 'events') = 'array' then p_settings -> 'events' else '[]'::jsonb end) e
   where e ->> 'id' is not null and coalesce(e ->> 'active', 'true') <> 'false' and app.rsv_day_match(e, p_day);
$$;

-- ---------------------------------------------------------------------------
-- 5. availability (cover per slot, shown BEFORE booking)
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
    out := out || (x || jsonb_build_object('cover', cv - 'event_id' - 'party_size'));
  end loop;
  return jsonb_build_object('mode', c.mode, 'date', p_date, 'party_size', p_party_size, 'slots', out,
    'deposit_cents_per_guest', case when p_party_size >= app.rsv_int(st, 'deposit_min_party', 1) then app.rsv_int(st, 'deposit_cents_per_guest', 0) else 0 end,
    'max_party', maxp, 'duration_minutes', app.turn_minutes(st, p_party_size),
    'refund_window_hours', app.rsv_int(st, 'refund_window_hours', 24), 'cover_rpc', 'reservation_cover',
    'events', app.rsv_events_on(st, p_date));
end $$;

-- ---------------------------------------------------------------------------
-- 6. the reservation as the apps see it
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
  from stores s
  left join lateral (select * from order_refunds_and_disputes x where x.reservation_id = r.id order by x.created_at desc limit 1) f on true
 where s.id = r.store_id;
$$;

-- ---------------------------------------------------------------------------
-- 7. money: refunds (orders/checkout refund model) and the deposit on cancel
-- ---------------------------------------------------------------------------
-- Refund the paid deposit (idempotent: app.refund_checkout keeps one automatic refund per checkout).
create or replace function app.queue_deposit_refund(p_reservation uuid, p_reason text) returns order_refunds_and_disputes
language plpgsql volatile security definer set search_path = public, app as $$
declare r reservations; cs payment_checkout_sessions; f order_refunds_and_disputes;
begin
  select * into r from reservations where id = p_reservation for update;
  if r.checkout_session_id is null then return null; end if;
  select * into cs from payment_checkout_sessions where id = r.checkout_session_id;
  if cs.status <> 'PAID' and cs.late_paid_at is null then return null; end if;
  f := app.refund_checkout(cs.id, null, p_reason,
    case p_reason when 'BOOKING_FAILED' then 'Deposit paid but the table could not be booked'
                  when 'LATE_PAYMENT' then 'Deposit paid after the table was let go'
                  else 'Reservation cancelled: deposit refunded per policy' end);
  update reservations set deposit_status = case when f.psp_refund_status in ('SUCCEEDED', 'NOT_APPLICABLE') then 'REFUNDED' else 'REFUND_PENDING' end
   where id = r.id and deposit_status <> 'REFUNDED';
  return f;
end $$;

-- After a cancel: close an open checkout, then refund or keep a paid deposit.
--   p_by GUEST / OPENTABLE → refund inside the free-cancellation window, otherwise kept (FORFEITED)
--   p_by RESTAURANT        → always refunded, unless p_keep (manager, only after the window)
create or replace function app.rsv_settle_deposit(p_reservation uuid, p_by text, p_keep boolean default false) returns jsonb
language plpgsql volatile security definer set search_path = public, app as $$
declare r reservations; cs payment_checkout_sessions; f order_refunds_and_disputes; outcome text := 'NONE';
begin
  select * into r from reservations where id = p_reservation for update;
  if r.checkout_session_id is not null then
    select * into cs from payment_checkout_sessions where id = r.checkout_session_id;
    if cs.status in ('CREATED', 'OPEN') then
      perform app.checkout_finalize(cs.id, false, null, 'CANCELLED');
    end if;
  end if;
  select * into r from reservations where id = p_reservation;
  if r.deposit_status = 'DUE' then
    update reservations set deposit_status = 'VOID' where id = r.id;
    outcome := 'VOID';
  elsif r.deposit_status = 'PAID' then
    if (p_by = 'RESTAURANT' and not coalesce(p_keep, false))
       or (p_by in ('GUEST', 'OPENTABLE') and r.deposit_refundable and r.deposit_refundable_until is not null and now() <= r.deposit_refundable_until) then
      f := app.queue_deposit_refund(r.id, 'RESERVATION_CANCELLED');
      outcome := case when f.psp_refund_status in ('SUCCEEDED', 'NOT_APPLICABLE') then 'REFUNDED' else 'REFUND_PENDING' end;
    else
      update reservations set deposit_status = 'FORFEITED' where id = r.id;
      outcome := 'FORFEITED';
    end if;
  elsif r.deposit_status in ('REFUND_PENDING', 'REFUNDED') then
    outcome := r.deposit_status;
  end if;
  return jsonb_build_object('deposit_status', outcome, 'amount_cents', r.deposit_cents, 'refund_id', f.id,
    'message', case outcome
      when 'REFUND_PENDING' then 'Your ' || app.rsv_money(r.deposit_cents) || ' deposit is on its way back to your card.'
      when 'REFUNDED' then 'Your ' || app.rsv_money(r.deposit_cents) || ' deposit has been refunded.'
      when 'FORFEITED' then 'Your ' || app.rsv_money(r.deposit_cents) || ' deposit was kept, as the free-cancellation time had passed.'
      when 'VOID' then 'Nothing was charged.' end);
end $$;

-- A booking that cannot be made: FAILED, hold released, paid deposit refunded.
create or replace function app.reservation_mark_failed(p_reservation uuid, p_reason text) returns reservations
language plpgsql volatile security definer set search_path = public, app as $$
declare r reservations;
begin
  update reservations set status = 'FAILED', failure_reason = left(p_reason, 300), hold_expires_at = null
   where id = p_reservation returning * into r;
  update ot_sim_slot_locks set expires_at = least(expires_at, now()) where id = r.ot_slot_lock_id and not used;
  if r.deposit_status = 'PAID' then
    perform app.queue_deposit_refund(r.id, 'BOOKING_FAILED');
  elsif r.deposit_status = 'DUE' then
    perform app.rsv_settle_deposit(r.id, 'RESTAURANT');
  end if;
  select * into r from reservations where id = p_reservation;
  return r;
end $$;

-- ---------------------------------------------------------------------------
-- 8. WRITE: the booking itself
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
  update reservations set status = 'REQUESTED', hold_expires_at = null where id = r.id returning * into r;
  req := app.call_function('opentable', jsonb_build_object('action', 'book', 'reservation_id', r.id, 'brand_id', r.brand_id, 'store_id', r.store_id));
  if req is null then
    perform app.log_run(r.brand_id, r.store_id, 'OPENTABLE', 'BOOK', false, c.mode, 'Edge Functions are not set up yet.');
    return app.reservation_mark_failed(r.id, 'Reservations are not connected yet. Please call the restaurant.');
  end if;
  return r;
end $$;

-- Take over an OpenTable id that the sync may already have attached to a copy of this booking.
create or replace function app.rsv_claim_ot_id(p_reservation uuid, p_store uuid, p_ot_id text) returns void
language plpgsql volatile security definer set search_path = public, app as $$
begin
  if p_ot_id is null then return; end if;
  delete from reservations d
   where d.store_id = p_store and d.ot_reservation_id = p_ot_id and d.id <> p_reservation
     and d.idempotency_key is null and d.checkout_session_id is null;          -- a copy made by the sync, not a guest's booking
  update reservations set ot_reservation_id = null
   where store_id = p_store and ot_reservation_id = p_ot_id and id <> p_reservation;
end $$;

-- Live booking result from the opentable Edge Function. Only a REQUESTED booking moves on: a guest who
-- cancelled meanwhile stays cancelled (and the new OpenTable booking is cancelled there too).
create or replace function public.opentable_booking_result(p_reservation_id uuid, p_ok boolean, p_ot_reservation_id text, p_confirmation text,
  p_error text, p_raw jsonb default '{}'::jsonb) returns jsonb
language plpgsql volatile security definer set search_path = public, app as $$
declare r reservations;
begin
  select * into r from reservations where id = p_reservation_id for update;
  if not found then raise exception 'Reservation not found.'; end if;
  if r.status = 'REQUESTED' then
    if p_ok then
      perform app.rsv_claim_ot_id(r.id, r.store_id, p_ot_reservation_id);
      update reservations set status = 'CONFIRMED', ot_reservation_id = coalesce(p_ot_reservation_id, ot_reservation_id),
        ot_confirmation_number = coalesce(p_confirmation, ot_confirmation_number), failure_reason = null, synced_at = now()
       where id = r.id returning * into r;
    else
      r := app.reservation_mark_failed(r.id, 'We couldn''t book that time on OpenTable. Please pick another time.');
    end if;
  elsif p_ok and r.status in ('CANCELLED', 'FAILED') then
    perform app.rsv_claim_ot_id(r.id, r.store_id, p_ot_reservation_id);
    update reservations set ot_reservation_id = coalesce(p_ot_reservation_id, ot_reservation_id),
      ot_confirmation_number = coalesce(p_confirmation, ot_confirmation_number), synced_at = now()
     where id = r.id returning * into r;
    perform app.ot_write_change(r, 'cancel');
    perform app.log_run(r.brand_id, r.store_id, 'OPENTABLE', 'BOOK', true, (app.connection(r.brand_id, r.store_id, 'OPENTABLE')).mode,
      'OpenTable booked a reservation that was already ' || lower(r.status) || '; cancelling it there too.', jsonb_build_object('reservation_id', r.id));
    return app.reservation_json(r);
  else
    perform app.log_run(r.brand_id, r.store_id, 'OPENTABLE', 'BOOK', p_ok, (app.connection(r.brand_id, r.store_id, 'OPENTABLE')).mode,
      'Late OpenTable answer ignored (reservation is ' || lower(r.status) || ').', jsonb_build_object('reservation_id', r.id));
    return app.reservation_json(r);
  end if;
  perform public.integration_report(r.brand_id, r.store_id, 'OPENTABLE', 'BOOK', p_ok,
    case when p_ok then 'Booked on OpenTable (confirmation ' || coalesce(p_confirmation, '?') || ').' else 'OpenTable booking failed: ' || coalesce(p_error, '?') end,
    jsonb_build_object('reservation_id', r.id) || coalesce(p_raw, '{}'::jsonb));
  return app.reservation_json(r);
end $$;

-- Public: book a table. Signed-in members, or guests with a guest token.
--   p: {brand_id, store_id, party_size, start_at, idempotency_key, guest_token?, event_id?, first_name?, last_name?, email?, phone?,
--       occasion?, seating_preference?, special_request?, dietary?}
--   cover > 0 → PENDING_PAYMENT + checkout (pay on Toast, then OpenTable); cover = 0 → OpenTable now.
create or replace function public.book_reservation(p jsonb) returns jsonb
language plpgsql volatile security definer set search_path = public, app as $$
declare v_brand uuid := (p ->> 'brand_id')::uuid; s stores; c integration_connections; st jsonb; v_customer uuid; g guest_sessions; cu customers;
  r reservations; v_start timestamptz := (p ->> 'start_at')::timestamptz; v_party integer := (p ->> 'party_size')::int; dur integer;
  tbl uuid; lk ot_sim_slot_locks; dep integer; cs payment_checkout_sessions; v_key text := nullif(btrim(p ->> 'idempotency_key'), '');
  cv jsonb; err text; v_event text := nullif(btrim(coalesce(p ->> 'event_id', '')), '');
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
    deposit_status, cover_kind, cover_label, event_id, deposit_refundable, deposit_refund_window_hours, deposit_refundable_until)
  values (v_brand, s.id, v_customer, g.id,
    left(coalesce(nullif(btrim(p ->> 'first_name'), ''), cu.first_name, split_part(g.guest_name, ' ', 1), ''), 80),
    left(coalesce(nullif(btrim(p ->> 'last_name'), ''), cu.last_name, nullif(btrim(substr(g.guest_name, length(split_part(g.guest_name, ' ', 1)) + 1)), ''), ''), 80),
    left(coalesce(nullif(btrim(p ->> 'email'), ''), cu.email, g.guest_email), 200), coalesce(app.phone_10d(p ->> 'phone'), cu.phone_10d, g.guest_phone_10d),
    v_party, v_start, dur, case when dep > 0 then 'PENDING_PAYMENT' else 'REQUESTED' end, 'APP',
    left(nullif(btrim(p ->> 'occasion'), ''), 60), left(nullif(btrim(p ->> 'seating_preference'), ''), 60),
    left(nullif(btrim(p ->> 'special_request'), ''), 500), left(nullif(btrim(p ->> 'dietary'), ''), 200), dep, lk.id, v_key,
    case when dep > 0 then 'DUE' else 'NONE' end, cv ->> 'kind', cv ->> 'label', v_event,
    coalesce((cv ->> 'refundable')::boolean, true), (cv ->> 'refund_window_hours')::int, (cv ->> 'refundable_until')::timestamptz)
  returning * into r;
  update ot_sim_slot_locks set reservation_id = r.id where id = lk.id;

  if dep > 0 then
    cs := app.checkout_create(v_brand, s.id, 'RESERVATION_DEPOSIT', null, r.id, dep, v_customer, g.id);
    -- the table is held for as long as the checkout can be paid (plus a little time for Toast's answer)
    update reservations set checkout_session_id = cs.id, hold_expires_at = cs.expires_at where id = r.id returning * into r;
    update ot_sim_slot_locks set expires_at = cs.expires_at + interval '5 minutes' where id = lk.id;
    return app.reservation_json(r);
  end if;
  r := app.ot_commit(r.id);
  return app.reservation_json(r);
end $$;

-- After a deposit payment: book it on OpenTable, or let the slot go.
create or replace function app.reservation_after_payment(p_reservation uuid, p_ok boolean, cs payment_checkout_sessions) returns void
language plpgsql volatile security definer set search_path = public, app as $$
declare r reservations;
begin
  select * into r from reservations where id = p_reservation for update;
  if not found then return; end if;
  if p_ok then
    if r.status = 'PENDING_PAYMENT' then
      update reservations set deposit_status = 'PAID' where id = r.id;
      perform app.ot_commit(r.id);                 -- FAILED there ⇒ the deposit refund is queued
    elsif r.deposit_status not in ('PAID', 'REFUND_PENDING', 'REFUNDED', 'FORFEITED') then
      -- the money arrived after the table was let go (expired / cancelled / failed): give it back
      update reservations set deposit_status = 'PAID' where id = r.id;
      perform app.queue_deposit_refund(r.id, 'LATE_PAYMENT');
    end if;
  else
    if r.status = 'PENDING_PAYMENT' then
      update reservations set status = 'CANCELLED', cancel_reason = 'Deposit not paid', deposit_status = 'VOID', hold_expires_at = null
       where id = r.id;
      update ot_sim_slot_locks set expires_at = least(expires_at, now()) where id = r.ot_slot_lock_id and not used;
    elsif r.deposit_status = 'DUE' then
      update reservations set deposit_status = 'VOID', hold_expires_at = null where id = r.id;
    end if;
  end if;
end $$;

create or replace function public.my_reservations(p_brand_id uuid, p_guest_token text default null) returns jsonb
language plpgsql stable security definer set search_path = public, app as $$
declare v_customer uuid := app.current_customer_id(p_brand_id); g guest_sessions;
begin
  if v_customer is null then g := app.guest_from_token(p_brand_id, p_guest_token); end if;
  if v_customer is null and g.id is null then return '[]'::jsonb; end if;
  return (select coalesce(jsonb_agg(app.reservation_json(r) order by r.start_at desc), '[]'::jsonb) from reservations r
           where r.brand_id = p_brand_id and ((v_customer is not null and r.customer_id = v_customer) or (g.id is not null and r.guest_session_id = g.id))
             and r.start_at > now() - interval '180 days'
             and not (r.status in ('CANCELLED', 'FAILED') and r.cancel_reason is not distinct from 'Deposit not paid' and r.idempotency_key like '%:retired:%'));
end $$;

create or replace function public.get_reservation(p_reservation_id uuid, p_guest_token text default null) returns jsonb
language plpgsql stable security definer set search_path = public, app as $$
declare r reservations; g guest_sessions;
begin
  select * into r from reservations where id = p_reservation_id;
  if not found then raise exception 'Reservation not found.'; end if;
  g := app.guest_from_token(r.brand_id, p_guest_token);
  if not ((r.customer_id is not null and r.customer_id = app.current_customer_id(r.brand_id))
          or (g.id is not null and r.guest_session_id = g.id) or app.is_operator(r.brand_id, r.store_id)) then
    raise exception 'Reservation not found.';
  end if;
  return app.reservation_json(r);
end $$;

-- WRITE back to OpenTable. Live: only cancels and party/time changes (floor states such as Seated are
-- GuestCenter-only and come back through the sync). Simulated: everything, so the simulator stays in step.
create or replace function app.ot_write_change(r reservations, p_action text) returns void
language plpgsql volatile security definer set search_path = public, app as $$
declare c integration_connections; req bigint;
begin
  c := app.connection(r.brand_id, r.store_id, 'OPENTABLE');
  if r.ot_reservation_id is null or c.id is null or c.mode = 'OFF' then return; end if;
  if c.mode = 'SIMULATED' then
    update ot_sim_reservations set state = case r.status when 'CANCELLED' then 'Cancelled' when 'FAILED' then 'Cancelled' when 'SEATED' then 'Seated'
                                                       when 'COMPLETED' then 'Done' when 'NO_SHOW' then 'NoShow' when 'ARRIVED' then 'Arrived'
                                                       when 'LATE' then 'Booked' when 'CONFIRMED' then 'Booked' else state end,
      party_size = r.party_size, start_at = r.start_at, end_at = r.start_at + make_interval(mins => r.duration_minutes),
      version = version + 1, updated_at = now()
     where ot_reservation_id = r.ot_reservation_id;
    update reservations set ot_version = (select version from ot_sim_reservations where ot_reservation_id = r.ot_reservation_id), synced_at = now() where id = r.id;
    perform app.log_run(r.brand_id, r.store_id, 'OPENTABLE', upper(p_action), true, c.mode,
      format('%s written to OpenTable (%s).', initcap(p_action), coalesce(r.ot_confirmation_number, r.ot_reservation_id)), jsonb_build_object('reservation_id', r.id));
  else
    req := app.call_function('opentable', jsonb_build_object('action', p_action, 'reservation_id', r.id, 'brand_id', r.brand_id, 'store_id', r.store_id));
    if req is null then perform app.log_run(r.brand_id, r.store_id, 'OPENTABLE', upper(p_action), false, c.mode, 'Edge Functions are not set up yet.'); end if;
  end if;
end $$;

-- Guest cancel. Refund per policy (free until refund_window_hours before the table).
create or replace function public.cancel_reservation(p_reservation_id uuid, p_guest_token text default null, p_reason text default null) returns jsonb
language plpgsql volatile security definer set search_path = public, app as $$
declare r reservations; g guest_sessions; money jsonb;
begin
  select * into r from reservations where id = p_reservation_id for update;
  if not found then raise exception 'Reservation not found.'; end if;
  g := app.guest_from_token(r.brand_id, p_guest_token);
  if not ((r.customer_id is not null and r.customer_id = app.current_customer_id(r.brand_id)) or (g.id is not null and r.guest_session_id = g.id)) then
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

-- ---------------------------------------------------------------------------
-- 9. restaurant app: reservation book (service day runs to 4 AM)
-- ---------------------------------------------------------------------------
create or replace function public.op_reservations(p_store_id uuid, p_from date default null, p_days integer default 1) returns jsonb
language plpgsql stable security definer set search_path = public, app as $$
declare s stores; d date; t0 timestamptz; t1 timestamptz;
begin
  select * into s from stores where id = p_store_id;
  if not found then raise exception 'Unknown location.'; end if;
  perform app.require_operator(s.brand_id, s.id, 'CURBSIDE_RUNNER');
  d := coalesce(p_from, ((now() at time zone s.timezone) - interval '4 hours')::date);
  t0 := (d + time '04:00') at time zone s.timezone;
  t1 := ((d + greatest(1, least(coalesce(p_days, 1), 31))) + time '04:00') at time zone s.timezone;
  return jsonb_build_object(
    'store_id', s.id, 'date', d, 'connection', (select jsonb_build_object('mode', c.mode, 'status', c.status,
        'interval', c.sync_interval_minutes, 'last_error', c.last_error) from app.connection(s.brand_id, s.id, 'OPENTABLE') c),
    'last_sync_at', (select last_sync_at from integration_sync_state where store_id = s.id and provider = 'OPENTABLE'),
    'reservations', (select coalesce(jsonb_agg(app.reservation_json(r) order by r.start_at), '[]'::jsonb) from reservations r
       where r.store_id = s.id and r.start_at >= t0 and r.start_at < t1),
    'covers', (select coalesce(sum(party_size), 0) from reservations r where r.store_id = s.id and r.status in ('CONFIRMED', 'ARRIVED', 'SEATED', 'COMPLETED', 'LATE')
       and r.start_at >= t0 and r.start_at < ((d + 1) + time '04:00') at time zone s.timezone),
    'deposits_due', (select count(*) from reservations r where r.store_id = s.id and r.status = 'PENDING_PAYMENT' and r.start_at >= t0 and r.start_at < t1),
    'refunds_pending', (select count(*) from order_refunds_and_disputes f where f.store_id = s.id and f.reservation_id is not null
       and f.psp_refund_status = 'PENDING'));
end $$;

-- Staff changes: an allowed-transitions state machine. A booking whose deposit is unpaid cannot be
-- confirmed or seated. Cancelling closes any open checkout and refunds a paid deposit.
create or replace function app.rsv_transition_ok(p_from text, p_to text) returns boolean
language sql immutable as $$
  select p_from = p_to or (p_from, p_to) in (
    ('PENDING_PAYMENT', 'CANCELLED'),
    ('REQUESTED', 'CONFIRMED'), ('REQUESTED', 'ARRIVED'), ('REQUESTED', 'LATE'), ('REQUESTED', 'SEATED'), ('REQUESTED', 'NO_SHOW'), ('REQUESTED', 'CANCELLED'),
    ('CONFIRMED', 'ARRIVED'), ('CONFIRMED', 'LATE'), ('CONFIRMED', 'SEATED'), ('CONFIRMED', 'NO_SHOW'), ('CONFIRMED', 'CANCELLED'),
    ('ARRIVED', 'SEATED'), ('ARRIVED', 'CONFIRMED'), ('ARRIVED', 'COMPLETED'), ('ARRIVED', 'CANCELLED'),
    ('LATE', 'ARRIVED'), ('LATE', 'SEATED'), ('LATE', 'CONFIRMED'), ('LATE', 'NO_SHOW'), ('LATE', 'CANCELLED'),
    ('SEATED', 'COMPLETED'), ('SEATED', 'ARRIVED'),
    ('COMPLETED', 'SEATED'),
    ('NO_SHOW', 'ARRIVED'), ('NO_SHOW', 'SEATED'), ('NO_SHOW', 'CONFIRMED'),
    ('FAILED', 'CANCELLED'));
$$;

create or replace function public.op_update_reservation(p_reservation_id uuid, p_patch jsonb) returns jsonb
language plpgsql volatile security definer set search_path = public, app as $$
declare r reservations; old reservations; op operator_users; v_status text := upper(nullif(btrim(coalesce(p_patch ->> 'status', '')), ''));
  v_party integer; v_keep boolean := coalesce(p_patch ->> 'keep_deposit', 'false') = 'true'; money jsonb; c integration_connections;
begin
  select * into r from reservations where id = p_reservation_id for update;
  if not found then raise exception 'Reservation not found.'; end if;
  op := app.require_operator(r.brand_id, r.store_id, 'SHIFT_LEAD');
  old := r;
  if v_status is not null and v_status not in ('CONFIRMED', 'ARRIVED', 'LATE', 'SEATED', 'COMPLETED', 'CANCELLED', 'NO_SHOW') then
    raise exception 'Unknown status.';
  end if;
  if p_patch ? 'party_size' then
    if coalesce(p_patch ->> 'party_size', '') !~ '^\d{1,3}$' or (p_patch ->> 'party_size')::int not between 1 and 50 then
      raise exception 'Party size must be between 1 and 50.';
    end if;
    v_party := (p_patch ->> 'party_size')::int;
  end if;
  if r.status in ('CANCELLED', 'FAILED') and coalesce(v_status, r.status) <> 'CANCELLED' then
    raise exception 'This reservation is %. Make a new one instead.', lower(r.status);
  end if;
  if coalesce(v_status, r.status) in ('CONFIRMED', 'ARRIVED', 'LATE', 'SEATED', 'COMPLETED')
     and (r.status = 'PENDING_PAYMENT' or r.deposit_status = 'DUE') then
    raise exception 'The deposit hasn''t been paid yet, so this table can''t be confirmed or seated. Ask the guest to finish paying, or cancel it.';
  end if;
  if v_status is not null and not app.rsv_transition_ok(r.status, v_status) then
    raise exception 'A % reservation can''t be marked %.', lower(app.rsv_status_label(r.status)), lower(app.rsv_status_label(v_status));
  end if;
  if v_status = 'CANCELLED' and v_keep then
    if r.deposit_status <> 'PAID' then v_keep := false;
    elsif not app.is_operator(r.brand_id, r.store_id, 'STORE_MANAGER') then
      raise exception 'Only a manager can keep a deposit.';
    elsif r.deposit_refundable and r.deposit_refundable_until is not null and now() <= r.deposit_refundable_until then
      raise exception 'The guest can still cancel for free, so the deposit must be refunded.';
    end if;
  end if;
  if r.status = 'CANCELLED' and v_status = 'CANCELLED' then return app.reservation_json(r); end if;

  update reservations set status = coalesce(v_status, status), table_label = coalesce(left(nullif(btrim(p_patch ->> 'table_label'), ''), 40), table_label),
    party_size = coalesce(v_party, party_size), hold_expires_at = case when v_status = 'CANCELLED' then null else hold_expires_at end,
    cancel_reason = case when v_status = 'CANCELLED' then coalesce(left(nullif(btrim(p_patch ->> 'reason'), ''), 200), 'Cancelled by the restaurant') else cancel_reason end,
    deposit_status = case when deposit_status = 'FORFEITED' and coalesce(v_status, status) not in ('NO_SHOW', 'CANCELLED') then 'PAID'
                          when deposit_status = 'PAID' and v_status = 'NO_SHOW' then 'FORFEITED' else deposit_status end
   where id = r.id returning * into r;
  if v_status = 'CANCELLED' then
    update ot_sim_slot_locks set expires_at = least(expires_at, now()) where id = r.ot_slot_lock_id and not used;
    money := app.rsv_settle_deposit(r.id, 'RESTAURANT', v_keep);
    select * into r from reservations where id = r.id;
  end if;
  perform app.audit(r.brand_id, 'RESERVATION_CHANGE', 'OPERATOR', op.id, 'reservations', r.id, 'INTERNAL',
    p_patch || jsonb_build_object('from_status', old.status, 'to_status', r.status, 'deposit', money));
  c := app.connection(r.brand_id, r.store_id, 'OPENTABLE');
  if v_status = 'CANCELLED' then
    perform app.ot_write_change(r, 'cancel');
  elsif c.mode = 'SIMULATED' or (v_party is not null and v_party <> old.party_size) then
    perform app.ot_write_change(r, 'update');
  end if;
  return app.reservation_json(r) || case when money is not null then jsonb_build_object('refund', money) else '{}'::jsonb end;
end $$;

-- ---------------------------------------------------------------------------
-- 10. OPENTABLE · SYNC — never brings a cancelled booking back
-- ---------------------------------------------------------------------------
create or replace function app.ot_state_to_status(p_state text) returns text
language sql immutable as $$
  select case
    when s = '' then null
    when s like '%cancel%' then 'CANCELLED'
    when s like '%noshow%' then 'NO_SHOW'
    when s like '%finish%' or s like '%complete%' or s = 'done' or s like '%paid%' then 'COMPLETED'
    when s like '%seat%' then 'SEATED'
    when s like '%arriv%' then 'ARRIVED'
    when s like '%late%' then 'LATE'
    when s in ('pending', 'requested', 'request', 'waitlist') then 'REQUESTED'
    when s like '%confirm%' or s like '%book%' then 'CONFIRMED'
    else null end
  from (select lower(regexp_replace(coalesce(p_state, ''), '[^A-Za-z]', '', 'g')) as s) x;
$$;

create or replace function app.ot_upsert(p_store uuid, rec jsonb) returns text
language plpgsql volatile security definer set search_path = public, app as $$
declare s stores; r reservations; v_status text; new_status text; v_cust uuid; v_ver integer := coalesce(app.rsv_int(rec, 'version', 0), 0);
  v_start timestamptz; v_party integer;
begin
  select * into s from stores where id = p_store;
  v_status := app.ot_state_to_status(rec ->> 'state');
  begin v_start := (rec ->> 'dateTime')::timestamptz; exception when others then v_start := null; end;
  v_party := app.rsv_int(rec, 'partySize', null);
  select * into r from reservations where store_id = p_store and ot_reservation_id = rec ->> 'id' for update;
  if not found and nullif(rec ->> 'confirmationNumber', '') is not null then
    select * into r from reservations where store_id = p_store and ot_reservation_id is null
       and ot_confirmation_number = rec ->> 'confirmationNumber' for update;
  end if;
  if not found and v_start is not null then
    -- our own app booking that OpenTable made before its answer reached us: merge, don't duplicate
    select * into r from reservations
     where store_id = p_store and ot_reservation_id is null and source = 'APP' and status = 'REQUESTED'
       and start_at = v_start and party_size = coalesce(v_party, party_size)
       and ((email is not null and lower(email) = lower(rec #>> '{guest,email}'))
            or (phone_10d is not null and phone_10d = app.phone_10d(rec #>> '{guest,phone}')))
     order by created_at limit 1 for update;
  end if;
  if found then
    if v_ver > 0 and v_ver <= r.ot_version and r.ot_reservation_id is not null then return 'same'; end if;
    new_status := case
      when v_status is null then r.status                                              -- unknown OpenTable state: keep ours
      when r.status in ('CANCELLED', 'FAILED') then r.status                           -- never resurrect
      when r.status = 'PENDING_PAYMENT' then r.status
      when r.status in ('COMPLETED', 'NO_SHOW') and v_status in ('REQUESTED', 'CONFIRMED', 'LATE') then r.status
      when r.status <> 'REQUESTED' and v_status = 'REQUESTED' then r.status            -- no downgrade to a request
      else v_status end;
    update reservations set status = new_status,
      party_size = case when r.status in ('CANCELLED', 'FAILED') then party_size else coalesce(v_party, party_size) end,
      start_at = case when r.status in ('CANCELLED', 'FAILED') then start_at else coalesce(v_start, start_at) end,
      duration_minutes = coalesce(app.rsv_int(rec, 'durationMinutes', null), duration_minutes),
      table_label = coalesce(rec ->> 'tableLabel', table_label), ot_version = greatest(v_ver, ot_version), synced_at = now(),
      ot_reservation_id = coalesce(ot_reservation_id, rec ->> 'id'), ot_confirmation_number = coalesce(ot_confirmation_number, rec ->> 'confirmationNumber'),
      cancel_reason = case when new_status = 'CANCELLED' and cancel_reason is null then 'Cancelled on OpenTable' else cancel_reason end,
      deposit_status = case when new_status = 'NO_SHOW' and deposit_status = 'PAID' then 'FORFEITED' else deposit_status end
     where id = r.id returning * into r;
    if r.status = 'CANCELLED' and v_status is not null and v_status not in ('CANCELLED', 'NO_SHOW', 'COMPLETED') then
      perform app.ot_write_change(r, 'cancel');                                        -- OpenTable missed our cancel: send it again
    elsif new_status = 'CANCELLED' and r.deposit_status in ('PAID', 'DUE') then
      perform app.rsv_settle_deposit(r.id, 'OPENTABLE');                               -- cancelled on OpenTable: deposit per policy
    end if;
    return 'updated';
  end if;
  if v_start is null then return 'skipped'; end if;
  select id into v_cust from customers where brand_id = s.brand_id and not is_anonymized
     and (((rec #>> '{guest,email}') is not null and lower(email) = lower(rec #>> '{guest,email}'))
          or ((rec #>> '{guest,phone}') is not null and phone_10d = app.phone_10d(rec #>> '{guest,phone}')))
   order by created_at limit 1;
  insert into reservations (brand_id, store_id, customer_id, first_name, last_name, email, phone_10d, party_size, start_at, duration_minutes,
    status, source, special_request, table_label, ot_reservation_id, ot_confirmation_number, ot_version, synced_at)
  values (s.brand_id, s.id, v_cust, coalesce(rec #>> '{guest,firstName}', ''), coalesce(rec #>> '{guest,lastName}', ''), rec #>> '{guest,email}',
    app.phone_10d(rec #>> '{guest,phone}'), least(greatest(coalesce(v_party, 2), 1), 50), v_start,
    coalesce(app.rsv_int(rec, 'durationMinutes', null), 90), coalesce(v_status, 'CONFIRMED'),
    case lower(coalesce(rec ->> 'origin', '')) when 'phone' then 'PHONE' when 'walkin' then 'WALK_IN' when 'app' then 'APP' else 'OPENTABLE' end,
    nullif(rec ->> 'notes', ''), rec ->> 'tableLabel', rec ->> 'id', rec ->> 'confirmationNumber', v_ver, now());
  return 'created';
end $$;

create or replace function public.opentable_ingest(p_store_id uuid, p_records jsonb, p_cursor timestamptz default null) returns jsonb
language plpgsql volatile security definer set search_path = public, app as $$
declare s stores; rec jsonb; res text; n_new integer := 0; n_upd integer := 0;
begin
  select * into s from stores where id = p_store_id;
  if not found then raise exception 'Unknown location.'; end if;
  perform app.rsv_lock_store(s.id);
  for rec in select value from jsonb_array_elements(case when jsonb_typeof(p_records) = 'array' then p_records else '[]'::jsonb end) loop
    continue when jsonb_typeof(rec) <> 'object' or nullif(rec ->> 'id', '') is null;
    res := app.ot_upsert(s.id, rec);
    if res = 'created' then n_new := n_new + 1; elsif res = 'updated' then n_upd := n_upd + 1; end if;
  end loop;
  insert into integration_sync_state (store_id, provider, last_sync_at, cursor_at) values (s.id, 'OPENTABLE', now(), coalesce(p_cursor, now()))
  on conflict (store_id, provider) do update set last_sync_at = now(), cursor_at = coalesce(p_cursor, integration_sync_state.cursor_at);
  perform public.integration_report(s.brand_id, s.id, 'OPENTABLE', 'SYNC', true, format('Synced: %s new, %s changed.', n_new, n_upd),
    jsonb_build_object('created', n_new, 'updated', n_upd));
  return jsonb_build_object('created', n_new, 'updated', n_upd);
end $$;

create or replace function app.opentable_sync(p_store uuid) returns jsonb
language plpgsql volatile security definer set search_path = public, app as $$
declare s stores; c integration_connections; ss integration_sync_state; rec record; recs jsonb := '[]'::jsonb; req bigint; x reservations; n_stuck integer := 0;
begin
  select * into s from stores where id = p_store;
  c := app.connection(s.brand_id, s.id, 'OPENTABLE');
  if c.id is null or c.mode = 'OFF' then return jsonb_build_object('skipped', true); end if;
  select * into ss from integration_sync_state where store_id = s.id and provider = 'OPENTABLE';
  if c.mode = 'SIMULATED' then
    perform app.rsv_lock_store(s.id);
    perform app.ot_sim_tick(s.id);
    for rec in select * from ot_sim_reservations where store_id = s.id and updated_at > coalesce(ss.cursor_at, '-infinity'::timestamptz) order by updated_at loop
      recs := recs || jsonb_build_object('id', rec.ot_reservation_id, 'confirmationNumber', rec.confirmation_number, 'version', rec.version,
        'state', rec.state, 'partySize', rec.party_size, 'dateTime', rec.start_at, 'durationMinutes', extract(epoch from rec.end_at - rec.start_at)::int / 60,
        'guest', rec.guest, 'notes', rec.notes, 'tableLabel', (select label from ot_sim_tables where id = rec.table_id), 'origin', rec.origin,
        'updatedAt', rec.updated_at);
    end loop;
    return public.opentable_ingest(s.id, recs, coalesce((select max(updated_at) from ot_sim_reservations where store_id = s.id), ss.cursor_at));
  end if;
  -- live: an app booking OpenTable never answered for 15 minutes is failed (and any deposit refunded)
  for x in select * from reservations where store_id = s.id and status = 'REQUESTED' and source = 'APP' and ot_reservation_id is null
             and updated_at < now() - interval '15 minutes' for update skip locked loop
    perform app.reservation_mark_failed(x.id, 'OpenTable didn''t confirm this in time. Please call the restaurant or pick another time.');
    n_stuck := n_stuck + 1;
  end loop;
  insert into integration_sync_state (store_id, provider, last_sync_at) values (s.id, 'OPENTABLE', now())
  on conflict (store_id, provider) do update set last_sync_at = now();
  req := app.call_function('opentable-sync', jsonb_build_object('store_id', s.id, 'brand_id', s.brand_id, 'since', ss.cursor_at));
  if req is null then
    perform public.integration_report(s.brand_id, s.id, 'OPENTABLE', 'SYNC', false, 'Edge Functions are not set up yet (see docs/INTEGRATIONS.md).');
  end if;
  return jsonb_build_object('queued', req is not null, 'requests_timed_out', n_stuck);
end $$;

create or replace function public.op_sync_opentable(p_store_id uuid) returns jsonb
language plpgsql volatile security definer set search_path = public, app as $$
declare s stores;
begin
  select * into s from stores where id = p_store_id;
  if not found then raise exception 'Unknown location.'; end if;
  perform app.require_operator(s.brand_id, s.id, 'SHIFT_LEAD');
  return app.opentable_sync(s.id);
end $$;

-- ---------------------------------------------------------------------------
-- 11. grants
-- ---------------------------------------------------------------------------
revoke execute on function app.rsv_int(jsonb, text, integer), app.rsv_is_clock(text), app.rsv_time_in(time, text, text),
  app.rsv_day_match(jsonb, date), app.rsv_money(integer), app.rsv_policy_text(integer, boolean, timestamptz, integer, text),
  app.rsv_status_label(text), app.rsv_lock_store(uuid), app.store_hours_window(uuid, date), app.store_open_at(uuid, timestamptz),
  app.rsv_service_window(uuid, jsonb, date), app.rsv_slot_error(uuid, jsonb, timestamptz, boolean),
  app.reservation_cover(uuid, uuid, integer, timestamptz, text), app.rsv_events_on(jsonb, date),
  app.queue_deposit_refund(uuid, text), app.rsv_settle_deposit(uuid, text, boolean), app.reservation_mark_failed(uuid, text),
  app.rsv_claim_ot_id(uuid, uuid, text), app.rsv_transition_ok(text, text), app.ot_state_to_status(text),
  app.ot_sim_availability(uuid, date, integer, jsonb), app.store_state(uuid), app.reservation_json(reservations),
  app.ot_commit(uuid), app.reservation_after_payment(uuid, boolean, payment_checkout_sessions), app.ot_write_change(reservations, text),
  app.ot_upsert(uuid, jsonb), app.opentable_sync(uuid)
  from public, anon, authenticated;

revoke execute on function public.reservation_cover(uuid, integer, timestamptz, text) from public;
grant execute on function public.reservation_cover(uuid, integer, timestamptz, text) to anon, authenticated;

revoke execute on function public.opentable_booking_result(uuid, boolean, text, text, text, jsonb), public.opentable_ingest(uuid, jsonb, timestamptz)
  from public, anon, authenticated;
grant execute on function public.opentable_booking_result(uuid, boolean, text, text, text, jsonb), public.opentable_ingest(uuid, jsonb, timestamptz)
  to service_role;

revoke execute on function public.reservation_availability(uuid, date, integer), public.book_reservation(jsonb), public.my_reservations(uuid, text),
  public.get_reservation(uuid, text), public.cancel_reservation(uuid, text, text) from public;
grant execute on function public.reservation_availability(uuid, date, integer), public.book_reservation(jsonb), public.my_reservations(uuid, text),
  public.get_reservation(uuid, text), public.cancel_reservation(uuid, text, text) to anon, authenticated;

revoke execute on function public.op_reservations(uuid, date, integer), public.op_update_reservation(uuid, jsonb), public.op_sync_opentable(uuid),
  public.op_set_store_hours(uuid, jsonb) from public, anon;
grant execute on function public.op_reservations(uuid, date, integer), public.op_update_reservation(uuid, jsonb), public.op_sync_opentable(uuid),
  public.op_set_store_hours(uuid, jsonb) to authenticated;
