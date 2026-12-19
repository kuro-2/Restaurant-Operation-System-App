-- =============================================================================
-- Cart pricing with generic offers, points paid as dollars and every reward kind;
-- the restaurant's reward and offer editors; points estimate from the earning engine.
-- =============================================================================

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
  avail integer := 0; earn jsonb; max_pts_value integer;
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
    'first_order', p_customer is null or not exists (select 1 from orders where customer_id = p_customer and status not in ('CANCELLED', 'PENDING_PAYMENT')),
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
      if promo.max_redemptions_per_customer > 0 and p_customer is not null then
        select count(*) into used from promo_redemptions where brand_id = v_brand and promo_campaign_id = promo.id and customer_id = p_customer;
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
    if ao.max_redemptions_per_customer > 0 and p_customer is not null
       and (select count(*) from promo_redemptions where promo_campaign_id = ao.id and customer_id = p_customer) >= ao.max_redemptions_per_customer then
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

-- =============================================================================
-- Rewards studio (restaurant app)
-- =============================================================================
create or replace function public.op_loyalty_settings(p_brand_id uuid) returns jsonb
language plpgsql stable security definer set search_path = public, app as $$
declare op operator_users; lp loyalty_programs;
begin
  op := app.require_operator(p_brand_id, null, 'STORE_MANAGER');
  select * into lp from loyalty_programs where brand_id = p_brand_id and is_active;
  if not found then return null; end if;
  return to_jsonb(lp) || jsonb_build_object(
    'can_edit', app.role_rank(op.role) >= app.role_rank('BRAND_HQ_ADMIN'),
    'rewards', (select coalesce(jsonb_agg(to_jsonb(r) || jsonb_build_object('item_name', ci.name,
                  'redeemed_30d', (select count(*) from loyalty_ledger_entries le join orders o on o.id = le.order_id
                                     join order_items oi on oi.order_id = o.id and oi.is_reward
                                    where le.entry_type = 'REDEEM_COMMIT' and le.created_at > now() - interval '30 days'
                                      and oi.catalog_item_id = r.reward_item_id and le.brand_id = p_brand_id))
                  order by r.is_active desc, r.sort_order, r.points_cost), '[]'::jsonb)
                  from loyalty_rewards r left join catalog_items ci on ci.id = r.reward_item_id where r.program_id = lp.id),
    'stats', (select jsonb_build_object('members', count(*), 'points_outstanding', coalesce(sum(points_balance - points_held), 0),
                'liability_cents', case when lp.redeem_points_per_dollar > 0
                                        then floor(coalesce(sum(points_balance - points_held), 0) * 100.0 / lp.redeem_points_per_dollar) else 0 end,
                'by_tier', (select coalesce(jsonb_object_agg(t, n), '{}'::jsonb) from (select tier t, count(*) n from loyalty_accounts
                              where brand_id = p_brand_id group by tier) x))
              from loyalty_accounts where brand_id = p_brand_id),
    'menu', (select coalesce(jsonb_agg(jsonb_build_object('id', i.id, 'name', i.name, 'group_id', i.menu_group_id, 'price_cents', i.base_price_cents)
              order by i.name), '[]'::jsonb) from catalog_items i where i.brand_id = p_brand_id and i.is_active),
    'groups', (select coalesce(jsonb_agg(jsonb_build_object('id', g.id, 'name', g.name) order by g.sort_order), '[]'::jsonb)
               from menu_groups g where g.brand_id = p_brand_id and g.is_active));
end $$;

