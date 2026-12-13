-- Review fixes (security + workflow). Re-creates the affected functions in full; grants are preserved by
-- CREATE OR REPLACE. See the commit message for the reasoning behind each change.

-- 1. migration helper must not be callable through the API
revoke all on procedure public.enable_brand_rls(text) from public, anon, authenticated;

-- 2. gift card PIN lockout: 5 wrong PINs lock the card for 15 minutes
alter table gift_cards add column if not exists pin_failed_attempts integer not null default 0;
alter table gift_cards add column if not exists pin_locked_until timestamptz;

create or replace function app.gift_card_pin_error(p_card gift_cards, p_pin text) returns text
language plpgsql volatile security definer set search_path = public, app as $$
begin
  if p_card.pin_locked_until is not null and p_card.pin_locked_until > now() then
    return 'Too many wrong PINs. This gift card is locked for 15 minutes.';
  end if;
  if p_card.pin_hash is distinct from app.sha256_hex(coalesce(p_pin, '')) then
    update gift_cards set
      pin_failed_attempts = case when pin_failed_attempts + 1 >= 5 then 0 else pin_failed_attempts + 1 end,
      pin_locked_until = case when pin_failed_attempts + 1 >= 5 then now() + interval '15 minutes' else pin_locked_until end
     where id = p_card.id;
    return 'Gift card number or PIN is not right.';
  end if;
  if p_card.pin_failed_attempts > 0 or p_card.pin_locked_until is not null then
    update gift_cards set pin_failed_attempts = 0, pin_locked_until = null where id = p_card.id;
  end if;
  return null;
end $$;
revoke all on function app.gift_card_pin_error(gift_cards, text) from public, anon, authenticated;

drop function if exists public.check_gift_card(uuid, text, text);
create function public.check_gift_card(p_brand_id uuid, p_number text, p_pin text) returns jsonb
language plpgsql volatile security definer set search_path = public, app as $$
declare gc gift_cards; err text;
begin
  select * into gc from gift_cards where brand_id = p_brand_id
     and card_number_hash = app.sha256_hex(regexp_replace(coalesce(p_number, ''), '\D', '', 'g')) for update;
  if not found then return jsonb_build_object('__error', 'Gift card number or PIN is not right.'); end if;
  err := app.gift_card_pin_error(gc, p_pin);
  if err is not null then return jsonb_build_object('__error', err); end if;
  return jsonb_build_object('last4', gc.card_last4, 'balance_cents', gc.current_balance_cents, 'status', gc.status);
end $$;
revoke all on function public.check_gift_card(uuid, text, text) from public;
grant execute on function public.check_gift_card(uuid, text, text) to anon, authenticated;

