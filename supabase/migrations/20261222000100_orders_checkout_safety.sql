-- =============================================================================
-- Orders & Toast hosted checkout: safety fixes
--
--  * place_order replays return the live checkout (or the paid state); concurrent
--    double taps replay instead of failing; no fabricated card capture when Toast
--    checkout is OFF (pay at the counter must be chosen explicitly; demo brands with
--    no checkout connection keep the MockPaymentAdapter); a non-demo brand cannot
--    take orders through the SIMULATED checkout.
--  * reward / points holds live as long as the checkout session; a payment that
--    lands after a hold was released re-commits the points (or flags it).
--  * a Toast payment confirmed after the session expired / was cancelled, or for
--    the wrong amount, is recorded and refunded automatically and shown to staff.
--  * checkout_simulate only works for SIMULATED sessions of a store whose
--    TOAST_CHECKOUT mode is still SIMULATED, on a DEMO brand or a training store.
--  * refunds are honest: PENDING → (Toast refund through the checkout contract's
--    refund_path | MANUAL: staff refund in Toast, then op_mark_toast_refund_done)
--    → SUCCEEDED. Simulated / gift card refunds settle at once; demo mock captures
--    are NOT_APPLICABLE (no money moved).
--  * cancelling an order releases holds, restores stock and refunds what was paid.
--  * sales report uses the 4 AM business day and no longer double-subtracts refunds.
-- =============================================================================

-- ---------------------------------------------------------------------------
-- schema
-- ---------------------------------------------------------------------------
alter table payment_checkout_sessions add column if not exists verify_requested_at timestamptz;
alter table payment_checkout_sessions add column if not exists late_paid_at timestamptz;
alter table payment_checkout_sessions add column if not exists late_amount_cents integer;
alter table payment_checkout_sessions add column if not exists refund_id uuid;
alter table payment_checkout_sessions force row level security;   -- AGENTS.md invariant 1
create index if not exists payment_checkout_sessions_order_idx on payment_checkout_sessions (order_id) where order_id is not null;

alter table orders add column if not exists stock_taken jsonb not null default '[]'::jsonb;     -- tracked stock this order took
alter table orders add column if not exists applied_offers jsonb not null default '[]'::jsonb;  -- offers from the quote (for redemptions)

alter table payment_intents drop constraint if exists payment_intents_provider_check;
alter table payment_intents add constraint payment_intents_provider_check
  check (provider in ('MOCK', 'STRIPE', 'ADYEN', 'GIFT_CARD', 'TOAST', 'IN_STORE'));

alter table order_refunds_and_disputes alter column order_id drop not null;
alter table order_refunds_and_disputes add column if not exists checkout_session_id uuid;
alter table order_refunds_and_disputes add column if not exists reservation_id uuid;
alter table order_refunds_and_disputes add column if not exists refund_method text;
alter table order_refunds_and_disputes add column if not exists failure_reason text;
alter table order_refunds_and_disputes add column if not exists provider_attempts integer not null default 0;
alter table order_refunds_and_disputes add column if not exists auto_key text;
alter table order_refunds_and_disputes add column if not exists updated_at timestamptz not null default now();
alter table order_refunds_and_disputes drop constraint if exists order_refunds_refund_method_check;
alter table order_refunds_and_disputes add constraint order_refunds_refund_method_check
  check (refund_method is null or refund_method in ('TOAST_API', 'MANUAL', 'SIMULATED', 'GIFT_CARD', 'DEMO', 'NONE'));
alter table order_refunds_and_disputes drop constraint if exists order_refunds_target_check;
alter table order_refunds_and_disputes add constraint order_refunds_target_check check (order_id is not null or checkout_session_id is not null);
alter table order_refunds_and_disputes drop constraint if exists order_refunds_and_disputes_reason_code_check;
alter table order_refunds_and_disputes add constraint order_refunds_and_disputes_reason_code_check check (reason_code in (
  'POS_HANDOFF_TIMEOUT', 'ITEM_MISSING', 'FOOD_QUALITY', 'LATE_DELIVERY', 'CUSTOMER_CANCEL', 'STORE_OFFLINE', 'PSP_CHARGEBACK',
  'COURIER_DAMAGE', 'LATE_PAYMENT', 'PAYMENT_MISMATCH', 'ORDER_CANCELLED', 'BOOKING_FAILED', 'RESERVATION_CANCELLED'));
create unique index if not exists order_refunds_auto_key on order_refunds_and_disputes (brand_id, auto_key) where auto_key is not null;
create index if not exists order_refunds_session_idx on order_refunds_and_disputes (checkout_session_id) where checkout_session_id is not null;
create index if not exists order_refunds_open_idx on order_refunds_and_disputes (store_id, created_at) where resolved_at is null;

-- ---------------------------------------------------------------------------
-- small helpers
-- ---------------------------------------------------------------------------
-- Orders a guest (by phone or email) has actually placed with the brand.
create or replace function app.guest_order_count(p_brand uuid, p_phone text, p_email text) returns integer
language sql stable security definer set search_path = public, app as $$
  select count(*)::int from orders o
   where o.brand_id = p_brand and o.status not in ('CANCELLED', 'PENDING_PAYMENT')
     and ((nullif(p_phone, '') is not null and o.guest_phone_10d = p_phone)
          or (nullif(p_email, '') is not null and lower(o.guest_email) = lower(p_email)));
$$;

-- How often a member, or a guest by phone / email, has used an offer.
create or replace function app.promo_uses(p_brand uuid, p_promo uuid, p_customer uuid, p_phone text, p_email text) returns integer
language sql stable security definer set search_path = public, app as $$
  select count(*)::int from promo_redemptions pr join orders o on o.id = pr.order_id
   where pr.brand_id = p_brand and pr.promo_campaign_id = p_promo
     and ((p_customer is not null and pr.customer_id = p_customer)
          or (p_customer is null and ((nullif(p_phone, '') is not null and o.guest_phone_10d = p_phone)
                                      or (nullif(p_email, '') is not null and lower(o.guest_email) = lower(p_email)))));
$$;

-- Money actually captured on an order and not yet refunded.
create or replace function app.order_refundable_cents(p_order uuid) returns integer
language sql stable security definer set search_path = public, app as $$
  select coalesce(sum(amount_cents - refunded_cents), 0)::int from payment_intents
   where order_id = p_order and status in ('CAPTURED', 'PARTIALLY_REFUNDED');
$$;

-- Has the money on this checkout already been queued for a refund (here, or in the
-- reservation deposit queue when that exists)?
create or replace function app.checkout_has_refund(p_session uuid) returns boolean
language plpgsql stable security definer set search_path = public, app as $$
declare n integer;
begin
  select count(*) into n from order_refunds_and_disputes where checkout_session_id = p_session;
  if n = 0 and to_regclass('public.reservation_deposit_refunds') is not null then
    execute 'select count(*) from public.reservation_deposit_refunds where checkout_session_id = $1' into n using p_session;
  end if;
  return n > 0;
end $$;

