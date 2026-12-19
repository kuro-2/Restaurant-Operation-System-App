-- =============================================================================
-- Rewards that the restaurant configures end to end, and generic offers.
--
-- Rewards (loyalty_programs + loyalty_rewards):
--   earn rate in points per $1 (default 1 point = $1 spent), what it is earned on,
--   member levels (names, thresholds, earn multipliers, perks, colours, rolling window),
--   bonus rules (days, hours, order types, items, categories, dates), birthday / sign-up /
--   referral bonuses, a cap per order, expiry after inactivity, points paid as dollars
--   (rate, minimum, max share of the bill), and rewards of four kinds:
--   FREE_ITEM, DOLLARS_OFF, PERCENT_OFF, EXPERIENCE (an in-store voucher).
--
-- Offers (promotional_campaigns): every offer can carry conditions — days, hours,
--   order types, member levels, first order only, members only, minimum items, stores,
--   and the items / categories it applies to — plus artwork, terms and a button.
--   Kinds: PERCENT_OFF, AMOUNT_OFF, FREE_DELIVERY, BOGO, THRESHOLD_FREE_ITEM,
--   BUNDLE_OFFER, POINTS_MULTIPLIER, BONUS_POINTS. Offers with no code can apply
--   themselves (auto_apply). Offers read from Toast carry source = 'TOAST'.
-- =============================================================================

-- audit domains used by the new settings screens
alter table privacy_erasure_and_audit_logs drop constraint if exists privacy_erasure_and_audit_logs_event_domain_check;
alter table privacy_erasure_and_audit_logs add constraint privacy_erasure_and_audit_logs_event_domain_check check (event_domain in (
  'GDPR_CCPA_ERASURE', 'OPERATOR_STOCK_86', 'OPERATOR_REFUND', 'PROMO_APPROVAL', 'LOYALTY_ADJUST', 'THEME_PUBLISH', 'FRAUD_BLOCK',
  'POS_FALLBACK_RETRY', 'MENU_CHANGE', 'TEAM_CHANGE', 'APP_CONFIG_SAVED', 'INTEGRATION_CHANGE', 'RESERVATION_CHANGE', 'PAYMENT_EVENT'));

-- ---------------------------------------------------------------------------
-- loyalty program settings
-- ---------------------------------------------------------------------------
alter table loyalty_programs drop constraint if exists loyalty_programs_earn_points_per_dollar_check;
alter table loyalty_programs drop constraint if exists loyalty_programs_expiry_policy_check;
alter table loyalty_programs alter column earn_points_per_dollar type numeric(7,2) using earn_points_per_dollar::numeric;
alter table loyalty_programs alter column earn_points_per_dollar set default 1;
alter table loyalty_programs add constraint loyalty_programs_earn_points_per_dollar_check check (earn_points_per_dollar between 0 and 100);
alter table loyalty_programs
  add column if not exists points_label text not null default 'points',
  add column if not exists earn_basis text not null default 'NET_SUBTOTAL',
  add column if not exists redeem_points_per_dollar integer not null default 20,
  add column if not exists min_redeem_points integer not null default 100,
  add column if not exists max_redeem_percent integer not null default 50,
  add column if not exists birthday_bonus_points integer not null default 0,
  add column if not exists max_points_per_order integer not null default 0,
  add column if not exists expiry_days integer not null default 365,
  add column if not exists tier_window_days integer not null default 0,
  add column if not exists earn_on_guest_orders boolean not null default true,
  add column if not exists tiers_jsonb jsonb not null default '[
     {"key":"MEMBER","name":"Member","threshold":0,"multiplier":1,"color":"#C9C9C6","perks":["Earn on every visit"]},
     {"key":"GOLD","name":"Gold","threshold":1500,"multiplier":1.25,"color":"#E8B007","perks":["1.25x points","Secret menu"]},
     {"key":"VIP","name":"VIP","threshold":5000,"multiplier":1.5,"color":"#F70206","perks":["1.5x points","Priority tables"]}]'::jsonb,
  add column if not exists bonus_rules_jsonb jsonb not null default '[]'::jsonb,
  add column if not exists updated_at timestamptz not null default now();
