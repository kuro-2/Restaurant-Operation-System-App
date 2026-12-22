-- =============================================================================
-- Review fixes (money, reservations, security, The Cut). Every function here replaces the latest
-- definition from 20261222000100..400; nothing earlier is edited.
--
--  F1  Toast-page tip: verification.amount_cents is the amount charged WITHOUT the tip, tip_cents is the
--      tip. The tip is no longer taken off a second time (a tipped order was cancelled as a mismatch).
--      Payment intents, late payments and mismatch / booking-failed refunds record amount + tip, so a
--      refund of a paid order gives the tip back too.
--  F2  customer_boot stores[].state: checkout_mode ('OFF'|'SIMULATED'|'SANDBOX'|'PRODUCTION') and
--      pay_at_counter (true only with checkout OFF at a pickup store).
--  F3  The Cut is invitation-only: member_invitations, op_invite_member, op_member_invitations,
--      activate_membership; customers.membership_status / membership_since; my_profile.membership.
--  F4  op_orders: ACTIVE oldest promise first (coalesce(promised_at, placed_at)), up to 200 (default 200),
--      money fields null below STORE_MANAGER. p_envelope => true returns {orders, has_more, limit}.
--  F5  op_create_refund: below STORE_MANAGER at most $20 refunded per order in total (make-good points
--      capped at 2,000); managers up to what was captured.
--  F6  op_update_reservation / op_create_reservation: sent_to_opentable; op_sync_opentable:
--      {ok, skipped, queued, message}; live walk-ins are sent to OpenTable (book, staff_booking=true).
--  F7  op_reservations: null p_from = the store's business date; result carries date + timezone.
--  F8  OpenTable dedupe: ot_upsert matches partner_reference (our reservation id) first; a match on our
--      FAILED / CANCELLED booking gets the OpenTable id and is cancelled there, never re-inserted.
--  F9  Snooze 999 ("rest of day") ends at 4 AM after the CURRENT business day.
--  F10 Service day for covers / events = the day whose service window holds the slot.
--  Events: a ticketed event running at the time is charged even without event_id; with one, the price
--      is greatest(event, rule, base) unless the event says replaces_cover; event capacity is enforced.
--  POS: no second Toast write while one is in flight (SENT < 2 min) or after ACCEPTED; retry only from
--      FAILED_POS_HANDOFF or a stale SENT.
--  OpenTable-sync cancel: a restaurant-side cancel refunds; only a guest cancel follows the policy.
--  Deposit paid with the wrong amount: REFUND_PENDING / REFUNDED with 'Payment amount didn''t match'.
--  Security: toast_loyalty_request / ingest_toast_webhook are service-role only; every public function
--      not on the client allow-list loses EXECUTE for anon / authenticated (and new ones start closed).
--  Abuse: guest sessions capped per phone (3/day) and per brand (60/min without a fingerprint);
--      guest bookings capped per phone / email (3 upcoming) and per store window from new sessions;
--      event inquiries over 20 per 10 minutes per brand are HELD; staff notifications are digested.
--  op_store_controls gains brand_id.
-- =============================================================================

-- ---------------------------------------------------------------------------
-- 1. columns and tables
-- ---------------------------------------------------------------------------
alter table orders add column if not exists pos_sent_at timestamptz;          -- last Toast write sent (in-flight guard)

alter table customers add column if not exists membership_status text not null default 'NONE';
alter table customers add column if not exists membership_since timestamptz;
do $$ begin
  if not exists (select 1 from pg_constraint where conname = 'customers_membership_status_chk') then
    alter table customers add constraint customers_membership_status_chk check (membership_status in ('ACTIVE', 'NONE'));
  end if;
end $$;
-- PCD members who joined before invitations existed stay members
update customers set membership_status = 'ACTIVE', membership_since = coalesce(membership_since, created_at)
 where brand_id in (select id from brands where slug = 'pcd') and auth_user_id is not null and not is_anonymized
   and membership_status <> 'ACTIVE';

alter table privacy_erasure_and_audit_logs drop constraint if exists privacy_erasure_and_audit_logs_event_domain_check;
alter table privacy_erasure_and_audit_logs add constraint privacy_erasure_and_audit_logs_event_domain_check check (event_domain in (
  'GDPR_CCPA_ERASURE', 'OPERATOR_STOCK_86', 'OPERATOR_REFUND', 'PROMO_APPROVAL', 'LOYALTY_ADJUST', 'THEME_PUBLISH', 'FRAUD_BLOCK',
  'POS_FALLBACK_RETRY', 'MENU_CHANGE', 'TEAM_CHANGE', 'APP_CONFIG_SAVED', 'INTEGRATION_CHANGE', 'RESERVATION_CHANGE', 'PAYMENT_EVENT',
  'EVENT_INQUIRY', 'MEMBERSHIP'));

alter table event_inquiries drop constraint if exists event_inquiries_status_check;
alter table event_inquiries add constraint event_inquiries_status_check check (status in ('NEW', 'CONTACTED', 'BOOKED', 'CLOSED', 'HELD'));
alter table event_inquiries add column if not exists notified_at timestamptz;   -- included in a staff notification
update event_inquiries set notified_at = created_at where notified_at is null;

create table if not exists member_invitations (
  id uuid primary key default gen_random_uuid(),
  brand_id uuid not null references brands(id) on delete cascade,
  email text not null check (email = lower(email)),
  code_hash text not null,
  name text,
  invited_by uuid,
  expires_at timestamptz not null,
  used_at timestamptz,
  customer_id uuid,
  created_at timestamptz not null default now(),
  unique (brand_id, id),
  unique (brand_id, code_hash),
  constraint member_invitations_customer_fk foreign key (brand_id, customer_id) references customers (brand_id, id) on delete set null (customer_id),
  constraint member_invitations_operator_fk foreign key (brand_id, invited_by) references operator_users (brand_id, id) on delete set null (invited_by)
);
create index if not exists member_invitations_email_idx on member_invitations (brand_id, email, created_at desc);
call enable_brand_rls('member_invitations');
revoke all on member_invitations from anon, authenticated;

create table if not exists member_activation_attempts (
  id uuid primary key default gen_random_uuid(),
  brand_id uuid not null references brands(id) on delete cascade,
  auth_user_id uuid not null,
  ok boolean not null default false,
  created_at timestamptz not null default now(),
  unique (brand_id, id)
);
create index if not exists member_activation_attempts_idx on member_activation_attempts (brand_id, auth_user_id, created_at desc);
call enable_brand_rls('member_activation_attempts');
revoke all on member_activation_attempts from anon, authenticated;

-- ---------------------------------------------------------------------------
-- 2. F1 + deposit mismatch: checkout_finalize / refund_checkout
-- ---------------------------------------------------------------------------
create or replace function app.checkout_finalize(p_session uuid, p_ok boolean, p_verification jsonb, p_reason text)
returns payment_checkout_sessions
language plpgsql security definer set search_path = public, app as $$
declare cs payment_checkout_sessions; o orders; ok boolean; earn integer; prog loyalty_programs; v_paid integer; v_tip integer;
  v_total integer; mismatch boolean := false; r order_refunds_and_disputes; rv record; x jsonb;