create or replace function public.op_save_loyalty(p_brand_id uuid, p jsonb) returns jsonb
language plpgsql volatile security definer set search_path = public, app as $$
declare op operator_users; lp loyalty_programs; t jsonb; keys text[] := '{}'; r jsonb;
begin
  op := app.require_operator(p_brand_id, null, 'BRAND_HQ_ADMIN');
  if p ? 'tiers' then
    if jsonb_typeof(p -> 'tiers') <> 'array' or jsonb_array_length(p -> 'tiers') not between 1 and 8 then
      raise exception 'Add 1 to 8 member levels.';
    end if;
    for t in select value from jsonb_array_elements(p -> 'tiers') loop
      if coalesce(t ->> 'key', '') !~ '^[A-Z0-9_]{2,20}$' then raise exception 'Level codes are 2–20 capital letters, e.g. GOLD.'; end if;
      if length(btrim(coalesce(t ->> 'name', ''))) not between 1 and 24 then raise exception 'Every level needs a name (up to 24 characters).'; end if;
      if coalesce(t ->> 'threshold', '') !~ '^\d{1,7}$' then raise exception 'Level thresholds are whole numbers of points.'; end if;
      if coalesce((t ->> 'multiplier')::numeric, 1) not between 1 and 10 then raise exception 'Level multipliers are 1x to 10x.'; end if;
      if (t ->> 'key') = any(keys) then raise exception 'Level % is listed twice.', t ->> 'key'; end if;
      keys := keys || (t ->> 'key');
    end loop;
    if not exists (select 1 from jsonb_array_elements(p -> 'tiers') x where (x ->> 'threshold')::int = 0) then
      raise exception 'One level must start at 0 points (the level every member joins at).';
    end if;
  end if;
  if p ? 'bonus_rules' then
    if jsonb_typeof(p -> 'bonus_rules') <> 'array' or jsonb_array_length(p -> 'bonus_rules') > 50 then raise exception 'Up to 50 bonus rules.'; end if;
    for r in select value from jsonb_array_elements(p -> 'bonus_rules') loop
      if length(btrim(coalesce(r ->> 'name', ''))) < 2 then raise exception 'Every bonus rule needs a name.'; end if;
      if coalesce((r ->> 'multiplier')::numeric, 1) not between 1 and 10 then raise exception 'Bonus multipliers are 1x to 10x.'; end if;
      if coalesce((r ->> 'bonus_points')::int, 0) not between 0 and 100000 then raise exception 'Bonus points are 0 to 100,000.'; end if;
    end loop;
  end if;
  update loyalty_programs set
    name = coalesce(nullif(btrim(p ->> 'name'), ''), name),
    points_label = coalesce(nullif(btrim(p ->> 'points_label'), ''), points_label),
    earn_points_per_dollar = coalesce((p ->> 'earn_points_per_dollar')::numeric, earn_points_per_dollar),
    earn_basis = coalesce(p ->> 'earn_basis', earn_basis),
    signup_bonus_points = coalesce((p ->> 'signup_bonus_points')::int, signup_bonus_points),
    referral_bonus_points = coalesce((p ->> 'referral_bonus_points')::int, referral_bonus_points),
    birthday_bonus_points = coalesce((p ->> 'birthday_bonus_points')::int, birthday_bonus_points),
    redeem_points_per_dollar = coalesce((p ->> 'redeem_points_per_dollar')::int, redeem_points_per_dollar),
    min_redeem_points = coalesce((p ->> 'min_redeem_points')::int, min_redeem_points),
    max_redeem_percent = coalesce((p ->> 'max_redeem_percent')::int, max_redeem_percent),
    max_points_per_order = coalesce((p ->> 'max_points_per_order')::int, max_points_per_order),
    expiry_policy = coalesce(p ->> 'expiry_policy', expiry_policy),
    expiry_days = coalesce((p ->> 'expiry_days')::int, expiry_days),
    tier_window_days = coalesce((p ->> 'tier_window_days')::int, tier_window_days),
    earn_on_guest_orders = coalesce((p ->> 'earn_on_guest_orders')::boolean, earn_on_guest_orders),
    hold_ttl_seconds = coalesce((p ->> 'hold_ttl_seconds')::int, hold_ttl_seconds),
    tiers_jsonb = coalesce(p -> 'tiers', tiers_jsonb),
    bonus_rules_jsonb = coalesce(p -> 'bonus_rules', bonus_rules_jsonb),
    updated_at = now()
   where brand_id = p_brand_id and is_active returning * into lp;
  if not found then raise exception 'There is no active rewards program.'; end if;
  -- levels may have been renamed or removed: re-place every member by their points
  if p ? 'tiers' or p ? 'tier_window_days' then
    update loyalty_accounts la set tier = app.tier_for(lp, app.tier_points(la, lp)) where la.program_id = lp.id;
  end if;
  perform app.audit(p_brand_id, 'LOYALTY_ADJUST', 'OPERATOR', op.id, 'loyalty_programs', lp.id, 'INTERNAL', p);
  return public.op_loyalty_settings(p_brand_id);
exception when check_violation then
  raise exception 'One of the values is out of range: % ', sqlerrm;
end $$;

