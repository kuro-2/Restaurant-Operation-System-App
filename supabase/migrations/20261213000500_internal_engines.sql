-- =============================================================================
-- INTERNAL ENGINES: ledger posting, outbox, audit, store state, modifiers,
-- authoritative pricing (/prices equivalent) and mock Toast POS handoff.
-- All functions in schema `app` are internal; client-callable RPCs live in public.
-- =============================================================================

-- ---------- small utilities ----------------------------------------------------
create or replace function app.sha256_hex(p text) returns text
language sql immutable as $$ select encode(extensions.digest(coalesce(p, ''), 'sha256'), 'hex') $$;

create or replace function app.fmt_cents(p integer) returns text
language sql immutable as $$ select '$' || to_char(coalesce(p, 0) / 100.0, 'FM999990.00') $$;

-- Toast business date: anything before 4:00 AM local belongs to the previous day.
create or replace function app.business_date(p_ts timestamptz, p_tz text) returns date
language sql stable as $$ select ((p_ts at time zone p_tz) - interval '4 hours')::date $$;

create or replace function app.outbox(p_brand uuid, p_aggregate text, p_id uuid, p_topic text, p_type text, p_payload jsonb)
returns void language sql security definer set search_path = public, app as $$
  insert into outbox_events (brand_id, aggregate_type, aggregate_id, topic, event_type, payload_jsonb)
  values (p_brand, p_aggregate, p_id, p_topic, p_type, coalesce(p_payload, '{}'::jsonb));
$$;

create or replace function app.audit(p_brand uuid, p_domain text, p_actor_type text, p_actor uuid,
  p_target_type text, p_target uuid, p_framework text, p_diff jsonb, p_status text default 'COMPLETED', p_due timestamptz default null)
returns void language sql security definer set search_path = public, app as $$
  insert into privacy_erasure_and_audit_logs (brand_id, event_domain, actor_type, actor_id, target_entity_type,
    target_entity_id, regulatory_framework, due_by, status, before_after_diff_jsonb)
  values (p_brand, p_domain, p_actor_type, p_actor, p_target_type, p_target, p_framework, p_due, p_status, coalesce(p_diff, '{}'::jsonb));
$$;

create or replace function app.order_event(p_brand uuid, p_order uuid, p_from text, p_to text, p_actor_type text, p_actor uuid, p_note text)
returns void language sql security definer set search_path = public, app as $$
  insert into order_status_events (brand_id, order_id, from_status, to_status, actor_type, actor_id, note)
  values (p_brand, p_order, p_from, p_to, p_actor_type, p_actor, p_note);
$$;

-- Operator guard: returns the acting operator or raises.
create or replace function app.require_operator(p_brand uuid, p_store uuid, p_min_role text)
returns operator_users language plpgsql stable security definer set search_path = public, app as $$
declare op operator_users;
begin
  select * into op from operator_users o
   where o.brand_id = p_brand and o.auth_user_id = auth.uid() and o.is_active
     and (o.store_id is null or p_store is null or o.store_id = p_store)
   order by app.role_rank(o.role) desc limit 1;
  if not found then
    raise exception 'FORBIDDEN: not an operator for this store' using errcode = '42501';
  end if;
  if app.role_rank(op.role) < app.role_rank(p_min_role) then
    raise exception 'FORBIDDEN: % or higher required (you are %)', p_min_role, op.role using errcode = '42501';
  end if;
  return op;
end $$;

-- ---------- loyalty ledger posting (append-only, idempotent) -------------------
create or replace function app.loyalty_post(p_brand uuid, p_account uuid, p_order uuid, p_type text,
  p_points_delta integer, p_held_delta integer, p_reason text, p_actor uuid, p_key text)
