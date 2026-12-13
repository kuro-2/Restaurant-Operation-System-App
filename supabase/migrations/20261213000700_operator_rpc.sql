-- =============================================================================
-- OPERATOR CONSOLE RPCs (RBAC-scoped: BRAND_HQ_ADMIN … CURBSIDE_RUNNER)
-- =============================================================================

create or replace function public.operator_bootstrap() returns jsonb
language sql stable security definer set search_path = public, app as $$
  select coalesce(jsonb_agg(jsonb_build_object(
    'operator_id', o.id, 'brand_id', o.brand_id, 'brand_name', b.name, 'brand_slug', b.slug,
    'role', o.role, 'display_name', o.display_name, 'email', o.email, 'store_id', o.store_id,
    'stores', (select coalesce(jsonb_agg(jsonb_build_object('id', s.id, 'name', s.name, 'is_training_mode', s.is_training_mode,
                 'timezone', s.timezone) order by s.is_training_mode, s.created_at), '[]'::jsonb)
                 from stores s where s.brand_id = o.brand_id and (o.store_id is null or s.id = o.store_id)))), '[]'::jsonb)
  from operator_users o join brands b on b.id = o.brand_id
  where o.auth_user_id = auth.uid() and o.is_active;
$$;

create or replace function public.op_dashboard(p_store_id uuid) returns jsonb
language plpgsql stable security definer set search_path = public, app as $$
declare s stores; op operator_users; day_start timestamptz;
begin
  select * into s from stores where id = p_store_id;
  op := app.require_operator(s.brand_id, s.id, 'CURBSIDE_RUNNER');
  day_start := date_trunc('day', now() at time zone s.timezone) at time zone s.timezone;
  return jsonb_build_object(
    'store', jsonb_build_object('id', s.id, 'name', s.name, 'is_open', s.is_open, 'snooze_until', s.snooze_until,
      'busy_extra_minutes', s.busy_extra_minutes, 'base_prep_minutes', s.base_prep_minutes, 'is_training_mode', s.is_training_mode,
      'tax_rate_bps', s.tax_rate_bps, 'modes', s.fulfillment_modes, 'timezone', s.timezone),
    'state', app.store_state(s.id),
    'me', jsonb_build_object('role', op.role, 'name', op.display_name),
    'today', (select jsonb_build_object(
        'orders', count(*), 'sales_cents', coalesce(sum(total_cents) filter (where status not in ('CANCELLED', 'REFUNDED')), 0),
        'avg_ticket_cents', coalesce(avg(total_cents) filter (where status not in ('CANCELLED', 'REFUNDED')), 0)::int,
        'completed', count(*) filter (where status = 'COMPLETED'))
      from orders where store_id = s.id and placed_at >= day_start),
    'counts', (select jsonb_build_object(
        'new', count(*) filter (where status = 'RECEIVED'), 'cooking', count(*) filter (where status = 'PREPARING'),
        'ready', count(*) filter (where status = 'READY'), 'failed_pos', count(*) filter (where status = 'FAILED_POS_HANDOFF'),
        'curbside_waiting', count(*) filter (where arrived_at is not null and status in ('RECEIVED', 'PREPARING', 'READY')))
      from orders where store_id = s.id and placed_at > now() - interval '2 days'),
    'open_tickets', (select count(*) from customer_support_tickets where store_id = s.id and status in ('OPEN', 'ESCALATED')),
    'sold_out', (select coalesce(jsonb_agg(ci.name), '[]'::jsonb) from catalog_item_overlays ov join catalog_items ci on ci.id = ov.catalog_item_id
                 where ov.store_id = s.id and ov.stock_status = 'OUT_OF_STOCK'),
    'top_items', (select coalesce(jsonb_agg(x), '[]'::jsonb) from (
        select oi.item_name as name, sum(oi.quantity)::int as qty from order_items oi join orders o on o.id = oi.order_id
         where o.store_id = s.id and o.placed_at > now() - interval '7 days' group by oi.item_name order by 2 desc limit 5) x));
end $$;

-- Order lifecycle: RECEIVED → PREPARING → READY → COMPLETED (earns loyalty / shadow points)
create or replace function public.op_advance_order(p_order_id uuid, p_to_status text, p_note text default null) returns jsonb
language plpgsql volatile security definer set search_path = public, app as $$
declare o orders; op operator_users; acct loyalty_accounts; prog loyalty_programs; earn integer; ref customer_referrals;
  allowed boolean;
begin
  select * into o from orders where id = p_order_id for update;
  if not found then raise exception 'Order not found'; end if;
  op := app.require_operator(o.brand_id, o.store_id, case when p_to_status = 'CANCELLED' then 'SHIFT_LEAD' else 'CURBSIDE_RUNNER' end);
  allowed := (o.status, p_to_status) in (('RECEIVED', 'PREPARING'), ('PREPARING', 'READY'), ('READY', 'COMPLETED'),
              ('RECEIVED', 'READY'), ('RECEIVED', 'CANCELLED'), ('PREPARING', 'CANCELLED'), ('PREPARING', 'RECEIVED'), ('READY', 'PREPARING'));
  if not allowed then raise exception 'Cannot move order #% from % to %.', o.order_number, o.status, p_to_status; end if;
  if op.role = 'CURBSIDE_RUNNER' and p_to_status <> 'COMPLETED' then raise exception 'FORBIDDEN: runners can only hand orders over.'; end if;

  update orders set status = p_to_status, handed_over_at = case when p_to_status = 'COMPLETED' then now() else handed_over_at end
   where id = o.id;
  perform app.order_event(o.brand_id, o.id, o.status, p_to_status, 'OPERATOR', op.id, p_note);
  perform app.outbox(o.brand_id, 'ORDER', o.id, 'order.lifecycle.events', 'order.' || lower(p_to_status),
    jsonb_build_object('order_number', o.order_number));

  if p_to_status = 'COMPLETED' then
    select * into prog from loyalty_programs where brand_id = o.brand_id and is_active;
    earn := floor((o.subtotal_cents - o.discount_cents) / 100.0)::int * coalesce(prog.earn_points_per_dollar, 10);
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
    elsif o.guest_session_id is not null and earn > 0 then
      update guest_sessions set shadow_points = shadow_points + earn where id = o.guest_session_id and claimed_by_customer_id is null;
      update orders set shadow_points_earned = earn where id = o.id;
    end if;
  elsif p_to_status = 'CANCELLED' then
    perform app.settle_reward_hold(o.id, false);
  end if;
  return public.get_order(o.id, null);
end $$;