-- One word the apps can switch on.
create or replace function app.order_payment_state(p_order uuid) returns text
language sql stable security definer set search_path = public, app as $$
  select case
    when o.status = 'PENDING_PAYMENT' then 'AWAITING_PAYMENT'
    when exists (select 1 from payment_intents p where p.order_id = o.id and p.status in ('CAPTURED', 'PARTIALLY_REFUNDED')) then
      case when exists (select 1 from payment_intents p where p.order_id = o.id and p.provider = 'IN_STORE' and p.status = 'REQUIRES_ACTION')
           then 'PAY_AT_COUNTER' else 'PAID' end
    when exists (select 1 from payment_intents p where p.order_id = o.id and p.status = 'REFUNDED') then 'REFUNDED'
    when exists (select 1 from payment_intents p where p.order_id = o.id and p.provider = 'IN_STORE' and p.status = 'REQUIRES_ACTION')
      then case when o.status = 'CANCELLED' then 'NOT_PAID' else 'PAY_AT_COUNTER' end
    when o.total_cents = 0 then 'NOTHING_DUE'
    else 'NOT_PAID' end
  from orders o where o.id = p_order;
$$;

-- The checkout as the apps see it, with any late payment / refund explained.
create or replace function app.checkout_view(cs payment_checkout_sessions) returns jsonb
language sql stable security definer set search_path = public, app as $$
  select app.checkout_json(cs) || jsonb_build_object(
    'late_payment', case when cs.late_paid_at is not null then jsonb_build_object('paid_at', cs.late_paid_at, 'amount_cents', cs.late_amount_cents) end,
    'refund', (select jsonb_build_object('id', r.id, 'amount_cents', r.refund_amount_cents, 'status', r.psp_refund_status, 'method', r.refund_method)
                 from order_refunds_and_disputes r where r.id = cs.refund_id),
    'message', case
      when cs.late_paid_at is not null and cs.purpose = 'RESERVATION_DEPOSIT'
        then 'Your deposit reached us after the hold ran out, so we are refunding it in full.'
      when cs.late_paid_at is not null
        then 'Your payment reached us after your order timed out, so we are refunding it in full.'
      when cs.refund_id is not null and cs.status = 'FAILED'
        then 'The amount paid did not match, so we are refunding it in full. Please try again.'
      when cs.refund_id is not null and cs.purpose = 'RESERVATION_DEPOSIT'
        then 'We could not hold your table, so we are refunding your deposit in full.'
      when cs.status = 'EXPIRED' then 'Your checkout timed out before payment. Nothing was charged.'
      when cs.status = 'CANCELLED' then 'Payment cancelled. Nothing was charged.'
      when cs.status = 'FAILED' then coalesce(cs.failure_reason, 'Payment did not go through.')
      end);
$$;

-- ---------------------------------------------------------------------------
-- loyalty: commit / release (a commit after a release re-spends the points)
-- ---------------------------------------------------------------------------
create or replace function app.settle_reward_hold(p_order uuid, p_commit boolean) returns void
language plpgsql security definer set search_path = public, app as $$
declare o orders; acct loyalty_accounts; held integer; released boolean;
begin
  select * into o from orders where id = p_order;
  if o.customer_id is null or o.loyalty_points_held = 0 then return; end if;
  select * into acct from loyalty_accounts where brand_id = o.brand_id and customer_id = o.customer_id;
  if acct.id is null then return; end if;
  if exists (select 1 from loyalty_ledger_entries where brand_id = o.brand_id and idempotency_key = 'commit:' || o.id) then return; end if;
  released := exists (select 1 from loyalty_ledger_entries where brand_id = o.brand_id and idempotency_key = 'release:' || o.id);
  held := o.loyalty_points_held;
  if p_commit then
    if not released then
      perform app.loyalty_post(o.brand_id, acct.id, o.id, 'REDEEM_COMMIT', -held, -held, 'Reward redeemed on order #' || o.order_number, null, 'commit:' || o.id);
    else
      -- the hold was let go (e.g. a slow payment); spend the points now if they are still there
      begin
        perform app.loyalty_post(o.brand_id, acct.id, o.id, 'REDEEM_COMMIT', -held, 0, 'Reward redeemed on order #' || o.order_number, null, 'commit:' || o.id);
      exception when others then
        perform app.log_run(o.brand_id, o.store_id, 'TOAST_CHECKOUT', 'LOYALTY_COMMIT', false, null,
          format('Order #%s used %s points the guest no longer has. Check it before handing over.', o.order_number, held),
          jsonb_build_object('order_id', o.id, 'error', sqlerrm));
        perform app.outbox(o.brand_id, 'ORDER', o.id, 'order.lifecycle.events', 'order.loyalty_commit_failed', jsonb_build_object('points', held));
      end;
    end if;
  elsif not released then
    perform app.loyalty_post(o.brand_id, acct.id, o.id, 'HOLD_RELEASE', 0, -held, 'Reward hold released for order #' || o.order_number, null, 'release:' || o.id);
  end if;
end $$;

-- Hold sweeper: never release while the guest can still pay on an open checkout.
create or replace function app.sweep_loyalty_holds() returns integer
language plpgsql volatile security definer set search_path = public, app as $$
declare o orders; n integer := 0;
begin
  for o in select ord.* from orders ord join loyalty_programs lp on lp.brand_id = ord.brand_id and lp.is_active
            where ord.loyalty_points_held > 0 and ord.status in ('FAILED_POS_HANDOFF', 'PENDING_PAYMENT')
              and ord.placed_at < now() - make_interval(secs => lp.hold_ttl_seconds)
              and not exists (select 1 from payment_checkout_sessions cs where cs.order_id = ord.id and cs.status in ('CREATED', 'OPEN'))
              and not exists (select 1 from loyalty_ledger_entries le where le.brand_id = ord.brand_id
                                and le.idempotency_key in ('commit:' || ord.id, 'release:' || ord.id)) loop
    perform app.settle_reward_hold(o.id, false);
    n := n + 1;
  end loop;
  return n;
end $$;

-- Give back what an order took: reward / points and tracked stock. Safe to call twice.
create or replace function app.order_unwind(p_order uuid) returns void
language plpgsql volatile security definer set search_path = public, app as $$
declare o orders; e jsonb; acct loyalty_accounts;
begin
  select * into o from orders where id = p_order;
  if not found then return; end if;
  if o.customer_id is not null and o.loyalty_points_held > 0 then
    if exists (select 1 from loyalty_ledger_entries where brand_id = o.brand_id and idempotency_key = 'commit:' || o.id) then
      select * into acct from loyalty_accounts where brand_id = o.brand_id and customer_id = o.customer_id;
      perform app.loyalty_post(o.brand_id, acct.id, o.id, 'REVERSE', o.loyalty_points_held, 0,
        'Points returned: order #' || o.order_number || ' was cancelled', null, 'unredeem:' || o.id);
    else
      perform app.settle_reward_hold(o.id, false);
    end if;
  end if;
  for e in select value from jsonb_array_elements(coalesce(o.stock_taken, '[]'::jsonb)) loop
    update catalog_item_overlays ov
       set stock_status = 'QUANTITY',
           quantity = (case when ov.stock_status = 'QUANTITY' then coalesce(ov.quantity, 0) else 0 end) + (e ->> 'quantity')::int
     where ov.store_id = o.store_id and ov.catalog_item_id = (e ->> 'catalog_item_id')::uuid
       and (ov.stock_status = 'QUANTITY' or (ov.stock_status = 'OUT_OF_STOCK' and ov.updated_by_operator_id is null));
  end loop;
  update orders set stock_taken = '[]'::jsonb where id = o.id and stock_taken <> '[]'::jsonb;
end $$;