returns jsonb language plpgsql security definer set search_path = public, app as $$
declare acct loyalty_accounts; existing loyalty_ledger_entries; e_id uuid;
begin
  select * into existing from loyalty_ledger_entries where brand_id = p_brand and idempotency_key = p_key;
  if found then
    return jsonb_build_object('id', existing.id, 'duplicate', true, 'balance', existing.balance_after, 'held', existing.held_after);
  end if;
  select * into acct from loyalty_accounts where brand_id = p_brand and id = p_account for update;
  if not found then raise exception 'LOYALTY_ACCOUNT_NOT_FOUND'; end if;
  if acct.points_balance + p_points_delta < 0 then raise exception 'INSUFFICIENT_POINTS'; end if;
  if acct.points_held + p_held_delta < 0 then raise exception 'INVALID_HOLD_RELEASE'; end if;
  if (acct.points_held + p_held_delta) > (acct.points_balance + p_points_delta) then raise exception 'INSUFFICIENT_POINTS'; end if;

  update loyalty_accounts
     set points_balance = points_balance + p_points_delta,
         points_held = points_held + p_held_delta,
         lifetime_points = lifetime_points + greatest(p_points_delta, 0) * (case when p_type in ('EARN','SIGNUP_BONUS','REFERRAL_BONUS','SHADOW_CLAIM','MAKE_GOOD_CREDIT') then 1 else 0 end),
         tier = case
           when lifetime_points + greatest(p_points_delta, 0) >= 5000 then 'VIP'
           when lifetime_points + greatest(p_points_delta, 0) >= 1500 then 'GOLD'
           else tier end,
         version = version + 1
   where id = acct.id
  returning * into acct;

  insert into loyalty_ledger_entries (brand_id, loyalty_account_id, order_id, entry_type, points_delta, held_delta,
    balance_after, held_after, reason, actor_operator_id, idempotency_key)
  values (p_brand, p_account, p_order, p_type, p_points_delta, p_held_delta, acct.points_balance, acct.points_held,
    p_reason, p_actor, p_key)
  returning id into e_id;

  perform app.outbox(p_brand, 'LOYALTY', p_account, 'loyalty.ledger.events', p_type,
    jsonb_build_object('points_delta', p_points_delta, 'held_delta', p_held_delta, 'balance', acct.points_balance));
  -- keep wallet passes in sync (APNs/FCM push is done by the outbox worker)
  update customer_wallet_passes set last_synced_points = acct.points_balance - acct.points_held
   where brand_id = p_brand and customer_id = acct.customer_id and is_active;
  return jsonb_build_object('id', e_id, 'duplicate', false, 'balance', acct.points_balance, 'held', acct.points_held);
end $$;

create or replace function app.ensure_loyalty_account(p_brand uuid, p_customer uuid) returns loyalty_accounts
language plpgsql security definer set search_path = public, app as $$
declare acct loyalty_accounts; prog loyalty_programs;
begin
  select * into acct from loyalty_accounts where brand_id = p_brand and customer_id = p_customer;
  if found then return acct; end if;
  select * into prog from loyalty_programs where brand_id = p_brand and is_active;
  if not found then raise exception 'NO_ACTIVE_LOYALTY_PROGRAM'; end if;
  insert into loyalty_accounts (brand_id, customer_id, program_id, toast_loyalty_identifier)
  values (p_brand, p_customer, prog.id, 'PIP-' || upper(substr(replace(p_customer::text, '-', ''), 1, 10)))
  returning * into acct;
  return acct;
end $$;

-- ---------- store state --------------------------------------------------------
create or replace function app.store_state(p_store uuid) returns jsonb
language plpgsql stable security definer set search_path = public, app as $$
declare s stores; h store_hours; local_ts timestamp; open_now boolean := false; reason text := null;
  load_now integer := 0; rules store_capacity_throttling_rules; eta integer;