create or replace function public.op_set_store_controls(p_store_id uuid, p_is_open boolean default null,
  p_snooze_minutes integer default null, p_busy_extra integer default null) returns jsonb
language plpgsql volatile security definer set search_path = public, app as $$
declare s stores; op operator_users;
begin
  select * into s from stores where id = p_store_id;
  op := app.require_operator(s.brand_id, s.id, 'SHIFT_LEAD');
  update stores set
    is_open = coalesce(p_is_open, is_open),
    snooze_until = case when p_is_open is not null then null
                        when p_snooze_minutes is null then snooze_until
                        when p_snooze_minutes = 0 then null
                        when p_snooze_minutes >= 999 then (date_trunc('day', now() at time zone timezone) + interval '1 day 4 hours') at time zone timezone
                        else now() + make_interval(mins => p_snooze_minutes) end,
    busy_extra_minutes = coalesce(p_busy_extra, busy_extra_minutes)
   where id = s.id;
  return app.store_state(s.id);
end $$;

create or replace function public.op_set_capacity(p_store_id uuid, p_max_orders integer, p_max_points integer, p_curbside_only boolean default false)
returns jsonb language plpgsql volatile security definer set search_path = public, app as $$
declare s stores; op operator_users; r store_capacity_throttling_rules;
begin
  select * into s from stores where id = p_store_id;
  op := app.require_operator(s.brand_id, s.id, 'STORE_MANAGER');
  insert into store_capacity_throttling_rules (brand_id, store_id, max_orders_per_slot, max_complexity_points_per_slot, applies_to_curbside_only, updated_by_operator_id)
  values (s.brand_id, s.id, greatest(1, p_max_orders), greatest(1, p_max_points), coalesce(p_curbside_only, false), op.id)
  on conflict (brand_id, store_id) do update set max_orders_per_slot = excluded.max_orders_per_slot,
    max_complexity_points_per_slot = excluded.max_complexity_points_per_slot,
    applies_to_curbside_only = excluded.applies_to_curbside_only, updated_by_operator_id = op.id
  returning * into r;
  return to_jsonb(r) || jsonb_build_object('next_hour', (
    select jsonb_agg(jsonb_build_object('starts_at', t, 'orders', (select orders_count from app.slot_load(s.id, t, r.slot_duration_min, r.applies_to_curbside_only))))
      from generate_series(to_timestamp(floor(extract(epoch from now()) / (r.slot_duration_min * 60)) * r.slot_duration_min * 60),
                           now() + interval '1 hour', make_interval(mins => r.slot_duration_min)) t));
end $$;

-- 1-tap Stock/86 (Toast Stock API mirror: quantity <= 0 → OUT_OF_STOCK)
create or replace function public.op_set_stock(p_store_id uuid, p_item_id uuid, p_status text, p_quantity integer default null)
returns jsonb language plpgsql volatile security definer set search_path = public, app as $$
declare s stores; op operator_users; before catalog_item_overlays; after catalog_item_overlays;
begin
  select * into s from stores where id = p_store_id;
  op := app.require_operator(s.brand_id, s.id, 'SHIFT_LEAD');
  select * into before from catalog_item_overlays where store_id = s.id and catalog_item_id = p_item_id;
  insert into catalog_item_overlays (brand_id, store_id, catalog_item_id, stock_status, quantity, updated_by_operator_id)
  values (s.brand_id, s.id, p_item_id, p_status, p_quantity, op.id)
  on conflict (brand_id, store_id, catalog_item_id) do update set stock_status = excluded.stock_status,
    quantity = excluded.quantity, updated_by_operator_id = op.id
  returning * into after;
  perform app.audit(s.brand_id, 'OPERATOR_STOCK_86', 'OPERATOR', op.id, 'catalog_items', p_item_id, 'INTERNAL',
    jsonb_build_object('before', jsonb_build_object('status', before.stock_status, 'quantity', before.quantity),
                       'after', jsonb_build_object('status', after.stock_status, 'quantity', after.quantity)));
  perform app.outbox(s.brand_id, 'STOCK', p_item_id, 'stock.events', 'stock.updated',
    jsonb_build_object('store_id', s.id, 'status', after.stock_status, 'quantity', after.quantity));
  return to_jsonb(after);
end $$;

-- Menu edits. Allergen / nutrition / dietary edits are BRAND_HQ_ADMIN only (allergen governance).
create or replace function public.op_update_item(p_store_id uuid, p_item_id uuid, p_patch jsonb) returns jsonb
language plpgsql volatile security definer set search_path = public, app as $$
declare s stores; op operator_users; ci catalog_items;
begin
  select * into s from stores where id = p_store_id;
  op := app.require_operator(s.brand_id, s.id, 'STORE_MANAGER');
  select * into ci from catalog_items where brand_id = s.brand_id and id = p_item_id;
  if not found then raise exception 'Item not found'; end if;
  if (p_patch ? 'allergens' or p_patch ? 'diet' or p_patch ? 'nutrition' or p_patch ? 'spice' or p_patch ? 'calories')
     and op.role <> 'BRAND_HQ_ADMIN' then
    raise exception 'FORBIDDEN: only Brand HQ can change allergens, diet marks, spice or nutrition.';
  end if;
  if op.role = 'BRAND_HQ_ADMIN' then
    update catalog_items set
      name = coalesce(p_patch ->> 'name', name), description = coalesce(p_patch ->> 'description', description),
      base_price_cents = coalesce((p_patch ->> 'base_price_cents')::int, base_price_cents),
      calories = coalesce((p_patch ->> 'calories')::int, calories), spice_level = coalesce((p_patch ->> 'spice')::int, spice_level),
      allergens = coalesce((select array_agg(x) from jsonb_array_elements_text(p_patch -> 'allergens') x), case when p_patch ? 'allergens' then '{}'::text[] else allergens end),
      dietary_tags = coalesce((select array_agg(x) from jsonb_array_elements_text(p_patch -> 'diet') x), case when p_patch ? 'diet' then '{}'::text[] else dietary_tags end),
      pos_reference_code = case when p_patch ? 'pos_reference_code' then nullif(p_patch ->> 'pos_reference_code', '') else pos_reference_code end,
      promo_tag = case when p_patch ? 'tag' then nullif(p_patch ->> 'tag', '') else promo_tag end,
      is_active = coalesce((p_patch ->> 'is_active')::boolean, is_active)
     where id = ci.id;
  else
    -- store-level price override & visibility through the overlay
    if p_patch ? 'pos_reference_code' then
      update catalog_items set pos_reference_code = nullif(p_patch ->> 'pos_reference_code', '') where id = ci.id;
    end if;
    if p_patch ? 'base_price_cents' or p_patch ? 'is_visible' then
      insert into catalog_item_overlays (brand_id, store_id, catalog_item_id, price_override_cents, is_visible, updated_by_operator_id)
      values (s.brand_id, s.id, ci.id, (p_patch ->> 'base_price_cents')::int, coalesce((p_patch ->> 'is_visible')::boolean, true), op.id)
      on conflict (brand_id, store_id, catalog_item_id) do update set
        price_override_cents = coalesce(excluded.price_override_cents, catalog_item_overlays.price_override_cents),
        is_visible = coalesce((p_patch ->> 'is_visible')::boolean, catalog_item_overlays.is_visible), updated_by_operator_id = op.id;
    end if;
  end if;
  return (select to_jsonb(x) from catalog_items x where id = ci.id);