alter table loyalty_programs drop constraint if exists loyalty_programs_settings_check;
alter table loyalty_programs add constraint loyalty_programs_settings_check check (
  earn_basis in ('NET_SUBTOTAL', 'SUBTOTAL', 'TOTAL')
  and expiry_policy in ('NEVER', 'ROLLING_365_INACTIVITY', 'INACTIVITY')
  and redeem_points_per_dollar between 0 and 100000 and min_redeem_points >= 0
  and max_redeem_percent between 0 and 100 and birthday_bonus_points between 0 and 100000
  and max_points_per_order >= 0 and expiry_days between 1 and 3650 and tier_window_days between 0 and 3650
  and jsonb_typeof(tiers_jsonb) = 'array' and jsonb_array_length(tiers_jsonb) between 1 and 8
  and jsonb_typeof(bonus_rules_jsonb) = 'array');

-- member levels are named by the restaurant now
alter table loyalty_accounts drop constraint if exists loyalty_accounts_tier_check;
alter table loyalty_accounts add column if not exists last_activity_at timestamptz not null default now();
alter table loyalty_accounts add column if not exists birthday_bonus_year integer;

alter table loyalty_ledger_entries drop constraint if exists loyalty_ledger_entries_entry_type_check;
alter table loyalty_ledger_entries add constraint loyalty_ledger_entries_entry_type_check check (entry_type in (
  'SIGNUP_BONUS', 'EARN', 'HOLD_RESERVE', 'HOLD_RELEASE', 'REDEEM_COMMIT', 'REVERSE', 'OPERATOR_ADJUST', 'MAKE_GOOD_CREDIT',
  'SHADOW_CLAIM', 'REFERRAL_BONUS', 'LOYALTY_TRANSFER', 'GIFT_SENT', 'EXPIRE', 'BIRTHDAY_BONUS', 'BONUS', 'VOUCHER_ISSUE'));

-- rewards of several kinds
alter table loyalty_rewards alter column reward_item_id drop not null;
alter table loyalty_rewards
  add column if not exists reward_type text not null default 'FREE_ITEM',
  add column if not exists amount_off_cents integer,
  add column if not exists percent_off integer,
  add column if not exists description text not null default '',
  add column if not exists image_url text,
  add column if not exists store_ids uuid[];
alter table loyalty_rewards drop constraint if exists loyalty_rewards_kind_check;
alter table loyalty_rewards add constraint loyalty_rewards_kind_check check (
  reward_type in ('FREE_ITEM', 'DOLLARS_OFF', 'PERCENT_OFF', 'EXPERIENCE')
  and (reward_type <> 'FREE_ITEM' or reward_item_id is not null)
  and (reward_type <> 'DOLLARS_OFF' or coalesce(amount_off_cents, 0) > 0)
  and (reward_type <> 'PERCENT_OFF' or coalesce(percent_off, 0) between 1 and 100));

-- in-store vouchers for EXPERIENCE rewards (shown as a code, marked used by staff)
create table if not exists loyalty_vouchers (
  id uuid primary key default gen_random_uuid(),
  brand_id uuid not null references brands(id) on delete cascade,
  customer_id uuid not null references customers(id) on delete cascade,
  reward_id uuid not null references loyalty_rewards(id) on delete cascade,
  code text not null,
  points_cost integer not null,
  status text not null default 'ISSUED' check (status in ('ISSUED', 'USED', 'VOID')),
  issued_at timestamptz not null default now(),
  used_at timestamptz,
  used_by_operator_id uuid,
  unique (brand_id, code)
);
alter table loyalty_vouchers enable row level security;
drop policy if exists loyalty_vouchers_read on loyalty_vouchers;
create policy loyalty_vouchers_read on loyalty_vouchers for select
  using (customer_id = app.current_customer_id(brand_id) or app.is_operator(brand_id, null, 'SHIFT_LEAD'));