begin
  select * into s from stores where id = p_store;
  if not found then return jsonb_build_object('accepting', false, 'reason', 'Store not found'); end if;
  local_ts := now() at time zone s.timezone;
  select * into h from store_hours where store_id = s.id and day_of_week = extract(dow from local_ts)::int;
  if found then
    open_now := local_ts::time >= h.opens_at and local_ts::time <= h.closes_at;
  end if;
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
    'is_training_mode', s.is_training_mode,
    'hours_today', case when h.id is null then null else to_char(h.opens_at, 'HH24:MI') || '–' || to_char(h.closes_at, 'HH24:MI') end,
    'active_orders', load_now);
end $$;

-- Slot load for capacity checks (orders + complexity points in a slot window).
create or replace function app.slot_load(p_store uuid, p_start timestamptz, p_minutes integer, p_curbside_only boolean)
returns table (orders_count integer, points integer)
language sql stable security definer set search_path = public, app as $$
  select count(distinct o.id)::int, coalesce(sum(oi.prep_complexity_points * oi.quantity), 0)::int
    from orders o left join order_items oi on oi.order_id = o.id
   where o.store_id = p_store
     and o.status not in ('CANCELLED', 'REFUNDED')
     and o.promised_at >= p_start and o.promised_at < p_start + make_interval(mins => p_minutes)
     and (not p_curbside_only or o.fulfillment_mode = 'CURBSIDE');
$$;

-- ---------- modifier engine (server-authoritative mirror of toast_modifier_engine) ----
create or replace function app.eval_selections(p_brand uuid, p_allowed uuid[], p_sel jsonb, p_depth integer, p_visited uuid[])
returns jsonb language plpgsql stable security definer set search_path = public, app as $$
declare
  gid uuid; g modifier_groups; s jsonb; o modifier_options; pm catalog_premodifiers;
  n integer; total integer := 0; parts text[] := '{}'; r jsonb; price integer; sz text; label text;
begin
  if p_depth > 5 then return jsonb_build_object('error', 'Modifier nesting is too deep.'); end if;
  p_sel := coalesce(p_sel, '[]'::jsonb);
  for s in select value from jsonb_array_elements(p_sel) loop
    if (s ->> 'group_id') is null or not ((s ->> 'group_id')::uuid = any(coalesce(p_allowed, '{}'))) then
      return jsonb_build_object('error', 'A choice does not belong to this item.');
    end if;
  end loop;
  if p_allowed is null then return jsonb_build_object('total', 0, 'summary', ''); end if;
  foreach gid in array p_allowed loop
    if gid = any(p_visited) then
      return jsonb_build_object('error', 'Menu loop detected in modifier groups (visitedGroupRefIds guard).');
    end if;
    select * into g from modifier_groups where brand_id = p_brand and id = gid;
    if not found then continue; end if;
    n := 0;
    for s in select value from jsonb_array_elements(p_sel) where (value ->> 'group_id')::uuid = gid loop
      n := n + 1;
      select * into o from modifier_options where brand_id = p_brand and id = (s ->> 'option_id')::uuid and modifier_group_id = gid;
      if not found then return jsonb_build_object('error', 'That choice is no longer available.'); end if;
      price := o.price_cents;
      if g.pricing_strategy in ('SEQUENCE_PRICE', 'SIZE_SEQUENCE_PRICE') and coalesce(array_length(g.sequence_prices_cents, 1), 0) >= n then
        price := g.sequence_prices_cents[n];
      end if;
      sz := s ->> 'size';
      if g.pricing_strategy in ('SIZE_PRICE', 'SIZE_SEQUENCE_PRICE') and sz is not null and o.size_prices_jsonb ? sz then
        price := (o.size_prices_jsonb ->> sz)::int;
      end if;
      label := o.name;
      if (s ->> 'premodifier_id') is not null and g.allows_premodifiers then
        select * into pm from catalog_premodifiers where brand_id = p_brand and id = (s ->> 'premodifier_id')::uuid;
        if found then
          if pm.fixed_price_cents is not null then price := pm.fixed_price_cents;
          else price := round(price * pm.price_multiplier_bps / 10000.0)::int; end if;
          label := initcap(pm.name) || ' ' || o.name;
        end if;
      end if;
      total := total + price;
      if o.nested_modifier_group_id is not null then
        r := app.eval_selections(p_brand, array[o.nested_modifier_group_id], s -> 'nested', p_depth + 1, p_visited || gid);
        if r ? 'error' then return r; end if;
        total := total + (r ->> 'total')::int;
        if coalesce(r ->> 'summary', '') <> '' then label := label || ' (' || (r ->> 'summary') || ')'; end if;
      end if;
      parts := parts || label;
    end loop;
    if n < g.min_selections then
      return jsonb_build_object('error', 'Choose at least ' || g.min_selections || ' for ' || g.name || '.');
    end if;
    if n > g.max_selections then
      return jsonb_build_object('error', 'Choose up to ' || g.max_selections || ' for ' || g.name || '.');
    end if;
  end loop;
  return jsonb_build_object('total', total, 'summary', array_to_string(parts, ', '));
