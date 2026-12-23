-- =============================================================================
-- PCD plugged into the payment service
--
-- An online checkout is now taken by one of two providers, chosen per location in PCD Kitchen →
-- Connections:
--   PAYMENTS         the payment service (Stripe), through the pcd-pay Edge Function
--   TOAST_CHECKOUT   Toast's hosted checkout. Kept and tested, but parked until Toast opens its
--                    checkout to us. Its simulator is what runs while PAYMENTS is off.
-- PAYMENTS wins when it is on (Sandbox or Live); switching it off goes back to TOAST_CHECKOUT.
-- Each checkout remembers its own provider, so older payments are still checked and refunded in
-- the right place after a switch.
--
-- The functions below are the latest versions from 20261218000400, 20261222000100 and
-- 20261222000500 with only the provider made a variable.
-- =============================================================================
alter table integration_connections drop constraint if exists integration_connections_provider_check;
alter table integration_connections add constraint integration_connections_provider_check
  check (provider in ('TOAST', 'TOAST_CHECKOUT', 'PAYMENTS', 'OPENTABLE', 'NEXORA'));

alter table payment_checkout_sessions add column if not exists provider text not null default 'TOAST_CHECKOUT';
alter table payment_checkout_sessions drop constraint if exists payment_checkout_sessions_provider_check;
alter table payment_checkout_sessions add constraint payment_checkout_sessions_provider_check check (provider in ('TOAST_CHECKOUT', 'PAYMENTS'));

alter table payment_intents drop constraint if exists payment_intents_provider_check;
alter table payment_intents add constraint payment_intents_provider_check
  check (provider in ('MOCK', 'STRIPE', 'ADYEN', 'GIFT_CARD', 'TOAST', 'IN_STORE', 'PAYMENTS'));

alter table order_refunds_and_disputes drop constraint if exists order_refunds_refund_method_check;
alter table order_refunds_and_disputes add constraint order_refunds_refund_method_check
  check (refund_method is null or refund_method in ('TOAST_API', 'PAY_API', 'MANUAL', 'SIMULATED', 'GIFT_CARD', 'DEMO', 'NONE'));

-- which provider takes an online payment at this location
create or replace function app.checkout_connection(p_brand uuid, p_store uuid) returns integration_connections
language plpgsql stable security definer set search_path = public, app as $$
declare c integration_connections;
begin
  c := app.connection(p_brand, p_store, 'PAYMENTS');
  if c.mode in ('SANDBOX', 'PRODUCTION') then
    if c.store_id is not null then       -- a location's own row only switches it on or off; the rest comes from the brand's row
      c.settings := coalesce((select settings from integration_connections where brand_id = p_brand and store_id is null and provider = 'PAYMENTS'), '{}'::jsonb) || coalesce(c.settings, '{}'::jsonb);
    end if;
    return c;
  end if;
  return app.connection(p_brand, p_store, 'TOAST_CHECKOUT');
end $$;

create or replace function app.checkout_required(p_brand uuid, p_store uuid) returns text
language sql stable security definer set search_path = public, app as $$
  select case when c.mode in ('SIMULATED', 'SANDBOX', 'PRODUCTION') then c.mode end from app.checkout_connection(p_brand, p_store) c;
$$;

create or replace function app.intent_provider(p_provider text) returns text
language sql immutable as $$ select case p_provider when 'PAYMENTS' then 'PAYMENTS' else 'TOAST' end $$;
create or replace function app.checkout_label(p_provider text) returns text
language sql immutable as $$ select case p_provider when 'PAYMENTS' then 'Card payment' else 'Toast checkout' end $$;
create or replace function app.checkout_function(p_provider text) returns text
language sql immutable as $$ select case p_provider when 'PAYMENTS' then 'pcd-pay' else 'toast-checkout' end $$;

create or replace function app.checkout_create(p_brand uuid, p_store uuid, p_purpose text, p_order uuid, p_reservation uuid, p_amount integer,
  p_customer uuid, p_guest uuid) returns payment_checkout_sessions
language plpgsql volatile security definer set search_path = public, app, extensions as $$
declare cs payment_checkout_sessions; chk integration_connections := app.checkout_connection(p_brand, p_store); m text := app.checkout_required(p_brand, p_store); ttl integer;
begin
  ttl := coalesce((chk.settings ->> 'session_minutes')::int, 15);
  insert into payment_checkout_sessions (brand_id, store_id, purpose, order_id, reservation_id, amount_cents, mode, provider, customer_id, guest_session_id, expires_at)
  values (p_brand, p_store, p_purpose, p_order, p_reservation, p_amount, m, chk.provider, p_customer, p_guest, now() + make_interval(mins => greatest(5, least(ttl, 60))))
  returning * into cs;
  perform app.log_run(p_brand, p_store, chk.provider, 'CHECKOUT_CREATE', true, m,
    format('Checkout %s for %s (%s).', cs.session_ref, app.fmt_cents(p_amount), lower(p_purpose)), jsonb_build_object('session_ref', cs.session_ref));
  return cs;
end $$;

create or replace function app.checkout_json(cs payment_checkout_sessions) returns jsonb
language sql stable as $$
  select jsonb_build_object('session_ref', cs.session_ref, 'status', cs.status, 'mode', cs.mode, 'provider', cs.provider, 'amount_cents', cs.amount_cents,
    'purpose', cs.purpose, 'checkout_url', cs.checkout_url, 'expires_at', cs.expires_at, 'paid_at', cs.paid_at,
    'failure_reason', cs.failure_reason, 'order_id', cs.order_id, 'reservation_id', cs.reservation_id,
    'card', cs.verification -> 'card');