end $$;

-- Promotions: franchise/local promos need HQ approval before they go live.
create or replace function public.op_create_promo(p_store_id uuid, p_payload jsonb) returns jsonb
language plpgsql volatile security definer set search_path = public, app as $$
declare s stores; op operator_users; pc promotional_campaigns; v_title text := trim(coalesce(p_payload ->> 'title', ''));
begin
  select * into s from stores where id = p_store_id;
  op := app.require_operator(s.brand_id, s.id, 'STORE_MANAGER');
  if v_title = '' then raise exception 'Give the promo a title.'; end if;
  -- Apple 2.3.14 guard: no unverifiable superlatives in promo copy
  if v_title ~* '(guaranteed|best in|cheapest|#1|lowest price)' then
    raise exception 'Promo copy cannot include unverifiable claims (e.g. "guaranteed", "cheapest").';
  end if;
  insert into promotional_campaigns (brand_id, store_id, code, title, subtitle, kind, percent_off_bps, amount_off_cents,
    max_discount_cents, min_subtotal_cents, hq_approved, approved_by_operator_id, created_by_operator_id, ends_at, max_redemptions_per_customer)
  values (s.brand_id, case when op.role = 'BRAND_HQ_ADMIN' and coalesce((p_payload ->> 'brand_wide')::boolean, false) then null else s.id end,
    upper(nullif(trim(p_payload ->> 'code'), '')), v_title, coalesce(p_payload ->> 'subtitle', ''),
    coalesce(p_payload ->> 'kind', 'PERCENT_OFF'), (p_payload ->> 'percent_off_bps')::int, (p_payload ->> 'amount_off_cents')::int,
    (p_payload ->> 'max_discount_cents')::int, coalesce((p_payload ->> 'min_subtotal_cents')::int, 0),
    op.role = 'BRAND_HQ_ADMIN', case when op.role = 'BRAND_HQ_ADMIN' then op.id end, op.id,
    nullif(p_payload ->> 'ends_at', '')::timestamptz, coalesce((p_payload ->> 'max_redemptions_per_customer')::int, 0))
  returning * into pc;
  if op.role = 'BRAND_HQ_ADMIN' then
    perform app.audit(s.brand_id, 'PROMO_APPROVAL', 'OPERATOR', op.id, 'promotional_campaigns', pc.id, 'INTERNAL', jsonb_build_object('auto_approved', true));
  end if;
  return to_jsonb(pc);
end $$;

create or replace function public.op_review_promo(p_promo_id uuid, p_approve boolean) returns jsonb
language plpgsql volatile security definer set search_path = public, app as $$
declare pc promotional_campaigns; op operator_users;
begin
  select * into pc from promotional_campaigns where id = p_promo_id;
  if not found then raise exception 'Promo not found'; end if;
  op := app.require_operator(pc.brand_id, null, 'BRAND_HQ_ADMIN');
  update promotional_campaigns set hq_approved = p_approve, is_active = p_approve,
    approved_by_operator_id = case when p_approve then op.id end where id = pc.id returning * into pc;
  perform app.audit(pc.brand_id, 'PROMO_APPROVAL', 'OPERATOR', op.id, 'promotional_campaigns', pc.id, 'INTERNAL',
    jsonb_build_object('approved', p_approve));
  return to_jsonb(pc);
end $$;

create or replace function public.op_toggle_promo(p_promo_id uuid, p_active boolean) returns jsonb
language plpgsql volatile security definer set search_path = public, app as $$
declare pc promotional_campaigns; op operator_users;
begin
  select * into pc from promotional_campaigns where id = p_promo_id;
  op := app.require_operator(pc.brand_id, pc.store_id, 'STORE_MANAGER');
  update promotional_campaigns set is_active = p_active where id = pc.id returning * into pc;
  return to_jsonb(pc);
end $$;

-- Dual-refund orchestrator: PSP refund + Toast void/refund honoring the 4:00 AM business-day cutoff.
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
  op := app.require_operator(o.brand_id, o.store_id, case when v_amount > 2000 or p_scope = 'FULL' then 'STORE_MANAGER' else 'SHIFT_LEAD' end);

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

create or replace function public.op_mark_toast_refund_done(p_refund_id uuid) returns jsonb
language plpgsql volatile security definer set search_path = public, app as $$
declare r order_refunds_and_disputes; op operator_users;
begin
  select * into r from order_refunds_and_disputes where id = p_refund_id;
  op := app.require_operator(r.brand_id, r.store_id, 'SHIFT_LEAD');
  update order_refunds_and_disputes set toast_void_refund_status = 'MANUAL_POS_DONE', resolved_at = now()
   where id = r.id and toast_void_refund_status = 'PENDING' returning * into r;
  return to_jsonb(r);
end $$;