end $$;

-- ---------- authoritative pricing / checkout quote ------------------------------
-- p_payload: { brand_id, store_id, fulfillment_mode, scheduled_for, items:[{catalog_item_id, quantity,
--   selections:[{group_id, option_id, premodifier_id?, size?, nested:[...]}], special_instructions}],
--   promo_code, tip_percent | tip_cents, reward_id, delivery:{lat,lng,address} }
create or replace function app.quote_internal(p_payload jsonb, p_customer uuid, p_guest uuid)
returns jsonb language plpgsql stable security definer set search_path = public, app, extensions as $$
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
begin
  select * into s from stores where brand_id = v_brand and id = v_store;
  if not found then return jsonb_build_object('ok', false, 'errors', jsonb_build_array('Pick a store first.')); end if;
  st := app.store_state(s.id);
  if not (st ->> 'accepting')::boolean then errors := errors || to_jsonb(st ->> 'reason'); end if;
  if not (v_mode = any(s.fulfillment_modes)) then
    errors := errors || to_jsonb('This store does not offer ' || lower(replace(v_mode, '_', ' ')) || '.');
  end if;
  select * into prog from loyalty_programs where brand_id = v_brand and is_active;

  -- lines ------------------------------------------------------------------------
  if jsonb_array_length(coalesce(p_payload -> 'items', '[]'::jsonb)) = 0 then
    errors := errors || to_jsonb('Your bag is empty.'::text);
  end if;
  for it in select value from jsonb_array_elements(coalesce(p_payload -> 'items', '[]'::jsonb)) loop
    qty := coalesce((it ->> 'quantity')::int, 1);
    select * into ci from catalog_items where brand_id = v_brand and id = (it ->> 'catalog_item_id')::uuid and is_active;
    if not found then errors := errors || to_jsonb('An item in your bag is no longer on the menu.'::text); continue; end if;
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
      if ov.is_secret_menu and coalesce((select tier from loyalty_accounts where brand_id = v_brand and customer_id = p_customer), 'MEMBER') not in ('GOLD', 'VIP') then
        errors := errors || to_jsonb(ci.name || ' is for Gold members.'); continue;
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
      'is_reward', false, 'is_promo_free_item', false);
  end loop;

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
      if promo.max_redemptions_per_customer > 0 and p_customer is not null then
        select count(*) into used from promo_redemptions where brand_id = v_brand and promo_campaign_id = promo.id and customer_id = p_customer;
        if used >= promo.max_redemptions_per_customer then
          warnings := warnings || to_jsonb('You have already used ' || upper(promo.code) || '.');
          promo := null;
        end if;
      end if;
      if promo.id is not null then
        if promo.kind = 'PERCENT_OFF' then discount := round(subtotal * promo.percent_off_bps / 10000.0)::int;
        elsif promo.kind = 'AMOUNT_OFF' then discount := least(promo.amount_off_cents, subtotal);
        end if;
        if promo.max_discount_cents is not null then discount := least(discount, promo.max_discount_cents); end if;
        discount_label := upper(promo.code) || ' promo';
        promo_id := promo.id;
      end if;
    end if;
  end if;

  -- auto threshold free item ("free fries bar" with true progress) -----------------
  select * into auto_promo from promotional_campaigns
   where brand_id = v_brand and kind = 'THRESHOLD_FREE_ITEM' and code is null and is_active and hq_approved
     and starts_at <= now() and (ends_at is null or ends_at > now()) and (store_id is null or store_id = s.id)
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
      select * into acct from loyalty_accounts where brand_id = v_brand and customer_id = p_customer;
      if not found or (acct.points_balance - acct.points_held) < reward.points_cost then
        warnings := warnings || to_jsonb('Not enough points for ' || reward.name || '.');
      else
        select * into reward_item from catalog_items where id = reward.reward_item_id;
        reward_points := reward.points_cost;
        lines := lines || jsonb_build_object('catalog_item_id', reward_item.id, 'name', reward_item.name, 'art_key', reward_item.art_key,
          'quantity', 1, 'unit_price_cents', 0, 'modifiers_total_cents', 0, 'line_total_cents', 0, 'selections', '[]'::jsonb,
          'summary', reward.name || ' (' || reward.points_cost || ' pts)', 'complexity', reward_item.prep_complexity_points,
          'calories', reward_item.calories, 'is_reward', true, 'is_promo_free_item', false, 'reward_id', reward.id);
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
      else delivery_fee := zone.delivery_fee_cents; end if;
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
    'earn_points_estimate', floor((subtotal - discount) / 100.0)::int * coalesce(prog.earn_points_per_dollar, 10),
    'complexity_points', points, 'eta_minutes', eta, 'promised_at', promised, 'is_scheduled', sched is not null,
    'threshold', threshold, 'upsell', upsell, 'store_state', st, 'quoted_at', now());