create or replace function public.op_save_reward(p_brand_id uuid, p jsonb) returns jsonb
language plpgsql volatile security definer set search_path = public, app as $$
declare op operator_users; lp loyalty_programs; rw loyalty_rewards; v_id uuid := nullif(p ->> 'id', '')::uuid;
  v_type text := upper(coalesce(p ->> 'reward_type', 'FREE_ITEM')); v_item uuid := nullif(p ->> 'item_id', '')::uuid;
begin
  op := app.require_operator(p_brand_id, null, 'BRAND_HQ_ADMIN');
  select * into lp from loyalty_programs where brand_id = p_brand_id and is_active;
  if not found then raise exception 'There is no active rewards program.'; end if;
  if length(btrim(coalesce(p ->> 'name', ''))) not between 2 and 60 then raise exception 'Reward names are 2–60 characters.'; end if;
  if coalesce((p ->> 'points_cost')::int, 0) not between 1 and 1000000 then raise exception 'Points needed must be 1 to 1,000,000.'; end if;
  if v_type = 'FREE_ITEM' and not exists (select 1 from catalog_items where brand_id = p_brand_id and id = v_item) then
    raise exception 'Pick the menu item the guest gets.';
  end if;
  if coalesce(p ->> 'required_tier', 'MEMBER') <> '' and not exists (select 1 from jsonb_array_elements(lp.tiers_jsonb) t where t ->> 'key' = coalesce(p ->> 'required_tier', app.tier_for(lp, 0))) then
    raise exception 'Unknown member level %.', p ->> 'required_tier';
  end if;
  if v_id is null then
    insert into loyalty_rewards (brand_id, program_id, name, reward_item_id, points_cost, required_tier, sort_order, reward_type,
      amount_off_cents, percent_off, description, image_url, store_ids, is_active)
    values (p_brand_id, lp.id, btrim(p ->> 'name'), case when v_type = 'FREE_ITEM' then v_item end, (p ->> 'points_cost')::int,
      coalesce(nullif(p ->> 'required_tier', ''), app.tier_for(lp, 0)),
      coalesce((p ->> 'sort_order')::int, (select coalesce(max(sort_order), 0) + 1 from loyalty_rewards where program_id = lp.id)),
      v_type, (p ->> 'amount_off_cents')::int, (p ->> 'percent_off')::int, coalesce(p ->> 'description', ''), nullif(p ->> 'image_url', ''),
      case when jsonb_typeof(p -> 'store_ids') = 'array' then array(select jsonb_array_elements_text(p -> 'store_ids'))::uuid[] end,
      coalesce((p ->> 'is_active')::boolean, true))
    returning * into rw;
  else
    update loyalty_rewards set name = btrim(p ->> 'name'), reward_item_id = case when v_type = 'FREE_ITEM' then v_item end,
      points_cost = (p ->> 'points_cost')::int, required_tier = coalesce(nullif(p ->> 'required_tier', ''), required_tier),
      sort_order = coalesce((p ->> 'sort_order')::int, sort_order), reward_type = v_type,
      amount_off_cents = (p ->> 'amount_off_cents')::int, percent_off = (p ->> 'percent_off')::int,
      description = coalesce(p ->> 'description', description), image_url = nullif(p ->> 'image_url', ''),
      store_ids = case when jsonb_typeof(p -> 'store_ids') = 'array' then array(select jsonb_array_elements_text(p -> 'store_ids'))::uuid[] end,
      is_active = coalesce((p ->> 'is_active')::boolean, is_active)
     where brand_id = p_brand_id and id = v_id returning * into rw;
    if not found then raise exception 'Reward not found.'; end if;
  end if;
  perform app.audit(p_brand_id, 'LOYALTY_ADJUST', 'OPERATOR', op.id, 'loyalty_rewards', rw.id, 'INTERNAL', p);
  return to_jsonb(rw);
exception when check_violation then
  raise exception 'Check the reward: dollars off needs an amount, percent off needs 1–100%%, a free item needs an item.';
end $$;