-- ---------------------------------------------------------------------------
-- refunds
-- ---------------------------------------------------------------------------
-- Creates one refund and starts it on the right path. Money comes back from what was
-- captured (most recent first). Toast-hosted payments:
--   SIMULATED checkout             → settled by the simulator at once
--   live + settings.refund_path    → PENDING, toast-checkout Edge Function refunds through
--                                    the checkout contract and calls checkout_refund_result
--   live, no refund_path / no Edge → PENDING, MANUAL: staff refund in Toast, then
--                                    op_mark_toast_refund_done
-- Gift card portions are re-credited at once; demo mock captures move no money.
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
      if pi.provider = 'TOAST' then toast_part := toast_part + part;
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
    if coalesce(cs.mode, v_chk.mode) = 'SIMULATED' then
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

  -- start the Toast refund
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

  perform app.log_run(p_brand, p_store, 'TOAST_CHECKOUT', 'REFUND', true, coalesce(cs.mode, null),
    format('Refund %s (%s) %s.', app.fmt_cents(v_total), lower(replace(p_reason, '_', ' ')),
      case r.refund_method when 'MANUAL' then 'waiting for staff to refund it in Toast'
                           when 'TOAST_API' then 'sent to Toast'
                           when 'DEMO' then 'recorded (demo payment, no money moved)'
                           else 'done' end),
    jsonb_build_object('refund_id', r.id, 'order_id', p_order, 'session_ref', cs.session_ref, 'method', r.refund_method));
  perform app.outbox(p_brand, case when p_order is not null then 'ORDER' else 'PAYMENT' end, coalesce(p_order, cs.id),
    'order.lifecycle.events', 'payment.refund_created',
    jsonb_build_object('refund_id', r.id, 'amount_cents', v_total, 'method', r.refund_method, 'status', r.psp_refund_status, 'reason', p_reason));
  return r;
end $$;

-- Refund the money taken on one checkout session (late payment, wrong amount, booking
-- that could not be made). Idempotent: one automatic refund per session.
--   reservation builders: perform app.refund_checkout(cs.id, null, 'BOOKING_FAILED', 'OpenTable could not book the table');
create or replace function app.refund_checkout(p_session uuid, p_amount integer, p_reason text, p_note text default null)
returns order_refunds_and_disputes
language plpgsql volatile security definer set search_path = public, app as $$
declare cs payment_checkout_sessions; r order_refunds_and_disputes; v_amount integer; pi payment_intents;
begin
  select * into cs from payment_checkout_sessions where id = p_session;
  if not found then raise exception 'Checkout not found.'; end if;
  select * into r from order_refunds_and_disputes where brand_id = cs.brand_id and auto_key = 'checkout:' || cs.id;
  if found then return r; end if;
  v_amount := coalesce(p_amount, cs.late_amount_cents, (cs.verification ->> 'amount_cents')::int, cs.amount_cents);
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

-- What the toast-checkout Edge Function needs to refund through the checkout contract.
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
    'session_ref', cs.session_ref, 'provider_session_id', cs.provider_session_id, 'provider_payment_id', cs.provider_payment_id,
    'refund_path', (app.connection(r.brand_id, r.store_id, 'TOAST_CHECKOUT')).settings ->> 'refund_path');
end $$;

-- The Edge Function reports the provider refund. A failure falls back to a manual refund.
create or replace function public.checkout_refund_result(p_refund_id uuid, p_ok boolean, p_reference text, p_error text default null) returns jsonb
language plpgsql volatile security definer set search_path = public, app as $$
declare r order_refunds_and_disputes;
begin
  select * into r from order_refunds_and_disputes where id = p_refund_id for update;
  if not found then raise exception 'Refund not found.'; end if;
  if r.psp_refund_status <> 'PENDING' then return to_jsonb(r); end if;   -- already settled (e.g. by staff)
  if p_ok then
    if coalesce(p_reference, '') = '' then raise exception 'A refund reference from Toast is required.'; end if;
    update order_refunds_and_disputes set psp_refund_status = 'SUCCEEDED', psp_refund_ref = p_reference, failure_reason = null,
      resolved_at = case when toast_void_refund_status in ('VOIDED_API', 'NOT_APPLICABLE', 'MANUAL_POS_DONE') then now() end, updated_at = now()
     where id = r.id returning * into r;
  else
    update order_refunds_and_disputes set refund_method = 'MANUAL', failure_reason = left(coalesce(p_error, 'Toast did not refund it.'), 300),
      updated_at = now() where id = r.id returning * into r;
  end if;
  perform app.log_run(r.brand_id, r.store_id, 'TOAST_CHECKOUT', 'REFUND', p_ok, null,
    case when p_ok then 'Toast refunded ' || app.fmt_cents(r.refund_amount_cents) || '.'
         else 'Toast could not refund ' || app.fmt_cents(r.refund_amount_cents) || '. Refund it in Toast by hand: ' || coalesce(p_error, '?') end,
    jsonb_build_object('refund_id', r.id, 'reference', p_reference));
  return to_jsonb(r);
end $$;

-- ---------------------------------------------------------------------------
-- cancelling an order: release holds, restore stock, refund what was paid
-- ---------------------------------------------------------------------------
create or replace function app.cancel_order(p_order uuid, p_note text, p_actor_type text, p_actor uuid, p_reason text default 'ORDER_CANCELLED')
returns void
language plpgsql volatile security definer set search_path = public, app as $$
declare o orders; cs payment_checkout_sessions; v_refundable integer; tc integration_connections;
begin
  select * into o from orders where id = p_order for update;
  if not found then raise exception 'Order not found'; end if;
  if o.status = 'PENDING_PAYMENT' then
    for cs in select * from payment_checkout_sessions where order_id = o.id and status in ('CREATED', 'OPEN') loop
      perform app.checkout_finalize(cs.id, false, null, 'CANCELLED');
    end loop;
    select * into o from orders where id = p_order;
    if o.status = 'PENDING_PAYMENT' then
      update orders set status = 'CANCELLED' where id = o.id;
      perform app.order_event(o.brand_id, o.id, 'PENDING_PAYMENT', 'CANCELLED', p_actor_type, p_actor, coalesce(p_note, 'Cancelled before payment'));
      update payment_intents set status = 'FAILED' where order_id = o.id and status = 'REQUIRES_ACTION';
      perform app.order_unwind(o.id);
    end if;
    return;
  end if;
  if o.status in ('CANCELLED', 'REFUNDED', 'COMPLETED') then
    raise exception 'Order #% is already %.', o.order_number, lower(o.status);
  end if;
  update orders set status = 'CANCELLED' where id = o.id;
  perform app.order_event(o.brand_id, o.id, o.status, 'CANCELLED', p_actor_type, p_actor, p_note);
  perform app.outbox(o.brand_id, 'ORDER', o.id, 'order.lifecycle.events', 'order.cancelled', jsonb_build_object('order_number', o.order_number));
  update payment_intents set status = 'VOIDED' where order_id = o.id and provider = 'IN_STORE' and status = 'REQUIRES_ACTION';
  perform app.order_unwind(o.id);
  v_refundable := app.order_refundable_cents(o.id);
  if v_refundable > 0 then
    perform app.refund_create(o.brand_id, o.store_id, o.id, null, null, v_refundable, 'FULL', p_reason,
      coalesce(p_note, 'Order cancelled'), case when p_actor_type = 'OPERATOR' then p_actor end, 'cancel:' || o.id);
  end if;
  tc := app.connection(o.brand_id, o.store_id, 'TOAST');
  if o.pos_status = 'ACCEPTED' and o.toast_order_guid is not null and tc.mode in ('SANDBOX', 'PRODUCTION') then
    perform app.log_run(o.brand_id, o.store_id, 'TOAST', 'ORDER_VOID', false, tc.mode,
      'Order #' || o.order_number || ' was cancelled in the app. Void it in Toast too.', jsonb_build_object('order_id', o.id, 'toast_order_guid', o.toast_order_guid));
    perform app.outbox(o.brand_id, 'ORDER', o.id, 'order.lifecycle.events', 'order.void_requested', jsonb_build_object('toast_order_guid', o.toast_order_guid));
  end if;