-- guest profile fields (birthday bonus, Guest 360)
alter table customers
  add column if not exists birthday date,
  add column if not exists anniversary date,
  add column if not exists dietary_notes text,
  add column if not exists guest_tags text[] not null default '{}',
  add column if not exists marketing_email boolean not null default false,
  add column if not exists marketing_sms boolean not null default false;

-- orders remember points paid as dollars
alter table orders add column if not exists points_redeemed integer not null default 0;
alter table orders add column if not exists points_discount_cents integer not null default 0;

-- ---------------------------------------------------------------------------
-- offers
-- ---------------------------------------------------------------------------
alter table promotional_campaigns drop constraint if exists promotional_campaigns_kind_check;
alter table promotional_campaigns add constraint promotional_campaigns_kind_check check (kind in (
  'PERCENT_OFF', 'AMOUNT_OFF', 'FREE_DELIVERY', 'BOGO', 'THRESHOLD_FREE_ITEM', 'BUNDLE_OFFER', 'POINTS_MULTIPLIER', 'BONUS_POINTS'));
alter table promotional_campaigns
  add column if not exists description text not null default '',
  add column if not exists conditions_jsonb jsonb not null default '{}'::jsonb,
  add column if not exists auto_apply boolean not null default false,
  add column if not exists stackable boolean not null default false,
  add column if not exists image_url text,
  add column if not exists terms text not null default '',
  add column if not exists badge text,
  add column if not exists cta_label text,
  add column if not exists cta_route text,
  add column if not exists buy_qty integer not null default 1,
  add column if not exists get_qty integer not null default 1,
  add column if not exists points_multiplier numeric(5,2),
  add column if not exists bonus_points integer,
  add column if not exists show_in_app boolean not null default true,
  add column if not exists source text not null default 'APP',
  add column if not exists external_ref text,
  add column if not exists updated_at timestamptz not null default now();
alter table promotional_campaigns drop constraint if exists promotional_campaigns_generic_check;
alter table promotional_campaigns add constraint promotional_campaigns_generic_check check (
  jsonb_typeof(conditions_jsonb) = 'object' and buy_qty between 1 and 20 and get_qty between 1 and 20
  and source in ('APP', 'TOAST') and coalesce(points_multiplier, 1) between 1 and 10 and coalesce(bonus_points, 0) between 0 and 100000);
create unique index if not exists promotional_campaigns_external_idx on promotional_campaigns (brand_id, source, external_ref) where external_ref is not null;

-- ---------------------------------------------------------------------------
-- helpers
-- ---------------------------------------------------------------------------

-- Member level for a points total, using the program's own levels (sorted by threshold).
create or replace function app.tier_for(p_prog loyalty_programs, p_points integer) returns text
language sql immutable as $$
  select coalesce((select t ->> 'key' from jsonb_array_elements(p_prog.tiers_jsonb) t
                    where coalesce((t ->> 'threshold')::int, 0) <= coalesce(p_points, 0)
                    order by (t ->> 'threshold')::int desc limit 1),
                  (select t ->> 'key' from jsonb_array_elements(p_prog.tiers_jsonb) t order by (t ->> 'threshold')::int limit 1),
                  'MEMBER');
$$;

-- 0 for the entry level, 1 for the next, and so on (secret menu = level 1 and up).
create or replace function app.tier_rank(p_brand uuid, p_tier text) returns integer
language sql stable security definer set search_path = public, app as $$
  select coalesce((select (x.ord - 1)::int from loyalty_programs lp,
      lateral jsonb_array_elements(lp.tiers_jsonb) with ordinality as x(t, ord)
     where lp.brand_id = p_brand and lp.is_active and x.t ->> 'key' = p_tier), 0);
$$;