-- POS cockpit ------------------------------------------------------------------------
create or replace function public.op_pos_status(p_store_id uuid) returns jsonb
language plpgsql volatile security definer set search_path = public, app as $$
declare s stores; op operator_users; pi pos_integrations;
begin
  select * into s from stores where id = p_store_id;
  op := app.require_operator(s.brand_id, s.id, 'KITCHEN_STAFF');
  select * into pi from pos_integrations where store_id = s.id;
  if pi.id is not null and pi.connection_status = 'CONNECTED' then
    update pos_integrations set autofire_heartbeat_at = now() where id = pi.id returning * into pi;   -- Autofire heartbeat
  end if;
  return jsonb_build_object(
    'integration', to_jsonb(pi),
    'heartbeat_ok', pi.autofire_heartbeat_at > now() - interval '2 minutes' and pi.connection_status = 'CONNECTED',
    'sent', (select count(*) from orders where store_id = s.id and pos_status = 'ACCEPTED' and placed_at > now() - interval '1 day'),
    'failed', (select count(*) from orders where store_id = s.id and status = 'FAILED_POS_HANDOFF'),
    'unmapped', (select coalesce(jsonb_agg(jsonb_build_object('id', id, 'name', name, 'art_key', art_key)), '[]'::jsonb)
                   from catalog_items where brand_id = s.brand_id and is_active and pos_reference_code is null),
    'mapped', (select coalesce(jsonb_agg(jsonb_build_object('id', id, 'name', name, 'code', pos_reference_code, 'art_key', art_key, 'price_cents', base_price_cents) order by name), '[]'::jsonb)
                   from catalog_items where brand_id = s.brand_id and is_active and pos_reference_code is not null),
    'webhook_backlog', (select count(*) from toast_webhook_events where brand_id = s.brand_id and processing_status = 'PENDING'),
    'last_sync', (select to_jsonb(r) from pos_menu_sync_runs r where store_id = s.id order by started_at desc limit 1),
    'failed_orders', (select coalesce(jsonb_agg(jsonb_build_object('id', id, 'order_number', order_number, 'reason', pos_failure_reason,
        'attempts', pos_attempts, 'total_cents', total_cents, 'placed_at', placed_at) order by placed_at), '[]'::jsonb)
      from orders where store_id = s.id and status = 'FAILED_POS_HANDOFF'),
    'log', (select coalesce(jsonb_agg(jsonb_build_object('at', e.created_at, 'type', e.event_type, 'payload', e.payload_jsonb) order by e.created_at desc), '[]'::jsonb)
      from (select * from outbox_events where brand_id = s.brand_id and (event_type like 'order.pos%' or event_type like 'stock%' or event_type like 'pos.%')
             order by created_at desc limit 15) e));
end $$;

create or replace function public.op_pos_settings(p_store_id uuid, p_patch jsonb) returns jsonb
language plpgsql volatile security definer set search_path = public, app as $$
declare s stores; op operator_users; pi pos_integrations;
begin
  select * into s from stores where id = p_store_id;
  op := app.require_operator(s.brand_id, s.id, 'STORE_MANAGER');
  insert into pos_integrations (brand_id, store_id) values (s.brand_id, s.id) on conflict (brand_id, store_id) do nothing;
  update pos_integrations set
    provider = coalesce(p_patch ->> 'provider', provider),
    connection_status = coalesce(p_patch ->> 'connection_status', connection_status),
    auto_send_orders = coalesce((p_patch ->> 'auto_send_orders')::boolean, auto_send_orders),
    auto_accept_orders = coalesce((p_patch ->> 'auto_accept_orders')::boolean, auto_accept_orders),
    pull_menu = coalesce((p_patch ->> 'pull_menu')::boolean, pull_menu),
    hide_sold_out = coalesce((p_patch ->> 'hide_sold_out')::boolean, hide_sold_out),
    alert_on_failure = coalesce((p_patch ->> 'alert_on_failure')::boolean, alert_on_failure),
    menu_sync_interval_minutes = coalesce((p_patch ->> 'menu_sync_interval_minutes')::int, menu_sync_interval_minutes)
   where store_id = s.id returning * into pi;
  perform app.outbox(s.brand_id, 'POS', pi.id, 'pos.events', 'pos.settings_changed', p_patch);
  return to_jsonb(pi);
end $$;

create or replace function public.op_retry_pos_handoff(p_order_id uuid) returns jsonb
language plpgsql volatile security definer set search_path = public, app as $$
declare o orders; op operator_users; ok boolean;
begin
  select * into o from orders where id = p_order_id;
  op := app.require_operator(o.brand_id, o.store_id, 'SHIFT_LEAD');
  ok := app.pos_handoff(o.id);
  perform app.audit(o.brand_id, 'POS_FALLBACK_RETRY', 'OPERATOR', op.id, 'orders', o.id, 'INTERNAL', jsonb_build_object('action', 'retry', 'ok', ok));
  if ok and o.loyalty_points_held > 0 then perform app.settle_reward_hold(o.id, true); end if;
  return public.get_order(o.id, null) || jsonb_build_object('retry_ok', ok);
end $$;

create or replace function public.op_fallback_print(p_order_id uuid) returns jsonb
language plpgsql volatile security definer set search_path = public, app as $$
declare o orders; op operator_users; pi pos_integrations;
begin
  select * into o from orders where id = p_order_id for update;
  op := app.require_operator(o.brand_id, o.store_id, 'SHIFT_LEAD');
  select * into pi from pos_integrations where store_id = o.store_id;
  update orders set pos_status = 'FALLBACK_PRINTED', status = case when status = 'FAILED_POS_HANDOFF' then 'RECEIVED' else status end where id = o.id;
  perform app.order_event(o.brand_id, o.id, o.status, 'RECEIVED', 'OPERATOR', op.id, 'Printed on backup printer: ' || coalesce(pi.fallback_printer_jsonb ->> 'name', 'Kitchen printer'));
  perform app.audit(o.brand_id, 'POS_FALLBACK_RETRY', 'OPERATOR', op.id, 'orders', o.id, 'INTERNAL', jsonb_build_object('action', 'fallback_print', 'printer', pi.fallback_printer_jsonb));
  return public.get_order(o.id, null);
end $$;

create or replace function public.op_auto_refund_failed(p_order_id uuid) returns jsonb
language plpgsql volatile security definer set search_path = public, app as $$
declare o orders; r jsonb;
begin
  select * into o from orders where id = p_order_id;
  if o.status <> 'FAILED_POS_HANDOFF' then raise exception 'Only failed POS handoffs can be auto-refunded here.'; end if;
  r := public.op_create_refund(o.id, 'FULL', 'STORE_OFFLINE', null, 'Auto-refund after failed POS handoff');
  perform app.outbox(o.brand_id, 'ORDER', o.id, 'notifications.sms', 'sms.apology',
    jsonb_build_object('template', 'Sorry! We could not make order #' || o.order_number || '. You have been refunded in full.'));
  return r;
end $$;

