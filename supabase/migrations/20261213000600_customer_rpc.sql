-- =============================================================================
-- CUSTOMER-FACING RPCs (Supabase equivalent of the NestJS BFF /v1/* endpoints)
-- =============================================================================

create or replace function app.guest_from_token(p_brand uuid, p_token text) returns guest_sessions
language plpgsql stable security definer set search_path = public, app as $$
declare g guest_sessions;
begin
  if coalesce(p_token, '') = '' then return null; end if;
  select * into g from guest_sessions
   where brand_id = p_brand and token_hash = app.sha256_hex(p_token) and expires_at > now();
  return g;
end $$;

-- GET brand id by slug (white-label boot)
create or replace function public.brand_by_slug(p_slug text) returns jsonb
language sql stable security definer set search_path = public, app as $$
  select jsonb_build_object('id', b.id, 'slug', b.slug, 'name', b.name, 'status', b.status)
    from brands b where b.slug = lower(p_slug);
$$;

-- GET /v1/customer/boot — one round trip hydrates theme, stores, menu, offers, loyalty, flags & profile.
create or replace function public.customer_boot(p_brand_id uuid, p_store_id uuid default null, p_theme_etag text default null)
returns jsonb language plpgsql stable security definer set search_path = public, app as $$
declare v_store uuid; v_customer uuid; v_tier text := 'MEMBER'; theme brand_themes; result jsonb;
begin
  if not exists (select 1 from brands where id = p_brand_id and status <> 'SUSPENDED') then
    raise exception 'BRAND_NOT_FOUND';
  end if;
  v_customer := app.current_customer_id(p_brand_id);
  if v_customer is not null then
    select tier into v_tier from loyalty_accounts where brand_id = p_brand_id and customer_id = v_customer;
    v_tier := coalesce(v_tier, 'MEMBER');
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
      from menu_groups g join menus m on m.id = g.menu_id where g.brand_id = p_brand_id and m.is_active),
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
     where i.brand_id = p_brand_id and i.is_active and coalesce(ov.is_visible, true)
       and (not coalesce(ov.is_secret_menu, false) or v_tier in ('GOLD', 'VIP'))),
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
        'kind', c.kind, 'art_key', c.art_key, 'variant', c.theme_variant, 'item_id', c.bundle_item_id,
        'price_cents', (select base_price_cents from catalog_items where id = c.bundle_item_id),
        'min_subtotal_cents', c.min_subtotal_cents) order by c.sort_order), '[]'::jsonb)
      from promotional_campaigns c
      where c.brand_id = p_brand_id and c.is_active and c.hq_approved and c.code is null
        and c.starts_at <= now() and (c.ends_at is null or c.ends_at > now())
        and (c.store_id is null or c.store_id = v_store)),
    'loyalty', (select jsonb_build_object('program_id', lp.id, 'name', lp.name, 'earn_points_per_dollar', lp.earn_points_per_dollar,
        'signup_bonus_points', lp.signup_bonus_points, 'expiry_policy', lp.expiry_policy,
        'rewards', (select coalesce(jsonb_agg(jsonb_build_object('id', r.id, 'name', r.name, 'points_cost', r.points_cost,
                      'item_id', r.reward_item_id, 'art_key', ci.art_key, 'required_tier', r.required_tier) order by r.points_cost), '[]'::jsonb)
                    from loyalty_rewards r join catalog_items ci on ci.id = r.reward_item_id
                    where r.program_id = lp.id and r.is_active))
      from loyalty_programs lp where lp.brand_id = p_brand_id and lp.is_active),
    'flags', (select coalesce(jsonb_object_agg(f.flag_key, f.is_enabled), '{}'::jsonb) from feature_flags f where f.brand_id = p_brand_id),
    'me', case when v_customer is null then null else public.my_profile(p_brand_id) end,
    'server_time', now());
  return result;
end $$;

-- POST /v1/guest/sessions — zero-login guest checkout with device velocity throttling.
create or replace function public.create_guest_session(p_brand_id uuid, p_name text, p_phone text,
  p_email text default null, p_device_fingerprint text default null)
returns jsonb language plpgsql volatile security definer set search_path = public, app, extensions as $$
declare v_phone text := app.phone_10d(p_phone); v_fp text := nullif(app.sha256_hex(p_device_fingerprint), app.sha256_hex(''));
  v_recent integer; v_token text; v_id uuid;
begin
  if length(trim(coalesce(p_name, ''))) < 2 then raise exception 'Enter your name.'; end if;
  if v_phone is null then raise exception 'Enter a 10-digit mobile number.'; end if;
  if v_fp is not null then
    select count(*) into v_recent from guest_sessions
     where brand_id = p_brand_id and device_fingerprint_hash = v_fp and created_at > now() - interval '1 hour';
    if v_recent >= 5 then
      perform app.audit(p_brand_id, 'FRAUD_BLOCK', 'SYSTEM', p_brand_id, 'guest_sessions', p_brand_id, 'INTERNAL',
        jsonb_build_object('reason', 'guest session velocity', 'device_fingerprint_hash', v_fp));
      raise exception 'Too many guest sessions from this device. Try again later.';
    end if;
  end if;
  v_token := encode(gen_random_bytes(24), 'hex');
  insert into guest_sessions (brand_id, token_hash, guest_name, guest_phone_10d, guest_email, device_fingerprint_hash)
  values (p_brand_id, app.sha256_hex(v_token), trim(p_name), v_phone, nullif(trim(p_email), ''), v_fp)
  returning id into v_id;
  return jsonb_build_object('guest_session_id', v_id, 'token', v_token, 'name', trim(p_name));
end $$;

-- Profile -------------------------------------------------------------------------
create or replace function public.my_profile(p_brand_id uuid) returns jsonb
language plpgsql stable security definer set search_path = public, app as $$
declare c customers; acct loyalty_accounts;
begin
  select * into c from customers where id = app.current_customer_id(p_brand_id);
  if not found then return null; end if;
  select * into acct from loyalty_accounts where brand_id = p_brand_id and customer_id = c.id;
  return jsonb_build_object(
    'id', c.id, 'first_name', c.first_name, 'last_name', c.last_name, 'email', c.email, 'phone', c.phone_10d,
    'postal_code', c.postal_code, 'allergens', c.allergen_profile, 'preferred_store_id', c.preferred_store_id,
    'referral_code', c.referral_code,
    'loyalty', case when acct.id is null then null else jsonb_build_object(
        'account_id', acct.id, 'balance', acct.points_balance, 'held', acct.points_held,
        'available', acct.points_balance - acct.points_held, 'lifetime', acct.lifetime_points, 'tier', acct.tier,
        'member_id', acct.toast_loyalty_identifier,
        'ledger', (select coalesce(jsonb_agg(x order by x.created_at desc), '[]'::jsonb) from (
            select l.entry_type, l.points_delta, l.held_delta, l.balance_after, l.reason, l.created_at
              from loyalty_ledger_entries l where l.loyalty_account_id = acct.id order by l.created_at desc limit 25) x)) end,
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

create or replace function public.record_consent(p_brand_id uuid, p_channel text, p_action text, p_source text default 'PREFERENCE_CENTER',
  p_timezone text default 'America/New_York', p_state_code text default null)
returns jsonb language plpgsql volatile security definer set search_path = public, app as $$
declare v_customer uuid := app.current_customer_id(p_brand_id); v_text text;
begin
  if v_customer is null then raise exception 'Sign in first.'; end if;
  v_text := case p_channel
    when 'SMS_MARKETING' then 'By checking this box you agree to receive recurring automated marketing texts from Pip''s at the number provided. Consent is not a condition of purchase. Msg & data rates may apply. Reply STOP to cancel, HELP for help.'
    when 'EMAIL_MARKETING' then 'Send me offers and rewards news by email. Unsubscribe any time.'
    when 'PUSH_MARKETING' then 'Send me offers as push notifications. Order updates are always sent.'
    when 'SMS_TRANSACTIONAL' then 'Text me updates about my order only.'
    else 'Use my location to tell the store I have arrived for curbside pickup.' end;
  insert into customer_consent_ledger (brand_id, customer_id, channel, consent_action, consent_source,
    consent_disclosure_version, exact_disclosure_text, recipient_timezone, recipient_state_code, a2p_10dlc_campaign_id)
  values (p_brand_id, v_customer, p_channel, p_action, p_source, 'v2026-11-25', v_text, coalesce(p_timezone, 'America/New_York'),
    upper(nullif(p_state_code, '')), case when p_channel like 'SMS%' then 'C-PIP-MKTG-01' end);
  perform app.outbox(p_brand_id, 'CONSENT', v_customer, 'consent.events', p_channel || '.' || p_action, jsonb_build_object('source', p_source));
  return public.my_profile(p_brand_id);
end $$;

-- Create/refresh the customer profile for the signed-in Supabase user.
create or replace function public.ensure_customer_profile(p_brand_id uuid, p_first_name text default null, p_last_name text default null,
  p_phone text default null, p_postal_code text default null, p_marketing_sms boolean default false,
  p_marketing_email boolean default false, p_referral_code text default null, p_guest_token text default null)
returns jsonb language plpgsql volatile security definer set search_path = public, app, extensions as $$
declare v_uid uuid := auth.uid(); v_email text; v_meta jsonb; c customers; acct loyalty_accounts; prog loyalty_programs; ref customers; is_new boolean := false;
begin
  if v_uid is null then raise exception 'Sign in first.'; end if;
  select email, coalesce(raw_user_meta_data, '{}'::jsonb) into v_email, v_meta from auth.users where id = v_uid;
  p_first_name := coalesce(nullif(trim(p_first_name), ''), v_meta ->> 'first_name', v_meta ->> 'name', split_part(v_email, '@', 1));
  p_last_name := coalesce(nullif(trim(p_last_name), ''), v_meta ->> 'last_name');
  p_phone := coalesce(nullif(trim(p_phone), ''), v_meta ->> 'phone');
  p_postal_code := coalesce(nullif(trim(p_postal_code), ''), v_meta ->> 'postal_code');
  p_referral_code := coalesce(nullif(trim(p_referral_code), ''), v_meta ->> 'referral_code');
  if not coalesce(p_marketing_sms, false) then p_marketing_sms := coalesce((v_meta ->> 'marketing_sms')::boolean, false); end if;
  if not coalesce(p_marketing_email, false) then p_marketing_email := coalesce((v_meta ->> 'marketing_email')::boolean, false); end if;
  select * into c from customers where brand_id = p_brand_id and auth_user_id = v_uid;
  if not found then
    is_new := true;
    insert into customers (brand_id, auth_user_id, first_name, last_name, email, phone_10d, postal_code, referral_code)
    values (p_brand_id, v_uid, nullif(trim(p_first_name), ''), nullif(trim(p_last_name), ''), v_email, app.phone_10d(p_phone),
      nullif(trim(p_postal_code), ''), upper(substr(encode(gen_random_bytes(6), 'hex'), 1, 8)))
    returning * into c;
  else
    update customers set first_name = coalesce(nullif(trim(p_first_name), ''), first_name),
      last_name = coalesce(nullif(trim(p_last_name), ''), last_name),
      phone_10d = coalesce(app.phone_10d(p_phone), phone_10d),
      postal_code = coalesce(nullif(trim(p_postal_code), ''), postal_code),
      email = coalesce(v_email, email)
     where id = c.id returning * into c;
  end if;

  acct := app.ensure_loyalty_account(p_brand_id, c.id);
  select * into prog from loyalty_programs where id = acct.program_id;
  if prog.signup_bonus_points > 0 then
    perform app.loyalty_post(p_brand_id, acct.id, null, 'SIGNUP_BONUS', prog.signup_bonus_points, 0, 'Welcome reward', null, 'signup:' || c.id);
  end if;

  if is_new then
    perform public.record_consent(p_brand_id, 'SMS_TRANSACTIONAL', 'OPT_IN', 'SIGNUP_FORM');
    if p_marketing_sms then perform public.record_consent(p_brand_id, 'SMS_MARKETING', 'OPT_IN', 'SIGNUP_FORM'); end if;
    if p_marketing_email then perform public.record_consent(p_brand_id, 'EMAIL_MARKETING', 'OPT_IN', 'SIGNUP_FORM'); end if;
    if coalesce(trim(p_referral_code), '') <> '' then
      select * into ref from customers where brand_id = p_brand_id and referral_code = upper(trim(p_referral_code)) and id <> c.id;
      if found then
        insert into customer_referrals (brand_id, referrer_customer_id, referee_customer_id, referral_code)
        values (p_brand_id, ref.id, c.id, upper(trim(p_referral_code))) on conflict do nothing;
      end if;
    end if;
  end if;
  if p_guest_token is not null then
    perform public.claim_shadow_points(p_brand_id, p_guest_token);
  end if;
  return public.my_profile(p_brand_id);
end $$;

create or replace function public.update_my_profile(p_brand_id uuid, p_patch jsonb) returns jsonb
language plpgsql volatile security definer set search_path = public, app as $$
declare v_customer uuid := app.current_customer_id(p_brand_id);
begin
  if v_customer is null then raise exception 'Sign in first.'; end if;
  update customers set
    first_name = coalesce(p_patch ->> 'first_name', first_name),
    last_name = coalesce(p_patch ->> 'last_name', last_name),
    phone_10d = coalesce(app.phone_10d(p_patch ->> 'phone'), phone_10d),
    allergen_profile = coalesce((select array_agg(x) from jsonb_array_elements_text(p_patch -> 'allergens') x), case when p_patch ? 'allergens' then '{}'::text[] else allergen_profile end),
    preferred_store_id = coalesce((p_patch ->> 'preferred_store_id')::uuid, preferred_store_id)
   where id = v_customer;
  return public.my_profile(p_brand_id);
end $$;

-- Shadow Points: points a guest earned are claimed once on sign-up/sign-in (strictly idempotent).
create or replace function public.claim_shadow_points(p_brand_id uuid, p_guest_token text) returns jsonb
language plpgsql volatile security definer set search_path = public, app as $$
declare g guest_sessions; v_customer uuid := app.current_customer_id(p_brand_id); acct loyalty_accounts; r jsonb;
begin
  if v_customer is null then raise exception 'Sign in first.'; end if;
  g := app.guest_from_token(p_brand_id, p_guest_token);
  if g.id is null then return jsonb_build_object('claimed', 0); end if;
  if g.claimed_by_customer_id is not null and g.claimed_by_customer_id <> v_customer then
    return jsonb_build_object('claimed', 0, 'reason', 'already claimed');
  end if;
  update guest_sessions set claimed_by_customer_id = v_customer, claimed_at = coalesce(claimed_at, now()) where id = g.id;
  update orders set customer_id = v_customer where guest_session_id = g.id and customer_id is null;
  acct := app.ensure_loyalty_account(p_brand_id, v_customer);
  if g.shadow_points > 0 then
    r := app.loyalty_post(p_brand_id, acct.id, null, 'SHADOW_CLAIM', g.shadow_points, 0, 'Points from your guest orders', null, 'shadow:' || g.id);
    return jsonb_build_object('claimed', case when (r ->> 'duplicate')::boolean then 0 else g.shadow_points end);
  end if;
  return jsonb_build_object('claimed', 0);
end $$;

-- Pickup slots with live capacity (full slots are unavailable to customers).
create or replace function public.get_pickup_slots(p_store_id uuid, p_day_offset integer default 0) returns jsonb
language plpgsql stable security definer set search_path = public, app as $$
declare s stores; rules store_capacity_throttling_rules; st jsonb; slot_min integer; t timestamptz; day_end timestamptz;
  h store_hours; local_day date; out jsonb := '[]'::jsonb; load record; cap integer; n integer := 0;
begin
  select * into s from stores where id = p_store_id;
  if not found then raise exception 'Store not found'; end if;
  if p_day_offset < 0 or p_day_offset > s.max_future_schedule_days then raise exception 'You can schedule up to % days ahead.', s.max_future_schedule_days; end if;
  st := app.store_state(s.id);
  select * into rules from store_capacity_throttling_rules where store_id = s.id and is_active;
  slot_min := coalesce(rules.slot_duration_min, 15);
  cap := coalesce(rules.max_orders_per_slot, 999);
  local_day := (now() at time zone s.timezone)::date + p_day_offset;
  select * into h from store_hours where store_id = s.id and day_of_week = extract(dow from local_day)::int;
  if not found then return jsonb_build_object('asap', null, 'slots', '[]'::jsonb); end if;
  t := greatest((local_day + h.opens_at) at time zone s.timezone, now() + make_interval(mins => (st ->> 'eta_minutes')::int + 5));
  t := to_timestamp(ceil(extract(epoch from t) / (slot_min * 60)) * slot_min * 60);
  day_end := (local_day + h.closes_at) at time zone s.timezone;
  while t <= day_end and n < 24 loop
    select * into load from app.slot_load(s.id, t, slot_min, coalesce(rules.applies_to_curbside_only, false));
    out := out || jsonb_build_object('starts_at', t, 'label', to_char(t at time zone s.timezone, 'HH12:MI AM'),
      'orders', load.orders_count, 'capacity', cap,
      'full', load.orders_count >= cap or load.points >= coalesce(rules.max_complexity_points_per_slot, 9999));
    t := t + make_interval(mins => slot_min);
    n := n + 1;
  end loop;
  return jsonb_build_object('asap', case when p_day_offset = 0 and (st ->> 'accepting')::boolean then st -> 'eta_minutes' else null end,
    'state', st, 'slots', out, 'day', local_day);
end $$;

-- POST /orders/v2/prices equivalent (authoritative quote).
create or replace function public.quote_cart(p_payload jsonb) returns jsonb
language plpgsql stable security definer set search_path = public, app as $$
declare v_brand uuid := (p_payload ->> 'brand_id')::uuid; g guest_sessions;
begin
  g := app.guest_from_token(v_brand, p_payload ->> 'guest_token');
  return app.quote_internal(p_payload, app.current_customer_id(v_brand), g.id);
end $$;

-- 7-step Checkout Saga: idempotency → identity → store/schedule/capacity → stock →
-- price lock → loyalty HOLD_RESERVE → payment capture (MockPaymentAdapter, OTHER tender)
-- → order + outbox → Toast handoff (FAILED_POS_HANDOFF rescue on failure).
create or replace function public.place_order(p_payload jsonb) returns jsonb
language plpgsql volatile security definer set search_path = public, app, extensions as $$
declare
  v_brand uuid := (p_payload ->> 'brand_id')::uuid;
  v_key text := nullif(trim(p_payload ->> 'idempotency_key'), '');
  v_customer uuid; g guest_sessions; c customers; existing orders; q jsonb; s stores; o orders;
  l jsonb; v_number integer; acct loyalty_accounts; gc gift_cards; gc_apply integer := 0; charge integer;
  pay_label text := coalesce(nullif(p_payload #>> '{payment,method_label}', ''), 'Card');
  ok boolean; earn integer; prog loyalty_programs; grp group_orders;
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
    if not found or gc.pin_hash <> app.sha256_hex(p_payload #>> '{gift_card,pin}') then raise exception 'Gift card number or PIN is not right.'; end if;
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

-- Order detail for the owner (member via auth, guest via token).
create or replace function public.get_order(p_order_id uuid, p_guest_token text default null) returns jsonb
language plpgsql stable security definer set search_path = public, app as $$
declare o orders; s stores; g guest_sessions;
begin
  select * into o from orders where id = p_order_id;
  if not found then raise exception 'Order not found'; end if;
  if not (o.customer_id is not null and o.customer_id = app.current_customer_id(o.brand_id)) then
    g := app.guest_from_token(o.brand_id, p_guest_token);
    if g.id is null or g.id is distinct from o.guest_session_id then
      if not app.is_operator(o.brand_id, o.store_id) then raise exception 'Order not found'; end if;
    end if;
  end if;
  select * into s from stores where id = o.store_id;
  return jsonb_build_object(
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
     order by o.placed_at desc limit p_limit) x);
end $$;

-- "I am here" curbside check-in (notifies the runner queue via realtime).
create or replace function public.curbside_check_in(p_order_id uuid, p_vehicle text default null, p_spot text default null, p_guest_token text default null)
returns jsonb language plpgsql volatile security definer set search_path = public, app as $$
declare o orders;
begin
  perform public.get_order(p_order_id, p_guest_token);   -- ownership check
  update orders set arrived_at = now(), vehicle_description = coalesce(nullif(trim(p_vehicle), ''), vehicle_description),
         parking_spot = coalesce(nullif(trim(p_spot), ''), parking_spot)
   where id = p_order_id returning * into o;
  perform app.order_event(o.brand_id, o.id, o.status, o.status, 'CUSTOMER', null, 'Customer arrived' || coalesce(' · ' || o.vehicle_description, '') || coalesce(' · spot ' || o.parking_spot, ''));
  perform app.outbox(o.brand_id, 'ORDER', o.id, 'order.lifecycle.events', 'order.customer_arrived', jsonb_build_object('spot', o.parking_spot));
  return public.get_order(p_order_id, p_guest_token);
end $$;

-- "Something wrong?" self-service with capped automatic make-good credits.
create or replace function public.report_order_issue(p_order_id uuid, p_category text, p_description text default null, p_guest_token text default null)
returns jsonb language plpgsql volatile security definer set search_path = public, app as $$
declare o orders; v_customer uuid; recent integer; prog loyalty_programs; acct loyalty_accounts; t_id uuid;
  v_resolution text; v_status text; v_credit integer := 0; g guest_sessions;
begin
  perform public.get_order(p_order_id, p_guest_token);
  select * into o from orders where id = p_order_id;
  if exists (select 1 from customer_support_tickets where order_id = o.id and status in ('OPEN', 'AUTO_RESOLVED', 'ESCALATED')) then
    raise exception 'We already have a report for this order.';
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

-- GDPR / CCPA / CPRA "Right to Delete": scrub PII, keep de-identified ledgers (7-year retention).
create or replace function public.request_account_erasure(p_brand_id uuid) returns jsonb
language plpgsql volatile security definer set search_path = public, app as $$
declare c customers; v_uid uuid := auth.uid();
begin
  select * into c from customers where id = app.current_customer_id(p_brand_id);
  if not found then raise exception 'Sign in first.'; end if;
  perform app.audit(p_brand_id, 'GDPR_CCPA_ERASURE', 'CUSTOMER', c.id, 'customers', c.id, 'CCPA_CPRA',
    jsonb_build_object('requested', now(), 'scope', jsonb_build_array('customers', 'customer_addresses', 'orders', 'customer_passkeys', 'guest_sessions')),
    'IN_PROGRESS', now() + interval '30 days');
  delete from customer_addresses where customer_id = c.id;
  delete from customer_passkeys where customer_id = c.id;
  delete from customer_devices where customer_id = c.id;
  delete from customer_favorites where customer_id = c.id;
  update customer_wallet_passes set is_active = false, push_token = null where customer_id = c.id;
  update orders set guest_name = null, guest_phone_10d = null, guest_email = null, delivery_address_snapshot_jsonb = null,
         vehicle_description = null, parking_spot = null, special_instructions = null
   where customer_id = c.id;
  update guest_sessions set guest_name = null, guest_phone_10d = null, guest_email = null, device_fingerprint_hash = null
   where claimed_by_customer_id = c.id;
  update customers set first_name = null, last_name = null, email = null, phone_10d = null, postal_code = null,
         allergen_profile = '{}', referral_code = null, auth_user_id = null, is_anonymized = true, anonymized_at = now()
   where id = c.id;
  perform app.audit(p_brand_id, 'GDPR_CCPA_ERASURE', 'SYSTEM', c.id, 'customers', c.id, 'CCPA_CPRA',
    jsonb_build_object('completed', now(), 'ledgers_retained', true), 'COMPLETED', now() + interval '30 days');
  delete from auth.users where id = v_uid;
  return jsonb_build_object('erased', true);
end $$;

-- Group ordering (up to 40 participants, host pays) ---------------------------------
create or replace function public.create_group_order(p_brand_id uuid, p_store_id uuid, p_host_name text, p_guest_token text default null)
returns jsonb language plpgsql volatile security definer set search_path = public, app, extensions as $$
declare v_customer uuid := app.current_customer_id(p_brand_id); g guest_sessions; v_code text; v_token text; grp group_orders;
begin
  if v_customer is null then
    g := app.guest_from_token(p_brand_id, p_guest_token);
    if g.id is null then raise exception 'Sign in or continue as a guest first.'; end if;
  end if;
  loop
    v_code := 'PIP-' || lpad((floor(random() * 9000) + 1000)::int::text, 4, '0');
    exit when not exists (select 1 from group_orders where brand_id = p_brand_id and share_code = v_code);
  end loop;
  v_token := encode(gen_random_bytes(16), 'hex');
  insert into group_orders (brand_id, store_id, share_code, host_customer_id, host_guest_session_id, host_name)
  values (p_brand_id, p_store_id, v_code, v_customer, g.id, coalesce(nullif(trim(p_host_name), ''), 'Host'))
  returning * into grp;
  insert into group_order_participants (brand_id, group_order_id, display_name, participant_token_hash, is_host)
  values (p_brand_id, grp.id, grp.host_name || ' (host)', app.sha256_hex(v_token), true);
  return jsonb_build_object('code', v_code, 'participant_token', v_token, 'group_order_id', grp.id);
end $$;

create or replace function public.join_group_order(p_brand_id uuid, p_code text, p_name text)
returns jsonb language plpgsql volatile security definer set search_path = public, app, extensions as $$
declare grp group_orders; v_token text; n integer;
begin
  select * into grp from group_orders where brand_id = p_brand_id and share_code = upper(trim(p_code)) and expires_at > now();
  if not found then raise exception 'That group code was not found or has expired.'; end if;
  if grp.status <> 'OPEN' then raise exception 'The host has locked this group order.'; end if;
  select count(*) into n from group_order_participants where group_order_id = grp.id;
  if n >= grp.max_participants then raise exception 'This group is full (% people).', grp.max_participants; end if;
  if length(trim(coalesce(p_name, ''))) < 1 then raise exception 'Enter your name.'; end if;
  v_token := encode(gen_random_bytes(16), 'hex');
  insert into group_order_participants (brand_id, group_order_id, display_name, participant_token_hash)
  values (p_brand_id, grp.id, trim(p_name), app.sha256_hex(v_token));
  return jsonb_build_object('code', grp.share_code, 'participant_token', v_token, 'group_order_id', grp.id, 'store_id', grp.store_id);
end $$;

create or replace function public.set_group_items(p_brand_id uuid, p_code text, p_participant_token text, p_items jsonb, p_done boolean default false)
returns jsonb language plpgsql volatile security definer set search_path = public, app as $$
declare grp group_orders; p group_order_participants; it jsonb; ci catalog_items; sub integer := 0; ev jsonb; allowed uuid[];
begin
  select * into grp from group_orders where brand_id = p_brand_id and share_code = upper(trim(p_code));
  if not found then raise exception 'Group not found'; end if;
  if grp.status <> 'OPEN' then raise exception 'The host has locked this group order.'; end if;
  select * into p from group_order_participants where group_order_id = grp.id and participant_token_hash = app.sha256_hex(p_participant_token);
  if not found then raise exception 'You are not in this group.'; end if;
  for it in select value from jsonb_array_elements(coalesce(p_items, '[]'::jsonb)) loop
    select * into ci from catalog_items where brand_id = p_brand_id and id = (it ->> 'catalog_item_id')::uuid;
    if not found then raise exception 'Unknown item'; end if;
    select array_agg(modifier_group_id) into allowed from catalog_item_modifier_groups where catalog_item_id = ci.id;
    ev := app.eval_selections(p_brand_id, allowed, it -> 'selections', 1, '{}');
    if ev ? 'error' then raise exception '%: %', ci.name, ev ->> 'error'; end if;
    sub := sub + (ci.base_price_cents + (ev ->> 'total')::int) * greatest(1, coalesce((it ->> 'quantity')::int, 1));
  end loop;
  update group_order_participants set items_jsonb = coalesce(p_items, '[]'::jsonb), subtotal_cents = sub, is_done = p_done where id = p.id;
  return public.get_group_order(p_brand_id, p_code, p_participant_token);
end $$;

create or replace function public.get_group_order(p_brand_id uuid, p_code text, p_participant_token text)
returns jsonb language plpgsql stable security definer set search_path = public, app as $$
declare grp group_orders; me group_order_participants;
begin
  select * into grp from group_orders where brand_id = p_brand_id and share_code = upper(trim(p_code));
  if not found then raise exception 'Group not found'; end if;
  select * into me from group_order_participants where group_order_id = grp.id and participant_token_hash = app.sha256_hex(p_participant_token);
  if not found then raise exception 'You are not in this group.'; end if;
  return jsonb_build_object('id', grp.id, 'code', grp.share_code, 'status', grp.status, 'store_id', grp.store_id,
    'host_name', grp.host_name, 'is_host', me.is_host, 'me', me.id, 'submitted_order_id', grp.submitted_order_id,
    'participants', (select coalesce(jsonb_agg(jsonb_build_object('id', p.id, 'name', p.display_name, 'is_host', p.is_host,
        'items', p.items_jsonb, 'subtotal_cents', p.subtotal_cents, 'is_done', p.is_done) order by p.joined_at), '[]'::jsonb)
      from group_order_participants p where p.group_order_id = grp.id),
    'total_cents', (select coalesce(sum(subtotal_cents), 0) from group_order_participants where group_order_id = grp.id));
end $$;

create or replace function public.lock_group_order(p_brand_id uuid, p_code text, p_participant_token text, p_lock boolean default true)
returns jsonb language plpgsql volatile security definer set search_path = public, app as $$
declare grp group_orders; me group_order_participants;
begin
  select * into grp from group_orders where brand_id = p_brand_id and share_code = upper(trim(p_code));
  select * into me from group_order_participants where group_order_id = grp.id and participant_token_hash = app.sha256_hex(p_participant_token);
  if me.id is null or not me.is_host then raise exception 'Only the host can lock the group.'; end if;
  update group_orders set status = case when p_lock then 'LOCKED' else 'OPEN' end where id = grp.id and status in ('OPEN', 'LOCKED');
  return public.get_group_order(p_brand_id, p_code, p_participant_token);
end $$;

-- Gift cards & wallet passes -----------------------------------------------------------
create or replace function public.check_gift_card(p_brand_id uuid, p_number text, p_pin text) returns jsonb
language plpgsql stable security definer set search_path = public, app as $$
declare gc gift_cards;
begin
  select * into gc from gift_cards where brand_id = p_brand_id and card_number_hash = app.sha256_hex(regexp_replace(p_number, '\D', '', 'g'));
  if not found or gc.pin_hash <> app.sha256_hex(p_pin) then raise exception 'Gift card number or PIN is not right.'; end if;
  return jsonb_build_object('last4', gc.card_last4, 'balance_cents', gc.current_balance_cents, 'status', gc.status);
end $$;

create or replace function public.issue_wallet_pass(p_brand_id uuid, p_platform text) returns jsonb
language plpgsql volatile security definer set search_path = public, app, extensions as $$
declare v_customer uuid := app.current_customer_id(p_brand_id); acct loyalty_accounts; wp customer_wallet_passes;
begin
  if v_customer is null then raise exception 'Sign in first.'; end if;
  acct := app.ensure_loyalty_account(p_brand_id, v_customer);
  select * into wp from customer_wallet_passes where customer_id = v_customer and platform = p_platform and is_active;
  if not found then
    insert into customer_wallet_passes (brand_id, customer_id, platform, pass_serial_number, pass_type_identifier, auth_token_hash, last_synced_points)
    values (p_brand_id, v_customer, p_platform, acct.toast_loyalty_identifier || '-' || left(p_platform, 1),
      case when p_platform = 'APPLE_WALLET' then 'pass.com.pips.rewards' else 'pips_rewards_class' end,
      app.sha256_hex(encode(gen_random_bytes(16), 'hex')), acct.points_balance - acct.points_held)
    returning * into wp;
  end if;
  return jsonb_build_object('platform', wp.platform, 'serial', wp.pass_serial_number, 'points', wp.last_synced_points,
    'member_id', acct.toast_loyalty_identifier,
    'signing', 'PENDING_CERTIFICATES',
    'note', 'Pass record created. Signed .pkpass / Google Wallet JWT is issued by the wallet service once brand certificates are configured.');
end $$;

-- Grants ----------------------------------------------------------------------------
revoke execute on all functions in schema public from public;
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
  public.request_account_erasure(uuid), public.issue_wallet_pass(uuid, text)
  to authenticated;