create or replace function app.tier_info(p_prog loyalty_programs, p_tier text) returns jsonb
language sql immutable as $$
  select coalesce((select t from jsonb_array_elements(p_prog.tiers_jsonb) t where t ->> 'key' = p_tier limit 1),
                  jsonb_build_object('key', p_tier, 'name', initcap(p_tier), 'threshold', 0, 'multiplier', 1));
$$;

-- Points that count toward member level: lifetime, or the last N days.
create or replace function app.tier_points(p_acct loyalty_accounts, p_prog loyalty_programs) returns integer
language sql stable security definer set search_path = public, app as $$
  select case when coalesce(p_prog.tier_window_days, 0) = 0 then p_acct.lifetime_points
    else coalesce((select sum(points_delta)::int from loyalty_ledger_entries
                    where loyalty_account_id = p_acct.id and points_delta > 0
                      and entry_type in ('EARN', 'SIGNUP_BONUS', 'REFERRAL_BONUS', 'SHADOW_CLAIM', 'MAKE_GOOD_CREDIT', 'BIRTHDAY_BONUS', 'BONUS')
                      and created_at > now() - make_interval(days => p_prog.tier_window_days)), 0) end;
$$;

-- Does an offer / bonus rule's conditions hold for this cart?  Returns null when it does,
-- else a short reason a guest can read.
--   ctx: {mode, local_ts, tier, tier_rank, customer_id, is_member, first_order, item_count, store_id}
create or replace function app.conditions_fail(p_cond jsonb, p_ctx jsonb) returns text
language plpgsql immutable as $$
declare lt timestamp := (p_ctx ->> 'local_ts')::timestamp; dow int := extract(dow from (p_ctx ->> 'local_ts')::timestamp)::int;
  st time; et time; t time := ((p_ctx ->> 'local_ts')::timestamp)::time;
begin
  if p_cond is null or p_cond = '{}'::jsonb then return null; end if;
  if jsonb_typeof(p_cond -> 'days') = 'array' and jsonb_array_length(p_cond -> 'days') > 0
     and not (p_cond -> 'days') @> to_jsonb(dow) then
    return 'Not available today.';
  end if;
  if coalesce(p_cond ->> 'start_time', '') <> '' and coalesce(p_cond ->> 'end_time', '') <> '' then
    st := (p_cond ->> 'start_time')::time; et := (p_cond ->> 'end_time')::time;
    if (st <= et and not (t >= st and t < et)) or (st > et and not (t >= st or t < et)) then
      return 'Only ' || to_char(st, 'FMHH12:MI AM') || '–' || to_char(et, 'FMHH12:MI AM') || '.';
    end if;
  end if;
  if coalesce(p_cond ->> 'starts_on', '') <> '' and lt::date < (p_cond ->> 'starts_on')::date then return 'Starts ' || (p_cond ->> 'starts_on') || '.'; end if;
  if coalesce(p_cond ->> 'ends_on', '') <> '' and lt::date > (p_cond ->> 'ends_on')::date then return 'Ended.'; end if;
  if jsonb_typeof(p_cond -> 'modes') = 'array' and jsonb_array_length(p_cond -> 'modes') > 0
     and not (p_cond -> 'modes') @> to_jsonb(p_ctx ->> 'mode') then
    return 'Not for ' || lower(replace(p_ctx ->> 'mode', '_', ' ')) || ' orders.';
  end if;
  if jsonb_typeof(p_cond -> 'store_ids') = 'array' and jsonb_array_length(p_cond -> 'store_ids') > 0
     and not (p_cond -> 'store_ids') @> to_jsonb(p_ctx ->> 'store_id') then
    return 'Not at this location.';
  end if;
  if coalesce((p_cond ->> 'members_only')::boolean, false) and not coalesce((p_ctx ->> 'is_member')::boolean, false) then
    return 'Sign in to use this offer.';
  end if;
  if jsonb_typeof(p_cond -> 'tiers') = 'array' and jsonb_array_length(p_cond -> 'tiers') > 0
     and not (p_cond -> 'tiers') @> to_jsonb(coalesce(p_ctx ->> 'tier', '')) then
    return 'For ' || (select string_agg(initcap(x), ' / ') from jsonb_array_elements_text(p_cond -> 'tiers') x) || ' members.';
  end if;
  if coalesce((p_cond ->> 'first_order_only')::boolean, false) and not coalesce((p_ctx ->> 'first_order')::boolean, false) then
    return 'For your first order only.';
  end if;
  if coalesce((p_cond ->> 'min_items')::int, 0) > coalesce((p_ctx ->> 'item_count')::int, 0) then
    return 'Add ' || ((p_cond ->> 'min_items')::int - coalesce((p_ctx ->> 'item_count')::int, 0)) || ' more item(s).';
  end if;
  return null;