-- Menus V3 sync with DFS cycle breaking (visitedGroupRefIds) and unmapped-item detection.
create or replace function public.op_run_menu_sync(p_store_id uuid) returns jsonb
language plpgsql volatile security definer set search_path = public, app as $$
declare s stores; op operator_users; run pos_menu_sync_runs; cycles jsonb; unmapped integer; items integer;
begin
  select * into s from stores where id = p_store_id;
  op := app.require_operator(s.brand_id, s.id, 'SHIFT_LEAD');
  insert into pos_menu_sync_runs (brand_id, store_id, status) values (s.brand_id, s.id, 'RUNNING') returning * into run;
  with recursive walk(group_id, path, cycle) as (
    select g.id, array[g.id], false from modifier_groups g where g.brand_id = s.brand_id
    union all
    select o.nested_modifier_group_id, w.path || o.nested_modifier_group_id, o.nested_modifier_group_id = any(w.path)
      from walk w join modifier_options o on o.modifier_group_id = w.group_id and o.nested_modifier_group_id is not null
     where not w.cycle and array_length(w.path, 1) < 12)
  select coalesce(jsonb_agg(distinct jsonb_build_object('group', (select name from modifier_groups where id = w.group_id),
           'path', (select jsonb_agg(name order by ord) from unnest(w.path) with ordinality u(gid, ord) join modifier_groups mg on mg.id = u.gid)))
         , '[]'::jsonb)
    into cycles from walk w where w.cycle;
  select count(*) filter (where pos_reference_code is null), count(*) into unmapped, items
    from catalog_items where brand_id = s.brand_id and is_active;
  update pos_menu_sync_runs set status = case when jsonb_array_length(cycles) > 0 or unmapped > 0 then 'SUCCEEDED_WITH_WARNINGS' else 'SUCCEEDED' end,
    items_synced = items - unmapped, unmapped_items = unmapped, cycle_warnings_jsonb = cycles, finished_at = now()
   where id = run.id returning * into run;
  update pos_integrations set last_menu_sync_at = now() where store_id = s.id;
  perform app.outbox(s.brand_id, 'POS', run.id, 'pos.events', 'pos.menu_synced', jsonb_build_object('unmapped', unmapped, 'cycles', jsonb_array_length(cycles)));
  return to_jsonb(run);
end $$;

-- Courier handoff seal (chargeback defense) ------------------------------------------
create or replace function public.op_courier_seal(p_order_id uuid, p_courier_name text) returns jsonb
language plpgsql volatile security definer set search_path = public, app as $$
declare o orders; op operator_users;
begin
  select * into o from orders where id = p_order_id;
  op := app.require_operator(o.brand_id, o.store_id, 'CURBSIDE_RUNNER');
  if length(trim(coalesce(p_courier_name, ''))) < 2 then raise exception 'Enter the courier name.'; end if;
  update orders set courier_name = trim(p_courier_name), courier_sealed_at = now() where id = o.id;
  perform app.order_event(o.brand_id, o.id, o.status, o.status, 'OPERATOR', op.id, 'Bag sealed & handed to courier ' || trim(p_courier_name));
  return public.get_order(o.id, null);
end $$;

-- Customers & loyalty ------------------------------------------------------------------
create or replace function public.op_customers(p_brand_id uuid, p_query text default null) returns jsonb
language plpgsql stable security definer set search_path = public, app as $$
declare op operator_users;
begin
  op := app.require_operator(p_brand_id, null, 'SHIFT_LEAD');
  return (select coalesce(jsonb_agg(x order by x.spent_cents desc), '[]'::jsonb) from (
    select c.id, coalesce(c.first_name, 'Guest') || coalesce(' ' || left(c.last_name, 1) || '.', '') as name,
      case when c.phone_10d is null then null else '(' || substr(c.phone_10d, 1, 3) || ') ***-' || substr(c.phone_10d, 7, 4) end as phone,
      c.email, c.allergen_profile as allergens, c.is_anonymized,
      (select count(*) from orders o where o.customer_id = c.id) as visits,
      (select coalesce(sum(total_cents), 0) from orders o where o.customer_id = c.id and o.status not in ('CANCELLED', 'REFUNDED')) as spent_cents,
      (select extract(day from now() - max(placed_at))::int from orders o where o.customer_id = c.id) as days_since_last,
      la.points_balance as points, la.tier,
      (select consent_action from customer_consent_ledger cl where cl.customer_id = c.id and cl.channel = 'SMS_MARKETING' order by recorded_at desc limit 1) as sms_marketing
      from customers c left join loyalty_accounts la on la.customer_id = c.id
     where c.brand_id = p_brand_id and not c.is_anonymized
       and (p_query is null or p_query = '' or c.first_name ilike '%' || p_query || '%' or c.last_name ilike '%' || p_query || '%'
            or c.email ilike '%' || p_query || '%' or c.phone_10d like '%' || regexp_replace(p_query, '\D', '', 'g') || '%')
     limit 100) x);
end $$;

create or replace function public.op_adjust_points(p_customer_id uuid, p_delta integer, p_reason text) returns jsonb
language plpgsql volatile security definer set search_path = public, app as $$
declare c customers; op operator_users; acct loyalty_accounts; r jsonb;
begin
  select * into c from customers where id = p_customer_id;
  op := app.require_operator(c.brand_id, null, 'STORE_MANAGER');
  if length(trim(coalesce(p_reason, ''))) < 3 then raise exception 'A reason is required for every adjustment.'; end if;
  if abs(p_delta) > 5000 then raise exception 'Adjustments over 5,000 points need Brand HQ.'; end if;
  acct := app.ensure_loyalty_account(c.brand_id, c.id);
  r := app.loyalty_post(c.brand_id, acct.id, null, 'OPERATOR_ADJUST', p_delta, 0, p_reason, op.id, 'adjust:' || gen_random_uuid());
  perform app.audit(c.brand_id, 'LOYALTY_ADJUST', 'OPERATOR', op.id, 'loyalty_accounts', acct.id, 'INTERNAL',
    jsonb_build_object('delta', p_delta, 'reason', p_reason, 'balance_after', r -> 'balance'));
  return r;
end $$;

create or replace function public.op_resolve_ticket(p_ticket_id uuid, p_resolution text, p_credit_points integer default 0) returns jsonb
language plpgsql volatile security definer set search_path = public, app as $$
declare t customer_support_tickets; op operator_users; acct loyalty_accounts;
begin
  select * into t from customer_support_tickets where id = p_ticket_id;
  op := app.require_operator(t.brand_id, t.store_id, 'SHIFT_LEAD');
  if p_credit_points > 0 then
    acct := app.ensure_loyalty_account(t.brand_id, t.customer_id);
    perform app.loyalty_post(t.brand_id, acct.id, t.order_id, 'MAKE_GOOD_CREDIT', p_credit_points, 0, 'Support ticket resolved', op.id, 'ticket:' || t.id);
  end if;
  update customer_support_tickets set resolution_type = p_resolution, status = 'CLOSED', assigned_operator_id = op.id, resolved_at = now(),
    auto_credit_cents = coalesce(auto_credit_cents, 0) + greatest(p_credit_points, 0)
   where id = t.id returning * into t;
  return to_jsonb(t);