begin
  select * into cs from payment_checkout_sessions where id = p_session for update;
  if not found then return null; end if;

  if p_ok then
    -- amount_cents = what was charged for the session (tip NOT included); tip_cents = the tip on top
    v_paid := nullif(p_verification ->> 'amount_cents', '')::int;
    v_tip := greatest(coalesce(nullif(p_verification ->> 'tip_cents', '')::int, 0), 0);
    if v_paid is null and cs.mode <> 'SIMULATED' then
      if cs.status in ('CREATED', 'OPEN') or cs.late_paid_at is null then
        perform app.log_run(cs.brand_id, cs.store_id, 'TOAST_CHECKOUT', 'CHECKOUT_VERIFY', false, cs.mode,
          'Toast said paid but sent no amount, so the payment is not accepted yet.', jsonb_build_object('session_ref', cs.session_ref, 'verification', p_verification));
      end if;
      return cs;
    end if;
    v_paid := coalesce(v_paid, cs.amount_cents);
    -- everything the guest's card was charged: total_cents when Toast says it, else amount + tip
    v_total := coalesce(nullif(p_verification ->> 'total_cents', '')::int, v_paid + v_tip);
    mismatch := v_paid <> cs.amount_cents;
    if mismatch and v_tip > 0 and v_paid - v_tip = cs.amount_cents and nullif(p_verification ->> 'total_cents', '') is null then
      -- older callers sent amount_cents with the tip already in it: same payment, counted once
      mismatch := false;
      v_total := v_paid;
      v_paid := v_paid - v_tip;
    end if;
  end if;

  -- already finished
  if cs.status = 'PAID' then return cs; end if;
  if cs.status in ('FAILED', 'CANCELLED', 'EXPIRED') then
    if p_ok and cs.late_paid_at is null then
      update payment_checkout_sessions set late_paid_at = now(), late_amount_cents = v_total,
        provider_payment_id = coalesce(p_verification ->> 'payment_id', provider_payment_id),
        verification = coalesce(verification, '{}'::jsonb) || jsonb_build_object('late', p_verification), updated_at = now()
       where id = cs.id returning * into cs;
      perform app.log_run(cs.brand_id, cs.store_id, 'TOAST_CHECKOUT', 'LATE_PAYMENT', false, cs.mode,
        format('Toast took %s on checkout %s after it had %s. Refunding it.', app.fmt_cents(v_total), cs.session_ref, lower(cs.status)),
        jsonb_build_object('session_ref', cs.session_ref, 'verification', p_verification));
      if cs.purpose = 'RESERVATION_DEPOSIT' then
        perform app.reservation_after_payment(cs.reservation_id, true, cs);   -- the reservation flow queues its own deposit refund
      end if;
      if not app.checkout_has_refund(cs.id) then
        r := app.refund_checkout(cs.id, v_total, 'LATE_PAYMENT', 'Paid after the checkout ' || lower(cs.status));
      end if;
      perform app.outbox(cs.brand_id, case when cs.order_id is not null then 'ORDER' else 'PAYMENT' end, coalesce(cs.order_id, cs.id),
        'order.lifecycle.events', 'payment.late', jsonb_build_object('session_ref', cs.session_ref, 'amount_cents', v_total, 'refund_id', r.id));
      select * into cs from payment_checkout_sessions where id = cs.id;
    end if;
    return cs;
  end if;

  -- an order that moved on without this payment (e.g. cancelled by staff) is treated as late
  if p_ok and cs.purpose = 'ORDER' then
    select * into o from orders where id = cs.order_id for update;
    if o.status <> 'PENDING_PAYMENT' then
      update payment_checkout_sessions set status = 'CANCELLED', failure_reason = 'The order was cancelled before payment arrived.', updated_at = now()
       where id = cs.id;
      return app.checkout_finalize(cs.id, true, p_verification, null);
    end if;
  end if;

  if p_ok and mismatch then
    update payment_checkout_sessions set status = 'FAILED', verification = p_verification, late_amount_cents = v_total,
      failure_reason = 'The amount paid did not match, so it is being refunded.',
      provider_payment_id = coalesce(p_verification ->> 'payment_id', provider_payment_id), updated_at = now()
     where id = cs.id returning * into cs;
    perform app.log_run(cs.brand_id, cs.store_id, 'TOAST_CHECKOUT', 'CHECKOUT_VERIFY', false, cs.mode,
      format('Toast took %s but %s was due on checkout %s. Refunding it.', app.fmt_cents(v_paid), app.fmt_cents(cs.amount_cents), cs.session_ref),
      jsonb_build_object('session_ref', cs.session_ref, 'verification', p_verification));
    if cs.purpose = 'ORDER' then
      update orders set status = 'CANCELLED' where id = cs.order_id and status = 'PENDING_PAYMENT';
      perform app.order_event(o.brand_id, o.id, 'PENDING_PAYMENT', 'CANCELLED', 'SYSTEM', null, 'Paid amount did not match');
      perform app.order_unwind(o.id);
    end if;
    if not app.checkout_has_refund(cs.id) then
      r := app.refund_checkout(cs.id, v_total, 'PAYMENT_MISMATCH', 'Paid ' || app.fmt_cents(v_total) || ', due ' || app.fmt_cents(cs.amount_cents));
    else
      select * into r from order_refunds_and_disputes where checkout_session_id = cs.id order by created_at desc limit 1;
    end if;
    if cs.purpose = 'RESERVATION_DEPOSIT' then
      -- money was taken and is going back: the booking says so (not "never paid")
      update reservations set
        status = case when status = 'PENDING_PAYMENT' then 'CANCELLED' else status end,
        cancel_reason = case when status = 'PENDING_PAYMENT' then 'Payment amount didn''t match' else cancel_reason end,
        deposit_status = case when r.psp_refund_status in ('SUCCEEDED', 'NOT_APPLICABLE') then 'REFUNDED' else 'REFUND_PENDING' end,
        hold_expires_at = null
       where id = cs.reservation_id and deposit_status in ('DUE', 'VOID', 'PAID');
      update ot_sim_slot_locks set expires_at = least(expires_at, now())
       where id = (select ot_slot_lock_id from reservations where id = cs.reservation_id) and not used;
    end if;
    perform app.outbox(cs.brand_id, case when cs.order_id is not null then 'ORDER' else 'PAYMENT' end, coalesce(cs.order_id, cs.id),
      'order.lifecycle.events', 'payment.mismatch', jsonb_build_object('session_ref', cs.session_ref, 'paid_cents', v_total, 'due_cents', cs.amount_cents));
    select * into cs from payment_checkout_sessions where id = cs.id;
    return cs;
  end if;

  update payment_checkout_sessions set status = case when p_ok then 'PAID' when p_reason = 'EXPIRED' then 'EXPIRED'
                                                     when p_reason = 'CANCELLED' then 'CANCELLED' else 'FAILED' end,
    paid_at = case when p_ok then now() end, verification = p_verification, failure_reason = case when p_ok then null else p_reason end,
    provider_payment_id = coalesce(p_verification ->> 'payment_id', provider_payment_id), updated_at = now()
   where id = cs.id returning * into cs;
  perform app.log_run(cs.brand_id, cs.store_id, 'TOAST_CHECKOUT', 'CHECKOUT_VERIFY', p_ok, cs.mode,
    case when p_ok then 'Payment verified for ' || app.fmt_cents(v_total) || case when v_tip > 0 then ' (' || app.fmt_cents(v_tip) || ' tip)' else '' end || '.'
         else 'Payment not completed: ' || coalesce(p_reason, '?') end,
    jsonb_build_object('session_ref', cs.session_ref, 'verification', p_verification));

  if cs.purpose = 'ORDER' then
    select * into o from orders where id = cs.order_id for update;
    if p_ok then
      update payment_intents set status = 'CAPTURED', captured_at = now(), amount_cents = v_total,
        psp_reference = coalesce(p_verification ->> 'payment_id', cs.session_ref),
        method_label = coalesce(p_verification #>> '{card,label}', method_label)
       where order_id = o.id and provider = 'TOAST' and status = 'REQUIRES_ACTION';
      -- the kitchen clock starts now (Toast: openedDate = promisedDate)
      update orders set status = 'RECEIVED', placed_at = now(),
        promised_at = case when is_scheduled then promised_at else now() + make_interval(mins => quoted_ready_minutes) end,
        opened_date = case when is_scheduled then opened_date else now() + make_interval(mins => quoted_ready_minutes) end
       where id = o.id and status = 'PENDING_PAYMENT';
      perform app.order_event(o.brand_id, o.id, 'PENDING_PAYMENT', 'RECEIVED', 'SYSTEM', null, 'Payment verified by Toast');
      perform app.outbox(o.brand_id, 'ORDER', o.id, 'order.lifecycle.events', 'order.created',
        jsonb_build_object('order_number', o.order_number, 'store_id', o.store_id, 'total_cents', o.total_cents, 'external_id', o.external_id));
      for x in select value from jsonb_array_elements(coalesce(o.applied_offers, '[]'::jsonb)) loop
        insert into promo_redemptions (brand_id, promo_campaign_id, order_id, customer_id, discount_cents)
        select o.brand_id, pc.id, o.id, o.customer_id, greatest(coalesce((x ->> 'discount_cents')::int, 0), 0)
          from promotional_campaigns pc where pc.brand_id = o.brand_id and pc.id = nullif(x ->> 'id', '')::uuid
        on conflict do nothing;
      end loop;
      if o.promo_campaign_id is not null then
        insert into promo_redemptions (brand_id, promo_campaign_id, order_id, customer_id, discount_cents)
        values (o.brand_id, o.promo_campaign_id, o.id, o.customer_id, o.discount_cents) on conflict do nothing;
      end if;
      perform app.settle_reward_hold(o.id, true);   -- paid: points are spent
      ok := app.pos_handoff(o.id);                  -- Toast WRITE
      if o.customer_id is null then
        select * into prog from loyalty_programs where brand_id = o.brand_id and is_active;
        if coalesce(prog.earn_on_guest_orders, true) then
          earn := coalesce((app.loyalty_points_for_order(o.id) ->> 'points')::int, 0);
          update orders set shadow_points_earned = earn where id = o.id;
        end if;
      end if;
    else
      update payment_intents set status = 'FAILED' where order_id = o.id and provider = 'TOAST' and status = 'REQUIRES_ACTION';
      update orders set status = 'CANCELLED' where id = o.id and status = 'PENDING_PAYMENT';
      if o.status = 'PENDING_PAYMENT' then
        perform app.order_event(o.brand_id, o.id, 'PENDING_PAYMENT', 'CANCELLED', 'SYSTEM', null, 'Payment not completed');
      end if;
      perform app.order_unwind(o.id);
    end if;
  elsif cs.purpose = 'RESERVATION_DEPOSIT' then
    perform app.reservation_after_payment(cs.reservation_id, p_ok, cs);
    if p_ok then
      -- paid but no table (slot gone / booking refused): the deposit goes back
      select status into rv from reservations where id = cs.reservation_id;
      if rv.status in ('CANCELLED', 'FAILED') and not app.checkout_has_refund(cs.id) then
        perform app.refund_checkout(cs.id, v_total, 'BOOKING_FAILED', 'Deposit paid but the table could not be booked');
        select * into cs from payment_checkout_sessions where id = cs.id;
      end if;
    end if;
  end if;
  return cs;
end $$;

-- the default refund of a checkout gives back everything charged, tip included
create or replace function app.refund_checkout(p_session uuid, p_amount integer, p_reason text, p_note text default null)
returns order_refunds_and_disputes
language plpgsql security definer set search_path = public, app as $$
declare cs payment_checkout_sessions; r order_refunds_and_disputes; v_amount integer; pi payment_intents;
begin
  select * into cs from payment_checkout_sessions where id = p_session;
  if not found then raise exception 'Checkout not found.'; end if;
  select * into r from order_refunds_and_disputes where brand_id = cs.brand_id and auto_key = 'checkout:' || cs.id;
  if found then return r; end if;
  v_amount := coalesce(p_amount, cs.late_amount_cents,
    (cs.verification ->> 'amount_cents')::int + greatest(coalesce(nullif(cs.verification ->> 'tip_cents', '')::int, 0), 0),
    cs.amount_cents);
  if v_amount <= 0 then raise exception 'Nothing was paid on this checkout.'; end if;
  if cs.purpose = 'ORDER' then
    -- make sure the money Toast took is on the order's record before giving it back
    select * into pi from payment_intents where order_id = cs.order_id and provider = 'TOAST' order by created_at desc limit 1;
    if pi.id is null then
      insert into payment_intents (brand_id, order_id, provider, method_label, amount_cents, status, psp_reference, captured_at)
      values (cs.brand_id, cs.order_id, 'TOAST', coalesce(cs.verification #>> '{card,label}', 'Toast checkout'), v_amount, 'CAPTURED',
        coalesce(cs.provider_payment_id, cs.session_ref), now());
    elsif pi.status not in ('CAPTURED', 'PARTIALLY_REFUNDED', 'REFUNDED') then
      update payment_intents set status = 'CAPTURED', amount_cents = v_amount, captured_at = now(),
        psp_reference = coalesce(cs.provider_payment_id, cs.session_ref) where id = pi.id;
    end if;
    r := app.refund_create(cs.brand_id, cs.store_id, cs.order_id, cs.id, null, v_amount, 'FULL', p_reason, p_note, null, 'checkout:' || cs.id);
  else
    r := app.refund_create(cs.brand_id, cs.store_id, null, cs.id, cs.reservation_id, v_amount, 'FULL', p_reason, p_note, null, 'checkout:' || cs.id);
  end if;
  update payment_checkout_sessions set refund_id = r.id, updated_at = now() where id = cs.id;
  return r;
end $$;

-- ---------------------------------------------------------------------------
-- 3. F2: store state carries how the guest pays
-- ---------------------------------------------------------------------------
create or replace function app.store_state(p_store uuid) returns jsonb
language plpgsql stable security definer set search_path = public, app as $$
declare s stores; h store_hours; local_ts timestamp; open_now boolean := false; reason text := null;
  load_now integer := 0; rules store_capacity_throttling_rules; eta integer; v_checkout text;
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
  v_checkout := coalesce(app.checkout_required(s.brand_id, s.id), 'OFF');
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
    'active_orders', load_now,
    'checkout_mode', v_checkout,
    'pay_at_counter', v_checkout = 'OFF' and 'PICKUP' = any(s.fulfillment_modes));
end $$;

-- ---------------------------------------------------------------------------
-- 4. F3: The Cut, by invitation only
-- ---------------------------------------------------------------------------
create or replace function public.my_profile(p_brand_id uuid) returns jsonb
language plpgsql stable security definer set search_path = public, app as $$
declare c customers; acct loyalty_accounts; lp loyalty_programs; tp integer; nxt jsonb;
begin
  select * into c from customers where id = app.current_customer_id(p_brand_id);
  if not found then return null; end if;
  select * into acct from loyalty_accounts where brand_id = p_brand_id and customer_id = c.id;
  select * into lp from loyalty_programs where brand_id = p_brand_id and is_active;
  if acct.id is not null and lp.id is not null then
    tp := app.tier_points(acct, lp);
    select t into nxt from jsonb_array_elements(lp.tiers_jsonb) t where (t ->> 'threshold')::int > tp order by (t ->> 'threshold')::int limit 1;
  end if;
  return jsonb_build_object(
    'id', c.id, 'first_name', c.first_name, 'last_name', c.last_name, 'email', c.email, 'phone', c.phone_10d,
    'postal_code', c.postal_code, 'allergens', c.allergen_profile, 'preferred_store_id', c.preferred_store_id,
    'referral_code', c.referral_code, 'birthday', c.birthday, 'anniversary', c.anniversary, 'dietary_notes', c.dietary_notes,
    'marketing_email', c.marketing_email, 'marketing_sms', c.marketing_sms, 'member_since', c.created_at,
    'membership', jsonb_build_object('status', case when c.membership_status = 'ACTIVE' then 'ACTIVE' else 'NONE' end,
                                     'since', case when c.membership_status = 'ACTIVE' then c.membership_since end),
    'loyalty', case when acct.id is null then null else jsonb_build_object(
        'account_id', acct.id, 'balance', acct.points_balance, 'held', acct.points_held,
        'available', acct.points_balance - acct.points_held, 'lifetime', acct.lifetime_points, 'tier', acct.tier,
        'tier_info', app.tier_info(lp, acct.tier), 'tier_points', tp, 'next_tier', nxt,
        'to_next_tier', case when nxt is null then null else (nxt ->> 'threshold')::int - tp end,
        'dollar_value_cents', case when coalesce(lp.redeem_points_per_dollar, 0) > 0
                                   then floor((acct.points_balance - acct.points_held) * 100.0 / lp.redeem_points_per_dollar)::int else 0 end,
        'member_id', acct.toast_loyalty_identifier,
        'ledger', (select coalesce(jsonb_agg(x order by x.created_at desc), '[]'::jsonb) from (
            select l.entry_type, l.points_delta, l.held_delta, l.balance_after, l.reason, l.created_at
              from loyalty_ledger_entries l where l.loyalty_account_id = acct.id order by l.created_at desc limit 25) x)) end,
    'vouchers', public.my_vouchers(p_brand_id),
    'favorites', (select coalesce(jsonb_agg(catalog_item_id), '[]'::jsonb) from customer_favorites where customer_id = c.id),
    'consents', (select coalesce(jsonb_object_agg(channel, consent_action), '{}'::jsonb) from (
        select distinct on (channel) channel, consent_action from customer_consent_ledger
         where customer_id = c.id order by channel, recorded_at desc) z),
    'wallet_passes', (select coalesce(jsonb_agg(jsonb_build_object('platform', platform, 'serial', pass_serial_number,
        'points', last_synced_points, 'is_active', is_active)), '[]'::jsonb) from customer_wallet_passes where customer_id = c.id),
    'gift_cards', (select coalesce(jsonb_agg(jsonb_build_object('id', id, 'last4', card_last4, 'balance_cents', current_balance_cents,
        'status', status)), '[]'::jsonb) from gift_cards where owner_customer_id = c.id),
    'referrals', (select count(*) from customer_referrals where referrer_customer_id = c.id and reward_status = 'REWARDED'));
end $$;

-- 6 characters, no look-alikes (0/O, 1/I/L)
create or replace function app.member_code() returns text
language plpgsql volatile set search_path = public, app, extensions as $$
declare a text := 'ABCDEFGHJKMNPQRSTUVWXYZ23456789'; b bytea := gen_random_bytes(6); v text := ''; i integer;
begin
  for i in 0..5 loop v := v || substr(a, (get_byte(b, i) % length(a)) + 1, 1); end loop;
  return v;
end $$;

create or replace function app.member_code_hash(p_code text) returns text
language sql immutable set search_path = public, app, extensions as $$
  select app.sha256_hex('cut:' || upper(regexp_replace(coalesce(p_code, ''), '[^A-Za-z0-9]', '', 'g')));
$$;

-- Store manager and up: invite a guest to The Cut. The code is returned once and never again.
create or replace function public.op_invite_member(p_brand_id uuid, p_email text, p_name text default null) returns jsonb
language plpgsql security definer set search_path = public, app, extensions as $$
declare op operator_users; v_email text := lower(nullif(btrim(coalesce(p_email, '')), '')); v_name text := left(nullif(btrim(coalesce(p_name, '')), ''), 120);
  v_code text; inv member_invitations; i integer := 0;
begin
  op := app.require_operator(p_brand_id, null, 'STORE_MANAGER');
  if v_email is null then raise exception 'Enter the guest''s email.'; end if;
  if length(v_email) > 200 or v_email !~ '^[^@\s]+@[^@\s]+\.[^@\s]+$' then raise exception 'That email doesn''t look right.'; end if;
  if exists (select 1 from customers where brand_id = p_brand_id and lower(email) = v_email and membership_status = 'ACTIVE' and not is_anonymized) then
    raise exception 'That guest is already a member.';
  end if;
  if (select count(*) from member_invitations where brand_id = p_brand_id and created_at > now() - interval '1 day') >= 200 then
    raise exception 'That''s a lot of invitations for one day. Please try again tomorrow.';
  end if;
  loop
    v_code := app.member_code();
    exit when not exists (select 1 from member_invitations where brand_id = p_brand_id and code_hash = app.member_code_hash(v_code));
    i := i + 1;
    if i > 20 then raise exception 'Could not make a code. Please try again.'; end if;
  end loop;
  -- one open invitation per email: a new one replaces the old
  update member_invitations set expires_at = now() where brand_id = p_brand_id and email = v_email and used_at is null and expires_at > now();
  insert into member_invitations (brand_id, email, code_hash, name, invited_by, expires_at)
  values (p_brand_id, v_email, app.member_code_hash(v_code), v_name, op.id, now() + interval '30 days')
  returning * into inv;
  perform app.audit(p_brand_id, 'MEMBERSHIP', 'OPERATOR', op.id, 'member_invitations', inv.id, 'INTERNAL',
    jsonb_build_object('action', 'invite', 'email', v_email, 'expires_at', inv.expires_at));
  return jsonb_build_object('id', inv.id, 'email', inv.email, 'name', inv.name, 'code', v_code, 'expires_at', inv.expires_at);
end $$;

create or replace function public.op_member_invitations(p_brand_id uuid) returns jsonb
language plpgsql stable security definer set search_path = public, app as $$
declare op operator_users;
begin
  op := app.require_operator(p_brand_id, null, 'STORE_MANAGER');
  return jsonb_build_object('invitations', (select coalesce(jsonb_agg(jsonb_build_object(
      'id', i.id, 'email', i.email, 'name', i.name, 'invited_by', o.display_name, 'created_at', i.created_at,
      'expires_at', i.expires_at, 'used_at', i.used_at, 'customer_id', i.customer_id,
      'status', case when i.used_at is not null then 'USED' when i.expires_at <= now() then 'EXPIRED' else 'PENDING' end)
      order by i.created_at desc), '[]'::jsonb)
    from (select * from member_invitations where brand_id = p_brand_id order by created_at desc limit 500) i
    left join operator_users o on o.id = i.invited_by));
end $$;

-- Guest (signed in): turn the account into a member with the invitation code. The account's email must be
-- the invited one. Safe to repeat. A wrong code is counted (5 an hour) and answered with the profile
-- unchanged plus activation_error (not an exception, so the count survives).
create or replace function public.activate_membership(p_code text) returns jsonb
language plpgsql security definer set search_path = public, app, extensions as $$
declare v_uid uuid := auth.uid(); v_brand uuid := app.current_brand_id(); v_email text; c customers; inv member_invitations; n integer;
begin
  if v_uid is null then raise exception 'Sign in first.'; end if;
  if v_brand is null or not exists (select 1 from brands where id = v_brand) then raise exception 'Pick a restaurant first.'; end if;
  select lower(email) into v_email from auth.users where id = v_uid;
  perform pg_advisory_xact_lock(hashtextextended('pcd-cut:' || v_brand::text || ':' || v_uid::text, 0));
  select * into c from customers where brand_id = v_brand and auth_user_id = v_uid;
  if c.id is not null and c.membership_status = 'ACTIVE' then return public.my_profile(v_brand); end if;
  select count(*) into n from member_activation_attempts
   where brand_id = v_brand and auth_user_id = v_uid and not ok and created_at > now() - interval '1 hour';
  if n >= 5 then raise exception 'Too many tries. Please wait an hour and try your code again.'; end if;

  select * into inv from member_invitations
   where brand_id = v_brand and code_hash = app.member_code_hash(p_code) and email = v_email for update;
  if inv.id is not null and inv.used_at is not null and (c.id is null or inv.customer_id is distinct from c.id) then
    raise exception 'That invitation has already been used.';
  end if;
  if inv.id is not null and inv.used_at is null and inv.expires_at <= now() then
    raise exception 'That invitation has expired. Ask the restaurant for a new one.';
  end if;
  if c.id is null then
    perform public.ensure_customer_profile(v_brand, inv.name);
    select * into c from customers where brand_id = v_brand and auth_user_id = v_uid;
  end if;
  if inv.id is null then
    insert into member_activation_attempts (brand_id, auth_user_id, ok) values (v_brand, v_uid, false);
    return public.my_profile(v_brand) || jsonb_build_object('activation_error', 'That code doesn''t match an invitation for this email.');
  end if;
  update member_invitations set used_at = coalesce(used_at, now()), customer_id = c.id where id = inv.id;
  update customers set membership_status = 'ACTIVE', membership_since = coalesce(membership_since, now()) where id = c.id;
  insert into member_activation_attempts (brand_id, auth_user_id, ok) values (v_brand, v_uid, true);
  perform app.audit(v_brand, 'MEMBERSHIP', 'CUSTOMER', c.id, 'customers', c.id, 'INTERNAL', jsonb_build_object('action', 'activate', 'invitation_id', inv.id));
  return public.my_profile(v_brand);
end $$;

-- ---------------------------------------------------------------------------
-- 5. F4: the kitchen board
-- ---------------------------------------------------------------------------
drop function if exists public.op_orders(uuid, text, integer);
create or replace function public.op_orders(p_store_id uuid, p_scope text default 'ACTIVE', p_limit integer default null,
  p_envelope boolean default false) returns jsonb
language plpgsql stable security definer set search_path = public, app as $$
declare s stores; op operator_users; v_scope text := upper(coalesce(nullif(btrim(p_scope), ''), 'ACTIVE')); v_limit integer;
  v_money boolean; rows jsonb; n integer;
begin
  select * into s from stores where id = p_store_id;
  op := app.require_operator(s.brand_id, s.id, 'CURBSIDE_RUNNER');
  v_money := app.role_rank(op.role) >= app.role_rank('STORE_MANAGER');
  v_limit := greatest(1, least(coalesce(p_limit, case when v_scope = 'ACTIVE' then 200 else 60 end), 200));
  select coalesce(jsonb_agg(to_jsonb(x) - 'sort_key' - 'rn' order by x.rn), '[]'::jsonb), count(*) into rows, n from (
    select row_number() over (order by
             case when v_scope = 'ACTIVE' then extract(epoch from coalesce(o.promised_at, o.placed_at)) else -extract(epoch from o.placed_at) end,
             o.order_number) as rn,
      o.id, o.order_number, o.status, o.pos_status, o.fulfillment_mode, o.placed_at, o.promised_at, o.is_scheduled,
      case when v_money then o.total_cents end as total_cents, case when v_money then o.subtotal_cents end as subtotal_cents,
      case when v_money then o.tip_cents end as tip_cents, case when v_money then o.discount_cents end as discount_cents,
      o.special_instructions,
      coalesce(o.guest_name, c.first_name, 'Guest') as customer_name, o.customer_id is not null as is_member,
      la.tier as tier, o.vehicle_description as vehicle, o.parking_spot, o.arrived_at, o.pos_failure_reason, o.pos_attempts,
      o.courier_name, o.courier_sealed_at, o.toast_order_guid, o.toast_business_date,
      case when v_money then (select coalesce(sum(r.refund_amount_cents), 0) from order_refunds_and_disputes r where r.order_id = o.id) end as refunded_cents,
      (select coalesce(jsonb_agg(jsonb_build_object('name', i.item_name, 'qty', i.quantity, 'summary', i.selections_summary,
          'art_key', i.art_key, 'line_total_cents', case when v_money then i.line_total_cents end, 'is_reward', i.is_reward,
          'is_promo_free_item', i.is_promo_free_item)
          order by i.id), '[]'::jsonb) from order_items i where i.order_id = o.id) as items,
      (select coalesce(sum(i.prep_complexity_points * i.quantity), 0) from order_items i where i.order_id = o.id) as complexity,
      (select jsonb_build_object('category', t.issue_category, 'status', t.status) from customer_support_tickets t
         where t.order_id = o.id order by t.created_at desc limit 1) as ticket
    from orders o
    left join customers c on c.id = o.customer_id
    left join loyalty_accounts la on la.customer_id = o.customer_id
   where o.store_id = s.id
     and case v_scope
           when 'ACTIVE' then o.status in ('RECEIVED', 'PREPARING', 'READY', 'FAILED_POS_HANDOFF')
           when 'HISTORY' then o.status in ('COMPLETED', 'CANCELLED', 'REFUNDED')
           else true end
   order by case when v_scope = 'ACTIVE' then extract(epoch from coalesce(o.promised_at, o.placed_at)) else -extract(epoch from o.placed_at) end,
            o.order_number
   limit v_limit + 1) x where x.rn <= v_limit + 1;
  if n > v_limit then
    rows := rows - v_limit;                               -- drop the probe row
  end if;
  if coalesce(p_envelope, false) then
    return jsonb_build_object('orders', rows, 'has_more', n > v_limit, 'limit', v_limit);
  end if;
  return rows;
end $$;

-- ---------------------------------------------------------------------------
-- 6. F5: refunds below a manager are capped per order, not per call
-- ---------------------------------------------------------------------------
create or replace function public.op_create_refund(p_order_id uuid, p_scope text, p_reason text, p_amount_cents integer default null, p_note text default null)
returns jsonb language plpgsql security definer set search_path = public, app as $$
declare o orders; s stores; op operator_users; v_amount integer; v_refundable integer; r order_refunds_and_disputes;
  acct loyalty_accounts; reverse_pts integer; v_paid integer; v_prior integer; v_role text;
begin
  select * into o from orders where id = p_order_id for update;
  if not found then raise exception 'Order not found'; end if;
  select * into s from stores where id = o.store_id;
  if p_scope not in ('FULL', 'PARTIAL', 'DELIVERY_FEE_ONLY', 'MAKE_GOOD_CREDIT') then raise exception 'Pick full, partial, delivery fee or make-good.'; end if;
  v_refundable := app.order_refundable_cents(o.id);
  select coalesce(sum(amount_cents), 0) into v_paid from payment_intents where order_id = o.id and captured_at is not null;
  select coalesce(sum(refund_amount_cents), 0) into v_prior from order_refunds_and_disputes where order_id = o.id and refund_scope <> 'MAKE_GOOD_CREDIT';
  v_amount := case p_scope when 'FULL' then v_refundable when 'DELIVERY_FEE_ONLY' then least(o.delivery_fee_cents, v_refundable)
                           when 'MAKE_GOOD_CREDIT' then greatest(coalesce(p_amount_cents, 300), 0)
                           else coalesce(p_amount_cents, 0) end;
  if p_scope <> 'MAKE_GOOD_CREDIT' then
    if o.status = 'PENDING_PAYMENT' then raise exception 'Order #% is not paid yet, so there is nothing to refund.', o.order_number; end if;
    if v_refundable <= 0 then raise exception 'Nothing paid is left to refund on order #%.', o.order_number; end if;
    if v_amount <= 0 then raise exception 'Enter an amount to refund.'; end if;
    if v_amount > v_refundable then raise exception 'Refund is more than the % left on this order.', app.fmt_cents(v_refundable); end if;
  end if;
  -- approval rule: below a Store Manager, at most $20 back on one order (all refunds together) and at most 2,000 make-good points
  -- (a shift lead may fully refund an order the store failed to send to the POS: the rescue queue's "Cancel & refund")
  v_role := case
    when o.status = 'FAILED_POS_HANDOFF' and p_scope = 'FULL' and p_reason = 'STORE_OFFLINE' then 'SHIFT_LEAD'
    when p_scope = 'FULL' then 'STORE_MANAGER'
    when p_scope = 'MAKE_GOOD_CREDIT' then case when v_amount > 2000 then 'STORE_MANAGER' else 'SHIFT_LEAD' end
    when v_prior + v_amount > 2000 then 'STORE_MANAGER'
    else 'SHIFT_LEAD' end;
  if v_role = 'STORE_MANAGER' and p_scope in ('PARTIAL', 'DELIVERY_FEE_ONLY') and v_prior > 0
     and app.is_operator(o.brand_id, o.store_id, 'SHIFT_LEAD') and not app.is_operator(o.brand_id, o.store_id, 'STORE_MANAGER') then
    raise exception 'FORBIDDEN: refunds over $20 on one order need a Store Manager (% is already refunded on order #%).',
      app.fmt_cents(v_prior), o.order_number using errcode = '42501';
  end if;
  op := app.require_operator(o.brand_id, o.store_id, v_role);

  if p_scope = 'MAKE_GOOD_CREDIT' then
    if o.customer_id is null then raise exception 'Guests have no rewards account. Use a refund instead.'; end if;
    acct := app.ensure_loyalty_account(o.brand_id, o.customer_id);
    perform app.loyalty_post(o.brand_id, acct.id, o.id, 'MAKE_GOOD_CREDIT', v_amount, 0,
      coalesce(p_note, 'Make-good credit'), op.id, 'opmakegood:' || o.id || ':' || clock_timestamp());
    insert into order_refunds_and_disputes (brand_id, order_id, store_id, refund_scope, reason_code, refund_amount_cents,
      psp_refund_status, toast_void_refund_status, toast_business_date, initiated_by_operator_id, resolved_at, evidence_urls_jsonb, refund_method)
    values (o.brand_id, o.id, o.store_id, 'MAKE_GOOD_CREDIT', p_reason, v_amount, 'NOT_APPLICABLE', 'NOT_APPLICABLE',
      coalesce(o.toast_business_date, app.business_date(o.opened_date, s.timezone)), op.id, now(),
      case when p_note is null then '[]'::jsonb else jsonb_build_array(jsonb_build_object('note', p_note)) end, 'NONE')
    returning * into r;
  else
    r := app.refund_create(o.brand_id, o.store_id, o.id, null, null, v_amount, p_scope, p_reason, p_note, op.id, null);
    if v_amount >= v_refundable then
      if o.status not in ('CANCELLED', 'REFUNDED') then
        update orders set status = 'REFUNDED' where id = o.id;
        perform app.order_event(o.brand_id, o.id, o.status, 'REFUNDED', 'OPERATOR', op.id, p_reason);
      end if;
      perform app.order_unwind(o.id);   -- full refund: points used on it come back, unsold stock goes back
    else
      perform app.order_event(o.brand_id, o.id, o.status, o.status, 'OPERATOR', op.id, 'Partial refund ' || app.fmt_cents(v_amount) || ' · ' || p_reason);
    end if;
    -- take back earned points in proportion to the money returned
    if o.loyalty_points_earned > 0 and o.customer_id is not null then
      reverse_pts := least(o.loyalty_points_earned, ceil(o.loyalty_points_earned * v_amount::numeric / greatest(v_paid, 1))::int);
      acct := app.ensure_loyalty_account(o.brand_id, o.customer_id);
      if acct.points_balance - acct.points_held >= reverse_pts and reverse_pts > 0 then
        perform app.loyalty_post(o.brand_id, acct.id, o.id, 'REVERSE', -reverse_pts, 0, 'Refund on order #' || o.order_number, op.id, 'reverse:' || r.id);
      end if;
    end if;
  end if;

  perform app.audit(o.brand_id, 'OPERATOR_REFUND', 'OPERATOR', op.id, 'orders', o.id, 'INTERNAL',
    jsonb_build_object('refund_id', r.id, 'scope', p_scope, 'reason', p_reason, 'amount_cents', v_amount, 'method', r.refund_method,
      'psp', r.psp_refund_status, 'toast', r.toast_void_refund_status));
  perform app.outbox(o.brand_id, 'ORDER', o.id, 'order.lifecycle.events', 'order.refunded',
    jsonb_build_object('amount_cents', v_amount, 'scope', p_scope, 'status', r.psp_refund_status, 'method', r.refund_method, 'toast_status', r.toast_void_refund_status));
  return to_jsonb(r);
end $$;

-- the rescue lane's "Cancel": nothing refundable ⇒ just cancelled (lock first, so two taps can't both act)
create or replace function public.op_auto_refund_failed(p_order_id uuid) returns jsonb
language plpgsql security definer set search_path = public, app as $$
declare o orders; r jsonb; op operator_users;
begin
  select * into o from orders where id = p_order_id;
  if not found then raise exception 'Order not found'; end if;
  op := app.require_operator(o.brand_id, o.store_id, 'SHIFT_LEAD');
  select * into o from orders where id = p_order_id for update;
  if o.status <> 'FAILED_POS_HANDOFF' then raise exception 'Only orders that didn''t reach Toast can be cancelled here (order #% is %).', o.order_number, lower(o.status); end if;
  if app.order_refundable_cents(o.id) > 0 then
    r := public.op_create_refund(o.id, 'FULL', 'STORE_OFFLINE', null, 'Auto-refund after failed POS handoff');
  else
    perform app.cancel_order(o.id, 'Could not reach the kitchen system', 'OPERATOR', op.id, 'STORE_OFFLINE');
    r := jsonb_build_object('order_id', o.id, 'refund', null, 'status', 'CANCELLED', 'note', 'Nothing was paid, so the order was cancelled.');
  end if;
  perform app.outbox(o.brand_id, 'ORDER', o.id, 'notifications.sms', 'sms.apology',
    jsonb_build_object('template', case when r ? 'refund_amount_cents'
      then 'Sorry! We could not make order #' || o.order_number || '. Your full refund of ' || app.fmt_cents((r ->> 'refund_amount_cents')::int) || ' is on its way.'
      else 'Sorry! We could not make order #' || o.order_number || '. It has been cancelled and nothing was charged.' end));
  return r;
end $$;

-- ---------------------------------------------------------------------------
-- 7. POS: never two Toast writes for one order at once
-- ---------------------------------------------------------------------------
create or replace function app.pos_handoff(p_order uuid) returns boolean
language plpgsql security definer set search_path = public, app as $$
declare o orders; pi pos_integrations; bad text; s stores; c integration_connections; req bigint; payload jsonb;
begin
  select * into o from orders where id = p_order for update;
  select * into s from stores where id = o.store_id;
  if o.status in ('PENDING_PAYMENT', 'CANCELLED', 'REFUNDED') then return false; end if;   -- never send unpaid or cancelled food
  c := app.connection(o.brand_id, o.store_id, 'TOAST');

  if c.id is not null and c.mode in ('SANDBOX', 'PRODUCTION', 'SIMULATED') then
    if o.pos_status = 'ACCEPTED' then return true; end if;                                -- already in Toast: a resend is a duplicate ticket
    if o.pos_status = 'SENT' and coalesce(o.pos_sent_at, '-infinity'::timestamptz) > now() - interval '2 minutes' then
      return true;                                                                        -- the first write is still in flight
    end if;
    select ci.name into bad from order_items oi join catalog_items ci on ci.id = oi.catalog_item_id
     where oi.order_id = o.id and ci.toast_item_guid is null and ci.pos_reference_code is null limit 1;
    if bad is not null then bad := bad || ' is not on the Toast menu.';
    elsif c.mode <> 'SIMULATED' and coalesce(c.settings #>> array['dining_options', o.fulfillment_mode], '') = '' then
      bad := 'Pick the Toast dining option for ' || lower(o.fulfillment_mode) || ' in Connections.';
    end if;
    update orders set pos_attempts = pos_attempts + 1, toast_business_date = app.business_date(opened_date, s.timezone) where id = o.id;
    if bad is not null then
      perform public.toast_order_result(o.id, false, null, bad);
      return false;
    end if;
    if c.mode = 'SIMULATED' then
      payload := public.toast_order_payload(o.id);
      perform public.toast_order_result(o.id, true, gen_random_uuid()::text, null);
      update integration_runs set detail = detail || jsonb_build_object('payload', payload)
       where id = (select max(id) from integration_runs where brand_id = o.brand_id and kind = 'ORDER_WRITE');
      return true;
    end if;
    update orders set pos_status = 'SENT', pos_sent_at = now() where id = o.id;
    req := app.call_function('toast-orders', jsonb_build_object('order_id', o.id, 'brand_id', o.brand_id, 'store_id', o.store_id));
    if req is null then
      perform public.toast_order_result(o.id, false, null, 'Edge Functions are not set up yet, so the order could not be sent to Toast.');
      return false;
    end if;
    return true;
  end if;

  -- original path (no Toast connection row): POS simulator / manual menu
  select * into pi from pos_integrations where store_id = o.store_id;
  if not found or pi.provider = 'NONE' or pi.connection_status = 'NOT_CONNECTED'
     or (select menu_source from brands where id = o.brand_id) = 'MANUAL' then
    update orders set pos_status = 'NOT_INTEGRATED' where id = o.id;
    return true;
  end if;
  if not pi.auto_send_orders then
    update orders set pos_status = 'NOT_SENT' where id = o.id;
    return true;
  end if;
  select ci.name into bad from order_items oi join catalog_items ci on ci.id = oi.catalog_item_id
   where oi.order_id = o.id and ci.pos_reference_code is null limit 1;
  if pi.connection_status in ('OFFLINE', 'ERROR') then bad := 'POS offline (Autofire heartbeat lost)';
  elsif bad is not null then bad := bad || ' is not mapped to a POS item';
  end if;
  if bad is not null then
    update orders set pos_status = 'FAILED', pos_failure_reason = bad, pos_attempts = pos_attempts + 1,
                      status = case when status in ('RECEIVED', 'FAILED_POS_HANDOFF') then 'FAILED_POS_HANDOFF' else status end
     where id = o.id;
    if o.status <> 'FAILED_POS_HANDOFF' then
      perform app.order_event(o.brand_id, o.id, o.status, 'FAILED_POS_HANDOFF', 'POS', null, bad);
    end if;
    perform app.outbox(o.brand_id, 'ORDER', o.id, 'order.lifecycle.events', 'order.pos_handoff_failed', jsonb_build_object('reason', bad));
    return false;
  end if;
  update orders set pos_status = 'ACCEPTED', pos_failure_reason = null, pos_attempts = pos_attempts + 1,
         toast_order_guid = coalesce(toast_order_guid, gen_random_uuid()),
         toast_business_date = app.business_date(opened_date, s.timezone),
         status = case when status = 'FAILED_POS_HANDOFF' then 'RECEIVED' else status end
   where id = o.id;
  if o.status = 'FAILED_POS_HANDOFF' then
    perform app.order_event(o.brand_id, o.id, 'FAILED_POS_HANDOFF', 'RECEIVED', 'POS', null, 'Landed in Toast after retry');
  end if;
  update pos_integrations set autofire_heartbeat_at = now() where id = pi.id;
  perform app.outbox(o.brand_id, 'ORDER', o.id, 'order.lifecycle.events', 'order.pos_accepted', jsonb_build_object('external_id', o.external_id));
  return true;
end $$;

create or replace function public.op_retry_pos_handoff(p_order_id uuid) returns jsonb
language plpgsql security definer set search_path = public, app as $$
declare o orders; op operator_users; ok boolean;
begin
  select * into o from orders where id = p_order_id;
  if not found then raise exception 'Order not found'; end if;
  op := app.require_operator(o.brand_id, o.store_id, 'SHIFT_LEAD');
  select * into o from orders where id = p_order_id for update;        -- a second tap waits here, then sees the first one's result
  if not (o.status = 'FAILED_POS_HANDOFF'
          or (o.status in ('RECEIVED', 'PREPARING', 'READY') and o.pos_status = 'SENT'
              and coalesce(o.pos_sent_at, '-infinity'::timestamptz) <= now() - interval '2 minutes')) then
    raise exception '%', case
      when o.pos_status = 'ACCEPTED' then format('Order #%s is already in Toast.', o.order_number)
      when o.pos_status = 'SENT' then format('Order #%s is still on its way to Toast. If it hasn''t landed in 2 minutes, try again.', o.order_number)
      else format('Order #%s doesn''t need to be sent again.', o.order_number) end;
  end if;
  ok := app.pos_handoff(o.id);
  perform app.audit(o.brand_id, 'POS_FALLBACK_RETRY', 'OPERATOR', op.id, 'orders', o.id, 'INTERNAL', jsonb_build_object('action', 'retry', 'ok', ok));
  if ok and o.loyalty_points_held > 0 then perform app.settle_reward_hold(o.id, true); end if;
  return public.get_order(o.id, null) || jsonb_build_object('retry_ok', ok);
end $$;

-- ---------------------------------------------------------------------------
-- 8. F9 snooze "rest of day" / op_store_controls brand_id
-- ---------------------------------------------------------------------------
create or replace function public.op_set_store_controls(p_store_id uuid, p_is_open boolean default null, p_snooze_minutes integer default null,
  p_busy_extra integer default null) returns jsonb
language plpgsql security definer set search_path = public, app as $$
declare s stores; op operator_users;
begin
  select * into s from stores where id = p_store_id;
  op := app.require_operator(s.brand_id, s.id, 'SHIFT_LEAD');
  update stores set
    is_open = coalesce(p_is_open, is_open),
    snooze_until = case when p_is_open is not null then null
                        when p_snooze_minutes is null then snooze_until
                        when p_snooze_minutes = 0 then null
                        -- rest of the CURRENT business day: 4 AM store time after today's business date
                        when p_snooze_minutes >= 999 then ((app.business_date(now(), timezone) + 1) + time '04:00') at time zone timezone
                        else now() + make_interval(mins => p_snooze_minutes) end,
    busy_extra_minutes = coalesce(p_busy_extra, busy_extra_minutes)
   where id = s.id;
  return app.store_state(s.id);
end $$;

create or replace function public.op_store_controls(p_store_id uuid) returns jsonb
language plpgsql stable security definer set search_path = public, app as $$
declare s stores; op operator_users; rules store_capacity_throttling_rules; st jsonb;
begin
  select * into s from stores where id = p_store_id;
  if not found then raise exception 'Unknown location.'; end if;
  op := app.require_operator(s.brand_id, s.id, 'KITCHEN_STAFF');
  select * into rules from store_capacity_throttling_rules where store_id = s.id and is_active;
  st := app.store_state(s.id);
  return jsonb_build_object('store_id', s.id, 'brand_id', s.brand_id,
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
-- 9. F10 service day + event covers / capacity
-- ---------------------------------------------------------------------------
-- The service day a slot belongs to: the day whose service window holds it (same d / d-1 search as the
-- slot check); outside every window, the 4 AM business-day rule.
create or replace function app.rsv_service_day(p_store uuid, p_settings jsonb, p_slot timestamptz) returns date
language plpgsql stable security definer set search_path = public, app as $$
declare s stores; d date; dd date; w record;
begin
  select * into s from stores where id = p_store;
  d := (p_slot at time zone s.timezone)::date;
  foreach dd in array array[d, d - 1] loop
    select * into w from app.rsv_service_window(p_store, p_settings, dd);
    continue when w.opens_at is null;
    if p_slot >= w.opens_at and p_slot < w.closes_at then return dd; end if;
  end loop;
  return ((p_slot at time zone s.timezone) - interval '4 hours')::date;
end $$;

-- The cover for a party at a slot. A ticketed event running then is charged even when no event_id is sent;
-- with an event the price is the highest of the event, the night's rule and the store's base deposit,
-- unless the event replaces the cover (replaces_cover true, or not set on a ticketed event).
create or replace function app.reservation_cover(p_brand uuid, p_store uuid, p_party integer, p_slot_at timestamptz, p_event_id text default null)
returns jsonb language plpgsql stable security definer set search_path = public, app as $$
declare s stores; st jsonb; loc timestamp; d date; t time; party integer := greatest(coalesce(p_party, 1), 1);
  per integer := 0; v_label text; v_kind text := 'NONE'; v_refundable boolean := true; base_win integer; win integer;
  ev jsonb; evs jsonb; rule jsonb; rp integer; ep integer; total integer; v_until timestamptz;
  v_event text := nullif(btrim(coalesce(p_event_id, '')), '');
begin
  select * into s from stores where id = p_store and brand_id = p_brand;
  if not found then raise exception 'Pick a restaurant.'; end if;
  st := coalesce((app.connection(s.brand_id, s.id, 'OPENTABLE')).settings, '{}'::jsonb);
  base_win := least(app.rsv_int(st, 'refund_window_hours', 24), 720);
  win := base_win;
  loc := p_slot_at at time zone s.timezone;
  d := app.rsv_service_day(s.id, st, p_slot_at);   -- the night this slot belongs to
  t := loc::time;
  evs := case when jsonb_typeof(st -> 'events') = 'array' then st -> 'events' else '[]'::jsonb end;

  if v_event is not null then
    select value into ev from jsonb_array_elements(evs) where value ->> 'id' = v_event limit 1;
    if ev is null or ev ->> 'active' = 'false' then raise exception 'That event isn''t taking bookings any more.'; end if;
    if not app.rsv_day_match(ev, d) or not app.rsv_time_in(t, ev ->> 'from', ev ->> 'to') then
      raise exception 'Please pick a time during %.', coalesce(nullif(ev ->> 'title', ''), 'the event');
    end if;
  else
    -- a ticketed event at this time can't be skipped by leaving event_id out
    select value into ev from jsonb_array_elements(evs)
     where jsonb_typeof(value) = 'object' and coalesce(value ->> 'active', 'true') <> 'false'
       and nullif(value ->> 'id', '') is not null and app.rsv_int(value, 'cents_per_guest', 0) > 0
       and app.rsv_day_match(value, d) and app.rsv_time_in(t, value ->> 'from', value ->> 'to')
     order by app.rsv_int(value, 'cents_per_guest', 0) desc limit 1;
    v_event := ev ->> 'id';
  end if;

  -- the night's normal cover: store base, then the best matching rule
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

  if ev is not null then
    ep := app.rsv_int(ev, 'cents_per_guest', 0);
    -- replaces_cover: true = the ticket is the night's cover; false = never less than the cover. Not set: a ticketed
    -- event (price > 0) is the cover the owner priced for it; a free event can never zero out the night's cover.
    if coalesce(ev ->> 'replaces_cover', case when ep > 0 then 'true' else 'false' end) = 'true' or ep >= per then
      per := ep;
      v_label := coalesce(nullif(ev ->> 'label', ''), nullif(ev ->> 'title', ''), 'Event ticket');
      v_kind := 'EVENT';
      v_refundable := coalesce(ev ->> 'refundable', 'true') <> 'false';
      win := least(app.rsv_int(ev, 'refund_window_hours', base_win), 720);
    end if;
  end if;

  per := least(per, 100000);                       -- at most $1,000 a guest (keeps totals inside integer cents)
  total := per * party;
  if total <= 0 then
    return jsonb_build_object('amount_cents', 0, 'per_guest_cents', 0, 'party_size', party,
      'kind', case when v_kind = 'EVENT' then 'EVENT' else 'NONE' end, 'label', case when v_kind = 'EVENT' then v_label end,
      'event_id', v_event, 'refundable', true, 'refund_window_hours', win, 'refundable_until', null, 'policy', null, 'summary', null,
      'service_date', d);
  end if;
  v_until := case when v_refundable then p_slot_at - make_interval(hours => win) end;
  return jsonb_build_object('amount_cents', total, 'per_guest_cents', per, 'party_size', party, 'kind', v_kind, 'label', v_label,
    'event_id', v_event, 'refundable', v_refundable, 'refund_window_hours', win, 'refundable_until', v_until,
    'policy', app.rsv_policy_text(total, v_refundable, v_until, win, s.timezone),
    'summary', app.rsv_money(total) || ' for ' || party || case when party = 1 then ' guest' else ' guests' end
               || case when party > 1 then ' (' || app.rsv_money(per) || ' each)' else '' end,
    'service_date', d);
end $$;

-- ---------------------------------------------------------------------------
-- 10. book_reservation: event capacity, booking caps across guest sessions
-- ---------------------------------------------------------------------------
create or replace function public.book_reservation(p jsonb) returns jsonb
language plpgsql security definer set search_path = public, app as $$
declare v_brand uuid := (p ->> 'brand_id')::uuid; s stores; c integration_connections; st jsonb; v_customer uuid; g guest_sessions; cu customers;
  r reservations; v_start timestamptz := (p ->> 'start_at')::timestamptz; v_party integer := (p ->> 'party_size')::int; dur integer;
  tbl uuid; lk ot_sim_slot_locks; dep integer; cs payment_checkout_sessions; v_key text := nullif(btrim(p ->> 'idempotency_key'), '');
  cv jsonb; err text; v_event text := nullif(btrim(coalesce(p ->> 'event_id', '')), '');
  v_token text := left(nullif(btrim(coalesce(p ->> 'slot_token', '')), ''), 2000); req bigint;
  v_phone text; v_email text; ev jsonb; cap integer; used integer; v_day date; v_title text;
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
  v_phone := coalesce(app.phone_10d(p ->> 'phone'), cu.phone_10d, g.guest_phone_10d);
  v_email := lower(left(coalesce(nullif(btrim(p ->> 'email'), ''), cu.email, g.guest_email), 200));
  if v_customer is null then
    -- guest sessions are free to make, so the cap also follows the person (phone / email) across sessions:
    -- a fresh session can't add more once 3 upcoming bookings with that phone or email exist elsewhere
    if (select count(*) from reservations where brand_id = v_brand and start_at > now() and status in ('REQUESTED', 'CONFIRMED', 'PENDING_PAYMENT')
          and guest_session_id is distinct from g.id
          and ((v_phone is not null and phone_10d = v_phone) or (v_email is not null and lower(email) = v_email))) >= 3 then
      raise exception 'You already have 3 upcoming reservations. Please call us to book more.';
    end if;
  end if;

  cv := app.reservation_cover(v_brand, s.id, v_party, v_start, v_event);
  v_event := cv ->> 'event_id';                    -- a ticketed event at this time is part of the booking even if not sent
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
  if v_customer is null and g.created_at > now() - interval '24 hours' then
    -- many brand-new guest sessions booking the same half hour: a bot filling the book
    if (select count(*) from reservations x join guest_sessions gs on gs.id = x.guest_session_id
         where x.store_id = s.id and x.customer_id is null and gs.created_at > now() - interval '24 hours'
           and x.status in ('REQUESTED', 'CONFIRMED', 'PENDING_PAYMENT')
           and x.start_at >= date_bin('30 minutes', v_start, timestamptz '2000-01-01')
           and x.start_at < date_bin('30 minutes', v_start, timestamptz '2000-01-01') + interval '30 minutes') >= 4 then
      raise exception 'Lots of people are booking this time right now. Please pick another time or call us.';
    end if;
  end if;
  if v_event is not null then
    select value into ev from jsonb_array_elements(case when jsonb_typeof(st -> 'events') = 'array' then st -> 'events' else '[]'::jsonb end)
     where value ->> 'id' = v_event limit 1;
    cap := app.rsv_int(ev, 'capacity', 0);
    if cap > 0 then
      v_day := (cv ->> 'service_date')::date;
      select coalesce(sum(x.party_size), 0) into used from reservations x
       where x.store_id = s.id and x.event_id = v_event and x.status not in ('CANCELLED', 'FAILED')
         and x.start_at between v_start - interval '36 hours' and v_start + interval '36 hours'
         and app.rsv_service_day(s.id, st, x.start_at) = v_day;
      v_title := coalesce(nullif(ev ->> 'title', ''), 'The event');
      if used + v_party > cap then
        if cap - used > 0 then
          raise exception 'Only % left for %. Please pick a smaller party or another night.',
            case when cap - used = 1 then '1 seat is' else (cap - used) || ' seats are' end, v_title;
        end if;
        raise exception '% is fully booked. Please pick another night.', v_title;
      end if;
    end if;
  end if;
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
    left(coalesce(nullif(btrim(p ->> 'email'), ''), cu.email, g.guest_email), 200), v_phone,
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

-- ---------------------------------------------------------------------------
-- 11. OpenTable writes report whether they went out (F6); staff bookings are flagged (book)
-- ---------------------------------------------------------------------------
drop function if exists app.ot_write_change(reservations, text);
create function app.ot_write_change(r reservations, p_action text) returns boolean
language plpgsql security definer set search_path = public, app as $$
declare c integration_connections; req bigint;
begin
  c := app.connection(r.brand_id, r.store_id, 'OPENTABLE');
  if r.ot_reservation_id is null or c.id is null or c.mode = 'OFF' then return false; end if;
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
    return true;
  end if;
  req := app.call_function('opentable', jsonb_build_object('action', p_action, 'reservation_id', r.id, 'brand_id', r.brand_id, 'store_id', r.store_id));
  if req is null then
    perform app.log_run(r.brand_id, r.store_id, 'OPENTABLE', upper(p_action), false, c.mode, 'Edge Functions are not set up yet.');
    return false;
  end if;
  return true;
end $$;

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
  -- reservation_id doubles as OpenTable's partner_reference (the Edge sends it), so a lost answer can be matched later
  req := app.call_function('opentable', jsonb_strip_nulls(jsonb_build_object('action', 'book', 'reservation_id', r.id, 'brand_id', r.brand_id,
    'store_id', r.store_id,
    'reservation_token', case when r.ot_locked_at is not null then r.ot_slot_token end,
    'slot_token', coalesce(r.ot_avail_token, case when r.ot_locked_at is null then r.ot_slot_token end),
    'staff_booking', case when r.source in ('PHONE', 'WALK_IN') then true end)));
  if req is null then
    perform app.log_run(r.brand_id, r.store_id, 'OPENTABLE', 'BOOK', false, c.mode, 'Edge Functions are not set up yet.');
    return app.reservation_mark_failed(r.id, 'Reservations are not connected yet. Please call the restaurant.');
  end if;
  return r;
end $$;

create or replace function public.op_update_reservation(p_reservation_id uuid, p_patch jsonb) returns jsonb
language plpgsql security definer set search_path = public, app as $$
declare r reservations; old reservations; op operator_users; v_status text := upper(nullif(btrim(coalesce(p_patch ->> 'status', '')), ''));
  v_party integer; v_keep boolean := coalesce(p_patch ->> 'keep_deposit', 'false') = 'true'; money jsonb; c integration_connections;
  v_sent boolean := false;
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
  if r.status = 'CANCELLED' and v_status = 'CANCELLED' then return app.reservation_json(r) || jsonb_build_object('sent_to_opentable', false); end if;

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
    v_sent := app.ot_write_change(r, 'cancel');
  elsif c.mode = 'SIMULATED' or (v_party is not null and v_party <> old.party_size) then
    v_sent := app.ot_write_change(r, 'update');
  end if;
  return app.reservation_json(r) || jsonb_build_object('sent_to_opentable', coalesce(v_sent, false))
         || case when money is not null then jsonb_build_object('refund', money) else '{}'::jsonb end;
end $$;

create or replace function public.op_create_reservation(p_store_id uuid, p jsonb) returns jsonb
language plpgsql security definer set search_path = public, app as $$
declare s stores; op operator_users; c integration_connections; st jsonb; r reservations; cv jsonb;
  v_src text := upper(coalesce(nullif(btrim(p ->> 'source'), ''), 'PHONE')); v_name text := left(nullif(btrim(coalesce(p ->> 'name', '')), ''), 160);
  v_raw_phone text := nullif(btrim(coalesce(p ->> 'phone', '')), ''); v_phone text; v_email text := lower(nullif(btrim(coalesce(p ->> 'email', '')), ''));
  v_party integer; v_start timestamptz; v_key text := left(nullif(btrim(coalesce(p ->> 'idempotency_key', '')), ''), 200); v_cust uuid;
  v_table text := left(nullif(btrim(coalesce(p ->> 'table_label', '')), ''), 40); v_first text; v_last text; dur integer;
  v_sent boolean := false; req bigint;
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
      v_sent := r.status <> 'FAILED';
    end if;
  else
    if c.mode = 'SIMULATED'
       and app.ot_sim_free_table(s.id, v_start, v_start + make_interval(mins => dur), v_party) is not null then
      r := app.ot_commit(r.id);
    end if;
    update reservations set status = 'SEATED', failure_reason = null, table_label = coalesce(v_table, table_label)
     where id = r.id returning * into r;
    if r.ot_reservation_id is not null then
      v_sent := app.ot_write_change(r, 'update');
    elsif c.mode in ('SANDBOX', 'PRODUCTION') then
      -- live: the walk-in goes on OpenTable too, so the floor plan there matches (answer: opentable_booking_result)
      req := app.call_function('opentable', jsonb_build_object('action', 'book', 'reservation_id', r.id, 'brand_id', r.brand_id,
        'store_id', r.store_id, 'staff_booking', true));
      v_sent := req is not null;
      if req is null then
        perform app.log_run(r.brand_id, r.store_id, 'OPENTABLE', 'BOOK', false, c.mode, 'Edge Functions are not set up yet; the walk-in is not on OpenTable.',
          jsonb_build_object('reservation_id', r.id));
      end if;
    end if;
  end if;
  if v_table is not null and r.table_label is distinct from v_table then
    update reservations set table_label = v_table where id = r.id returning * into r;
  end if;
  perform app.audit(s.brand_id, 'RESERVATION_CHANGE', 'OPERATOR', op.id, 'reservations', r.id, 'INTERNAL',
    jsonb_build_object('action', 'staff_booking', 'source', v_src, 'party_size', v_party, 'cover_waived', r.cover_kind = 'WAIVED_BY_STAFF'));
  select * into r from reservations where id = r.id;
  return app.reservation_json(r) || jsonb_build_object('sent_to_opentable', coalesce(v_sent, false));
end $$;

-- OpenTable's answer to 'book'. A staff booking already seated / confirmed just gets its OpenTable id.
create or replace function public.opentable_booking_result(p_reservation_id uuid, p_ok boolean, p_ot_reservation_id text, p_confirmation text,
  p_error text, p_raw jsonb default '{}'::jsonb) returns jsonb
language plpgsql security definer set search_path = public, app as $$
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
  elsif r.source in ('PHONE', 'WALK_IN') and r.status in ('CONFIRMED', 'ARRIVED', 'LATE', 'SEATED', 'COMPLETED', 'NO_SHOW') then
    if p_ok and p_ot_reservation_id is not null and r.ot_reservation_id is null then
      perform app.rsv_claim_ot_id(r.id, r.store_id, p_ot_reservation_id);
      update reservations set ot_reservation_id = p_ot_reservation_id, ot_confirmation_number = coalesce(p_confirmation, ot_confirmation_number),
        synced_at = now()
       where id = r.id returning * into r;
    end if;
    perform public.integration_report(r.brand_id, r.store_id, 'OPENTABLE', 'BOOK', p_ok,
      case when p_ok then 'Staff booking added to OpenTable (confirmation ' || coalesce(p_confirmation, '?') || ').'
           else 'Staff booking could not be added to OpenTable: ' || coalesce(p_error, '?') end,
      jsonb_build_object('reservation_id', r.id) || coalesce(p_raw, '{}'::jsonb));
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

create or replace function public.op_sync_opentable(p_store_id uuid) returns jsonb
language plpgsql security definer set search_path = public, app as $$
declare s stores; res jsonb; n_stuck integer;
begin
  select * into s from stores where id = p_store_id;
  if not found then raise exception 'Unknown location.'; end if;
  perform app.require_operator(s.brand_id, s.id, 'SHIFT_LEAD');
  res := app.opentable_sync(s.id);
  if coalesce((res ->> 'skipped')::boolean, false) then
    return res || jsonb_build_object('ok', false, 'skipped', true, 'queued', false,
      'message', 'OpenTable isn''t switched on for this restaurant, so there is nothing to sync.');
  end if;
  if res ? 'created' then                                  -- simulated: done right here
    return res || jsonb_build_object('ok', true, 'skipped', false, 'queued', false,
      'message', format('Synced with OpenTable: %s new, %s changed.', coalesce(res ->> 'created', '0'), coalesce(res ->> 'updated', '0')));
  end if;
  n_stuck := coalesce((res ->> 'requests_timed_out')::int, 0);
  if coalesce((res ->> 'queued')::boolean, false) then
    return res || jsonb_build_object('ok', true, 'skipped', false, 'queued', true,
      'message', 'Sync started. Changes from OpenTable show here in a minute.'
        || case when n_stuck > 0 then format(' %s booking%s OpenTable never confirmed %s marked failed.', n_stuck,
                                             case when n_stuck = 1 then '' else 's' end, case when n_stuck = 1 then 'was' else 'were' end) else '' end);
  end if;
  return res || jsonb_build_object('ok', false, 'skipped', false, 'queued', false,
    'message', 'Couldn''t reach OpenTable: the connection isn''t set up yet, so this list may be out of date.');
end $$;

-- ---------------------------------------------------------------------------
-- 12. F7 op_reservations: the store's business day, with its timezone
-- ---------------------------------------------------------------------------
create or replace function public.op_reservations(p_store_id uuid, p_from date default null, p_days integer default 1) returns jsonb
language plpgsql stable security definer set search_path = public, app as $$
declare s stores; d date; t0 timestamptz; t1 timestamptz;
begin
  select * into s from stores where id = p_store_id;
  if not found then raise exception 'Unknown location.'; end if;
  perform app.require_operator(s.brand_id, s.id, 'CURBSIDE_RUNNER');
  d := coalesce(p_from, app.business_date(now(), s.timezone));
  t0 := (d + time '04:00') at time zone s.timezone;
  t1 := ((d + greatest(1, least(coalesce(p_days, 1), 31))) + time '04:00') at time zone s.timezone;
  return jsonb_build_object(
    'store_id', s.id, 'date', d, 'timezone', s.timezone, 'business_date', app.business_date(now(), s.timezone),
    'connection', (select jsonb_build_object('mode', c.mode, 'status', c.status,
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

-- ---------------------------------------------------------------------------
-- 13. F8 + sync cancels: ot_upsert
-- ---------------------------------------------------------------------------
create or replace function app.ot_upsert(p_store uuid, rec jsonb) returns text
language plpgsql security definer set search_path = public, app as $$
declare s stores; r reservations; v_status text; new_status text; v_cust uuid; v_ver integer := coalesce(app.rsv_int(rec, 'version', 0), 0);
  v_start timestamptz; v_party integer; v_ref uuid; v_by_guest boolean; v_who text;
begin
  select * into s from stores where id = p_store;
  v_status := app.ot_state_to_status(rec ->> 'state');
  begin v_start := (rec ->> 'dateTime')::timestamptz; exception when others then v_start := null; end;
  v_party := app.rsv_int(rec, 'partySize', null);
  begin
    v_ref := nullif(btrim(coalesce(rec ->> 'partner_reference', rec ->> 'partnerReference', '')), '')::uuid;
  exception when others then v_ref := null;
  end;
  -- 1. our own reservation id, sent to OpenTable as partner_reference on 'book'
  if v_ref is not null then
    select * into r from reservations where id = v_ref and store_id = p_store for update;
  end if;
  if r.id is null then
    select * into r from reservations where store_id = p_store and ot_reservation_id = rec ->> 'id' for update;
  end if;
  if r.id is null and nullif(rec ->> 'confirmationNumber', '') is not null then
    select * into r from reservations where store_id = p_store and ot_reservation_id is null
       and ot_confirmation_number = rec ->> 'confirmationNumber' for update;
  end if;
  if r.id is null and v_start is not null then
    -- our own app booking that OpenTable made before its answer reached us (or after we gave up): merge, don't duplicate
    select * into r from reservations
     where store_id = p_store and ot_reservation_id is null and source = 'APP' and status in ('REQUESTED', 'FAILED', 'CANCELLED')
       and start_at = v_start and party_size = coalesce(v_party, party_size)
       and ((email is not null and lower(email) = lower(rec #>> '{guest,email}'))
            or (phone_10d is not null and phone_10d = app.phone_10d(rec #>> '{guest,phone}')))
     order by (status = 'REQUESTED') desc, created_at desc limit 1 for update;
  end if;
  if r.id is not null then
    if v_ver > 0 and v_ver <= r.ot_version and r.ot_reservation_id is not null then return 'same'; end if;
    if r.ot_reservation_id is null and nullif(rec ->> 'id', '') is not null then
      perform app.rsv_claim_ot_id(r.id, r.store_id, rec ->> 'id');
    end if;
    new_status := case
      when v_status is null then r.status                                              -- unknown OpenTable state: keep ours
      when r.status in ('CANCELLED', 'FAILED') then r.status                           -- never resurrect
      when r.status = 'PENDING_PAYMENT' then r.status
      when r.status in ('COMPLETED', 'NO_SHOW') and v_status in ('REQUESTED', 'CONFIRMED', 'LATE') then r.status
      when r.status <> 'REQUESTED' and v_status = 'REQUESTED' then r.status            -- no downgrade to a request
      else v_status end;
    -- who cancelled it on OpenTable? Only a guest's own cancel follows the deposit policy
    v_who := lower(coalesce(rec ->> 'cancelledBy', rec ->> 'cancelled_by', rec ->> 'cancellationSource', rec ->> 'cancelled_by_type', ''));
    v_by_guest := v_who ~ '(guest|diner|customer|consumer)'
                  or lower(coalesce(rec ->> 'stateRaw', rec ->> 'state', '')) ~ '(guest|diner|customer)';
    update reservations set status = new_status,
      party_size = case when r.status in ('CANCELLED', 'FAILED') then party_size else coalesce(v_party, party_size) end,
      start_at = case when r.status in ('CANCELLED', 'FAILED') then start_at else coalesce(v_start, start_at) end,
      duration_minutes = case when r.status in ('CANCELLED', 'FAILED') then duration_minutes
                              else coalesce(app.rsv_int(rec, 'durationMinutes', null), duration_minutes) end,
      table_label = coalesce(rec ->> 'tableLabel', table_label), ot_version = greatest(v_ver, ot_version), synced_at = now(),
      ot_reservation_id = coalesce(ot_reservation_id, rec ->> 'id'), ot_confirmation_number = coalesce(ot_confirmation_number, rec ->> 'confirmationNumber'),
      cancel_reason = case when new_status = 'CANCELLED' and r.status <> 'CANCELLED' and cancel_reason is null
                           then case when v_by_guest then 'Cancelled by the guest on OpenTable' else 'Cancelled on OpenTable' end
                           else cancel_reason end,
      deposit_status = case when new_status = 'NO_SHOW' and deposit_status = 'PAID' then 'FORFEITED' else deposit_status end
     where id = r.id returning * into r;
    if r.status in ('CANCELLED', 'FAILED') and v_status is not null and v_status not in ('CANCELLED', 'NO_SHOW', 'COMPLETED') then
      perform app.ot_write_change(r, 'cancel');                                        -- OpenTable has a table we let go: cancel it there
      perform app.log_run(r.brand_id, r.store_id, 'OPENTABLE', 'SYNC', true, (app.connection(r.brand_id, r.store_id, 'OPENTABLE')).mode,
        'OpenTable still had a table for a booking that is ' || lower(r.status) || ' here; cancelling it there.', jsonb_build_object('reservation_id', r.id));
    elsif new_status = 'CANCELLED' and r.deposit_status in ('PAID', 'DUE') then
      perform app.rsv_settle_deposit(r.id, case when v_by_guest then 'GUEST' else 'RESTAURANT' end);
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

-- ---------------------------------------------------------------------------
-- 14. abuse limits: guest sessions, event inquiries
-- ---------------------------------------------------------------------------
create or replace function public.create_guest_session(p_brand_id uuid, p_name text, p_phone text, p_email text default null,
  p_device_fingerprint text default null) returns jsonb
language plpgsql security definer set search_path = public, app, extensions as $$
declare v_phone text := app.phone_10d(p_phone); v_fp text := nullif(app.sha256_hex(p_device_fingerprint), app.sha256_hex(''));
  v_recent integer; v_token text; v_id uuid;
begin
  if length(trim(coalesce(p_name, ''))) < 2 then raise exception 'Enter your name.'; end if;
  if v_phone is null then raise exception 'Enter a 10-digit mobile number.'; end if;
  if not exists (select 1 from brands where id = p_brand_id) then raise exception 'Pick a restaurant.'; end if;
  perform pg_advisory_xact_lock(hashtextextended('pcd-guest:' || p_brand_id::text, 0));
  if v_fp is not null then
    select count(*) into v_recent from guest_sessions
     where brand_id = p_brand_id and device_fingerprint_hash = v_fp and created_at > now() - interval '1 hour';
    if v_recent >= 5 then
      perform app.audit(p_brand_id, 'FRAUD_BLOCK', 'SYSTEM', p_brand_id, 'guest_sessions', p_brand_id, 'INTERNAL',
        jsonb_build_object('reason', 'guest session velocity', 'device_fingerprint_hash', v_fp));
      raise exception 'Too many guest sessions from this device. Try again later.';
    end if;
  else
    -- no device id to go on: a brand-wide ceiling so a script can't mint sessions without end
    select count(*) into v_recent from guest_sessions
     where brand_id = p_brand_id and device_fingerprint_hash is null and created_at > now() - interval '1 minute';
    if v_recent >= 60 then
      raise exception 'Lots of people are checking in right now. Please try again in a minute.';
    end if;
  end if;
  select count(*) into v_recent from guest_sessions
   where brand_id = p_brand_id and guest_phone_10d = v_phone and created_at > now() - interval '1 day';
  if v_recent >= 3 then
    perform app.audit(p_brand_id, 'FRAUD_BLOCK', 'SYSTEM', p_brand_id, 'guest_sessions', p_brand_id, 'INTERNAL',
      jsonb_build_object('reason', 'guest sessions per phone', 'phone_last4', right(v_phone, 4)));
    raise exception 'Too many guest check-ins with this phone number today. Please try again tomorrow, or sign in.';
  end if;
  v_token := encode(gen_random_bytes(24), 'hex');
  insert into guest_sessions (brand_id, token_hash, guest_name, guest_phone_10d, guest_email, device_fingerprint_hash)
  values (p_brand_id, app.sha256_hex(v_token), trim(p_name), v_phone, nullif(trim(p_email), ''), v_fp)
  returning id into v_id;
  return jsonb_build_object('guest_session_id', v_id, 'token', v_token, 'name', trim(p_name));
end $$;

create or replace function public.submit_event_inquiry(p jsonb) returns jsonb
language plpgsql security definer set search_path = public, app as $$
declare v_brand uuid; b brands; s stores; e event_inquiries; v_key text; v_name text; v_email text; v_raw_phone text; v_phone text;
  v_reach text; v_date date; v_raw_date text; v_guests integer; v_raw_guests text; v_ref text; v_cust uuid; i integer := 0;
  v_held boolean; ob outbox_events; refs jsonb; n integer;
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
      return jsonb_build_object('id', e.id, 'reference', e.reference, 'status', case when e.status = 'HELD' then 'NEW' else e.status end,
        'idempotent_replay', true, 'message', 'Thanks! We have your inquiry (' || e.reference || ').');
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
  perform pg_advisory_xact_lock(hashtextextended('pcd-inq-brand:' || v_brand::text, 0));
  -- a flood (more than 20 in 10 minutes for the brand) is kept but held back from staff until someone looks
  v_held := (select count(*) from event_inquiries where brand_id = v_brand and created_at > now() - interval '10 minutes') >= 20;
  v_cust := app.current_customer_id(v_brand);
  loop
    v_ref := 'EV-' || (10000 + floor(random() * 90000))::int::text;
    exit when not exists (select 1 from event_inquiries where brand_id = v_brand and reference = v_ref);
    i := i + 1;
    if i > 50 then v_ref := 'EV-' || upper(substr(md5(gen_random_uuid()::text), 1, 8)); exit; end if;
  end loop;
  insert into event_inquiries (brand_id, store_id, customer_id, reference, occasion, venue, event_date, guests, guests_text, time_of_day,
    name, email, phone_10d, reach_by, notes, idempotency_key, status)
  values (v_brand, s.id, v_cust, v_ref, left(nullif(btrim(coalesce(p ->> 'occasion', '')), ''), 80), left(nullif(btrim(coalesce(p ->> 'venue', '')), ''), 120),
    v_date, v_guests, v_raw_guests, left(nullif(btrim(coalesce(p ->> 'time_of_day', '')), ''), 40), v_name, v_email, v_phone, v_reach,
    left(nullif(btrim(coalesce(p ->> 'notes', '')), ''), 2000), v_key, case when v_held then 'HELD' else 'NEW' end)
  returning * into e;
  if v_held then
    perform app.audit(v_brand, 'FRAUD_BLOCK', 'SYSTEM', v_brand, 'event_inquiries', e.id, 'INTERNAL',
      jsonb_build_object('reason', 'event inquiry flood', 'reference', e.reference));
  else
    -- staff hear about inquiries at most once per 10 minutes per brand; that one message lists every inquiry not yet sent
    select * into ob from outbox_events where brand_id = v_brand and topic = 'notifications.staff' and event_type = 'event_inquiry.created'
       and created_at > now() - interval '10 minutes' order by created_at desc limit 1;
    if ob.id is null or ob.status = 'PENDING' then
      select coalesce(jsonb_agg(x.reference order by x.created_at), '[]'::jsonb), count(*) into refs, n
        from event_inquiries x where x.brand_id = v_brand and x.status <> 'HELD' and x.notified_at is null;
      if ob.id is null then
        perform app.outbox(v_brand, 'EVENT_INQUIRY', e.id, 'notifications.staff', 'event_inquiry.created',
          jsonb_build_object('reference', e.reference, 'store_id', e.store_id, 'occasion', e.occasion, 'venue', e.venue, 'date', e.event_date,
                             'guests', e.guests, 'name', e.name, 'email', e.email, 'phone', e.phone_10d, 'reach_by', e.reach_by,
                             'count', n, 'references', refs));
      else
        update outbox_events set payload_jsonb = payload_jsonb || jsonb_build_object(
            'count', coalesce((payload_jsonb ->> 'count')::int, 1) + n,
            'references', coalesce(payload_jsonb -> 'references', '[]'::jsonb) || refs)
         where id = ob.id;
      end if;
      update event_inquiries set notified_at = now() where brand_id = v_brand and status <> 'HELD' and notified_at is null;
    end if;
  end if;
  if v_cust is not null then perform app.g360_enqueue(v_brand, 'GUEST', v_cust); end if;
  return jsonb_build_object('id', e.id, 'reference', e.reference, 'status', 'NEW',
    'message', 'Thanks! Our events team will reach out within one business day. Your reference is ' || e.reference || '.');
end $$;

create or replace function public.op_event_inquiries(p_brand_id uuid, p_store_id uuid default null, p_status text default null) returns jsonb
language plpgsql stable security definer set search_path = public, app as $$
declare op operator_users; v_status text := upper(nullif(btrim(coalesce(p_status, '')), ''));
begin
  op := app.require_operator(p_brand_id, p_store_id, 'SHIFT_LEAD');
  if v_status is not null and v_status not in ('NEW', 'CONTACTED', 'BOOKED', 'CLOSED', 'OPEN', 'HELD') then raise exception 'Unknown status.'; end if;
  return jsonb_build_object(
    'inquiries', (select coalesce(jsonb_agg(app.event_inquiry_json(e) order by e.created_at desc), '[]'::jsonb)
       from event_inquiries e
      where e.brand_id = p_brand_id
        and (p_store_id is null or e.store_id = p_store_id or e.store_id is null)
        and (op.store_id is null or e.store_id is null or e.store_id = op.store_id)
        and (v_status is null or e.status = v_status or (v_status = 'OPEN' and e.status in ('NEW', 'CONTACTED')))),
    'counts', (select jsonb_build_object('NEW', count(*) filter (where status = 'NEW'), 'CONTACTED', count(*) filter (where status = 'CONTACTED'),
                 'BOOKED', count(*) filter (where status = 'BOOKED'), 'CLOSED', count(*) filter (where status = 'CLOSED'),
                 'HELD', count(*) filter (where status = 'HELD'))
       from event_inquiries e
      where e.brand_id = p_brand_id
        and (p_store_id is null or e.store_id = p_store_id or e.store_id is null)
        and (op.store_id is null or e.store_id is null or e.store_id = op.store_id)));
end $$;

-- ---------------------------------------------------------------------------
-- 15. grants: one explicit allow-list for client roles; everything else is service-role / internal
-- ---------------------------------------------------------------------------
revoke execute on function app.ot_write_change(reservations, text), app.rsv_service_day(uuid, jsonb, timestamptz),
  app.member_code(), app.member_code_hash(text) from public, anon, authenticated;

-- new public functions no longer get EXECUTE for anon / authenticated by default (Supabase's schema default):
-- grant each client RPC explicitly. (PUBLIC's built-in EXECUTE can only be revoked per function, as below.)
alter default privileges in schema public revoke execute on functions from anon, authenticated;
revoke execute on all functions in schema public from public, anon, authenticated;
grant execute on all functions in schema public to service_role;

do $$
declare
  -- callable without signing in (guest app, the menu import API key, group orders)
  anon_ok text[] := array['app_config', 'app_config_by_slug', 'book_reservation', 'brand_by_slug', 'cancel_reservation', 'check_gift_card',
    'checkout_cancel', 'checkout_simulate', 'checkout_status', 'create_group_order', 'create_guest_session', 'curbside_check_in',
    'customer_boot', 'get_group_order', 'get_my_orders', 'get_order', 'get_pickup_slots', 'get_reservation', 'join_group_order',
    'lock_group_order', 'menu_api_import', 'my_reservations', 'my_vouchers', 'place_order', 'quote_cart', 'report_order_issue',
    'reservation_availability', 'reservation_cover', 'reservation_guest_eta', 'set_group_items', 'submit_event_inquiry'];
  -- signed-in members and staff (op_* check the operator role inside)
  auth_ok text[] := array['activate_membership', 'claim_shadow_points', 'ensure_customer_profile', 'issue_wallet_pass', 'my_profile',
    'operator_bootstrap', 'record_consent', 'redeem_reward_voucher', 'request_account_erasure', 'update_my_profile'];
  f record;
begin
  for f in select p.oid::regprocedure as sig, p.proname from pg_proc p join pg_namespace n on n.oid = p.pronamespace
            where n.nspname = 'public' and p.prokind = 'f' loop
    if f.proname = any(anon_ok) then
      execute format('grant execute on function %s to anon, authenticated', f.sig);
    elsif f.proname = any(auth_ok) or f.proname like 'op\_%' then
      execute format('grant execute on function %s to authenticated', f.sig);
    end if;
  end loop;
end $$;

-- service role only (Edge Functions): the Toast loyalty proxy and the webhook ingest
revoke execute on function public.toast_loyalty_request(uuid, jsonb), public.ingest_toast_webhook(uuid, jsonb, integer, boolean, timestamptz)
  from public, anon, authenticated;
grant execute on function public.toast_loyalty_request(uuid, jsonb), public.ingest_toast_webhook(uuid, jsonb, integer, boolean, timestamptz)
  to service_role;