end $$;

-- ---------------------------------------------------------------------------
-- TOAST HOSTED CHECKOUT state machine
-- ---------------------------------------------------------------------------
-- Payment result → move the order / reservation on. Idempotent.
--  * live confirmations must carry amount_cents (tip_cents optional); without it the
--    session stays open and the next verify decides
--  * wrong amount → FAILED, the order is let go and the money refunded
--  * payment after EXPIRED / CANCELLED / FAILED → recorded (late_paid_at) and refunded
create or replace function app.checkout_finalize(p_session uuid, p_ok boolean, p_verification jsonb, p_reason text) returns payment_checkout_sessions
language plpgsql volatile security definer set search_path = public, app as $$
declare cs payment_checkout_sessions; o orders; ok boolean; earn integer; prog loyalty_programs; v_paid integer; v_tip integer;
  mismatch boolean := false; r order_refunds_and_disputes; rv record; x jsonb;
begin
  select * into cs from payment_checkout_sessions where id = p_session for update;
  if not found then return null; end if;

  if p_ok then
    v_paid := nullif(p_verification ->> 'amount_cents', '')::int;
    v_tip := coalesce(nullif(p_verification ->> 'tip_cents', '')::int, 0);
    if v_paid is null and cs.mode <> 'SIMULATED' then
      if cs.status in ('CREATED', 'OPEN') or cs.late_paid_at is null then
        perform app.log_run(cs.brand_id, cs.store_id, 'TOAST_CHECKOUT', 'CHECKOUT_VERIFY', false, cs.mode,
          'Toast said paid but sent no amount, so the payment is not accepted yet.', jsonb_build_object('session_ref', cs.session_ref, 'verification', p_verification));
      end if;
      return cs;
    end if;
    v_paid := coalesce(v_paid, cs.amount_cents);
    mismatch := (v_paid - v_tip) <> cs.amount_cents;
  end if;

  -- already finished
  if cs.status = 'PAID' then return cs; end if;
  if cs.status in ('FAILED', 'CANCELLED', 'EXPIRED') then
    if p_ok and cs.late_paid_at is null then
      update payment_checkout_sessions set late_paid_at = now(), late_amount_cents = v_paid,
        provider_payment_id = coalesce(p_verification ->> 'payment_id', provider_payment_id),
        verification = coalesce(verification, '{}'::jsonb) || jsonb_build_object('late', p_verification), updated_at = now()
       where id = cs.id returning * into cs;
      perform app.log_run(cs.brand_id, cs.store_id, 'TOAST_CHECKOUT', 'LATE_PAYMENT', false, cs.mode,
        format('Toast took %s on checkout %s after it had %s. Refunding it.', app.fmt_cents(v_paid), cs.session_ref, lower(cs.status)),
        jsonb_build_object('session_ref', cs.session_ref, 'verification', p_verification));
      if cs.purpose = 'RESERVATION_DEPOSIT' then
        perform app.reservation_after_payment(cs.reservation_id, true, cs);   -- the reservation flow queues its own deposit refund
      end if;
      if not app.checkout_has_refund(cs.id) then
        r := app.refund_checkout(cs.id, v_paid, 'LATE_PAYMENT', 'Paid after the checkout ' || lower(cs.status));
      end if;
      perform app.outbox(cs.brand_id, case when cs.order_id is not null then 'ORDER' else 'PAYMENT' end, coalesce(cs.order_id, cs.id),
        'order.lifecycle.events', 'payment.late', jsonb_build_object('session_ref', cs.session_ref, 'amount_cents', v_paid, 'refund_id', r.id));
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
    update payment_checkout_sessions set status = 'FAILED', verification = p_verification, late_amount_cents = v_paid,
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
    elsif cs.purpose = 'RESERVATION_DEPOSIT' then
      perform app.reservation_after_payment(cs.reservation_id, false, cs);
    end if;
    if not app.checkout_has_refund(cs.id) then
      r := app.refund_checkout(cs.id, v_paid, 'PAYMENT_MISMATCH', 'Paid ' || app.fmt_cents(v_paid) || ', due ' || app.fmt_cents(cs.amount_cents));
    end if;
    perform app.outbox(cs.brand_id, case when cs.order_id is not null then 'ORDER' else 'PAYMENT' end, coalesce(cs.order_id, cs.id),
      'order.lifecycle.events', 'payment.mismatch', jsonb_build_object('session_ref', cs.session_ref, 'paid_cents', v_paid, 'due_cents', cs.amount_cents));
    select * into cs from payment_checkout_sessions where id = cs.id;
    return cs;
  end if;

  update payment_checkout_sessions set status = case when p_ok then 'PAID' when p_reason = 'EXPIRED' then 'EXPIRED'
                                                     when p_reason = 'CANCELLED' then 'CANCELLED' else 'FAILED' end,
    paid_at = case when p_ok then now() end, verification = p_verification, failure_reason = case when p_ok then null else p_reason end,
    provider_payment_id = coalesce(p_verification ->> 'payment_id', provider_payment_id), updated_at = now()
   where id = cs.id returning * into cs;
  perform app.log_run(cs.brand_id, cs.store_id, 'TOAST_CHECKOUT', 'CHECKOUT_VERIFY', p_ok, cs.mode,
    case when p_ok then 'Payment verified for ' || app.fmt_cents(cs.amount_cents) || '.' else 'Payment not completed: ' || coalesce(p_reason, '?') end,
    jsonb_build_object('session_ref', cs.session_ref, 'verification', p_verification));

  if cs.purpose = 'ORDER' then
    select * into o from orders where id = cs.order_id for update;
    if p_ok then
      update payment_intents set status = 'CAPTURED', captured_at = now(), amount_cents = v_paid,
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
        perform app.refund_checkout(cs.id, v_paid, 'BOOKING_FAILED', 'Deposit paid but the table could not be booked');
        select * into cs from payment_checkout_sessions where id = cs.id;
      end if;
    end if;
  end if;
  return cs;
end $$;

-- Simulated checkout: the in-app sandbox reports the shopper's choice. Only for sessions
-- made in SIMULATED mode, while the store is still SIMULATED, on a demo brand or a
-- training store. Never for SANDBOX / PRODUCTION sessions.
create or replace function public.checkout_simulate(p_session_ref text, p_outcome text default 'PAID') returns jsonb
language plpgsql volatile security definer set search_path = public, app as $$
declare cs payment_checkout_sessions; v_live boolean;
begin
  select * into cs from payment_checkout_sessions where session_ref = p_session_ref;
  if not found then raise exception 'Checkout not found.'; end if;
  if cs.mode <> 'SIMULATED' then raise exception 'This checkout is paid on the Toast page.'; end if;
  if app.connection_mode(cs.brand_id, cs.store_id, 'TOAST_CHECKOUT') <> 'SIMULATED' then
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