end $$;

-- Is a cart line one the offer / rule targets?  (no item or category list = every line)
create or replace function app.line_targeted(p_cond jsonb, p_item uuid, p_group uuid) returns boolean
language sql immutable as $$
  select (coalesce(jsonb_array_length(case when jsonb_typeof(p_cond -> 'item_ids') = 'array' then p_cond -> 'item_ids' end), 0) = 0
          and coalesce(jsonb_array_length(case when jsonb_typeof(p_cond -> 'group_ids') = 'array' then p_cond -> 'group_ids' end), 0) = 0)
      or coalesce((p_cond -> 'item_ids') @> to_jsonb(p_item::text), false)
      or coalesce((p_cond -> 'group_ids') @> to_jsonb(p_group::text), false);
$$;

-- Discount an offer gives on these lines (lines carry catalog_item_id, line_total_cents, unit+mods, quantity, group_id).
create or replace function app.offer_discount(p promotional_campaigns, p_lines jsonb, p_subtotal integer, p_delivery integer) returns integer
language plpgsql stable security definer set search_path = public, app as $$
declare base integer := 0; d integer := 0; units integer[] := '{}'; l jsonb; i integer; n integer; free_n integer;
  pct numeric := coalesce(p.percent_off_bps, 10000) / 10000.0;
begin
  for l in select value from jsonb_array_elements(p_lines) loop
    continue when coalesce((l ->> 'is_reward')::boolean, false) or coalesce((l ->> 'is_promo_free_item')::boolean, false);
    if app.line_targeted(p.conditions_jsonb, (l ->> 'catalog_item_id')::uuid, nullif(l ->> 'group_id', '')::uuid) then
      base := base + (l ->> 'line_total_cents')::int;
      for i in 1..coalesce((l ->> 'quantity')::int, 1) loop
        units := units || ((l ->> 'unit_price_cents')::int + coalesce((l ->> 'modifiers_total_cents')::int, 0));
      end loop;
    end if;
  end loop;
  if p.kind = 'PERCENT_OFF' then d := round(base * coalesce(p.percent_off_bps, 0) / 10000.0)::int;
  elsif p.kind = 'AMOUNT_OFF' then d := least(coalesce(p.amount_off_cents, 0), base);
  elsif p.kind = 'FREE_DELIVERY' then d := 0;   -- handled as a delivery fee waiver
  elsif p.kind = 'BOGO' then
    n := coalesce(array_length(units, 1), 0);
    free_n := (n / (p.buy_qty + p.get_qty)) * p.get_qty;
    if free_n > 0 then
      select coalesce(sum(u), 0) into d from (select u from unnest(units) u order by u asc limit free_n) x;
      d := round(d * pct)::int;
    end if;
  end if;
  if p.max_discount_cents is not null then d := least(d, p.max_discount_cents); end if;
  return greatest(least(d, p_subtotal), 0);
end $$;