-- 3. checkout counts wrong gift card PINs
create or replace function public.place_order(p_payload jsonb) returns jsonb
language plpgsql volatile security definer set search_path = public, app, extensions as $$
declare
  v_brand uuid := (p_payload ->> 'brand_id')::uuid;
  v_key text := nullif(trim(p_payload ->> 'idempotency_key'), '');
  v_customer uuid; g guest_sessions; c customers; existing orders; q jsonb; s stores; o orders;
  l jsonb; v_number integer; acct loyalty_accounts; gc gift_cards; gc_apply integer := 0; charge integer;
  pay_label text := coalesce(nullif(p_payload #>> '{payment,method_label}', ''), 'Card');
  ok boolean; earn integer; prog loyalty_programs; grp group_orders; v_gc_err text;
begin
  -- 1. idempotency (double-tap safe)
  if v_key is null then raise exception 'Missing Idempotency-Key'; end if;
  select * into existing from orders where brand_id = v_brand and idempotency_key = v_key;
  if found then return public.get_order(existing.id, p_payload ->> 'guest_token') || jsonb_build_object('idempotent_replay', true); end if;

  -- 2. identity: member or guest session
  v_customer := app.current_customer_id(v_brand);
  if v_customer is null then
    g := app.guest_from_token(v_brand, p_payload ->> 'guest_token');
    if g.id is null then raise exception 'Sign in or continue as a guest first.'; end if;
  else
    select * into c from customers where id = v_customer;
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

  -- 7a. payment: gift card first (append-only ledger), remainder via MockPaymentAdapter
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
  if coalesce((p_payload #>> '{payment,simulate_decline}')::boolean, false) and charge > 0 then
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
    vehicle_description, special_instructions, toast_business_date)
  values (v_brand, s.id, v_number, v_customer, g.id, nullif(p_payload ->> 'group_order_id', '')::uuid,
    coalesce(g.guest_name, c.first_name), coalesce(g.guest_phone_10d, c.phone_10d), coalesce(g.guest_email, c.email),
    p_payload -> 'delivery',
    coalesce(p_payload ->> 'fulfillment_mode', 'PICKUP'), 'RECEIVED', (q ->> 'is_scheduled')::boolean, (q ->> 'promised_at')::timestamptz,
    (q ->> 'promised_at')::timestamptz,   -- Toast: openedDate = promisedDate
    greatest(1, ceil(extract(epoch from (q ->> 'promised_at')::timestamptz - now()) / 60.0)::int),
    (q ->> 'subtotal_cents')::int, (q ->> 'discount_cents')::int, (q ->> 'tax_cents')::int, (q ->> 'tip_cents')::int,
    (q ->> 'delivery_fee_cents')::int, 0, gc_apply, (q ->> 'total_cents')::int, (q ->> 'promo_campaign_id')::uuid,
    coalesce((q ->> 'reward_points')::int, 0), v_key, nullif(trim(p_payload ->> 'vehicle'), ''),
    nullif(trim(p_payload ->> 'special_instructions'), ''), app.business_date(now(), s.timezone))
  returning * into o;

  for l in select value from jsonb_array_elements(q -> 'lines') loop
    insert into order_items (brand_id, order_id, catalog_item_id, item_name, art_key, quantity, unit_price_cents,
      modifiers_total_cents, line_total_cents, selections_jsonb, selections_summary, is_reward, is_promo_free_item, prep_complexity_points)
    values (v_brand, o.id, (l ->> 'catalog_item_id')::uuid, l ->> 'name', l ->> 'art_key', (l ->> 'quantity')::int,
      (l ->> 'unit_price_cents')::int, (l ->> 'modifiers_total_cents')::int, (l ->> 'line_total_cents')::int,
      coalesce(l -> 'selections', '[]'::jsonb), coalesce(l ->> 'summary', ''), (l ->> 'is_reward')::boolean,
      (l ->> 'is_promo_free_item')::boolean, coalesce((l ->> 'complexity')::int, 1));
    -- decrement tracked stock (quantity <= 0 is coerced to OUT_OF_STOCK by trigger)
    update catalog_item_overlays set quantity = quantity - (l ->> 'quantity')::int
     where store_id = s.id and catalog_item_id = (l ->> 'catalog_item_id')::uuid and stock_status = 'QUANTITY';
  end loop;

  -- 6. loyalty HOLD_RESERVE (10-minute TTL enforced by the hold sweeper)
  if o.loyalty_points_held > 0 then
    acct := app.ensure_loyalty_account(v_brand, v_customer);
    perform app.loyalty_post(v_brand, acct.id, o.id, 'HOLD_RESERVE', 0, o.loyalty_points_held, 'Reward held for order #' || o.order_number, null, 'hold:' || o.id);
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
  if charge > 0 then
    insert into payment_intents (brand_id, order_id, provider, method_label, amount_cents, status, psp_reference, captured_at)
    values (v_brand, o.id, 'MOCK', pay_label, charge, 'CAPTURED', 'mock_pi_' || substr(replace(o.id::text, '-', ''), 1, 16), now());
  end if;

  if o.promo_campaign_id is not null then
    insert into promo_redemptions (brand_id, promo_campaign_id, order_id, customer_id, discount_cents)
    values (v_brand, o.promo_campaign_id, o.id, v_customer, o.discount_cents);
  end if;
  if o.group_order_id is not null then
    update group_orders set status = 'SUBMITTED', submitted_order_id = o.id where id = o.group_order_id;
  end if;

  perform app.order_event(v_brand, o.id, null, 'RECEIVED', case when v_customer is null then 'CUSTOMER' else 'CUSTOMER' end, coalesce(v_customer, g.id), 'Order placed');
  perform app.outbox(v_brand, 'ORDER', o.id, 'order.lifecycle.events', 'order.created',
    jsonb_build_object('order_number', o.order_number, 'store_id', s.id, 'total_cents', o.total_cents, 'external_id', o.external_id));

  -- Toast handoff (sandbox simulator); loyalty hold commits on success, releases on failure (<1s)
  ok := app.pos_handoff(o.id);
  perform app.settle_reward_hold(o.id, ok);

  -- guests accrue Shadow Points to claim after sign-up
  if v_customer is null then
    select * into prog from loyalty_programs where brand_id = v_brand and is_active;
    earn := floor((o.subtotal_cents - o.discount_cents) / 100.0)::int * coalesce(prog.earn_points_per_dollar, 10);
    update orders set shadow_points_earned = earn where id = o.id;
  end if;

  return public.get_order(o.id, p_payload ->> 'guest_token');
end $$;

-- 4. "Something wrong?": one report per order, only once it is ready (or late), within 7 days, not on refunded orders
create or replace function public.report_order_issue(p_order_id uuid, p_category text, p_description text default null, p_guest_token text default null)
returns jsonb language plpgsql volatile security definer set search_path = public, app as $$
declare o orders; v_customer uuid; recent integer; prog loyalty_programs; acct loyalty_accounts; t_id uuid;
  v_resolution text; v_status text; v_credit integer := 0; g guest_sessions;
begin
  perform public.get_order(p_order_id, p_guest_token);
  select * into o from orders where id = p_order_id;
  -- one report per order, ever (a closed ticket must not unlock another automatic credit)
  if exists (select 1 from customer_support_tickets where order_id = o.id) then
    raise exception 'We already have a report for this order.';
  end if;
  if o.status in ('CANCELLED', 'REFUNDED') then
    raise exception 'This order was cancelled or refunded. Call the store if you still need help.';
  end if;
  if o.placed_at < now() - interval '7 days' then
    raise exception 'Problems can be reported within 7 days. Please call the store.';
  end if;
  if o.status not in ('READY', 'COMPLETED') and not (p_category = 'LATE_ORDER' and now() > o.promised_at + interval '10 minutes') then
    raise exception 'You can report a problem once your order is ready (or 10 minutes after it was due).';
  end if;
  v_customer := o.customer_id;
  if v_customer is null then
    -- guest: keep a CRM contact so the store can call back (no loyalty credit without an account)
    select * into g from guest_sessions where id = o.guest_session_id;
    insert into customers (brand_id, first_name, phone_10d, email)
    values (o.brand_id, coalesce(o.guest_name, 'Guest'), o.guest_phone_10d, o.guest_email) returning id into v_customer;
    v_resolution := 'MANAGER_CALLBACK'; v_status := 'ESCALATED';
  else
    select * into prog from loyalty_programs where brand_id = o.brand_id and is_active;
    select count(*) into recent from customer_support_tickets
     where customer_id = v_customer and resolution_type = 'AUTO_LOYALTY_CREDIT' and created_at > now() - interval '30 days';
    if p_category in ('MISSING_ITEM', 'WRONG_ITEM', 'FOOD_TEMPERATURE', 'LATE_ORDER') and recent < coalesce(prog.max_make_good_credits_per_30d, 3) then
      v_resolution := 'AUTO_LOYALTY_CREDIT'; v_status := 'AUTO_RESOLVED'; v_credit := 300;
    else
      v_resolution := 'MANAGER_CALLBACK'; v_status := 'ESCALATED';
    end if;
  end if;
  insert into customer_support_tickets (brand_id, store_id, order_id, customer_id, issue_category, description,
    resolution_type, auto_credit_cents, status, resolved_at)
  values (o.brand_id, o.store_id, o.id, v_customer, p_category, nullif(trim(p_description), ''), v_resolution, v_credit, v_status,
    case when v_status = 'AUTO_RESOLVED' then now() end)
  returning id into t_id;
  if v_credit > 0 then
    acct := app.ensure_loyalty_account(o.brand_id, v_customer);
    -- $3.00 make-good = 300 points, recorded in the immutable ledger
    perform app.loyalty_post(o.brand_id, acct.id, o.id, 'MAKE_GOOD_CREDIT', v_credit, 0, 'Sorry about order #' || o.order_number, null, 'makegood:' || t_id);
  end if;
  perform app.outbox(o.brand_id, 'ORDER', o.id, 'support.events', 'ticket.created', jsonb_build_object('category', p_category, 'resolution', v_resolution));
  return jsonb_build_object('ticket_id', t_id, 'resolution', v_resolution, 'status', v_status, 'credit_cents', v_credit);
end $$;

-- 5. order history page size is capped
create or replace function public.get_my_orders(p_brand_id uuid, p_guest_token text default null, p_limit integer default 20)
returns jsonb language plpgsql stable security definer set search_path = public, app as $$
declare v_customer uuid := app.current_customer_id(p_brand_id); g guest_sessions;
begin
  if v_customer is null then g := app.guest_from_token(p_brand_id, p_guest_token); end if;
  if v_customer is null and g.id is null then return '[]'::jsonb; end if;
  return (select coalesce(jsonb_agg(x order by x.placed_at desc), '[]'::jsonb) from (
    select o.id, o.order_number, o.status, o.total_cents, o.placed_at, o.promised_at, o.fulfillment_mode,
      (select string_agg(i.quantity || '× ' || i.item_name, ', ') from order_items i where i.order_id = o.id) as summary,
      (select coalesce(jsonb_agg(jsonb_build_object('catalog_item_id', i.catalog_item_id, 'quantity', i.quantity,
          'selections', i.selections_jsonb)), '[]'::jsonb) from order_items i where i.order_id = o.id
          and not i.is_reward and not i.is_promo_free_item) as reorder_items
      from orders o
     where o.brand_id = p_brand_id
       and ((v_customer is not null and o.customer_id = v_customer) or (g.id is not null and o.guest_session_id = g.id))
     order by o.placed_at desc limit least(greatest(coalesce(p_limit, 20), 1), 50)) x);
end $$;

-- 6. rescue queue "Cancel & refund" works for shift leads (store-caused failure)
create or replace function public.op_create_refund(p_order_id uuid, p_scope text, p_reason text, p_amount_cents integer default null,
  p_note text default null) returns jsonb
language plpgsql volatile security definer set search_path = public, app as $$
declare o orders; s stores; op operator_users; v_amount integer; already integer; remaining integer; r order_refunds_and_disputes;
  v_toast text; pi payment_intents; left_to_refund integer; part integer; acct loyalty_accounts; reverse_pts integer;
begin
  select * into o from orders where id = p_order_id for update;
  if not found then raise exception 'Order not found'; end if;
  select * into s from stores where id = o.store_id;
  select coalesce(sum(refund_amount_cents), 0) into already from order_refunds_and_disputes where order_id = o.id and refund_scope <> 'MAKE_GOOD_CREDIT';
  remaining := o.total_cents - already;
  v_amount := case p_scope when 'FULL' then remaining when 'DELIVERY_FEE_ONLY' then least(o.delivery_fee_cents, remaining)
                           else coalesce(p_amount_cents, 0) end;
  if v_amount <= 0 and p_scope <> 'MAKE_GOOD_CREDIT' then raise exception 'Nothing left to refund on order #%.', o.order_number; end if;
  if p_scope <> 'MAKE_GOOD_CREDIT' and v_amount > remaining then raise exception 'Refund is more than the % left on this order.', app.fmt_cents(remaining); end if;
  -- approval rule: refunds over $20 need a Store Manager
  -- (a shift lead may fully refund an order the store failed to send to the POS: the rescue queue's "Cancel & refund")
  op := app.require_operator(o.brand_id, o.store_id, case
    when o.status = 'FAILED_POS_HANDOFF' and p_scope = 'FULL' and p_reason = 'STORE_OFFLINE' then 'SHIFT_LEAD'
    when v_amount > 2000 or p_scope = 'FULL' then 'STORE_MANAGER' else 'SHIFT_LEAD' end);

  v_toast := case
    when o.toast_order_guid is null then 'NOT_APPLICABLE'
    when app.business_date(now(), s.timezone) = coalesce(o.toast_business_date, app.business_date(o.opened_date, s.timezone)) then 'VOIDED_API'
    else 'PENDING' end;   -- after the 4:00 AM cutoff the POS refund is recorded manually

  if p_scope = 'MAKE_GOOD_CREDIT' then
    if o.customer_id is null then raise exception 'Guests have no rewards account. Use a refund instead.'; end if;
    acct := app.ensure_loyalty_account(o.brand_id, o.customer_id);
    perform app.loyalty_post(o.brand_id, acct.id, o.id, 'MAKE_GOOD_CREDIT', greatest(coalesce(p_amount_cents, 300), 0), 0,
      coalesce(p_note, 'Make-good credit'), op.id, 'opmakegood:' || o.id || ':' || now());
    v_toast := 'NOT_APPLICABLE';
  end if;

  insert into order_refunds_and_disputes (brand_id, order_id, store_id, refund_scope, reason_code, refund_amount_cents,
    psp_refund_status, psp_refund_ref, toast_void_refund_status, toast_business_date, initiated_by_operator_id, resolved_at,
    evidence_urls_jsonb)
  values (o.brand_id, o.id, o.store_id, p_scope, p_reason, greatest(v_amount, coalesce(p_amount_cents, 0)),
    case when p_scope = 'MAKE_GOOD_CREDIT' then 'NOT_APPLICABLE' else 'SUCCEEDED' end,
    case when p_scope = 'MAKE_GOOD_CREDIT' then null else 'mock_re_' || substr(md5(random()::text), 1, 14) end,
    v_toast, coalesce(o.toast_business_date, app.business_date(o.opened_date, s.timezone)), op.id,
    case when v_toast in ('VOIDED_API', 'NOT_APPLICABLE') then now() end,
    case when p_note is null then '[]'::jsonb else jsonb_build_array(jsonb_build_object('note', p_note)) end)
  returning * into r;

  if p_scope <> 'MAKE_GOOD_CREDIT' then
    -- refund PSP captures, most recent first (gift card portions are re-credited to the card)
    left_to_refund := v_amount;
    for pi in select * from payment_intents where order_id = o.id and status in ('CAPTURED', 'PARTIALLY_REFUNDED') order by created_at desc loop
      exit when left_to_refund <= 0;
      part := least(left_to_refund, pi.amount_cents - pi.refunded_cents);
      continue when part <= 0;
      update payment_intents set refunded_cents = refunded_cents + part,
        status = case when refunded_cents + part >= amount_cents then 'REFUNDED' else 'PARTIALLY_REFUNDED' end where id = pi.id;
      if pi.provider = 'GIFT_CARD' then
        update gift_cards set current_balance_cents = current_balance_cents + part, status = 'ACTIVE', version = version + 1
         where brand_id = o.brand_id and card_last4 = right(pi.method_label, 4)
           and id = (select gift_card_id from gift_card_ledger_entries where order_id = o.id and entry_type = 'REDEEM' limit 1);
        insert into gift_card_ledger_entries (brand_id, gift_card_id, order_id, entry_type, amount_delta_cents, balance_after_cents, idempotency_key)
        select o.brand_id, g.id, o.id, 'REFUND_CREDIT', part, g.current_balance_cents, 'refund:' || r.id
          from gift_cards g where g.id = (select gift_card_id from gift_card_ledger_entries where order_id = o.id and entry_type = 'REDEEM' limit 1);
      end if;
      left_to_refund := left_to_refund - part;
    end loop;
    if already + v_amount >= o.total_cents then
      update orders set status = 'REFUNDED' where id = o.id;
      perform app.order_event(o.brand_id, o.id, o.status, 'REFUNDED', 'OPERATOR', op.id, p_reason);
      perform app.settle_reward_hold(o.id, false);
    else
      perform app.order_event(o.brand_id, o.id, o.status, o.status, 'OPERATOR', op.id, 'Partial refund ' || app.fmt_cents(v_amount) || ' · ' || p_reason);
    end if;
    -- reverse earned points proportionally
    if o.loyalty_points_earned > 0 and o.customer_id is not null then
      reverse_pts := least(o.loyalty_points_earned, ceil(o.loyalty_points_earned * v_amount::numeric / greatest(o.total_cents, 1))::int);
      acct := app.ensure_loyalty_account(o.brand_id, o.customer_id);
      if acct.points_balance - acct.points_held >= reverse_pts and reverse_pts > 0 then
        perform app.loyalty_post(o.brand_id, acct.id, o.id, 'REVERSE', -reverse_pts, 0, 'Refund on order #' || o.order_number, op.id, 'reverse:' || r.id);
      end if;
    end if;
  end if;

  perform app.audit(o.brand_id, 'OPERATOR_REFUND', 'OPERATOR', op.id, 'orders', o.id, 'INTERNAL',
    jsonb_build_object('refund_id', r.id, 'scope', p_scope, 'reason', p_reason, 'amount_cents', v_amount, 'toast', v_toast));
  perform app.outbox(o.brand_id, 'ORDER', o.id, 'order.lifecycle.events', 'order.refunded',
    jsonb_build_object('amount_cents', v_amount, 'scope', p_scope, 'toast_status', v_toast));
  return to_jsonb(r);
end $$;

-- 7. ticket credits are capped by role; closed tickets cannot be credited again
create or replace function public.op_resolve_ticket(p_ticket_id uuid, p_resolution text, p_credit_points integer default 0) returns jsonb
language plpgsql volatile security definer set search_path = public, app as $$
declare t customer_support_tickets; op operator_users; acct loyalty_accounts; v_cap integer;
begin
  select * into t from customer_support_tickets where id = p_ticket_id;
  if not found then raise exception 'Ticket not found'; end if;
  op := app.require_operator(t.brand_id, t.store_id, 'SHIFT_LEAD');
  if t.status = 'CLOSED' then raise exception 'This ticket is already closed.'; end if;
  if coalesce(p_credit_points, 0) < 0 then raise exception 'Points must be zero or more.'; end if;
  v_cap := case op.role when 'SHIFT_LEAD' then 1000 when 'STORE_MANAGER' then 5000 else 50000 end;
  if p_credit_points > v_cap then
    raise exception 'FORBIDDEN: that many points needs a higher role (shift lead up to 1,000, manager up to 5,000).';
  end if;
  if p_credit_points > 0 then
    acct := app.ensure_loyalty_account(t.brand_id, t.customer_id);
    perform app.loyalty_post(t.brand_id, acct.id, t.order_id, 'MAKE_GOOD_CREDIT', p_credit_points, 0, 'Support ticket resolved', op.id, 'ticket:' || t.id);
  end if;
  update customer_support_tickets set resolution_type = p_resolution, status = 'CLOSED', assigned_operator_id = op.id, resolved_at = now(),
    auto_credit_cents = coalesce(auto_credit_cents, 0) + greatest(p_credit_points, 0)
   where id = t.id returning * into t;
  return to_jsonb(t);
end $$;

-- 8. brand-wide offers are HQ-only; unapproved offers cannot be switched on
create or replace function public.op_toggle_promo(p_promo_id uuid, p_active boolean) returns jsonb
language plpgsql volatile security definer set search_path = public, app as $$
declare pc promotional_campaigns; op operator_users;
begin
  select * into pc from promotional_campaigns where id = p_promo_id;
  if not found then raise exception 'Promo not found'; end if;
  -- brand-wide offers belong to HQ; nothing goes live without HQ approval
  op := app.require_operator(pc.brand_id, pc.store_id, case when pc.store_id is null then 'BRAND_HQ_ADMIN' else 'STORE_MANAGER' end);
  if p_active and not pc.hq_approved then raise exception 'HQ has to approve this offer before it can go live.'; end if;
  update promotional_campaigns set is_active = p_active where id = pc.id returning * into pc;
  return to_jsonb(pc);
end $$;

-- 9. tickets say whether the guest has a rewards account (points can only go to members)
create or replace function public.op_tickets(p_store_id uuid) returns jsonb
language plpgsql stable security definer set search_path = public, app as $$
declare s stores; op operator_users;
begin
  select * into s from stores where id = p_store_id;
  op := app.require_operator(s.brand_id, s.id, 'SHIFT_LEAD');
  return jsonb_build_object(
    'tickets', (select coalesce(jsonb_agg(jsonb_build_object('id', t.id, 'order_id', t.order_id, 'order_number', o.order_number,
        'category', t.issue_category, 'status', t.status, 'resolution', t.resolution_type, 'description', t.description,
        'credit_cents', t.auto_credit_cents, 'created_at', t.created_at,
        'customer', coalesce(c.first_name || ' ' || coalesce(c.last_name, ''), o.guest_name, 'Guest'),
        'phone', coalesce(c.phone_10d, o.guest_phone_10d), 'is_member', c.auth_user_id is not null) order by t.created_at desc), '[]'::jsonb)
      from customer_support_tickets t left join orders o on o.id = t.order_id left join customers c on c.id = t.customer_id
     where t.brand_id = s.brand_id and (t.store_id = s.id or t.store_id is null)),
    'refunds', (select coalesce(jsonb_agg(jsonb_build_object('id', r.id, 'order_id', r.order_id, 'order_number', o.order_number,
        'amount_cents', r.refund_amount_cents, 'scope', r.refund_scope, 'reason', r.reason_code, 'psp', r.psp_refund_status,
        'toast', r.toast_void_refund_status, 'created_at', r.created_at) order by r.created_at desc), '[]'::jsonb)
      from order_refunds_and_disputes r join orders o on o.id = r.order_id where o.store_id = s.id));
end $$;

-- 10. demo data: a fixed "Your usual" tag misled brand-new guests (it is not personalised)
update catalog_items set promo_tag = 'Fan favorite' where promo_tag = 'Your usual';