-- Anyone holding the (unguessable) session reference can see its state.
create or replace function public.checkout_status(p_session_ref text) returns jsonb
language plpgsql stable security definer set search_path = public, app as $$
declare cs payment_checkout_sessions;
begin
  select * into cs from payment_checkout_sessions where session_ref = p_session_ref;
  if not found then raise exception 'Checkout not found.'; end if;
  return app.checkout_view(cs) || jsonb_build_object(
    'order', case when cs.order_id is not null then (select jsonb_build_object('id', id, 'status', status, 'order_number', order_number, 'pos_status', pos_status,
                                                       'payment_state', app.order_payment_state(id), 'promised_at', promised_at)
                                                       from orders where id = cs.order_id) end,
    'reservation', case when cs.reservation_id is not null then (select jsonb_build_object('id', id, 'status', status, 'confirmation', ot_confirmation_number)
                                                                   from reservations where id = cs.reservation_id) end);
end $$;

-- Live: the toast-checkout Edge Function stores the hosted page it got from Toast …
create or replace function public.checkout_set_page(p_session_ref text, p_url text, p_provider_session_id text) returns jsonb
language plpgsql volatile security definer set search_path = public, app as $$
declare cs payment_checkout_sessions;
begin
  if p_url is null or p_url !~ '^https://' then raise exception 'Checkout URL must be https.'; end if;
  select * into cs from payment_checkout_sessions where session_ref = p_session_ref for update;
  if not found then raise exception 'Checkout not found.'; end if;
  if cs.mode = 'SIMULATED' then raise exception 'Simulated checkouts have no Toast page.'; end if;
  if cs.status not in ('CREATED', 'OPEN') then raise exception 'Checkout is no longer open.'; end if;
  if cs.expires_at < now() then raise exception 'This checkout timed out. Please start again.'; end if;
  update payment_checkout_sessions set checkout_url = p_url, provider_session_id = coalesce(p_provider_session_id, provider_session_id),
    status = 'OPEN', updated_at = now()
   where id = cs.id returning * into cs;
  return app.checkout_json(cs);
end $$;

-- … and, after verifying with Toast (signed webhook or a server-side status query), confirms it.
create or replace function public.checkout_confirm(p_session_ref text, p_paid boolean, p_verification jsonb, p_reason text default null) returns jsonb
language plpgsql volatile security definer set search_path = public, app as $$
declare cs payment_checkout_sessions;
begin
  select * into cs from payment_checkout_sessions where session_ref = p_session_ref;
  if not found then raise exception 'Checkout not found.'; end if;
  if cs.mode = 'SIMULATED' then raise exception 'Simulated checkouts are confirmed in the app.'; end if;
  if not coalesce(p_paid, false) and cs.status in ('PAID', 'FAILED', 'CANCELLED', 'EXPIRED') then return app.checkout_view(cs); end if;
  cs := app.checkout_finalize(cs.id, coalesce(p_paid, false), p_verification, coalesce(p_reason, case when not coalesce(p_paid, false) then 'Payment was not completed.' end));
  return app.checkout_view(cs);
end $$;

-- The shopper closed the checkout without paying. A live page that was opened may still be
-- paid in another tab, so it is re-checked with Toast and left to expire.
create or replace function public.checkout_cancel(p_session_ref text) returns jsonb
language plpgsql volatile security definer set search_path = public, app as $$
declare cs payment_checkout_sessions;
begin
  select * into cs from payment_checkout_sessions where session_ref = p_session_ref;
  if not found then raise exception 'Checkout not found.'; end if;
  if cs.status not in ('CREATED', 'OPEN') then return public.checkout_status(p_session_ref); end if;
  if cs.mode <> 'SIMULATED' and cs.status = 'OPEN' then
    perform app.call_function('toast-checkout', jsonb_build_object('action', 'verify', 'session_ref', cs.session_ref));
    update payment_checkout_sessions set verify_requested_at = now() where id = cs.id;
    return public.checkout_status(p_session_ref) || jsonb_build_object('still_open', true,
      'message', 'If you already paid on the Toast page, we will finish your order as soon as Toast confirms it.');
  end if;
  cs := app.checkout_finalize(cs.id, false, null, 'CANCELLED');
  return public.checkout_status(p_session_ref);
end $$;

-- Expire unpaid sessions. Live pages that were opened get one Toast re-check and a grace
-- period (settings.expiry_grace_minutes, default 10) before they are let go.
create or replace function app.sweep_checkouts() returns integer
language plpgsql volatile security definer set search_path = public, app as $$
declare cs payment_checkout_sessions; n integer := 0; grace integer;
begin
  for cs in select * from payment_checkout_sessions where status in ('CREATED', 'OPEN') and expires_at < now() order by expires_at for update skip locked loop
    if cs.mode in ('SANDBOX', 'PRODUCTION') and cs.status = 'OPEN' then
      grace := greatest(coalesce(((app.connection(cs.brand_id, cs.store_id, 'TOAST_CHECKOUT')).settings ->> 'expiry_grace_minutes')::int, 10), 1);
      if cs.verify_requested_at is null or cs.verify_requested_at < cs.expires_at then
        perform app.call_function('toast-checkout', jsonb_build_object('action', 'verify', 'session_ref', cs.session_ref));
        update payment_checkout_sessions set verify_requested_at = now() where id = cs.id;
        continue;
      end if;
      continue when cs.expires_at > now() - make_interval(mins => grace);
    end if;
    perform app.checkout_finalize(cs.id, false, null, 'EXPIRED');
    n := n + 1;
  end loop;
  return n;
end $$;

-- ---------------------------------------------------------------------------
-- QUOTE (guests: first-order and per-guest limits by phone / email; reward items must be
-- sold at the store and in stock)
-- ---------------------------------------------------------------------------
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
  if not (st ->> 'accepting')::boolean then errors := errors || to_jsonb(st ->> 'reason'); end if;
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

-- ---------------------------------------------------------------------------
-- PLACE ORDER
-- ---------------------------------------------------------------------------
-- payload.payment.method = 'PAY_AT_COUNTER' (or 'IN_STORE'): pay when collecting. Only when
-- the restaurant's Toast checkout is OFF, and not for delivery.
-- Response: get_order(...) + payment_state + checkout (when one exists) [+ idempotent_replay].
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

  -- Toast hosted checkout: when it is on for this location every card payment goes through it
  v_checkout := case when charge > 0 then app.checkout_required(v_brand, s.id) end;
  if v_checkout is not null then
    if gc_apply > 0 then raise exception 'Gift cards are paid on the Toast checkout page. Remove the gift card here and use it there.'; end if;
    if v_counter then raise exception 'This restaurant takes payment online when you order.'; end if;
    if v_checkout = 'SIMULATED' and v_brand_status <> 'DEMO' and not s.is_training_mode then
      raise exception 'Online payment for this restaurant is still in test mode, so orders cannot be placed yet. Please call the restaurant.';
    end if;
    v_pay := 'TOAST';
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
    coalesce(p_payload ->> 'fulfillment_mode', 'PICKUP'), case when v_pay = 'TOAST' then 'PENDING_PAYMENT' else 'RECEIVED' end, (q ->> 'is_scheduled')::boolean, (q ->> 'promised_at')::timestamptz,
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

  -- 7b'. Toast hosted checkout: wait for Toast to verify the payment (app.checkout_finalize moves the order on)
  if v_pay = 'TOAST' then
    insert into payment_intents (brand_id, order_id, provider, method_label, amount_cents, status, psp_reference)
    values (v_brand, o.id, 'TOAST', 'Toast checkout', charge, 'REQUIRES_ACTION', null);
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