-- Points a cart earns. Lines as in quote_internal (with group_id). Amounts in cents.
-- Returns {points, base, multiplier, bonuses:[{name, points}]}.
create or replace function app.loyalty_points_for(p_brand uuid, p_customer uuid, p_store uuid, p_mode text, p_lines jsonb,
  p_subtotal integer, p_discount integer, p_total_ex_tip integer, p_at timestamptz default now()) returns jsonb
language plpgsql stable security definer set search_path = public, app as $$
declare prog loyalty_programs; acct loyalty_accounts; tz text; basis integer; base numeric; mult numeric := 1;
  extra numeric := 0; r jsonb; l jsonb; tgt integer; bonuses jsonb := '[]'::jsonb; ctx jsonb; pts integer; tier text; add numeric;
  p promotional_campaigns; first boolean;
begin
  select * into prog from loyalty_programs where brand_id = p_brand and is_active;
  if not found then return jsonb_build_object('points', 0, 'base', 0, 'multiplier', 1, 'bonuses', '[]'::jsonb); end if;
  select timezone into tz from stores where id = p_store;
  if p_customer is not null then select * into acct from loyalty_accounts where brand_id = p_brand and customer_id = p_customer; end if;
  tier := coalesce(acct.tier, app.tier_for(prog, 0));
  basis := case prog.earn_basis when 'SUBTOTAL' then p_subtotal when 'TOTAL' then p_total_ex_tip else p_subtotal - p_discount end;
  base := greatest(basis, 0) / 100.0 * prog.earn_points_per_dollar;
  mult := coalesce((app.tier_info(prog, tier) ->> 'multiplier')::numeric, 1);
  first := p_customer is null or not exists (select 1 from orders where customer_id = p_customer and status not in ('CANCELLED', 'PENDING_PAYMENT'));
  ctx := jsonb_build_object('mode', p_mode, 'local_ts', (p_at at time zone coalesce(tz, 'America/Detroit')), 'tier', tier,
    'is_member', p_customer is not null, 'first_order', first, 'store_id', p_store,
    'item_count', (select coalesce(sum((x ->> 'quantity')::int), 0) from jsonb_array_elements(p_lines) x where not coalesce((x ->> 'is_reward')::boolean, false)));

  -- restaurant bonus rules + points offers share one shape
  for r in
    select value from jsonb_array_elements(prog.bonus_rules_jsonb) where coalesce((value ->> 'active')::boolean, true)
    union all
    select jsonb_build_object('name', c.title, 'multiplier', coalesce(c.points_multiplier, 1), 'bonus_points', coalesce(c.bonus_points, 0))
           || jsonb_build_object('conditions', c.conditions_jsonb)
      from promotional_campaigns c
     where c.brand_id = p_brand and c.kind in ('POINTS_MULTIPLIER', 'BONUS_POINTS') and c.is_active and c.hq_approved
       and c.starts_at <= p_at and (c.ends_at is null or c.ends_at > p_at) and (c.store_id is null or c.store_id = p_store)
  loop
    continue when app.conditions_fail(coalesce(r -> 'conditions', r - 'name' - 'multiplier' - 'bonus_points' - 'id' - 'active'), ctx) is not null;
    tgt := 0;
    for l in select value from jsonb_array_elements(p_lines) loop
      continue when coalesce((l ->> 'is_reward')::boolean, false);
      if app.line_targeted(coalesce(r -> 'conditions', r), (l ->> 'catalog_item_id')::uuid, nullif(l ->> 'group_id', '')::uuid) then
        tgt := tgt + (l ->> 'line_total_cents')::int;
      end if;
    end loop;
    continue when tgt = 0;
    add := least(tgt, greatest(basis, 0)) / 100.0 * prog.earn_points_per_dollar * (coalesce((r ->> 'multiplier')::numeric, 1) - 1)
           + coalesce((r ->> 'bonus_points')::int, 0);
    if add > 0 then
      extra := extra + add;
      bonuses := bonuses || jsonb_build_object('name', coalesce(r ->> 'name', 'Bonus'), 'points', floor(add)::int);
    end if;
  end loop;

  pts := floor(base * mult + extra)::int;
  if prog.max_points_per_order > 0 then pts := least(pts, prog.max_points_per_order); end if;
  return jsonb_build_object('points', greatest(pts, 0), 'base', floor(base)::int, 'multiplier', mult, 'tier', tier, 'bonuses', bonuses);