$$;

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
        perform app.log_run(cs.brand_id, cs.store_id, cs.provider, 'CHECKOUT_VERIFY', false, cs.mode,
          'The payment page said paid but sent no amount, so the payment is not accepted yet.', jsonb_build_object('session_ref', cs.session_ref, 'verification', p_verification));
      end if;
      return cs;
    end if;
    v_paid := coalesce(v_paid, cs.amount_cents);
    -- everything the guest's card was charged: total_cents when the provider says it, else amount + tip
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
      perform app.log_run(cs.brand_id, cs.store_id, cs.provider, 'LATE_PAYMENT', false, cs.mode,
        format('The guest paid %s on checkout %s after it had %s. Refunding it.', app.fmt_cents(v_total), cs.session_ref, lower(cs.status)),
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
    perform app.log_run(cs.brand_id, cs.store_id, cs.provider, 'CHECKOUT_VERIFY', false, cs.mode,
      format('The guest paid %s but %s was due on checkout %s. Refunding it.', app.fmt_cents(v_paid), app.fmt_cents(cs.amount_cents), cs.session_ref),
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
  perform app.log_run(cs.brand_id, cs.store_id, cs.provider, 'CHECKOUT_VERIFY', p_ok, cs.mode,
    case when p_ok then 'Payment verified for ' || app.fmt_cents(v_total) || case when v_tip > 0 then ' (' || app.fmt_cents(v_tip) || ' tip)' else '' end || '.'
         else 'Payment not completed: ' || coalesce(p_reason, '?') end,
    jsonb_build_object('session_ref', cs.session_ref, 'verification', p_verification));

  -- let go here while the guest may still have the payment page open: close that page too
  if not p_ok and cs.provider = 'PAYMENTS' and cs.checkout_url is not null and not coalesce((p_verification ->> 'closed')::boolean, false) then
    perform app.call_function('pcd-pay', jsonb_build_object('action', 'cancel', 'session_ref', cs.session_ref));
  end if;

  if cs.purpose = 'ORDER' then
    select * into o from orders where id = cs.order_id for update;
    if p_ok then
      update payment_intents set status = 'CAPTURED', captured_at = now(), amount_cents = v_total,
        psp_reference = coalesce(p_verification ->> 'payment_id', cs.session_ref),
        method_label = coalesce(p_verification #>> '{card,label}', method_label)
       where order_id = o.id and provider = app.intent_provider(cs.provider) and status = 'REQUIRES_ACTION';
      -- the kitchen clock starts now (Toast: openedDate = promisedDate)
      update orders set status = 'RECEIVED', placed_at = now(),
        promised_at = case when is_scheduled then promised_at else now() + make_interval(mins => quoted_ready_minutes) end,
        opened_date = case when is_scheduled then opened_date else now() + make_interval(mins => quoted_ready_minutes) end
       where id = o.id and status = 'PENDING_PAYMENT';
      perform app.order_event(o.brand_id, o.id, 'PENDING_PAYMENT', 'RECEIVED', 'SYSTEM', null, case when cs.provider = 'TOAST_CHECKOUT' then 'Payment verified by Toast' else 'Payment verified' end);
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
      update payment_intents set status = 'FAILED' where order_id = o.id and provider = app.intent_provider(cs.provider) and status = 'REQUIRES_ACTION';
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
    -- make sure the money the guest paid is on the order's record before giving it back
    select * into pi from payment_intents where order_id = cs.order_id and provider = app.intent_provider(cs.provider) order by created_at desc limit 1;
    if pi.id is null then
      insert into payment_intents (brand_id, order_id, provider, method_label, amount_cents, status, psp_reference, captured_at)
      values (cs.brand_id, cs.order_id, app.intent_provider(cs.provider), coalesce(cs.verification #>> '{card,label}', app.checkout_label(cs.provider)), v_amount, 'CAPTURED',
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

create or replace function app.refund_create(p_brand uuid, p_store uuid, p_order uuid, p_session uuid, p_reservation uuid,
  p_amount integer, p_scope text, p_reason text, p_note text, p_operator uuid, p_auto_key text) returns order_refunds_and_disputes
language plpgsql volatile security definer set search_path = public, app as $$
declare r order_refunds_and_disputes; o orders; s stores; cs payment_checkout_sessions; pi payment_intents;
  left_to_refund integer; part integer; toast_part integer := 0; gift_part integer := 0; mock_part integer := 0;
  v_method text; v_psp text; v_ref text := null; v_toast text; v_toast_conn integration_connections; v_chk integration_connections;
  v_total integer := 0; req bigint; v_fail text := null; gc_id uuid;
begin
  if p_auto_key is not null then
    select * into r from order_refunds_and_disputes where brand_id = p_brand and auto_key = p_auto_key;
    if found then return r; end if;
  end if;
  select * into s from stores where id = p_store;
  if p_order is not null then select * into o from orders where id = p_order; end if;
  if p_amount is null or p_amount <= 0 then raise exception 'Nothing to refund.'; end if;

  -- what the money came through
  if p_order is not null then
    left_to_refund := p_amount;
    for pi in select * from payment_intents where order_id = o.id and status in ('CAPTURED', 'PARTIALLY_REFUNDED') order by created_at desc loop
      exit when left_to_refund <= 0;
      part := least(left_to_refund, pi.amount_cents - pi.refunded_cents);
      continue when part <= 0;
      if pi.provider in ('TOAST', 'PAYMENTS') then toast_part := toast_part + part;
      elsif pi.provider = 'GIFT_CARD' then gift_part := gift_part + part;
      else mock_part := mock_part + part; end if;
      left_to_refund := left_to_refund - part;
    end loop;
    v_total := p_amount - left_to_refund;
    if v_total <= 0 then raise exception 'Nothing was paid on order #%, so there is nothing to refund.', o.order_number; end if;
    select * into cs from payment_checkout_sessions where id = p_session;
    if cs.id is null then
      select * into cs from payment_checkout_sessions where order_id = o.id and (status = 'PAID' or late_paid_at is not null)
       order by coalesce(paid_at, late_paid_at) desc limit 1;
    end if;
  else
    select * into cs from payment_checkout_sessions where id = p_session;
    if cs.id is null then raise exception 'Checkout not found.'; end if;
    toast_part := p_amount; v_total := p_amount;
  end if;

  if toast_part > 0 then
    v_chk := app.connection(p_brand, p_store, 'TOAST_CHECKOUT');
    if cs.provider = 'PAYMENTS' then            -- the payment service sends it back to the card
      v_method := 'PAY_API'; v_psp := 'PENDING';
    elsif coalesce(cs.mode, v_chk.mode) = 'SIMULATED' then
      v_method := 'SIMULATED'; v_psp := 'SUCCEEDED';
    elsif coalesce(v_chk.settings ->> 'refund_path', '') <> '' then
      v_method := 'TOAST_API'; v_psp := 'PENDING';
    else
      v_method := 'MANUAL'; v_psp := 'PENDING';
    end if;
  elsif gift_part > 0 then v_method := 'GIFT_CARD'; v_psp := 'SUCCEEDED';
  else v_method := 'DEMO'; v_psp := 'NOT_APPLICABLE';
  end if;

  -- the POS check in Toast
  v_toast_conn := app.connection(p_brand, p_store, 'TOAST');
  v_toast := case
    when p_order is null or o.toast_order_guid is null then 'NOT_APPLICABLE'
    when v_method = 'MANUAL' then 'PENDING'                                    -- staff refund the check in Toast
    when v_toast_conn.mode in ('SANDBOX', 'PRODUCTION') then 'PENDING'          -- no Toast void API call is made from here
    when app.business_date(now(), s.timezone) = coalesce(o.toast_business_date, app.business_date(o.opened_date, s.timezone)) then 'VOIDED_API'
    else 'PENDING' end;

  insert into order_refunds_and_disputes (brand_id, order_id, store_id, refund_scope, reason_code, refund_amount_cents,
    psp_refund_status, psp_refund_ref, toast_void_refund_status, toast_business_date, initiated_by_operator_id, resolved_at,
    evidence_urls_jsonb, checkout_session_id, reservation_id, refund_method, auto_key)
  values (p_brand, p_order, p_store, p_scope, p_reason, v_total, v_psp,
    case v_method when 'SIMULATED' then 'sim_re_' || substr(md5(coalesce(cs.session_ref, '') || clock_timestamp()::text), 1, 14)
                  when 'GIFT_CARD' then 'gift card credit' end,
    v_toast, coalesce(o.toast_business_date, app.business_date(coalesce(o.opened_date, now()), s.timezone)), p_operator,
    case when v_psp in ('SUCCEEDED', 'NOT_APPLICABLE') and v_toast in ('VOIDED_API', 'NOT_APPLICABLE') then now() end,
    case when p_note is null then '[]'::jsonb else jsonb_build_array(jsonb_build_object('note', p_note)) end,
    cs.id, coalesce(p_reservation, cs.reservation_id), v_method, p_auto_key)
  returning * into r;

  -- move the captures
  if p_order is not null then
    left_to_refund := v_total;
    for pi in select * from payment_intents where order_id = o.id and status in ('CAPTURED', 'PARTIALLY_REFUNDED') order by created_at desc loop
      exit when left_to_refund <= 0;
      part := least(left_to_refund, pi.amount_cents - pi.refunded_cents);
      continue when part <= 0;
      update payment_intents set refunded_cents = refunded_cents + part,
        status = case when refunded_cents + part >= amount_cents then 'REFUNDED' else 'PARTIALLY_REFUNDED' end where id = pi.id;
      if pi.provider = 'GIFT_CARD' then
        select gift_card_id into gc_id from gift_card_ledger_entries where order_id = o.id and entry_type = 'REDEEM' limit 1;
        update gift_cards set current_balance_cents = current_balance_cents + part, status = 'ACTIVE', version = version + 1 where id = gc_id;
        insert into gift_card_ledger_entries (brand_id, gift_card_id, order_id, entry_type, amount_delta_cents, balance_after_cents, idempotency_key)
        select o.brand_id, g.id, o.id, 'REFUND_CREDIT', part, g.current_balance_cents, 'refund:' || r.id || ':' || pi.id from gift_cards g where g.id = gc_id;
      end if;
      left_to_refund := left_to_refund - part;
    end loop;
  end if;

  -- start the refund
  if v_method = 'PAY_API' then
    perform app.call_function('pcd-pay', jsonb_build_object('action', 'refund', 'refund_id', r.id));     -- asked again by the minute job until it answers
    update order_refunds_and_disputes set provider_attempts = provider_attempts + 1, updated_at = now() where id = r.id returning * into r;
  end if;
  if v_method = 'TOAST_API' then
    req := app.call_function('toast-checkout', jsonb_build_object('action', 'refund', 'refund_id', r.id, 'session_ref', cs.session_ref));
    if req is null then
      update order_refunds_and_disputes set refund_method = 'MANUAL', toast_void_refund_status = case when toast_void_refund_status = 'NOT_APPLICABLE' then 'NOT_APPLICABLE' else 'PENDING' end,
        failure_reason = 'Edge Functions are not set up, so refund it in Toast by hand.', updated_at = now()
       where id = r.id returning * into r;
    else
      update order_refunds_and_disputes set provider_attempts = provider_attempts + 1, updated_at = now() where id = r.id returning * into r;
    end if;
  end if;

  perform app.log_run(p_brand, p_store, coalesce(cs.provider, 'TOAST_CHECKOUT'), 'REFUND', true, coalesce(cs.mode, null),
    format('Refund %s (%s) %s.', app.fmt_cents(v_total), lower(replace(p_reason, '_', ' ')),
      case r.refund_method when 'MANUAL' then 'waiting for staff to refund it in Toast'
                           when 'TOAST_API' then 'sent to Toast'
                           when 'PAY_API' then 'on its way back to the card'
                           when 'DEMO' then 'recorded (demo payment, no money moved)'
                           else 'done' end),
    jsonb_build_object('refund_id', r.id, 'order_id', p_order, 'session_ref', cs.session_ref, 'method', r.refund_method));
  perform app.outbox(p_brand, case when p_order is not null then 'ORDER' else 'PAYMENT' end, coalesce(p_order, cs.id),
    'order.lifecycle.events', 'payment.refund_created',
    jsonb_build_object('refund_id', r.id, 'amount_cents', v_total, 'method', r.refund_method, 'status', r.psp_refund_status, 'reason', p_reason));
  return r;
end $$;

create or replace function public.checkout_refund_request(p_refund_id uuid) returns jsonb
language plpgsql stable security definer set search_path = public, app as $$
declare r order_refunds_and_disputes; cs payment_checkout_sessions;
begin
  select * into r from order_refunds_and_disputes where id = p_refund_id;
  if not found then raise exception 'Refund not found.'; end if;
  select * into cs from payment_checkout_sessions where id = r.checkout_session_id;
  if cs.id is null then
    select * into cs from payment_checkout_sessions where order_id = r.order_id and (status = 'PAID' or late_paid_at is not null)
     order by coalesce(paid_at, late_paid_at) desc limit 1;
  end if;
  return jsonb_build_object('refund_id', r.id, 'brand_id', r.brand_id, 'store_id', r.store_id, 'amount_cents', r.refund_amount_cents,
    'currency', coalesce(cs.currency, 'USD'), 'method', r.refund_method, 'status', r.psp_refund_status,
    'session_ref', cs.session_ref, 'provider', cs.provider, 'provider_session_id', cs.provider_session_id, 'provider_payment_id', cs.provider_payment_id,
    'refund_path', (app.connection(r.brand_id, r.store_id, 'TOAST_CHECKOUT')).settings ->> 'refund_path');
end $$;

create or replace function public.checkout_refund_result(p_refund_id uuid, p_ok boolean, p_reference text, p_error text default null) returns jsonb
language plpgsql volatile security definer set search_path = public, app as $$
declare r order_refunds_and_disputes; v_pay boolean;
begin
  select * into r from order_refunds_and_disputes where id = p_refund_id for update;
  if not found then raise exception 'Refund not found.'; end if;
  v_pay := r.refund_method = 'PAY_API';
  -- settled already (e.g. by staff). A card refund the bank sends back later opens it again for staff.
  if r.psp_refund_status <> 'PENDING' and not (v_pay and not p_ok and r.psp_refund_status = 'SUCCEEDED') then return to_jsonb(r); end if;
  if p_ok then
    if coalesce(p_reference, '') = '' then raise exception 'A refund reference is required.'; end if;
    update order_refunds_and_disputes set psp_refund_status = 'SUCCEEDED', psp_refund_ref = p_reference, failure_reason = null,
      resolved_at = case when toast_void_refund_status in ('VOIDED_API', 'NOT_APPLICABLE', 'MANUAL_POS_DONE') then now() end, updated_at = now()
     where id = r.id returning * into r;
  else
    update order_refunds_and_disputes set refund_method = 'MANUAL', psp_refund_status = 'PENDING', resolved_at = null, failure_reason = left(coalesce(p_error, case when v_pay then 'The card refund did not go through.' else 'Toast did not refund it.' end), 300),
      updated_at = now() where id = r.id returning * into r;
  end if;
  if p_ok and r.reservation_id is not null then
    update reservations set deposit_status = 'REFUNDED' where id = r.reservation_id and deposit_status = 'REFUND_PENDING';
  end if;
  perform app.log_run(r.brand_id, r.store_id, case when v_pay then 'PAYMENTS' else 'TOAST_CHECKOUT' end, 'REFUND', p_ok, null,
    case when v_pay and p_ok then 'Refunded ' || app.fmt_cents(r.refund_amount_cents) || ' to the guest''s card.'
         when v_pay then 'Could not refund ' || app.fmt_cents(r.refund_amount_cents) || ' to the card: ' || coalesce(p_error, '?')
         when p_ok then 'Toast refunded ' || app.fmt_cents(r.refund_amount_cents) || '.'
         else 'Toast could not refund ' || app.fmt_cents(r.refund_amount_cents) || '. Refund it in Toast by hand: ' || coalesce(p_error, '?') end,
    jsonb_build_object('refund_id', r.id, 'reference', p_reference));
  return to_jsonb(r);
end $$;

create or replace function public.checkout_simulate(p_session_ref text, p_outcome text default 'PAID') returns jsonb
language plpgsql volatile security definer set search_path = public, app as $$
declare cs payment_checkout_sessions; v_live boolean;
begin
  select * into cs from payment_checkout_sessions where session_ref = p_session_ref;
  if not found then raise exception 'Checkout not found.'; end if;
  if cs.mode <> 'SIMULATED' then raise exception 'This checkout is paid on the payment page.'; end if;
  if app.checkout_required(cs.brand_id, cs.store_id) is distinct from 'SIMULATED' then
    raise exception 'Test payments are switched off for this restaurant. Please start checkout again.';
  end if;
  select not (b.status = 'DEMO' or s.is_training_mode) into v_live from brands b join stores s on s.brand_id = b.id where s.id = cs.store_id;
  if v_live then raise exception 'Test payments are not allowed for a live restaurant.'; end if;
  if cs.status not in ('CREATED', 'OPEN') then return public.checkout_status(p_session_ref); end if;
  if cs.expires_at < now() then
    cs := app.checkout_finalize(cs.id, false, null, 'EXPIRED');
    return public.checkout_status(p_session_ref);
  end if;
  if upper(p_outcome) = 'PAID' then
    cs := app.checkout_finalize(cs.id, true, jsonb_build_object('provider', 'TOAST_SIMULATOR', 'payment_id', 'sim_' || substr(md5(cs.session_ref), 1, 20),
      'amount_cents', cs.amount_cents, 'card', jsonb_build_object('brand', 'Visa', 'last4', '4242', 'label', 'Visa ···· 4242'), 'verified_at', now()), null);
  elsif upper(p_outcome) = 'CANCELLED' then
    cs := app.checkout_finalize(cs.id, false, null, 'CANCELLED');
  else
    cs := app.checkout_finalize(cs.id, false, jsonb_build_object('provider', 'TOAST_SIMULATOR', 'decline_code', 'card_declined'), 'Your card was declined.');
  end if;
  return public.checkout_status(p_session_ref);
end $$;

create or replace function public.checkout_set_page(p_session_ref text, p_url text, p_provider_session_id text) returns jsonb
language plpgsql volatile security definer set search_path = public, app as $$
declare cs payment_checkout_sessions;
begin
  if p_url is null or p_url !~ '^https://' then raise exception 'Checkout URL must be https.'; end if;
  select * into cs from payment_checkout_sessions where session_ref = p_session_ref for update;
  if not found then raise exception 'Checkout not found.'; end if;
  if cs.mode = 'SIMULATED' then raise exception 'Simulated checkouts have no payment page.'; end if;
  if cs.status not in ('CREATED', 'OPEN') then raise exception 'Checkout is no longer open.'; end if;
  if cs.expires_at < now() then raise exception 'This checkout timed out. Please start again.'; end if;
  update payment_checkout_sessions set checkout_url = p_url, provider_session_id = coalesce(p_provider_session_id, provider_session_id),
    status = 'OPEN', updated_at = now()
   where id = cs.id returning * into cs;
  return app.checkout_json(cs);
end $$;

create or replace function public.checkout_cancel(p_session_ref text) returns jsonb
language plpgsql volatile security definer set search_path = public, app as $$
declare cs payment_checkout_sessions;
begin
  select * into cs from payment_checkout_sessions where session_ref = p_session_ref;
  if not found then raise exception 'Checkout not found.'; end if;
  if cs.status not in ('CREATED', 'OPEN') then return public.checkout_status(p_session_ref); end if;
  if cs.mode <> 'SIMULATED' and cs.status = 'OPEN' then
    perform app.call_function(app.checkout_function(cs.provider), jsonb_build_object('action', case when cs.provider = 'PAYMENTS' then 'cancel' else 'verify' end, 'session_ref', cs.session_ref));
    update payment_checkout_sessions set verify_requested_at = now() where id = cs.id;
    return public.checkout_status(p_session_ref) || jsonb_build_object('still_open', true,
      'message', 'If you already paid, we will finish your order as soon as the payment is confirmed.');
  end if;
  cs := app.checkout_finalize(cs.id, false, null, 'CANCELLED');
  return public.checkout_status(p_session_ref);
end $$;

create or replace function app.sweep_checkouts() returns integer
language plpgsql volatile security definer set search_path = public, app as $$
declare cs payment_checkout_sessions; r order_refunds_and_disputes; n integer := 0; grace integer;
begin
  for cs in select * from payment_checkout_sessions where status in ('CREATED', 'OPEN') and expires_at < now() order by expires_at for update skip locked loop
    if cs.mode in ('SANDBOX', 'PRODUCTION') and cs.status = 'OPEN' then
      grace := greatest(coalesce(((app.connection(cs.brand_id, cs.store_id, cs.provider)).settings ->> 'expiry_grace_minutes')::int, 10), 1);
      if cs.verify_requested_at is null or cs.verify_requested_at < cs.expires_at then
        perform app.call_function(app.checkout_function(cs.provider), jsonb_build_object('action', 'verify', 'session_ref', cs.session_ref));
        update payment_checkout_sessions set verify_requested_at = now() where id = cs.id;
        continue;
      end if;
      continue when cs.expires_at > now() - make_interval(mins => grace);
    end if;
    perform app.checkout_finalize(cs.id, false, null, 'EXPIRED');
    n := n + 1;
  end loop;
  -- refunds the payment service has not answered yet: ask again (it never refunds the same one twice)
  for r in select * from order_refunds_and_disputes where refund_method = 'PAY_API' and psp_refund_status = 'PENDING'
             and updated_at < now() - case when provider_attempts < 10 then interval '2 minutes' else interval '1 hour' end
           order by updated_at limit 20 for update skip locked loop
    perform app.call_function('pcd-pay', jsonb_build_object('action', 'refund', 'refund_id', r.id));
    update order_refunds_and_disputes set provider_attempts = provider_attempts + 1, updated_at = now() where id = r.id;
  end loop;
  return n;
end $$;

CREATE OR REPLACE FUNCTION public.place_order(p_payload jsonb)
 RETURNS jsonb
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO 'public', 'app', 'extensions'
AS $function$
declare
  v_brand uuid := (p_payload ->> 'brand_id')::uuid;
  v_key text := nullif(trim(p_payload ->> 'idempotency_key'), '');
  v_customer uuid; g guest_sessions; c customers; existing orders; q jsonb; s stores; o orders;
  l jsonb; v_number integer; acct loyalty_accounts; gc gift_cards; gc_apply integer := 0; charge integer;
  pay_label text := coalesce(nullif(p_payload #>> '{payment,method_label}', ''), 'Card');
  ok boolean; earn integer; prog loyalty_programs; grp group_orders; v_gc_err text;
  v_checkout text; cs payment_checkout_sessions; v_pay_method text := upper(coalesce(p_payload #>> '{payment,method}', ''));
  v_counter boolean; v_chk integration_connections; v_brand_status text; v_pay text; v_taken jsonb := '[]'::jsonb; v_item uuid; x jsonb;
begin
  -- 1. idempotency (double-tap safe, also when two taps arrive at the same moment)
  if v_key is null then raise exception 'Missing Idempotency-Key'; end if;
  if v_brand is null then raise exception 'Pick a restaurant first.'; end if;
  perform pg_advisory_xact_lock(hashtext('place_order:' || v_brand || ':' || v_key));
  select * into existing from orders where brand_id = v_brand and idempotency_key = v_key;
  if found then
    -- never hand back an unpaid order as if it were placed: attach its checkout
    select * into cs from payment_checkout_sessions where order_id = existing.id order by created_at desc limit 1;
    if cs.id is not null and cs.status in ('CREATED', 'OPEN') and cs.expires_at < now() and cs.mode = 'SIMULATED' then
      cs := app.checkout_finalize(cs.id, false, null, 'EXPIRED');
    end if;
    return public.get_order(existing.id, p_payload ->> 'guest_token')
      || jsonb_build_object('idempotent_replay', true, 'payment_state', app.order_payment_state(existing.id),
                            'checkout', case when cs.id is not null then app.checkout_view(cs) end);
  end if;

  -- 2. identity: member or guest session
  v_customer := app.current_customer_id(v_brand);
  if v_customer is null then
    g := app.guest_from_token(v_brand, p_payload ->> 'guest_token');
    if g.id is null then raise exception 'Sign in or continue as a guest first.'; end if;
  else
    select * into c from customers where id = v_customer;
  end if;

  v_counter := v_pay_method in ('PAY_AT_COUNTER', 'IN_STORE', 'PAY_IN_STORE');
  if v_counter and coalesce(p_payload ->> 'fulfillment_mode', 'PICKUP') = 'DELIVERY' then
    raise exception 'Delivery orders are paid online. Choose pickup to pay at the counter.';
  end if;

  -- 3–5. store state, schedule (≤7 days), capacity, synchronous stock check, price lock
  perform pg_advisory_xact_lock(hashtext('store:' || (p_payload ->> 'store_id')));
  q := app.quote_internal(p_payload, v_customer, g.id);
  if not (q ->> 'ok')::boolean then
    raise exception '%', (select string_agg(value, ' ') from jsonb_array_elements_text(q -> 'errors'));
  end if;
  if (p_payload ->> 'expected_total_cents') is not null and (p_payload ->> 'expected_total_cents')::int <> (q ->> 'total_cents')::int then
    raise exception 'PRICE_CHANGED: your total changed to %. Please review your bag.', app.fmt_cents((q ->> 'total_cents')::int);
  end if;
  select * into s from stores where id = (p_payload ->> 'store_id')::uuid;
  select status into v_brand_status from brands where id = v_brand;

  -- 7a. payment: gift card first (append-only ledger)
  if coalesce(p_payload #>> '{gift_card,number}', '') <> '' then
    select * into gc from gift_cards where brand_id = v_brand
      and card_number_hash = app.sha256_hex(regexp_replace(p_payload #>> '{gift_card,number}', '\D', '', 'g')) for update;
    if not found then raise exception 'Gift card number or PIN is not right.'; end if;
    -- wrong PINs are counted (and the card locked after 5) so the result is returned, not raised, to keep the count
    v_gc_err := app.gift_card_pin_error(gc, p_payload #>> '{gift_card,pin}');
    if v_gc_err is not null then return jsonb_build_object('__error', v_gc_err); end if;
    if gc.status <> 'ACTIVE' then raise exception 'That gift card is %.', lower(gc.status); end if;
    gc_apply := least(gc.current_balance_cents, (q ->> 'total_cents')::int);
  end if;
  charge := (q ->> 'total_cents')::int - gc_apply;

  -- online checkout: when it is on for this location every card payment goes through it
  v_checkout := case when charge > 0 then app.checkout_required(v_brand, s.id) end;
  if v_checkout is not null then
    if gc_apply > 0 then raise exception 'Gift cards can''t be used with online payment yet. Remove the gift card to continue.'; end if;
    if v_counter then raise exception 'This restaurant takes payment online when you order.'; end if;
    if v_checkout = 'SIMULATED' and v_brand_status <> 'DEMO' and not s.is_training_mode then
      raise exception 'Online payment for this restaurant is still in test mode, so orders cannot be placed yet. Please call the restaurant.';
    end if;
    v_pay := 'CHECKOUT';
    v_chk := app.checkout_connection(v_brand, s.id);
  elsif charge > 0 then
    v_chk := app.connection(v_brand, s.id, 'TOAST_CHECKOUT');
    if v_counter then
      v_pay := 'IN_STORE';
    elsif v_brand_status = 'DEMO' and v_chk.id is null then
      v_pay := 'MOCK';                       -- demo brand without a checkout connection: MockPaymentAdapter
    else
      raise exception 'Online payment is not set up for this restaurant yet. Choose pay at the counter, or try again later.';
    end if;
  end if;
  if v_pay = 'MOCK' and coalesce((p_payload #>> '{payment,simulate_decline}')::boolean, false) then
    raise exception 'PAYMENT_DECLINED: Your card was declined. Try another payment method.';
  end if;

  -- order row
  select coalesce(max(order_number), 0) + 1 into v_number from orders where store_id = s.id;
  if v_number < 40 then v_number := v_number + 40; end if;
  insert into orders (brand_id, store_id, order_number, customer_id, guest_session_id, group_order_id,
    guest_name, guest_phone_10d, guest_email, delivery_address_snapshot_jsonb,
    fulfillment_mode, status, is_scheduled, promised_at, opened_date, quoted_ready_minutes,
    subtotal_cents, discount_cents, tax_cents, tip_cents, delivery_fee_cents, service_fee_cents,
    gift_card_applied_cents, total_cents, promo_campaign_id, loyalty_points_held, idempotency_key,
    vehicle_description, special_instructions, toast_business_date, points_redeemed, points_discount_cents, applied_offers)
  values (v_brand, s.id, v_number, v_customer, g.id, nullif(p_payload ->> 'group_order_id', '')::uuid,
    coalesce(g.guest_name, c.first_name), coalesce(g.guest_phone_10d, c.phone_10d), coalesce(g.guest_email, c.email),
    p_payload -> 'delivery',
    coalesce(p_payload ->> 'fulfillment_mode', 'PICKUP'), case when v_pay = 'CHECKOUT' then 'PENDING_PAYMENT' else 'RECEIVED' end, (q ->> 'is_scheduled')::boolean, (q ->> 'promised_at')::timestamptz,
    (q ->> 'promised_at')::timestamptz,   -- Toast: openedDate = promisedDate
    greatest(1, ceil(extract(epoch from (q ->> 'promised_at')::timestamptz - now()) / 60.0)::int),
    (q ->> 'subtotal_cents')::int, (q ->> 'discount_cents')::int, (q ->> 'tax_cents')::int, (q ->> 'tip_cents')::int,
    (q ->> 'delivery_fee_cents')::int, 0, gc_apply, (q ->> 'total_cents')::int, (q ->> 'promo_campaign_id')::uuid,
    coalesce((q ->> 'reward_points')::int, 0), v_key, nullif(trim(p_payload ->> 'vehicle'), ''),
    nullif(trim(p_payload ->> 'special_instructions'), ''), app.business_date(now(), s.timezone),
    coalesce((q ->> 'points_redeemed')::int, 0), coalesce((q ->> 'points_discount_cents')::int, 0), coalesce(q -> 'applied_offers', '[]'::jsonb))
  returning * into o;

  for l in select value from jsonb_array_elements(q -> 'lines') loop
    insert into order_items (brand_id, order_id, catalog_item_id, item_name, art_key, quantity, unit_price_cents,
      modifiers_total_cents, line_total_cents, selections_jsonb, selections_summary, is_reward, is_promo_free_item, prep_complexity_points)
    values (v_brand, o.id, (l ->> 'catalog_item_id')::uuid, l ->> 'name', l ->> 'art_key', (l ->> 'quantity')::int,
      (l ->> 'unit_price_cents')::int, (l ->> 'modifiers_total_cents')::int, (l ->> 'line_total_cents')::int,
      coalesce(l -> 'selections', '[]'::jsonb), coalesce(l ->> 'summary', ''), (l ->> 'is_reward')::boolean,
      (l ->> 'is_promo_free_item')::boolean, coalesce((l ->> 'complexity')::int, 1));
    -- decrement tracked stock (quantity <= 0 is coerced to OUT_OF_STOCK by trigger) and remember it
    v_item := null;
    update catalog_item_overlays set quantity = quantity - (l ->> 'quantity')::int, updated_by_operator_id = null
     where store_id = s.id and catalog_item_id = (l ->> 'catalog_item_id')::uuid and stock_status = 'QUANTITY'
     returning catalog_item_id into v_item;
    if v_item is not null then
      v_taken := v_taken || jsonb_build_object('catalog_item_id', v_item, 'quantity', (l ->> 'quantity')::int);
    end if;
  end loop;
  if jsonb_array_length(v_taken) > 0 then update orders set stock_taken = v_taken where id = o.id returning * into o; end if;

  -- 6. loyalty HOLD_RESERVE (kept while a checkout is open; otherwise released by the hold sweeper)
  if o.loyalty_points_held > 0 then
    acct := app.ensure_loyalty_account(v_brand, v_customer);
    perform app.loyalty_post(v_brand, acct.id, o.id, 'HOLD_RESERVE', 0, o.loyalty_points_held, 'Reward held for order #' || o.order_number, null, 'hold:' || o.id);
  end if;

  -- 7b'. online checkout: wait until the payment is verified (app.checkout_finalize moves the order on)
  if v_pay = 'CHECKOUT' then
    insert into payment_intents (brand_id, order_id, provider, method_label, amount_cents, status, psp_reference)
    values (v_brand, o.id, app.intent_provider(v_chk.provider), app.checkout_label(v_chk.provider), charge, 'REQUIRES_ACTION', null);
    cs := app.checkout_create(v_brand, s.id, 'ORDER', o.id, null, charge, v_customer, g.id);
    if o.group_order_id is not null then
      update group_orders set status = 'SUBMITTED', submitted_order_id = o.id where id = o.group_order_id;
    end if;
    perform app.order_event(v_brand, o.id, null, 'PENDING_PAYMENT', 'CUSTOMER', coalesce(v_customer, g.id), 'Waiting for payment');
    return public.get_order(o.id, p_payload ->> 'guest_token')
      || jsonb_build_object('checkout', app.checkout_view(cs), 'payment_state', 'AWAITING_PAYMENT');
  end if;

  -- 7b. capture (immediate capture even for scheduled orders: paidDate = captured_at)
  if gc_apply > 0 then
    update gift_cards set current_balance_cents = current_balance_cents - gc_apply, last_used_at = now(), version = version + 1,
      status = case when current_balance_cents - gc_apply = 0 then 'DEPLETED' else status end
     where id = gc.id returning * into gc;
    insert into gift_card_ledger_entries (brand_id, gift_card_id, order_id, entry_type, amount_delta_cents, balance_after_cents, idempotency_key)
    values (v_brand, gc.id, o.id, 'REDEEM', -gc_apply, gc.current_balance_cents, 'redeem:' || o.id);
    insert into payment_intents (brand_id, order_id, provider, method_label, amount_cents, status, psp_reference, captured_at)
    values (v_brand, o.id, 'GIFT_CARD', 'Gift card ' || gc.card_last4, gc_apply, 'CAPTURED', 'gc_' || gc.card_last4, now());
  end if;
  if v_pay = 'MOCK' then
    insert into payment_intents (brand_id, order_id, provider, method_label, amount_cents, status, psp_reference, captured_at)
    values (v_brand, o.id, 'MOCK', pay_label, charge, 'CAPTURED', 'mock_pi_' || substr(replace(o.id::text, '-', ''), 1, 16), now());
  elsif v_pay = 'IN_STORE' then
    insert into payment_intents (brand_id, order_id, provider, method_label, amount_cents, status, psp_reference)
    values (v_brand, o.id, 'IN_STORE', 'Pay at the counter', charge, 'REQUIRES_ACTION', null);
  end if;

  for x in select value from jsonb_array_elements(coalesce(o.applied_offers, '[]'::jsonb)) loop
    insert into promo_redemptions (brand_id, promo_campaign_id, order_id, customer_id, discount_cents)
    select v_brand, pc.id, o.id, v_customer, greatest(coalesce((x ->> 'discount_cents')::int, 0), 0)
      from promotional_campaigns pc where pc.brand_id = v_brand and pc.id = nullif(x ->> 'id', '')::uuid
    on conflict do nothing;
  end loop;
  if o.promo_campaign_id is not null then
    insert into promo_redemptions (brand_id, promo_campaign_id, order_id, customer_id, discount_cents)
    values (v_brand, o.promo_campaign_id, o.id, v_customer, o.discount_cents) on conflict do nothing;
  end if;
  if o.group_order_id is not null then
    update group_orders set status = 'SUBMITTED', submitted_order_id = o.id where id = o.group_order_id;
  end if;

  perform app.order_event(v_brand, o.id, null, 'RECEIVED', 'CUSTOMER', coalesce(v_customer, g.id),
    case when v_pay = 'IN_STORE' then 'Order placed · pay at the counter' else 'Order placed' end);
  perform app.outbox(v_brand, 'ORDER', o.id, 'order.lifecycle.events', 'order.created',
    jsonb_build_object('order_number', o.order_number, 'store_id', s.id, 'total_cents', o.total_cents, 'external_id', o.external_id));

  -- Toast handoff; loyalty hold commits on success, releases on failure (<1s)
  ok := app.pos_handoff(o.id);
  perform app.settle_reward_hold(o.id, ok);

  -- guests accrue Shadow Points to claim after sign-up
  if v_customer is null then
    select * into prog from loyalty_programs where brand_id = v_brand and is_active;
    if coalesce(prog.earn_on_guest_orders, true) then
      earn := coalesce((app.loyalty_points_for_order(o.id) ->> 'points')::int, 0);
      update orders set shadow_points_earned = earn where id = o.id;
    end if;
  end if;

  return public.get_order(o.id, p_payload ->> 'guest_token') || jsonb_build_object('payment_state', app.order_payment_state(o.id));
end $function$;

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
    'checkout_provider', case when v_checkout <> 'OFF' then (app.checkout_connection(s.brand_id, s.id)).provider end,
    'pay_at_counter', v_checkout = 'OFF' and 'PICKUP' = any(s.fulfillment_modes));
end $$;

create or replace function public.toast_order_payload(p_order_id uuid) returns jsonb
language plpgsql stable security definer set search_path = public, app as $$
declare o orders; s stores; c integration_connections; sel jsonb := '[]'::jsonb; oi record; mods jsonb; m jsonb; n jsonb;
  dining text; settings jsonb; cust jsonb; first text; last text; disc jsonb := '[]'::jsonb; pays jsonb := '[]'::jsonb;
  chk jsonb; attaches boolean; captured integer; tip_part integer;
begin
  select * into o from orders where id = p_order_id;
  select * into s from stores where id = o.store_id;
  c := app.connection(o.brand_id, o.store_id, 'TOAST');
  settings := coalesce(c.settings, '{}'::jsonb);
  chk := coalesce((app.connection(o.brand_id, o.store_id, 'TOAST_CHECKOUT')).settings, '{}'::jsonb);
  attaches := coalesce((chk ->> 'checkout_attaches_payment')::boolean, (settings ->> 'checkout_attaches_payment')::boolean, false);
  dining := nullif(settings #>> array['dining_options', o.fulfillment_mode], '');
  for oi in select i.*, ci.toast_item_guid, ci.pos_reference_code, g.toast_group_guid
              from order_items i left join catalog_items ci on ci.id = i.catalog_item_id left join menu_groups g on g.id = ci.menu_group_id
             where i.order_id = o.id loop
    mods := '[]'::jsonb;
    for m in select value from jsonb_array_elements(coalesce(oi.selections_jsonb, '[]'::jsonb)) loop
      mods := mods || jsonb_build_object('entityType', 'MenuItemSelection', 'quantity', 1,
        'item', jsonb_build_object('guid', (select toast_option_guid from modifier_options where id = (m ->> 'option_id')::uuid)),
        'optionGroup', jsonb_build_object('guid', (select toast_group_guid from modifier_groups where id = (m ->> 'group_id')::uuid)));
      for n in select value from jsonb_array_elements(coalesce(m -> 'nested', '[]'::jsonb)) loop
        mods := mods || jsonb_build_object('entityType', 'MenuItemSelection', 'quantity', 1,
          'item', jsonb_build_object('guid', (select toast_option_guid from modifier_options where id = (n ->> 'option_id')::uuid)),
          'optionGroup', jsonb_build_object('guid', (select toast_group_guid from modifier_groups where id = (n ->> 'group_id')::uuid)));
      end loop;
    end loop;
    sel := sel || jsonb_strip_nulls(jsonb_build_object('entityType', 'MenuItemSelection',
      'item', jsonb_build_object('guid', coalesce(oi.toast_item_guid::text, oi.pos_reference_code)),
      'itemGroup', case when oi.toast_group_guid is not null then jsonb_build_object('guid', oi.toast_group_guid) end,
      'quantity', oi.quantity, 'modifiers', mods,
      'externalPriceAmount', case when oi.is_reward or oi.is_promo_free_item then 0 end,
      'displayName', oi.item_name));
  end loop;
  first := split_part(coalesce(o.guest_name, ''), ' ', 1);
  last := nullif(btrim(substr(coalesce(o.guest_name, ''), length(first) + 1)), '');
  if o.customer_id is not null then select first_name, coalesce(last_name, last) into first, last from customers where id = o.customer_id; end if;
  cust := jsonb_strip_nulls(jsonb_build_object('firstName', coalesce(nullif(first, ''), 'Guest'), 'lastName', coalesce(last, '-'),
    'email', o.guest_email, 'phone', o.guest_phone_10d));
  if o.discount_cents > 0 and coalesce(settings ->> 'app_discount_guid', '') <> '' then
    disc := jsonb_build_array(jsonb_build_object('discount', jsonb_build_object('guid', settings ->> 'app_discount_guid'),
      'discountAmount', o.discount_cents / 100.0, 'name', 'App discount'));
  end if;
  -- money taken in the app goes on the check as an "Other" tender
  select coalesce(sum(amount_cents - refunded_cents), 0) into captured from payment_intents
   where order_id = o.id and status in ('CAPTURED', 'PARTIALLY_REFUNDED') and provider <> 'IN_STORE' and not (provider = 'TOAST' and attaches);
  if coalesce(settings ->> 'other_payment_guid', '') <> '' and captured > 0 then
    tip_part := case when captured >= o.total_cents then o.tip_cents else 0 end;
    pays := jsonb_build_array(jsonb_build_object('type', 'OTHER', 'otherPayment', jsonb_build_object('guid', settings ->> 'other_payment_guid'),
      'amount', (captured - tip_part) / 100.0, 'tipAmount', tip_part / 100.0,
      'externalReference', (select psp_reference from payment_intents where order_id = o.id and status = 'CAPTURED' and provider <> 'IN_STORE'
                             order by captured_at desc nulls last limit 1)));
  end if;
  return jsonb_strip_nulls(jsonb_build_object(
    'entityType', 'Order', 'externalId', o.external_id,
    'diningOption', case when dining is not null then jsonb_build_object('guid', dining) end,
    'promisedDate', case when o.is_scheduled then to_char(o.promised_at at time zone 'UTC', 'YYYY-MM-DD"T"HH24:MI:SS.MS"+0000"') end,
    'numberOfGuests', 1,
    'deliveryInfo', case when o.fulfillment_mode = 'DELIVERY' then jsonb_strip_nulls(jsonb_build_object(
        'address1', o.delivery_address_snapshot_jsonb ->> 'line1', 'address2', o.delivery_address_snapshot_jsonb ->> 'line2',
        'city', o.delivery_address_snapshot_jsonb ->> 'city', 'state', o.delivery_address_snapshot_jsonb ->> 'state',
        'zipCode', o.delivery_address_snapshot_jsonb ->> 'zip', 'latitude', (o.delivery_address_snapshot_jsonb ->> 'lat')::numeric,
        'longitude', (o.delivery_address_snapshot_jsonb ->> 'lng')::numeric, 'notes', o.delivery_address_snapshot_jsonb ->> 'notes')) end,
    'checks', jsonb_build_array(jsonb_strip_nulls(jsonb_build_object('entityType', 'Check', 'customer', cust, 'selections', sel,
       'appliedDiscounts', case when jsonb_array_length(disc) > 0 then disc end,
       'payments', case when jsonb_array_length(pays) > 0 then pays end))),
    -- read by the toast-orders function, not sent to Toast
    'paidInApp', captured > 0,
    'paidOutsideToast', exists (select 1 from payment_intents where order_id = o.id and provider = 'PAYMENTS' and status in ('CAPTURED', 'PARTIALLY_REFUNDED')),
    'restaurantGuid', s.toast_restaurant_guid));
end $$;

create or replace function public.op_mark_toast_refund_done(p_refund_id uuid, p_reference text default null) returns jsonb
language plpgsql volatile security definer set search_path = public, app as $$
declare r order_refunds_and_disputes; op operator_users;
begin
  select * into r from order_refunds_and_disputes where id = p_refund_id for update;
  if not found then raise exception 'Refund not found.'; end if;
  op := app.require_operator(r.brand_id, r.store_id, 'SHIFT_LEAD');
  if r.resolved_at is not null then return to_jsonb(r); end if;
  -- the card refund is still running by itself: staff can only finish the Toast side
  if r.refund_method = 'PAY_API' and r.psp_refund_status = 'PENDING' then
    update order_refunds_and_disputes set toast_void_refund_status = case when toast_void_refund_status in ('PENDING', 'FAILED') then 'MANUAL_POS_DONE' else toast_void_refund_status end,
      updated_at = now() where id = r.id returning * into r;
    return to_jsonb(r);
  end if;
  update order_refunds_and_disputes set
    toast_void_refund_status = case when toast_void_refund_status in ('PENDING', 'FAILED') then 'MANUAL_POS_DONE' else toast_void_refund_status end,
    psp_refund_status = case when psp_refund_status in ('PENDING', 'FAILED') then 'SUCCEEDED' else psp_refund_status end,
    psp_refund_ref = case when psp_refund_status in ('PENDING', 'FAILED')
                          then coalesce(nullif(btrim(p_reference), ''), 'Refunded in Toast by ' || op.display_name) else psp_refund_ref end,
    refund_method = case when psp_refund_status in ('PENDING', 'FAILED') and refund_method = 'TOAST_API' then 'MANUAL' else refund_method end,
    failure_reason = null, resolved_at = now(), updated_at = now()
   where id = r.id returning * into r;
  perform app.audit(r.brand_id, 'OPERATOR_REFUND', 'OPERATOR', op.id, 'order_refunds_and_disputes', r.id, 'INTERNAL',
    jsonb_build_object('action', 'marked_done_in_toast', 'reference', p_reference));
  return to_jsonb(r);
end $$;

create or replace function public.op_payment_issues(p_store_id uuid) returns jsonb
language plpgsql stable security definer set search_path = public, app as $$
declare s stores; op operator_users;
begin
  select * into s from stores where id = p_store_id;
  if s.id is null then raise exception 'Store not found.'; end if;
  op := app.require_operator(s.brand_id, s.id, 'SHIFT_LEAD');
  return jsonb_build_object(
    'refunds_to_finish', (select coalesce(jsonb_agg(jsonb_build_object('id', r.id, 'order_id', r.order_id, 'order_number', o.order_number,
        'reservation_id', r.reservation_id, 'guest', coalesce(o.guest_name, nullif(btrim(rv.first_name || ' ' || rv.last_name), ''), 'Guest'),
        'amount_cents', r.refund_amount_cents, 'reason', r.reason_code, 'method', r.refund_method, 'provider', (select provider from payment_checkout_sessions where id = r.checkout_session_id), 'psp', r.psp_refund_status,
        'toast', r.toast_void_refund_status, 'note', r.failure_reason, 'created_at', r.created_at,
        'action', case when r.refund_method = 'PAY_API' and r.psp_refund_status = 'PENDING' and r.toast_void_refund_status = 'PENDING'
                       then 'The card refund is on its way. Void or refund the order in Toast, then mark it done.'
                       when r.refund_method = 'PAY_API' and r.psp_refund_status = 'PENDING' then 'The money is on its way back to the card. Nothing to do yet.'
                       when r.refund_method = 'PAY_API' then 'The guest has the money back. Void or refund the order in Toast, then mark it done.'
                       when (select provider from payment_checkout_sessions where id = r.checkout_session_id) = 'PAYMENTS'
                       then 'The card refund of ' || app.fmt_cents(r.refund_amount_cents) || ' did not go through. Ask the payments team to refund it, then mark it done.'
                       when r.refund_method = 'TOAST_API' and r.psp_refund_status = 'PENDING' and r.failure_reason is null
                       then 'Toast is refunding this. Nothing to do yet.'
                       else 'Refund ' || app.fmt_cents(r.refund_amount_cents) || ' in Toast, then mark it done.' end)
        order by r.created_at), '[]'::jsonb)
      from order_refunds_and_disputes r left join orders o on o.id = r.order_id left join reservations rv on rv.id = r.reservation_id
     where r.store_id = s.id and r.resolved_at is null and r.refund_scope <> 'MAKE_GOOD_CREDIT'),
    'late_payments', (select coalesce(jsonb_agg(jsonb_build_object('session_ref', cs.session_ref, 'purpose', cs.purpose, 'order_id', cs.order_id,
        'reservation_id', cs.reservation_id, 'amount_cents', cs.late_amount_cents, 'paid_at', cs.late_paid_at, 'session_status', cs.status,
        'refund_id', cs.refund_id) order by cs.late_paid_at desc), '[]'::jsonb)
      from payment_checkout_sessions cs where cs.store_id = s.id and cs.late_paid_at > now() - interval '30 days'),
    'amount_mismatches', (select coalesce(jsonb_agg(jsonb_build_object('session_ref', cs.session_ref, 'order_id', cs.order_id,
        'due_cents', cs.amount_cents, 'paid_cents', cs.late_amount_cents, 'at', cs.updated_at, 'refund_id', cs.refund_id) order by cs.updated_at desc), '[]'::jsonb)
      from payment_checkout_sessions cs where cs.store_id = s.id and cs.status = 'FAILED' and cs.late_paid_at is null
        and cs.late_amount_cents is not null and cs.updated_at > now() - interval '30 days'),
    'awaiting_payment', (select count(*) from orders where store_id = s.id and status = 'PENDING_PAYMENT'));
end $$;

create or replace function public.op_set_integration_secret(p_brand_id uuid, p_store_id uuid, p_provider text, p_key text, p_value text) returns jsonb
language plpgsql volatile security definer set search_path = public, app, vault as $$
declare op operator_users; ref integration_secret_refs; sid uuid; v_name text;
begin
  op := app.require_operator(p_brand_id, null, 'BRAND_HQ_ADMIN');
  if p_provider not in ('TOAST', 'TOAST_CHECKOUT', 'PAYMENTS', 'OPENTABLE', 'NEXORA') then raise exception 'Unknown connection.'; end if;
  if p_key !~ '^[a-z_]{2,40}$' then raise exception 'Unknown credential.'; end if;
  select * into ref from integration_secret_refs where brand_id = p_brand_id and provider = p_provider and key = p_key and store_id is not distinct from p_store_id;
  if coalesce(p_value, '') = '' then
    if found then
      delete from vault.secrets where id = ref.vault_secret_id;
      delete from integration_secret_refs where vault_secret_id = ref.vault_secret_id;
    end if;
    return jsonb_build_object('key', p_key, 'set', false);
  end if;
  if length(p_value) > 4000 then raise exception 'That value is too long.'; end if;
  v_name := 'int:' || p_brand_id || ':' || coalesce(p_store_id::text, 'all') || ':' || p_provider || ':' || p_key;
  if found then
    perform vault.update_secret(ref.vault_secret_id, p_value);
    update integration_secret_refs set hint = '…' || right(p_value, 4), updated_at = now() where vault_secret_id = ref.vault_secret_id;
  else
    sid := vault.create_secret(p_value, v_name, p_provider || ' ' || p_key);
    insert into integration_secret_refs (brand_id, store_id, provider, key, vault_secret_id, hint) values (p_brand_id, p_store_id, p_provider, p_key, sid, '…' || right(p_value, 4));
  end if;
  perform app.audit(p_brand_id, 'INTEGRATION_CHANGE', 'OPERATOR', op.id, 'integration_secret_refs', coalesce(ref.vault_secret_id, sid), 'INTERNAL',
    jsonb_build_object('provider', p_provider, 'credential', p_key, 'store_id', p_store_id));
  return jsonb_build_object('key', p_key, 'set', true, 'hint', '…' || right(p_value, 4));
end $$;

-- the wording under the Pay button follows the new checkout, unless someone changed it in PCD Kitchen
update brand_app_config set data = jsonb_set(data, '{strings,checkout_note}', '"You pay on a secure payment page. Your order goes to the kitchen once the payment is confirmed."')
 where section = 'content' and data #>> '{strings,checkout_note}' = 'Payment is handled by Toast. Your order goes to the kitchen once Toast confirms it.';

-- ---------------------------------------------------------------------------
-- grants
-- ---------------------------------------------------------------------------
revoke execute on function app.checkout_connection(uuid, uuid), app.checkout_required(uuid, uuid), app.intent_provider(text), app.checkout_label(text), app.checkout_function(text)
  from public, anon, authenticated;