-- ---------------------------------------------------------------------------
-- TOAST · WRITE
-- ---------------------------------------------------------------------------
-- Payment tender on the Toast check: only money that was really captured in the app, and not
-- when Toast's own checkout already attached it (setting on TOAST_CHECKOUT, falling back to TOAST).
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
    'restaurantGuid', s.toast_restaurant_guid));
end $$;

-- Edge Function reports the result of the Toast order write. A cancelled order that still
-- reached Toast is flagged for a void instead of coming back to life.
create or replace function public.toast_order_result(p_order_id uuid, p_ok boolean, p_toast_guid text, p_error text) returns void
language plpgsql volatile security definer set search_path = public, app as $$
declare o orders;
begin
  select * into o from orders where id = p_order_id for update;
  if not found then return; end if;
  if o.status in ('CANCELLED', 'REFUNDED') then
    if p_ok then
      update orders set pos_status = 'ACCEPTED', toast_order_guid = coalesce(nullif(p_toast_guid, '')::uuid, toast_order_guid) where id = o.id;
      perform app.outbox(o.brand_id, 'ORDER', o.id, 'order.lifecycle.events', 'order.void_requested', jsonb_build_object('toast_order_guid', p_toast_guid));
      perform public.integration_report(o.brand_id, o.store_id, 'TOAST', 'ORDER_WRITE', false,
        'Order #' || o.order_number || ' was cancelled here but reached Toast. Void it in Toast.', jsonb_build_object('order_id', o.id, 'toast_order_guid', p_toast_guid));
    end if;
    return;
  end if;
  if p_ok then
    update orders set pos_status = 'ACCEPTED', pos_failure_reason = null,
      toast_order_guid = coalesce(nullif(p_toast_guid, '')::uuid, toast_order_guid),
      status = case when status = 'FAILED_POS_HANDOFF' then 'RECEIVED' else status end
     where id = o.id;
    if o.status = 'FAILED_POS_HANDOFF' then perform app.order_event(o.brand_id, o.id, 'FAILED_POS_HANDOFF', 'RECEIVED', 'POS', null, 'Landed in Toast'); end if;
    perform app.outbox(o.brand_id, 'ORDER', o.id, 'order.lifecycle.events', 'order.pos_accepted', jsonb_build_object('toast_order_guid', p_toast_guid));
    perform public.integration_report(o.brand_id, o.store_id, 'TOAST', 'ORDER_WRITE', true, 'Order #' || o.order_number || ' is in Toast.', jsonb_build_object('order_id', o.id, 'toast_order_guid', p_toast_guid));
  else
    update orders set pos_status = 'FAILED', pos_failure_reason = left(coalesce(p_error, 'Toast rejected the order'), 300),
      status = case when status in ('RECEIVED', 'FAILED_POS_HANDOFF') then 'FAILED_POS_HANDOFF' else status end
     where id = o.id;
    if o.status = 'RECEIVED' then perform app.order_event(o.brand_id, o.id, 'RECEIVED', 'FAILED_POS_HANDOFF', 'POS', null, p_error); end if;
    perform app.outbox(o.brand_id, 'ORDER', o.id, 'order.lifecycle.events', 'order.pos_handoff_failed', jsonb_build_object('reason', p_error));
    perform public.integration_report(o.brand_id, o.store_id, 'TOAST', 'ORDER_WRITE', false, 'Order #' || o.order_number || ': ' || coalesce(p_error, 'rejected'), jsonb_build_object('order_id', o.id));
  end if;
end $$;

-- Order handoff: Toast connection first (live → Edge Function, simulated → Orders API simulator),
-- otherwise the original POS path. Orders Toast would reject are stopped here with a clear reason.
create or replace function app.pos_handoff(p_order uuid) returns boolean
language plpgsql security definer set search_path = public, app as $$
declare o orders; pi pos_integrations; bad text; s stores; c integration_connections; req bigint; payload jsonb;
begin
  select * into o from orders where id = p_order for update;
  select * into s from stores where id = o.store_id;
  if o.status in ('PENDING_PAYMENT', 'CANCELLED', 'REFUNDED') then return false; end if;   -- never send unpaid or cancelled food
  c := app.connection(o.brand_id, o.store_id, 'TOAST');

  if c.id is not null and c.mode in ('SANDBOX', 'PRODUCTION', 'SIMULATED') then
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
    update orders set pos_status = 'SENT' where id = o.id;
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

-- ---------------------------------------------------------------------------
-- KITCHEN
-- ---------------------------------------------------------------------------
-- Order lifecycle: RECEIVED → PREPARING → READY → COMPLETED (earns points). Cancelling gives
-- back holds and stock and refunds what was paid.
CREATE OR REPLACE FUNCTION public.op_advance_order(p_order_id uuid, p_to_status text, p_note text DEFAULT NULL::text)
 RETURNS jsonb
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO 'public', 'app'
AS $function$
declare o orders; op operator_users; acct loyalty_accounts; prog loyalty_programs; earn integer; ref customer_referrals;
  allowed boolean;
begin
  select * into o from orders where id = p_order_id for update;
  if not found then raise exception 'Order not found'; end if;
  op := app.require_operator(o.brand_id, o.store_id, case when p_to_status = 'CANCELLED' then 'SHIFT_LEAD' else 'CURBSIDE_RUNNER' end);
  allowed := (o.status, p_to_status) in (('RECEIVED', 'PREPARING'), ('PREPARING', 'READY'), ('READY', 'COMPLETED'),
              ('RECEIVED', 'READY'), ('RECEIVED', 'CANCELLED'), ('PREPARING', 'CANCELLED'), ('PREPARING', 'RECEIVED'), ('READY', 'PREPARING'),
              ('PENDING_PAYMENT', 'CANCELLED'), ('FAILED_POS_HANDOFF', 'CANCELLED'));
  if not allowed then raise exception 'Cannot move order #% from % to %.', o.order_number, o.status, p_to_status; end if;
  if op.role = 'CURBSIDE_RUNNER' and p_to_status <> 'COMPLETED' then raise exception 'FORBIDDEN: runners can only hand orders over.'; end if;

  if p_to_status = 'CANCELLED' then
    perform app.cancel_order(o.id, coalesce(p_note, 'Cancelled by the restaurant'), 'OPERATOR', op.id, 'ORDER_CANCELLED');
    return public.get_order(o.id, null) || jsonb_build_object('payment_state', app.order_payment_state(o.id));
  end if;

  update orders set status = p_to_status, handed_over_at = case when p_to_status = 'COMPLETED' then now() else handed_over_at end
   where id = o.id;
  perform app.order_event(o.brand_id, o.id, o.status, p_to_status, 'OPERATOR', op.id, p_note);
  perform app.outbox(o.brand_id, 'ORDER', o.id, 'order.lifecycle.events', 'order.' || lower(p_to_status),
    jsonb_build_object('order_number', o.order_number));

  if p_to_status = 'COMPLETED' then
    select * into prog from loyalty_programs where brand_id = o.brand_id and is_active;
    earn := coalesce((app.loyalty_points_for_order(o.id) ->> 'points')::int, 0);
    if o.customer_id is not null and earn > 0 then
      acct := app.ensure_loyalty_account(o.brand_id, o.customer_id);
      perform app.loyalty_post(o.brand_id, acct.id, o.id, 'EARN', earn, 0, 'Order #' || o.order_number, null, 'earn:' || o.id);
      update orders set loyalty_points_earned = earn where id = o.id;
      -- referral: first completed order qualifies the referrer bonus
      select * into ref from customer_referrals where brand_id = o.brand_id and referee_customer_id = o.customer_id and reward_status = 'PENDING';
      if found then
        update customer_referrals set reward_status = 'REWARDED', qualifying_order_id = o.id, rewarded_at = now() where id = ref.id;
        acct := app.ensure_loyalty_account(o.brand_id, ref.referrer_customer_id);
        perform app.loyalty_post(o.brand_id, acct.id, o.id, 'REFERRAL_BONUS', coalesce(prog.referral_bonus_points, 500), 0,
          'Friend placed their first order', null, 'referral:' || ref.id);
      end if;
    elsif o.guest_session_id is not null and earn > 0 and coalesce(prog.earn_on_guest_orders, true) then
      update guest_sessions set shadow_points = shadow_points + earn where id = o.guest_session_id and claimed_by_customer_id is null;
      update orders set shadow_points_earned = earn where id = o.id;
    end if;
  end if;
  return public.get_order(o.id, null);