end $$;

-- Order → points, using the stored order lines.
create or replace function app.loyalty_points_for_order(p_order uuid) returns jsonb
language sql stable security definer set search_path = public, app as $$
  select app.loyalty_points_for(o.brand_id, o.customer_id, o.store_id, o.fulfillment_mode,
    (select coalesce(jsonb_agg(jsonb_build_object('catalog_item_id', oi.catalog_item_id, 'group_id', ci.menu_group_id,
        'line_total_cents', oi.line_total_cents, 'quantity', oi.quantity, 'is_reward', oi.is_reward or oi.is_promo_free_item)), '[]'::jsonb)
       from order_items oi left join catalog_items ci on ci.id = oi.catalog_item_id where oi.order_id = o.id),
    o.subtotal_cents, o.discount_cents, o.total_cents - o.tip_cents, coalesce(o.placed_at, now()))
  from orders o where o.id = p_order;
$$;

-- ---------------------------------------------------------------------------
-- ledger posting: member level from the program's own levels; activity clock
-- ---------------------------------------------------------------------------
create or replace function app.loyalty_post(p_brand uuid, p_account uuid, p_order uuid, p_type text,
  p_points_delta integer, p_held_delta integer, p_reason text, p_actor uuid, p_key text)
returns jsonb language plpgsql security definer set search_path = public, app as $$
declare acct loyalty_accounts; existing loyalty_ledger_entries; e_id uuid; prog loyalty_programs; earned boolean; new_tier text;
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
  select * into prog from loyalty_programs where id = acct.program_id;
  earned := p_type in ('EARN', 'SIGNUP_BONUS', 'REFERRAL_BONUS', 'SHADOW_CLAIM', 'MAKE_GOOD_CREDIT', 'BIRTHDAY_BONUS', 'BONUS');

  update loyalty_accounts
     set points_balance = points_balance + p_points_delta,
         points_held = points_held + p_held_delta,
         lifetime_points = lifetime_points + case when earned then greatest(p_points_delta, 0) else 0 end,
         last_activity_at = case when p_type in ('HOLD_RELEASE', 'EXPIRE') then last_activity_at else now() end,
         version = version + 1
   where id = acct.id
  returning * into acct;

  insert into loyalty_ledger_entries (brand_id, loyalty_account_id, order_id, entry_type, points_delta, held_delta,
    balance_after, held_after, reason, actor_operator_id, idempotency_key)
  values (p_brand, p_account, p_order, p_type, p_points_delta, p_held_delta, acct.points_balance, acct.points_held,
    p_reason, p_actor, p_key)
  returning id into e_id;

  -- member level (never moves down on a redemption; re-evaluated on earning)
  -- (lifetime levels only go up; with a rolling window the level follows the window)
  if earned and prog.id is not null then
    new_tier := app.tier_for(prog, app.tier_points(acct, prog));
    if new_tier is distinct from acct.tier
       and (prog.tier_window_days > 0 or app.tier_rank(p_brand, new_tier) > app.tier_rank(p_brand, acct.tier)) then
      update loyalty_accounts set tier = new_tier where id = acct.id returning * into acct;
    end if;
  end if;

  perform app.outbox(p_brand, 'LOYALTY', p_account, 'loyalty.ledger.events', p_type,
    jsonb_build_object('points_delta', p_points_delta, 'held_delta', p_held_delta, 'balance', acct.points_balance));
  update customer_wallet_passes set last_synced_points = acct.points_balance - acct.points_held
   where brand_id = p_brand and customer_id = acct.customer_id and is_active;
  return jsonb_build_object('id', e_id, 'duplicate', false, 'balance', acct.points_balance, 'held', acct.points_held, 'tier', acct.tier);