end $$;

-- ---------- mock Toast POS handoff (Orders V2 sandbox simulator) ----------------
-- Real deployments replace this with ToastIntegrationGateway (POST /orders/v2/orders with externalId).
create or replace function app.pos_handoff(p_order uuid) returns boolean
language plpgsql security definer set search_path = public, app as $$
declare o orders; pi pos_integrations; bad text; s stores;
begin
  select * into o from orders where id = p_order for update;
  select * into s from stores where id = o.store_id;
  select * into pi from pos_integrations where store_id = o.store_id;
  if not found or pi.provider = 'NONE' or pi.connection_status = 'NOT_CONNECTED' then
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

-- Commit or release the loyalty hold attached to an order.
create or replace function app.settle_reward_hold(p_order uuid, p_commit boolean) returns void
language plpgsql security definer set search_path = public, app as $$
declare o orders; acct loyalty_accounts; held integer;
begin
  select * into o from orders where id = p_order;
  if o.customer_id is null or o.loyalty_points_held = 0 then return; end if;
  select * into acct from loyalty_accounts where brand_id = o.brand_id and customer_id = o.customer_id;
  -- only act if the hold is still outstanding
  if exists (select 1 from loyalty_ledger_entries where brand_id = o.brand_id and idempotency_key in ('commit:' || o.id, 'release:' || o.id)) then
    return;
  end if;
  held := o.loyalty_points_held;
  if p_commit then
    perform app.loyalty_post(o.brand_id, acct.id, o.id, 'REDEEM_COMMIT', -held, -held, 'Reward redeemed on order #' || o.order_number, null, 'commit:' || o.id);
  else
    perform app.loyalty_post(o.brand_id, acct.id, o.id, 'HOLD_RELEASE', 0, -held, 'Reward hold released for order #' || o.order_number, null, 'release:' || o.id);
  end if;
end $$;