end $function$;

-- ---------------------------------------------------------------------------
-- REFUNDS (staff)
-- ---------------------------------------------------------------------------
create or replace function public.op_create_refund(p_order_id uuid, p_scope text, p_reason text, p_amount_cents integer default null,
  p_note text default null) returns jsonb
language plpgsql volatile security definer set search_path = public, app as $$
declare o orders; s stores; op operator_users; v_amount integer; v_refundable integer; r order_refunds_and_disputes;
  acct loyalty_accounts; reverse_pts integer; v_paid integer;
begin
  select * into o from orders where id = p_order_id for update;
  if not found then raise exception 'Order not found'; end if;
  select * into s from stores where id = o.store_id;
  if p_scope not in ('FULL', 'PARTIAL', 'DELIVERY_FEE_ONLY', 'MAKE_GOOD_CREDIT') then raise exception 'Pick full, partial, delivery fee or make-good.'; end if;
  v_refundable := app.order_refundable_cents(o.id);
  select coalesce(sum(amount_cents), 0) into v_paid from payment_intents where order_id = o.id and captured_at is not null;
  v_amount := case p_scope when 'FULL' then v_refundable when 'DELIVERY_FEE_ONLY' then least(o.delivery_fee_cents, v_refundable)
                           when 'MAKE_GOOD_CREDIT' then greatest(coalesce(p_amount_cents, 300), 0)
                           else coalesce(p_amount_cents, 0) end;
  if p_scope <> 'MAKE_GOOD_CREDIT' then
    if o.status = 'PENDING_PAYMENT' then raise exception 'Order #% is not paid yet, so there is nothing to refund.', o.order_number; end if;
    if v_refundable <= 0 then raise exception 'Nothing paid is left to refund on order #%.', o.order_number; end if;
    if v_amount <= 0 then raise exception 'Enter an amount to refund.'; end if;
    if v_amount > v_refundable then raise exception 'Refund is more than the % left on this order.', app.fmt_cents(v_refundable); end if;
  end if;
  -- approval rule: refunds over $20 need a Store Manager
  -- (a shift lead may fully refund an order the store failed to send to the POS: the rescue queue's "Cancel & refund")
  op := app.require_operator(o.brand_id, o.store_id, case
    when o.status = 'FAILED_POS_HANDOFF' and p_scope = 'FULL' and p_reason = 'STORE_OFFLINE' then 'SHIFT_LEAD'
    when v_amount > 2000 or p_scope = 'FULL' then 'STORE_MANAGER' else 'SHIFT_LEAD' end);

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

-- Staff refunded the guest (and / or the check) in Toast by hand.
drop function if exists public.op_mark_toast_refund_done(uuid);
create or replace function public.op_mark_toast_refund_done(p_refund_id uuid, p_reference text default null) returns jsonb
language plpgsql volatile security definer set search_path = public, app as $$
declare r order_refunds_and_disputes; op operator_users;
begin
  select * into r from order_refunds_and_disputes where id = p_refund_id for update;
  if not found then raise exception 'Refund not found.'; end if;
  op := app.require_operator(r.brand_id, r.store_id, 'SHIFT_LEAD');
  if r.resolved_at is not null then return to_jsonb(r); end if;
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

-- Rescue queue: an order that never reached the POS is refunded in full and given back.
create or replace function public.op_auto_refund_failed(p_order_id uuid) returns jsonb
language plpgsql volatile security definer set search_path = public, app as $$
declare o orders; r jsonb; op operator_users;
begin
  select * into o from orders where id = p_order_id;
  if not found then raise exception 'Order not found'; end if;
  op := app.require_operator(o.brand_id, o.store_id, 'SHIFT_LEAD');
  if o.status <> 'FAILED_POS_HANDOFF' then raise exception 'Only failed POS handoffs can be auto-refunded here.'; end if;
  if app.order_refundable_cents(o.id) > 0 then
    r := public.op_create_refund(o.id, 'FULL', 'STORE_OFFLINE', null, 'Auto-refund after failed POS handoff');
  else
    perform app.cancel_order(o.id, 'Could not reach the kitchen system', 'OPERATOR', op.id, 'STORE_OFFLINE');
    r := jsonb_build_object('order_id', o.id, 'refund', null, 'note', 'Nothing was paid, so the order was cancelled.');
  end if;
  perform app.outbox(o.brand_id, 'ORDER', o.id, 'notifications.sms', 'sms.apology',
    jsonb_build_object('template', case when r ? 'refund_amount_cents'
      then 'Sorry! We could not make order #' || o.order_number || '. Your full refund of ' || app.fmt_cents((r ->> 'refund_amount_cents')::int) || ' is on its way.'
      else 'Sorry! We could not make order #' || o.order_number || '. It has been cancelled and nothing was charged.' end));
  return r;
end $$;

-- Payments that need a person: refunds waiting on Toast, late payments, wrong amounts.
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
        'amount_cents', r.refund_amount_cents, 'reason', r.reason_code, 'method', r.refund_method, 'psp', r.psp_refund_status,
        'toast', r.toast_void_refund_status, 'note', r.failure_reason, 'created_at', r.created_at,
        'action', case when r.refund_method = 'TOAST_API' and r.psp_refund_status = 'PENDING' and r.failure_reason is null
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

-- ---------------------------------------------------------------------------
-- SALES REPORT: 4 AM business days; sold = paid / in progress / done / refunded orders;
-- refunds of sold orders are subtracted once (cancelled orders are not sales at all).
-- ---------------------------------------------------------------------------
create or replace function public.op_sales_report(p_store_id uuid, p_from date, p_to date) returns jsonb
language plpgsql stable security definer set search_path = public, app as $$
declare s stores; op operator_users; t0 timestamptz; t1 timestamptz; v_refunds bigint; v_total bigint;
begin
  select * into s from stores where id = p_store_id;
  if s.id is null then raise exception 'Store not found.'; end if;
  op := app.require_operator(s.brand_id, s.id, 'STORE_MANAGER');
  if p_to < p_from then raise exception 'The end date is before the start date.'; end if;
  if p_to - p_from > 92 then raise exception 'Pick a range of 3 months or less.'; end if;
  t0 := (p_from::timestamp + interval '4 hours') at time zone s.timezone;
  t1 := ((p_to + 1)::timestamp + interval '4 hours') at time zone s.timezone;

  select coalesce(sum(r.refund_amount_cents), 0) into v_refunds
    from order_refunds_and_disputes r join orders o on o.id = r.order_id
   where r.store_id = s.id and r.created_at >= t0 and r.created_at < t1 and r.refund_scope <> 'MAKE_GOOD_CREDIT'
     and r.psp_refund_status <> 'FAILED' and o.status <> 'CANCELLED';
  select coalesce(sum(total_cents), 0) into v_total from orders
   where store_id = s.id and placed_at >= t0 and placed_at < t1 and status not in ('PENDING_PAYMENT', 'CANCELLED');

  return jsonb_build_object(
    'store', jsonb_build_object('id', s.id, 'name', s.name, 'timezone', s.timezone),
    'from', p_from, 'to', p_to, 'business_day_starts', '04:00',
    'totals', (select jsonb_build_object(
        'orders', count(*) filter (where status not in ('PENDING_PAYMENT', 'CANCELLED')),
        'refunded_orders', count(*) filter (where status = 'REFUNDED'),
        'cancelled', count(*) filter (where status = 'CANCELLED'),
        'subtotal_cents', coalesce(sum(subtotal_cents) filter (where status not in ('PENDING_PAYMENT', 'CANCELLED')), 0),
        'discount_cents', coalesce(sum(discount_cents) filter (where status not in ('PENDING_PAYMENT', 'CANCELLED')), 0),
        'tax_cents', coalesce(sum(tax_cents) filter (where status not in ('PENDING_PAYMENT', 'CANCELLED')), 0),
        'tip_cents', coalesce(sum(tip_cents) filter (where status not in ('PENDING_PAYMENT', 'CANCELLED')), 0),
        'total_cents', v_total,
        'net_cents', v_total - v_refunds,
        'gift_card_cents', coalesce(sum(gift_card_applied_cents) filter (where status not in ('PENDING_PAYMENT', 'CANCELLED')), 0),
        'avg_ticket_cents', coalesce(avg(total_cents) filter (where status not in ('PENDING_PAYMENT', 'CANCELLED')), 0)::int)
      from orders where store_id = s.id and placed_at >= t0 and placed_at < t1),
    'refunds', (select jsonb_build_object(
        'count', count(*) filter (where r.refund_scope <> 'MAKE_GOOD_CREDIT' and o.status <> 'CANCELLED' and r.psp_refund_status <> 'FAILED'),
        'cents', v_refunds,
        'pending_cents', coalesce(sum(r.refund_amount_cents) filter (where r.refund_scope <> 'MAKE_GOOD_CREDIT' and r.psp_refund_status = 'PENDING'), 0),
        'cancelled_order_refunds_cents', coalesce(sum(r.refund_amount_cents) filter (where r.refund_scope <> 'MAKE_GOOD_CREDIT'
                                                   and o.status = 'CANCELLED' and r.psp_refund_status <> 'FAILED'), 0),
        'make_good_count', count(*) filter (where r.refund_scope = 'MAKE_GOOD_CREDIT'))
      from order_refunds_and_disputes r join orders o on o.id = r.order_id
     where r.store_id = s.id and r.created_at >= t0 and r.created_at < t1),
    'by_day', (select coalesce(jsonb_agg(x order by x.day), '[]'::jsonb) from (
        select app.business_date(placed_at, s.timezone) as day, count(*)::int as orders, sum(total_cents)::bigint as total_cents
          from orders where store_id = s.id and placed_at >= t0 and placed_at < t1 and status not in ('PENDING_PAYMENT', 'CANCELLED')
         group by 1) x),
    'by_mode', (select coalesce(jsonb_agg(x order by x.total_cents desc), '[]'::jsonb) from (
        select fulfillment_mode as mode, count(*)::int as orders, sum(total_cents)::bigint as total_cents
          from orders where store_id = s.id and placed_at >= t0 and placed_at < t1 and status not in ('PENDING_PAYMENT', 'CANCELLED')
         group by 1) x),
    'by_payment', (select coalesce(jsonb_agg(x order by x.cents desc), '[]'::jsonb) from (
        select case when p.provider = 'GIFT_CARD' then 'Gift card' when p.provider = 'TOAST' then 'Toast' else split_part(p.method_label, ' ', 1) end as method,
               count(*)::int as count, sum(p.amount_cents - p.refunded_cents)::bigint as cents
          from payment_intents p join orders o on o.id = p.order_id
         where o.store_id = s.id and p.captured_at >= t0 and p.captured_at < t1 and o.status <> 'CANCELLED' group by 1) x),
    'top_items', (select coalesce(jsonb_agg(x order by x.qty desc), '[]'::jsonb) from (
        select oi.item_name as name, sum(oi.quantity)::int as qty, sum(oi.line_total_cents)::bigint as cents
          from order_items oi join orders o on o.id = oi.order_id
         where o.store_id = s.id and o.placed_at >= t0 and o.placed_at < t1 and o.status not in ('PENDING_PAYMENT', 'CANCELLED', 'REFUNDED')
         group by 1 order by 2 desc limit 8) x),
    'settlements', (select coalesce(jsonb_agg(x order by x.period_starts_at desc), '[]'::jsonb) from (
        select period_code, period_starts_at, period_ends_at, gross_digital_sales_cents, refunds_and_voids_cents,
               net_royalty_base_cents, royalty_due_cents, naf_due_cents, psp_fees_cents, erp_sync_status
          from franchise_settlement_ledgers where store_id = s.id order by period_starts_at desc limit 12) x));
end $$;

-- ---------------------------------------------------------------------------
-- grants
-- ---------------------------------------------------------------------------
revoke execute on function app.guest_order_count(uuid, text, text), app.promo_uses(uuid, uuid, uuid, text, text),
  app.order_refundable_cents(uuid), app.order_payment_state(uuid), app.checkout_has_refund(uuid), app.checkout_view(payment_checkout_sessions),
  app.order_unwind(uuid), app.refund_create(uuid, uuid, uuid, uuid, uuid, integer, text, text, text, uuid, text),
  app.refund_checkout(uuid, integer, text, text), app.cancel_order(uuid, text, text, uuid, text)
  from public, anon, authenticated;
revoke execute on function public.checkout_refund_request(uuid), public.checkout_refund_result(uuid, boolean, text, text)
  from public, anon, authenticated;
grant execute on function public.checkout_refund_request(uuid), public.checkout_refund_result(uuid, boolean, text, text) to service_role;
revoke execute on function public.op_payment_issues(uuid), public.op_mark_toast_refund_done(uuid, text) from public, anon;
grant execute on function public.op_payment_issues(uuid), public.op_mark_toast_refund_done(uuid, text) to authenticated;
-- unchanged grants for replaced functions are kept by CREATE OR REPLACE; restated for clarity
revoke execute on function public.place_order(jsonb), public.checkout_status(text), public.checkout_simulate(text, text),
  public.checkout_cancel(text) from public;
grant execute on function public.place_order(jsonb), public.checkout_status(text), public.checkout_simulate(text, text),
  public.checkout_cancel(text) to anon, authenticated;
revoke execute on function public.checkout_set_page(text, text, text), public.checkout_confirm(text, boolean, jsonb, text),
  public.toast_order_payload(uuid), public.toast_order_result(uuid, boolean, text, text) from public, anon, authenticated;
grant execute on function public.checkout_set_page(text, text, text), public.checkout_confirm(text, boolean, jsonb, text),
  public.toast_order_payload(uuid), public.toast_order_result(uuid, boolean, text, text) to service_role;