-- Guests: redeem an EXPERIENCE reward for an in-store voucher code.
create or replace function public.redeem_reward_voucher(p_brand_id uuid, p_reward_id uuid) returns jsonb
language plpgsql volatile security definer set search_path = public, app as $$
declare v_customer uuid := app.current_customer_id(p_brand_id); rw loyalty_rewards; acct loyalty_accounts; v loyalty_vouchers; code text;
begin
  if v_customer is null then raise exception 'Sign in to redeem rewards.'; end if;
  select * into rw from loyalty_rewards where brand_id = p_brand_id and id = p_reward_id and is_active;
  if not found then raise exception 'That reward is not available.'; end if;
  acct := app.ensure_loyalty_account(p_brand_id, v_customer);
  if app.tier_rank(p_brand_id, acct.tier) < app.tier_rank(p_brand_id, rw.required_tier) then raise exception 'That reward is for a higher member level.'; end if;
  if acct.points_balance - acct.points_held < rw.points_cost then raise exception 'You need % more points.', rw.points_cost - (acct.points_balance - acct.points_held); end if;
  code := upper(substr(md5(gen_random_uuid()::text), 1, 4) || '-' || substr(md5(gen_random_uuid()::text), 1, 4));
  insert into loyalty_vouchers (brand_id, customer_id, reward_id, code, points_cost) values (p_brand_id, v_customer, rw.id, code, rw.points_cost)
  returning * into v;
  perform app.loyalty_post(p_brand_id, acct.id, null, 'VOUCHER_ISSUE', -rw.points_cost, 0, rw.name || ' voucher ' || code, null, 'voucher:' || v.id);
  return jsonb_build_object('code', v.code, 'reward', rw.name, 'points_cost', rw.points_cost, 'issued_at', v.issued_at);
end $$;