end $$;

create or replace function app.ensure_loyalty_account(p_brand uuid, p_customer uuid) returns loyalty_accounts
language plpgsql security definer set search_path = public, app as $$
declare acct loyalty_accounts; prog loyalty_programs; b brands;
begin
  select * into acct from loyalty_accounts where brand_id = p_brand and customer_id = p_customer;
  if found then return acct; end if;
  select * into prog from loyalty_programs where brand_id = p_brand and is_active;
  if not found then raise exception 'NO_ACTIVE_LOYALTY_PROGRAM'; end if;
  select * into b from brands where id = p_brand;
  insert into loyalty_accounts (brand_id, customer_id, program_id, toast_loyalty_identifier, tier)
  values (p_brand, p_customer, prog.id,
          upper(left(regexp_replace(b.slug, '[^a-z0-9]', '', 'g'), 4)) || '-' || upper(substr(replace(p_customer::text, '-', ''), 1, 10)),
          app.tier_for(prog, 0))
  returning * into acct;
  return acct;
end $$;

-- Secret menu: any level above the entry level.
create or replace function app.is_secret_tier(p_brand uuid, p_tier text) returns boolean
language sql stable security definer set search_path = public, app as $$
  select p_tier is not null and app.tier_rank(p_brand, p_tier) >= 1;
$$;
grant execute on function app.is_secret_tier(uuid, text), app.tier_rank(uuid, text) to anon, authenticated;
drop policy if exists overlays_read on catalog_item_overlays;
create policy overlays_read on catalog_item_overlays for select using (
  (brand_id = app.current_brand_id() and (not is_secret_menu or app.is_secret_tier(brand_id, app.customer_tier(brand_id))))
  or app.is_operator(brand_id, store_id));

-- Birthday bonus (daily, once a year, if the program gives one) and inactivity expiry.
create or replace function app.loyalty_daily() returns jsonb
language plpgsql volatile security definer set search_path = public, app as $$
declare a record; n_bday integer := 0; n_exp integer := 0; yr integer := extract(year from now())::int;
begin
  for a in select la.*, lp.birthday_bonus_points as bonus from loyalty_accounts la
             join loyalty_programs lp on lp.id = la.program_id and lp.is_active and lp.birthday_bonus_points > 0
             join customers c on c.id = la.customer_id
            where c.birthday is not null and to_char(c.birthday, 'MM-DD') = to_char(now() at time zone 'America/Detroit', 'MM-DD')
              and coalesce(la.birthday_bonus_year, 0) < yr and not c.is_anonymized loop
    perform app.loyalty_post(a.brand_id, a.id, null, 'BIRTHDAY_BONUS', a.bonus, 0, 'Happy birthday', null, 'bday:' || a.id || ':' || yr);
    update loyalty_accounts set birthday_bonus_year = yr where id = a.id;
    n_bday := n_bday + 1;
  end loop;
  for a in select la.* from loyalty_accounts la join loyalty_programs lp on lp.id = la.program_id and lp.is_active
            where lp.expiry_policy in ('INACTIVITY', 'ROLLING_365_INACTIVITY')
              and la.points_balance - la.points_held > 0
              and la.last_activity_at < now() - make_interval(days => case when lp.expiry_policy = 'ROLLING_365_INACTIVITY' then 365 else lp.expiry_days end) loop
    perform app.loyalty_post(a.brand_id, a.id, null, 'EXPIRE', -(a.points_balance - a.points_held), 0, 'Points expired after inactivity', null,
      'expire:' || a.id || ':' || to_char(now(), 'YYYYMMDD'));
    n_exp := n_exp + 1;
  end loop;
  return jsonb_build_object('birthday_bonuses', n_bday, 'expired_accounts', n_exp);
end $$;