end $$;

-- Theme Studio: publish DTCG theme (data only), versioned with ETag for If-None-Match.
create or replace function public.op_publish_theme(p_brand_id uuid, p_payload jsonb) returns jsonb
language plpgsql volatile security definer set search_path = public, app, extensions as $$
declare op operator_users; v integer; old brand_themes; t brand_themes;
begin
  op := app.require_operator(p_brand_id, null, 'BRAND_HQ_ADMIN');
  if coalesce((p_payload #>> '{contrast_audit,passes}')::boolean, false) is not true then
    raise exception 'Theme fails WCAG 2.2 AA contrast. Fix the flagged colors before publishing.';
  end if;
  select * into old from brand_themes where brand_id = p_brand_id and status = 'PUBLISHED';
  select coalesce(max(version), 0) + 1 into v from brand_themes where brand_id = p_brand_id;
  update brand_themes set status = 'ARCHIVED' where brand_id = p_brand_id and status = 'PUBLISHED';
  insert into brand_themes (brand_id, version, status, dtcg_tokens_jsonb, display_name, font_family_display, font_family_body,
    corner_style, show_mascot, logo_url, contrast_audit_jsonb, published_at)
  values (p_brand_id, v, 'PUBLISHED', coalesce(p_payload -> 'tokens', old.dtcg_tokens_jsonb, '{}'::jsonb),
    coalesce(p_payload ->> 'display_name', old.display_name, 'Brand'), coalesce(p_payload ->> 'font_display', old.font_family_display, 'Baloo 2'),
    coalesce(p_payload ->> 'font_body', old.font_family_body, 'Nunito Sans'), coalesce(p_payload ->> 'corner_style', old.corner_style, 'SOFT'),
    coalesce((p_payload ->> 'show_mascot')::boolean, old.show_mascot, true), coalesce(p_payload ->> 'logo_url', old.logo_url),
    p_payload -> 'contrast_audit', now())
  returning * into t;
  perform app.audit(p_brand_id, 'THEME_PUBLISH', 'OPERATOR', op.id, 'brand_themes', t.id, 'INTERNAL',
    jsonb_build_object('from_version', old.version, 'to_version', v));
  return jsonb_build_object('version', t.version, 'etag', t.etag, 'published_at', t.published_at);
end $$;

create or replace function public.op_update_loyalty(p_brand_id uuid, p_patch jsonb) returns jsonb
language plpgsql volatile security definer set search_path = public, app as $$
declare op operator_users; lp loyalty_programs; rw jsonb;
begin
  op := app.require_operator(p_brand_id, null, 'BRAND_HQ_ADMIN');
  update loyalty_programs set
    earn_points_per_dollar = coalesce((p_patch ->> 'earn_points_per_dollar')::int, earn_points_per_dollar),
    signup_bonus_points = coalesce((p_patch ->> 'signup_bonus_points')::int, signup_bonus_points),
    expiry_policy = coalesce(p_patch ->> 'expiry_policy', expiry_policy),
    rules_ast_jsonb = coalesce(p_patch -> 'rules_ast', rules_ast_jsonb)
   where brand_id = p_brand_id and is_active returning * into lp;
  for rw in select value from jsonb_array_elements(coalesce(p_patch -> 'rewards', '[]'::jsonb)) loop
    update loyalty_rewards set points_cost = coalesce((rw ->> 'points_cost')::int, points_cost),
      is_active = coalesce((rw ->> 'is_active')::boolean, is_active)
     where brand_id = p_brand_id and id = (rw ->> 'id')::uuid;
  end loop;
  perform app.audit(p_brand_id, 'LOYALTY_ADJUST', 'OPERATOR', op.id, 'loyalty_programs', lp.id, 'INTERNAL', p_patch);
  return to_jsonb(lp);
end $$;

-- Franchise royalty / NAF settlement on a brand period calendar.
create or replace function public.op_generate_settlement(p_store_id uuid, p_period_code text, p_start timestamptz, p_end timestamptz)
returns jsonb language plpgsql volatile security definer set search_path = public, app as $$
declare s stores; op operator_users; gross bigint; refunds bigint; psp bigint; r franchise_settlement_ledgers;
begin
  select * into s from stores where id = p_store_id;
  op := app.require_operator(s.brand_id, s.id, 'STORE_MANAGER');
  select coalesce(sum(subtotal_cents - discount_cents), 0) into gross from orders
   where store_id = s.id and placed_at >= p_start and placed_at < p_end and status <> 'CANCELLED';
  select coalesce(sum(refund_amount_cents), 0) into refunds from order_refunds_and_disputes
   where store_id = s.id and created_at >= p_start and created_at < p_end and refund_scope <> 'MAKE_GOOD_CREDIT';
  select coalesce(sum(round(amount_cents * 0.029) + 30), 0) into psp from payment_intents p join orders o on o.id = p.order_id
   where o.store_id = s.id and p.provider in ('MOCK', 'STRIPE') and p.captured_at >= p_start and p.captured_at < p_end;
  insert into franchise_settlement_ledgers (brand_id, store_id, period_code, period_starts_at, period_ends_at,
    gross_digital_sales_cents, refunds_and_voids_cents, net_royalty_base_cents, royalty_due_cents, naf_due_cents, psp_fees_cents,
    tax_withholding_jsonb, erp_sync_status)
  values (s.brand_id, s.id, p_period_code, p_start, p_end, gross, refunds, greatest(gross - refunds, 0),
    round(greatest(gross - refunds, 0) * 500 / 10000.0), round(greatest(gross - refunds, 0) * 300 / 10000.0), psp,
    jsonb_build_object('jurisdiction', 'US', 'sales_tax_collected_by', 'store'), 'RECONCILED')
  on conflict (brand_id, store_id, period_code) do update set gross_digital_sales_cents = excluded.gross_digital_sales_cents,
    refunds_and_voids_cents = excluded.refunds_and_voids_cents, net_royalty_base_cents = excluded.net_royalty_base_cents,
    royalty_due_cents = excluded.royalty_due_cents, naf_due_cents = excluded.naf_due_cents, psp_fees_cents = excluded.psp_fees_cents,
    erp_sync_status = 'RECONCILED'
  returning * into r;
  return to_jsonb(r);
end $$;

create or replace function public.op_issue_gift_card(p_store_id uuid, p_amount_cents integer, p_state_code text default 'NY') returns jsonb
language plpgsql volatile security definer set search_path = public, app, extensions as $$
declare s stores; op operator_users; v_number text; v_pin text; gc gift_cards;
begin
  select * into s from stores where id = p_store_id;
  op := app.require_operator(s.brand_id, s.id, 'STORE_MANAGER');
  if p_amount_cents < 500 or p_amount_cents > 50000 then raise exception 'Gift cards are $5 to $500.'; end if;
  v_number := '6050' || lpad((floor(random() * 1e12))::bigint::text, 12, '0');
  v_pin := lpad((floor(random() * 10000))::int::text, 4, '0');
  insert into gift_cards (brand_id, card_number_hash, card_last4, pin_hash, initial_balance_cents, current_balance_cents, issuing_state_code)
  values (s.brand_id, app.sha256_hex(v_number), right(v_number, 4), app.sha256_hex(v_pin), p_amount_cents, p_amount_cents, upper(p_state_code))
  returning * into gc;
  insert into gift_card_ledger_entries (brand_id, gift_card_id, entry_type, amount_delta_cents, balance_after_cents, idempotency_key)
  values (s.brand_id, gc.id, 'ISSUE', p_amount_cents, p_amount_cents, 'issue:' || gc.id);
  -- number and PIN are shown once; only hashes are stored
  return jsonb_build_object('number', v_number, 'pin', v_pin, 'last4', gc.card_last4, 'balance_cents', p_amount_cents);
end $$;

-- =============================================================================
-- TOAST OUTBOUND LOYALTY (all 7 transaction types) — called by the edge function
-- with the service role. Returns {http_status, body}. LOYALTY_SEARCH miss → 404.
-- =============================================================================
create or replace function public.toast_loyalty_request(p_brand_id uuid, p_request jsonb) returns jsonb
language plpgsql volatile security definer set search_path = public, app as $$
declare v_type text := upper(coalesce(p_request ->> 'transactionType', p_request ->> 'type'));
  v_ident text := p_request #>> '{checkIdentifier}'; acct loyalty_accounts; c customers; v_points integer; r jsonb;
  v_txn text := coalesce(p_request ->> 'transactionGuid', gen_random_uuid()::text); recent integer;
begin
  if v_type in ('LOYALTY_SEARCH', 'SEARCH') then
    select la.* into acct from loyalty_accounts la join customers cu on cu.id = la.customer_id
     where la.brand_id = p_brand_id and not cu.is_anonymized
       and (cu.phone_10d = app.phone_10d(p_request #>> '{searchCriteria,phone}')
            or lower(cu.email) = lower(p_request #>> '{searchCriteria,email}')
            or la.toast_loyalty_identifier = p_request #>> '{searchCriteria,identifier}')
     limit 5;
    if not found then
      return jsonb_build_object('http_status', 404, 'body', jsonb_build_object('errorCode', 'ERROR_ACCOUNT_INVALID'));
    end if;
    return jsonb_build_object('http_status', 200, 'body', jsonb_build_object('accounts', jsonb_build_array(
      jsonb_build_object('identifier', acct.toast_loyalty_identifier, 'pointsBalance', acct.points_balance - acct.points_held, 'tier', acct.tier))));
  end if;

  if v_type in ('LOYALTY_SIGNUP', 'SIGNUP') then
    insert into customers (brand_id, first_name, phone_10d, email, referral_code)
    values (p_brand_id, p_request #>> '{customer,firstName}', app.phone_10d(p_request #>> '{customer,phone}'), p_request #>> '{customer,email}',
      upper(substr(md5(random()::text), 1, 8))) returning * into c;
    acct := app.ensure_loyalty_account(p_brand_id, c.id);
    return jsonb_build_object('http_status', 200, 'body', jsonb_build_object('identifier', acct.toast_loyalty_identifier));
  end if;

  select * into acct from loyalty_accounts where brand_id = p_brand_id and toast_loyalty_identifier = v_ident;
  if not found then
    return jsonb_build_object('http_status', 404, 'body', jsonb_build_object('errorCode', 'ERROR_ACCOUNT_INVALID'));
  end if;
  v_points := coalesce((p_request ->> 'points')::int, 0);

  if v_type in ('LOYALTY_INQUIRE', 'INQUIRE') then
    return jsonb_build_object('http_status', 200, 'body', jsonb_build_object('identifier', acct.toast_loyalty_identifier,
      'pointsBalance', acct.points_balance - acct.points_held,
      'rewards', (select coalesce(jsonb_agg(jsonb_build_object('rewardId', id, 'name', name, 'points', points_cost)), '[]'::jsonb)
                    from loyalty_rewards where brand_id = p_brand_id and is_active and points_cost <= acct.points_balance - acct.points_held)));
  elsif v_type in ('LOYALTY_ACCRUE', 'ACCRUE') then
    v_points := floor(coalesce((p_request ->> 'checkAmountCents')::int, 0) / 100.0)::int * 10;
    r := app.loyalty_post(p_brand_id, acct.id, null, 'EARN', v_points, 0, 'In-store accrual', null, 'toast:' || v_txn);
  elsif v_type in ('LOYALTY_REDEEM', 'REDEEM') then
    r := app.loyalty_post(p_brand_id, acct.id, null, 'REDEEM_COMMIT', -v_points, 0, 'In-store redemption', null, 'toast:' || v_txn);
  elsif v_type in ('LOYALTY_REVERSE', 'REVERSE') then
    r := app.loyalty_post(p_brand_id, acct.id, null, 'REVERSE', v_points, 0, 'Toast reversal of ' || coalesce(p_request ->> 'originalTransactionGuid', '?'), null, 'toast:' || v_txn);
  elsif v_type in ('LOYALTY_TRANSFER', 'TRANSFER') then
    -- fraud velocity guard: max 2 transfers / 24h / account, max 1,000 points each
    select count(*) into recent from loyalty_ledger_entries where loyalty_account_id = acct.id and entry_type = 'LOYALTY_TRANSFER' and created_at > now() - interval '24 hours';
    if recent >= 2 or v_points > 1000 then
      perform app.audit(p_brand_id, 'FRAUD_BLOCK', 'SYSTEM', acct.id, 'loyalty_accounts', acct.id, 'INTERNAL', jsonb_build_object('type', 'transfer_velocity', 'points', v_points));
      return jsonb_build_object('http_status', 429, 'body', jsonb_build_object('errorCode', 'ERROR_TRANSFER_VELOCITY'));
    end if;
    r := app.loyalty_post(p_brand_id, acct.id, null, 'LOYALTY_TRANSFER', -v_points, 0, 'Transfer to ' || coalesce(p_request ->> 'toIdentifier', '?'), null, 'toast:' || v_txn);
    perform app.loyalty_post(p_brand_id, (select id from loyalty_accounts where brand_id = p_brand_id and toast_loyalty_identifier = p_request ->> 'toIdentifier'),
      null, 'GIFT_SENT', v_points, 0, 'Points received', null, 'toast-in:' || v_txn);
  else
    return jsonb_build_object('http_status', 400, 'body', jsonb_build_object('errorCode', 'ERROR_UNSUPPORTED_TRANSACTION'));
  end if;
  return jsonb_build_object('http_status', 200, 'body', jsonb_build_object('identifier', acct.toast_loyalty_identifier, 'result', r));
exception when others then
  if sqlerrm like 'INSUFFICIENT_POINTS%' then
    return jsonb_build_object('http_status', 400, 'body', jsonb_build_object('errorCode', 'ERROR_INSUFFICIENT_BALANCE'));
  end if;
  raise;
end $$;

-- Toast webhook ingestion (called by edge function after Base64 HMAC-SHA256 verification).
create or replace function public.ingest_toast_webhook(p_brand_id uuid, p_event jsonb, p_bytes integer, p_signature_valid boolean, p_toast_ts timestamptz)
returns jsonb language plpgsql volatile security definer set search_path = public, app as $$
declare e toast_webhook_events; v_store uuid;
begin
  select id into v_store from stores where brand_id = p_brand_id and toast_restaurant_guid = (p_event ->> 'restaurantGuid')::uuid;
  insert into toast_webhook_events (brand_id, store_id, event_guid, event_category, payload_jsonb, payload_bytes, signature_valid, toast_timestamp)
  values (p_brand_id, v_store, coalesce(p_event ->> 'guid', p_event ->> 'eventGuid', gen_random_uuid()::text),
    coalesce(p_event ->> 'eventCategory', p_event ->> 'category', 'unknown'), p_event, p_bytes, p_signature_valid, p_toast_ts)
  on conflict (brand_id, event_guid) do nothing
  returning * into e;
  return jsonb_build_object('accepted', true, 'duplicate', e.id is null);
end $$;

-- Hold sweeper: release loyalty holds older than the program TTL (default 10 min).
create or replace function app.sweep_loyalty_holds() returns integer
language plpgsql volatile security definer set search_path = public, app as $$
declare o orders; n integer := 0;
begin
  for o in select ord.* from orders ord join loyalty_programs lp on lp.brand_id = ord.brand_id and lp.is_active
            where ord.loyalty_points_held > 0 and ord.status in ('FAILED_POS_HANDOFF', 'PENDING_PAYMENT')
              and ord.placed_at < now() - make_interval(secs => lp.hold_ttl_seconds) loop
    perform app.settle_reward_hold(o.id, false);
    n := n + 1;
  end loop;
  return n;
end $$;

-- =============================================================================
-- GRANTS, REALTIME & SCHEDULED JOBS
-- =============================================================================
revoke execute on all functions in schema public from public, anon;
revoke execute on all functions in schema app from public, anon, authenticated;
-- RLS helper functions must stay callable by client roles
grant execute on function app.current_brand_id(), app.current_customer_id(uuid), app.operator_row(uuid), app.role_rank(text),
  app.is_operator(uuid, uuid, text), app.customer_tier(uuid) to anon, authenticated;

grant execute on function public.brand_by_slug(text), public.customer_boot(uuid, uuid, text),
  public.create_guest_session(uuid, text, text, text, text), public.get_pickup_slots(uuid, integer),
  public.quote_cart(jsonb), public.place_order(jsonb), public.get_order(uuid, text), public.get_my_orders(uuid, text, integer),
  public.curbside_check_in(uuid, text, text, text), public.report_order_issue(uuid, text, text, text),
  public.create_group_order(uuid, uuid, text, text), public.join_group_order(uuid, text, text),
  public.set_group_items(uuid, text, text, jsonb, boolean), public.get_group_order(uuid, text, text),
  public.lock_group_order(uuid, text, text, boolean), public.check_gift_card(uuid, text, text)
  to anon, authenticated;
grant execute on function public.my_profile(uuid), public.record_consent(uuid, text, text, text, text, text),
  public.ensure_customer_profile(uuid, text, text, text, text, boolean, boolean, text, text),
  public.update_my_profile(uuid, jsonb), public.claim_shadow_points(uuid, text),
  public.request_account_erasure(uuid), public.issue_wallet_pass(uuid, text),
  public.operator_bootstrap(), public.op_dashboard(uuid), public.op_advance_order(uuid, text, text),
  public.op_set_store_controls(uuid, boolean, integer, integer), public.op_set_capacity(uuid, integer, integer, boolean),
  public.op_set_stock(uuid, uuid, text, integer), public.op_update_item(uuid, uuid, jsonb),
  public.op_create_promo(uuid, jsonb), public.op_review_promo(uuid, boolean), public.op_toggle_promo(uuid, boolean),
  public.op_create_refund(uuid, text, text, integer, text), public.op_mark_toast_refund_done(uuid),
  public.op_pos_status(uuid), public.op_pos_settings(uuid, jsonb), public.op_retry_pos_handoff(uuid),
  public.op_fallback_print(uuid), public.op_auto_refund_failed(uuid), public.op_run_menu_sync(uuid),
  public.op_courier_seal(uuid, text), public.op_customers(uuid, text), public.op_adjust_points(uuid, integer, text),
  public.op_resolve_ticket(uuid, text, integer), public.op_publish_theme(uuid, jsonb), public.op_update_loyalty(uuid, jsonb),
  public.op_generate_settlement(uuid, text, timestamptz, timestamptz), public.op_issue_gift_card(uuid, integer, text)
  to authenticated;
grant execute on function public.toast_loyalty_request(uuid, jsonb), public.ingest_toast_webhook(uuid, jsonb, integer, boolean, timestamptz)
  to service_role;

-- Realtime: kitchen board, curbside queue, live tracking, stock & store state
do $$
begin
  if exists (select 1 from pg_publication where pubname = 'supabase_realtime') then
    alter publication supabase_realtime add table orders, order_status_events, stores, catalog_item_overlays, customer_support_tickets;
  end if;
end $$;
alter table orders replica identity full;

-- pg_cron sweeper for loyalty holds (every minute)
do $$
begin
  if exists (select 1 from pg_available_extensions where name = 'pg_cron') then
    create extension if not exists pg_cron;
    perform cron.schedule('qsr-sweep-loyalty-holds', '* * * * *', 'select app.sweep_loyalty_holds()');
  end if;
exception when others then
  raise notice 'pg_cron not available: %', sqlerrm;
end $$;