create or replace function public.my_vouchers(p_brand_id uuid) returns jsonb
language sql stable security definer set search_path = public, app as $$
  select coalesce(jsonb_agg(jsonb_build_object('code', v.code, 'reward', r.name, 'status', v.status, 'issued_at', v.issued_at, 'used_at', v.used_at,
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
  update loyalty_vouchers set status = 'USED', used_at = now(), used_by_operator_id = op.id where id = v.id returning * into v;
  select * into c from customers where id = v.customer_id; select * into r from loyalty_rewards where id = v.reward_id;
  return jsonb_build_object('code', v.code, 'reward', r.name, 'guest', trim(coalesce(c.first_name, '') || ' ' || coalesce(c.last_name, '')), 'used_at', v.used_at);
end $$;

-- =============================================================================
-- Offers studio (restaurant app): every field of an offer
-- =============================================================================
create or replace function public.op_offers(p_brand_id uuid) returns jsonb
language plpgsql stable security definer set search_path = public, app as $$
declare op operator_users;
begin
  op := app.require_operator(p_brand_id, null, 'STORE_MANAGER');
  return jsonb_build_object(
    'can_approve', app.role_rank(op.role) >= app.role_rank('BRAND_HQ_ADMIN'),
    'offers', (select coalesce(jsonb_agg(to_jsonb(c) || jsonb_build_object(
        'redemptions', (select count(*) from promo_redemptions pr where pr.promo_campaign_id = c.id),
        'discount_given_cents', (select coalesce(sum(discount_cents), 0) from promo_redemptions pr where pr.promo_campaign_id = c.id),
        'store_name', (select name from stores where id = c.store_id),
        'live', c.is_active and c.hq_approved and c.starts_at <= now() and (c.ends_at is null or c.ends_at > now()))
      order by c.is_active desc, c.sort_order, c.created_at desc), '[]'::jsonb)
      from promotional_campaigns c where c.brand_id = p_brand_id and (op.store_id is null or c.store_id is null or c.store_id = op.store_id)));
end $$;

create or replace function public.op_save_offer(p_brand_id uuid, p jsonb) returns jsonb
language plpgsql volatile security definer set search_path = public, app as $$
declare op operator_users; pc promotional_campaigns; v_id uuid := nullif(p ->> 'id', '')::uuid; v_kind text := upper(coalesce(p ->> 'kind', 'PERCENT_OFF'));
  v_title text := btrim(coalesce(p ->> 'title', '')); hq boolean; v_store uuid := nullif(p ->> 'store_id', '')::uuid;
  v_code text := upper(nullif(btrim(coalesce(p ->> 'code', '')), ''));
begin
  op := app.require_operator(p_brand_id, v_store, 'STORE_MANAGER');
  hq := app.role_rank(op.role) >= app.role_rank('BRAND_HQ_ADMIN');
  if not hq then v_store := coalesce(op.store_id, v_store); end if;
  if length(v_title) not between 2 and 60 then raise exception 'Give the offer a title (2–60 characters).'; end if;
  if v_title ~* '(guaranteed|best in|cheapest|#1|lowest price)' then
    raise exception 'Offer copy cannot include unverifiable claims (e.g. "guaranteed", "cheapest").';
  end if;
  if v_code is not null and v_code !~ '^[A-Z0-9_-]{3,24}$' then raise exception 'Codes are 3–24 letters or numbers.'; end if;
  if v_code is not null and exists (select 1 from promotional_campaigns where brand_id = p_brand_id and upper(code) = v_code and id is distinct from v_id and is_active) then
    raise exception 'Another live offer already uses the code %.', v_code;
  end if;
  if v_kind = 'PERCENT_OFF' and coalesce((p ->> 'percent_off_bps')::int, 0) not between 1 and 10000 then raise exception 'Percent off must be 0.01–100%%.'; end if;
  if v_kind = 'AMOUNT_OFF' and coalesce((p ->> 'amount_off_cents')::int, 0) <= 0 then raise exception 'Enter the dollars off.'; end if;
  if v_kind = 'THRESHOLD_FREE_ITEM' and nullif(p ->> 'free_item_id', '') is null then raise exception 'Pick the free item.'; end if;
  if v_kind = 'POINTS_MULTIPLIER' and coalesce((p ->> 'points_multiplier')::numeric, 0) <= 1 then raise exception 'The multiplier must be more than 1x.'; end if;
  if v_kind = 'BONUS_POINTS' and coalesce((p ->> 'bonus_points')::int, 0) <= 0 then raise exception 'Enter the bonus points.'; end if;
  if v_id is null then
    insert into promotional_campaigns (brand_id, store_id, code, title, subtitle, kind, created_by_operator_id, hq_approved, approved_by_operator_id)
    values (p_brand_id, v_store, v_code, v_title, '', v_kind, op.id, hq, case when hq then op.id end) returning * into pc;
    v_id := pc.id;
  elsif not exists (select 1 from promotional_campaigns where brand_id = p_brand_id and id = v_id and (hq or store_id = op.store_id)) then
    raise exception 'Offer not found.';
  end if;
  update promotional_campaigns set
    store_id = v_store, code = v_code, title = v_title, subtitle = coalesce(p ->> 'subtitle', ''), description = coalesce(p ->> 'description', ''),
    kind = v_kind, percent_off_bps = (p ->> 'percent_off_bps')::int, amount_off_cents = (p ->> 'amount_off_cents')::int,
    max_discount_cents = (p ->> 'max_discount_cents')::int, min_subtotal_cents = coalesce((p ->> 'min_subtotal_cents')::int, 0),
    free_item_id = nullif(p ->> 'free_item_id', '')::uuid, bundle_item_id = nullif(p ->> 'bundle_item_id', '')::uuid,
    art_key = coalesce(nullif(p ->> 'art_key', ''), art_key), theme_variant = coalesce(nullif(p ->> 'theme_variant', ''), theme_variant),
    conditions_jsonb = coalesce(p -> 'conditions', '{}'::jsonb), auto_apply = coalesce((p ->> 'auto_apply')::boolean, v_code is null),
    stackable = coalesce((p ->> 'stackable')::boolean, false), image_url = nullif(p ->> 'image_url', ''), terms = coalesce(p ->> 'terms', ''),
    badge = nullif(p ->> 'badge', ''), cta_label = nullif(p ->> 'cta_label', ''), cta_route = nullif(p ->> 'cta_route', ''),
    buy_qty = coalesce((p ->> 'buy_qty')::int, 1), get_qty = coalesce((p ->> 'get_qty')::int, 1),
    points_multiplier = (p ->> 'points_multiplier')::numeric, bonus_points = (p ->> 'bonus_points')::int,
    show_in_app = coalesce((p ->> 'show_in_app')::boolean, true),
    is_active = coalesce((p ->> 'is_active')::boolean, true),
    starts_at = coalesce(nullif(p ->> 'starts_at', '')::timestamptz, starts_at),
    ends_at = nullif(p ->> 'ends_at', '')::timestamptz,
    max_redemptions_per_customer = coalesce((p ->> 'max_redemptions_per_customer')::int, 0),
    sort_order = coalesce((p ->> 'sort_order')::int, sort_order),
    hq_approved = hq,
    updated_at = now()
   where id = v_id returning * into pc;
  perform app.audit(p_brand_id, 'PROMO_APPROVAL', 'OPERATOR', op.id, 'promotional_campaigns', pc.id, 'INTERNAL',
    jsonb_build_object('saved', true, 'needs_approval', not hq));
  return to_jsonb(pc);
exception when check_violation then
  raise exception 'Check the offer values (percent, amounts, buy / get counts, multiplier).';
end $$;

grant execute on function public.op_loyalty_settings(uuid), public.op_save_loyalty(uuid, jsonb), public.op_save_reward(uuid, jsonb),
  public.op_use_voucher(uuid, text), public.op_offers(uuid), public.op_save_offer(uuid, jsonb) to authenticated;
grant execute on function public.redeem_reward_voucher(uuid, uuid), public.my_vouchers(uuid) to authenticated;

CREATE OR REPLACE FUNCTION public.customer_boot(p_brand_id uuid, p_store_id uuid DEFAULT NULL::uuid, p_theme_etag text DEFAULT NULL::text)
 RETURNS jsonb
 LANGUAGE plpgsql
 STABLE SECURITY DEFINER
 SET search_path TO 'public', 'app'
AS $function$
declare v_store uuid; v_customer uuid; v_tier text; theme brand_themes; result jsonb;
begin
  if not exists (select 1 from brands where id = p_brand_id and status <> 'SUSPENDED') then
    raise exception 'BRAND_NOT_FOUND';
  end if;
  v_customer := app.current_customer_id(p_brand_id);
  if v_customer is not null then
    select tier into v_tier from loyalty_accounts where brand_id = p_brand_id and customer_id = v_customer;
    null;
  end if;
  v_store := coalesce(p_store_id,
    (select preferred_store_id from customers where id = v_customer),
    (select id from stores where brand_id = p_brand_id and not is_training_mode order by created_at limit 1));
  select * into theme from brand_themes where brand_id = p_brand_id and status = 'PUBLISHED';

  result := jsonb_build_object(
    'brand', (select jsonb_build_object('id', id, 'slug', slug, 'name', name, 'support_email', support_email) from brands where id = p_brand_id),
    'theme', case when theme.id is null then null
                  when p_theme_etag is not null and p_theme_etag = theme.etag then jsonb_build_object('etag', theme.etag, 'not_modified', true)
                  else jsonb_build_object('etag', theme.etag, 'version', theme.version, 'display_name', theme.display_name,
                        'tokens', theme.dtcg_tokens_jsonb, 'font_display', theme.font_family_display, 'font_body', theme.font_family_body,
                        'corner_style', theme.corner_style, 'show_mascot', theme.show_mascot, 'logo_url', theme.logo_url) end,
    'store_id', v_store,
    'stores', (select coalesce(jsonb_agg(jsonb_build_object(
        'id', s.id, 'name', s.name, 'address', s.address_line || ', ' || s.city || ', ' || s.state_code,
        'phone', s.phone, 'timezone', s.timezone, 'modes', s.fulfillment_modes, 'tax_rate_bps', s.tax_rate_bps,
        'max_future_schedule_days', s.max_future_schedule_days,
        'lat', extensions.st_y(s.location::extensions.geometry), 'lng', extensions.st_x(s.location::extensions.geometry),
        'state', app.store_state(s.id)) order by s.created_at), '[]'::jsonb)
      from stores s where s.brand_id = p_brand_id and not s.is_training_mode),
    'groups', (select coalesce(jsonb_agg(jsonb_build_object('id', g.id, 'name', g.name, 'sort', g.sort_order) order by g.sort_order), '[]'::jsonb)
      from menu_groups g join menus m on m.id = g.menu_id where g.brand_id = p_brand_id and m.is_active and g.is_active
        and exists (select 1 from catalog_items gi where gi.menu_group_id = g.id and gi.is_active and app.item_at_store(gi.store_ids, v_store))),
    'items', (select coalesce(jsonb_agg(jsonb_build_object(
        'id', i.id, 'group_id', i.menu_group_id, 'name', i.name, 'description', i.description,
        'price_cents', coalesce(ov.price_override_cents, i.base_price_cents), 'calories', i.calories,
        'art_key', i.art_key, 'image_url', i.image_url, 'diet', i.dietary_tags, 'spice', i.spice_level,
        'allergens', i.allergens, 'tag', i.promo_tag, 'is_combo', i.is_combo,
        'stock_status', coalesce(ov.stock_status, 'IN_STOCK'), 'quantity', ov.quantity,
        'is_secret', coalesce(ov.is_secret_menu, false),
        'modifier_group_ids', (select coalesce(jsonb_agg(l.modifier_group_id order by l.sort_order), '[]'::jsonb)
                                 from catalog_item_modifier_groups l where l.catalog_item_id = i.id)
      ) order by i.sort_order, i.name), '[]'::jsonb)
      from catalog_items i
      left join catalog_item_overlays ov on ov.catalog_item_id = i.id and ov.store_id = v_store
     where i.brand_id = p_brand_id and i.is_active and coalesce(ov.is_visible, true) and app.item_at_store(i.store_ids, v_store)
       and (not coalesce(ov.is_secret_menu, false) or app.is_secret_tier(p_brand_id, v_tier))),
    'modifier_groups', (select coalesce(jsonb_agg(jsonb_build_object(
        'id', g.id, 'name', g.name, 'min', g.min_selections, 'max', g.max_selections,
        'pricing_strategy', g.pricing_strategy, 'sequence_prices', g.sequence_prices_cents,
        'allows_premodifiers', g.allows_premodifiers,
        'options', (select coalesce(jsonb_agg(jsonb_build_object('id', o.id, 'name', o.name, 'price_cents', o.price_cents,
                      'size_prices', o.size_prices_jsonb, 'nested_group_id', o.nested_modifier_group_id, 'is_default', o.is_default)
                      order by o.sort_order), '[]'::jsonb) from modifier_options o where o.modifier_group_id = g.id)
      ) order by g.sort_order), '[]'::jsonb) from modifier_groups g where g.brand_id = p_brand_id),
    'premodifiers', (select coalesce(jsonb_agg(jsonb_build_object('id', p.id, 'name', p.name,
        'multiplier_bps', p.price_multiplier_bps, 'fixed_price_cents', p.fixed_price_cents) order by p.sort_order), '[]'::jsonb)
      from catalog_premodifiers p where p.brand_id = p_brand_id),
    'offers', (select coalesce(jsonb_agg(jsonb_build_object('id', c.id, 'title', c.title, 'subtitle', c.subtitle,
        'description', c.description, 'kind', c.kind, 'code', c.code, 'art_key', c.art_key, 'variant', c.theme_variant,
        'item_id', coalesce(c.bundle_item_id, c.free_item_id), 'image_url', c.image_url, 'terms', c.terms, 'badge', c.badge,
        'cta_label', c.cta_label, 'cta_route', c.cta_route, 'conditions', c.conditions_jsonb, 'auto_apply', c.auto_apply,
        'percent_off_bps', c.percent_off_bps, 'amount_off_cents', c.amount_off_cents, 'buy_qty', c.buy_qty, 'get_qty', c.get_qty,
        'points_multiplier', c.points_multiplier, 'bonus_points', c.bonus_points, 'ends_at', c.ends_at, 'source', c.source,
        'price_cents', (select base_price_cents from catalog_items where id = c.bundle_item_id),
        'min_subtotal_cents', c.min_subtotal_cents) order by c.sort_order), '[]'::jsonb)
      from promotional_campaigns c
      where c.brand_id = p_brand_id and c.is_active and c.hq_approved and c.show_in_app
        and c.starts_at <= now() and (c.ends_at is null or c.ends_at > now())
        and (c.store_id is null or c.store_id = v_store)),
    'loyalty', (select jsonb_build_object('program_id', lp.id, 'name', lp.name, 'points_label', lp.points_label,
        'earn_points_per_dollar', lp.earn_points_per_dollar, 'earn_basis', lp.earn_basis,
        'signup_bonus_points', lp.signup_bonus_points, 'referral_bonus_points', lp.referral_bonus_points,
        'birthday_bonus_points', lp.birthday_bonus_points, 'expiry_policy', lp.expiry_policy, 'expiry_days', lp.expiry_days,
        'redeem_points_per_dollar', lp.redeem_points_per_dollar, 'min_redeem_points', lp.min_redeem_points,
        'max_redeem_percent', lp.max_redeem_percent, 'max_points_per_order', lp.max_points_per_order,
        'tiers', lp.tiers_jsonb, 'tier_window_days', lp.tier_window_days,
        'bonus_rules', (select coalesce(jsonb_agg(b), '[]'::jsonb) from jsonb_array_elements(lp.bonus_rules_jsonb) b where coalesce((b ->> 'active')::boolean, true)),
        'rewards', (select coalesce(jsonb_agg(jsonb_build_object('id', r.id, 'name', r.name, 'points_cost', r.points_cost,
                      'reward_type', r.reward_type, 'amount_off_cents', r.amount_off_cents, 'percent_off', r.percent_off,
                      'description', r.description, 'image_url', coalesce(r.image_url, ci.image_url),
                      'item_id', r.reward_item_id, 'item_name', ci.name, 'art_key', ci.art_key, 'required_tier', r.required_tier) order by r.sort_order, r.points_cost), '[]'::jsonb)
                    from loyalty_rewards r left join catalog_items ci on ci.id = r.reward_item_id
                    where r.program_id = lp.id and r.is_active and (r.reward_item_id is null or ci.is_active)
                      and (r.store_ids is null or cardinality(r.store_ids) = 0 or v_store = any(r.store_ids))))
      from loyalty_programs lp where lp.brand_id = p_brand_id and lp.is_active),
    'flags', (select coalesce(jsonb_object_agg(f.flag_key, f.is_enabled), '{}'::jsonb) from feature_flags f where f.brand_id = p_brand_id),
    'me', case when v_customer is null then null else public.my_profile(p_brand_id) end,
    'server_time', now());
  return result;
end $function$

;

-- points on completion come from the earning engine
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
  elsif p_to_status = 'CANCELLED' then
    perform app.settle_reward_hold(o.id, false);
  end if;
  return public.get_order(o.id, null);
end $function$

;

-- in-store accrual from Toast uses the program's own rate
CREATE OR REPLACE FUNCTION public.toast_loyalty_request(p_brand_id uuid, p_request jsonb)
 RETURNS jsonb
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO 'public', 'app'
AS $function$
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
    v_points := floor(coalesce((p_request ->> 'checkAmountCents')::int, 0) / 100.0 * coalesce((select earn_points_per_dollar from loyalty_programs where brand_id = p_brand_id and is_active), 1))::int;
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
end $function$

;

-- =============================================================================
-- Guest profile: birthday, anniversary, dietary notes, marketing choices; member level
-- progress and vouchers. (These fields also flow to Guest 360.)
-- =============================================================================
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

create or replace function public.update_my_profile(p_brand_id uuid, p_patch jsonb) returns jsonb
language plpgsql volatile security definer set search_path = public, app as $$
declare v_customer uuid := app.current_customer_id(p_brand_id);
begin
  if v_customer is null then raise exception 'Sign in first.'; end if;
  if nullif(p_patch ->> 'birthday', '') is not null and (p_patch ->> 'birthday')::date > current_date then raise exception 'Birthday cannot be in the future.'; end if;
  update customers set
    first_name = coalesce(p_patch ->> 'first_name', first_name),
    last_name = coalesce(p_patch ->> 'last_name', last_name),
    phone_10d = coalesce(app.phone_10d(p_patch ->> 'phone'), phone_10d),
    allergen_profile = coalesce((select array_agg(x) from jsonb_array_elements_text(p_patch -> 'allergens') x), case when p_patch ? 'allergens' then '{}'::text[] else allergen_profile end),
    preferred_store_id = coalesce((p_patch ->> 'preferred_store_id')::uuid, preferred_store_id),
    -- the birthday can be set once by the guest (so the bonus cannot be farmed); staff can change it
    birthday = case when birthday is null and p_patch ? 'birthday' then nullif(p_patch ->> 'birthday', '')::date else birthday end,
    anniversary = case when p_patch ? 'anniversary' then nullif(p_patch ->> 'anniversary', '')::date else anniversary end,
    dietary_notes = case when p_patch ? 'dietary_notes' then left(nullif(btrim(p_patch ->> 'dietary_notes'), ''), 500) else dietary_notes end,
    marketing_email = coalesce((p_patch ->> 'marketing_email')::boolean, marketing_email),
    marketing_sms = coalesce((p_patch ->> 'marketing_sms')::boolean, marketing_sms),
    updated_at = now()
   where id = v_customer;
  return public.my_profile(p_brand_id);
end $$;
