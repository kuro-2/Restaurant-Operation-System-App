-- =============================================================================
-- Menu from Toast, done properly + FORCE row-level security on the newer tables.
--
-- 1. FORCE RLS (AGENTS.md invariant 1) on the 14 tables that only ENABLED it, with the
--    worker-role brand policy, UNIQUE (brand_id, id) and brand-safe foreign keys.
-- 2. Toast Menus v2 import that only publishes what guests may order online:
--      * menus picked by name per restaurant (include / exclude lists; by default banquet,
--        deposit, misc, "do not remove", appfront and pharma menus stay off the app)
--      * visibility: the menu, every parent group, the item, the option group and the option
--        must be visible to an online channel (ORDERING_PARTNERS or TOAST_ONLINE_ORDERING)
--      * menu serving times (alwaysAvailable / schedule, store-local) are kept per restaurant
--      * no $0 by accident: open-priced, $0 and price-less items are left out (and listed),
--        size-priced items are shown "from" the smallest size and the size choice is required
--      * nested option groups, sequence / size option prices, option defaults, more than 20
--        options, options with the same name (kept apart by Toast GUID, not by name)
--      * each restaurant keeps its own Toast price (store price), shared items are not overwritten
--      * sold out from the Toast Stock API: status OUT_OF_STOCK or quantity <= 0 => sold out
-- 3. customer_boot / op_menu: per-item serving times, "from" prices, stock source; op_menu shows
--    only the items of the chosen restaurant.
-- =============================================================================

-- -----------------------------------------------------------------------------
-- 1. FORCE RLS
-- -----------------------------------------------------------------------------
-- Tables with brand_id get the standard installer (ENABLE + FORCE + worker brand policy + grants).
call enable_brand_rls('brand_app_config');
call enable_brand_rls('brand_app_config_history');
call enable_brand_rls('loyalty_vouchers');
call enable_brand_rls('integration_connections');
call enable_brand_rls('integration_runs');
call enable_brand_rls('payment_checkout_sessions');
call enable_brand_rls('reservations');
call enable_brand_rls('guest360_outbox');
-- Credential references: FORCE only. No worker role and no app role needs to read them
-- (Edge Functions use the service role through integration_credentials()).
alter table integration_secret_refs enable row level security;
alter table integration_secret_refs force row level security;
-- Store-keyed simulator / sync tables (no brand_id column): FORCE; they are only touched by
-- SECURITY DEFINER functions, which run as the owner and keep working.
alter table toast_sim_catalogs force row level security;
alter table ot_sim_tables force row level security;
alter table ot_sim_reservations force row level security;
alter table ot_sim_slot_locks force row level security;
alter table integration_sync_state force row level security;

-- The worker roles (NOBYPASSRLS) start every transaction with app.set_brand() and their policy reads
-- app.current_brand_id(); 20261218000400 revoked every app.* function from PUBLIC, which locked them out of
-- all tenant tables. Give them back exactly what the policies call (same list anon/authenticated have).
grant usage on schema app to qsr_app_user, qsr_webhook_ingestor, qsr_outbox_worker;
grant execute on function app.set_brand(uuid), app.current_brand_id(), app.current_customer_id(uuid), app.operator_row(uuid),
  app.role_rank(text), app.is_operator(uuid, uuid, text), app.customer_tier(uuid), app.is_secret_tier(uuid, text), app.tier_rank(uuid, text)
  to qsr_app_user, qsr_webhook_ingestor, qsr_outbox_worker;
-- Same revoke broke menu photo uploads: the storage policies on menu-images call app.can_edit_menu_folder().
grant execute on function app.can_edit_menu_folder(text) to authenticated;

-- UNIQUE (brand_id, id) and brand-safe references (a row can never point at another brand's parent)
do $$
declare t text;
begin
  foreach t in array array['brand_app_config_history', 'loyalty_vouchers', 'integration_connections', 'integration_runs',
                           'payment_checkout_sessions', 'reservations', 'guest360_outbox'] loop
    if not exists (select 1 from pg_constraint where conrelid = ('public.' || t)::regclass and conname = t || '_brand_id_id_key') then
      execute format('alter table public.%I add constraint %I unique (brand_id, id)', t, t || '_brand_id_id_key');
    end if;
  end loop;
end $$;

do $$
begin
  if not exists (select 1 from pg_constraint where conname = 'reservations_brand_store_fk') then
    alter table reservations add constraint reservations_brand_store_fk
      foreign key (brand_id, store_id) references stores (brand_id, id) on delete cascade;
  end if;
  if not exists (select 1 from pg_constraint where conname = 'reservations_brand_customer_fk') then
    alter table reservations add constraint reservations_brand_customer_fk
      foreign key (brand_id, customer_id) references customers (brand_id, id) on delete set null (customer_id);
  end if;
  if not exists (select 1 from pg_constraint where conname = 'payment_checkout_sessions_brand_store_fk') then
    alter table payment_checkout_sessions add constraint payment_checkout_sessions_brand_store_fk
      foreign key (brand_id, store_id) references stores (brand_id, id) on delete cascade;
  end if;
  if not exists (select 1 from pg_constraint where conname = 'payment_checkout_sessions_brand_order_fk') then
    alter table payment_checkout_sessions add constraint payment_checkout_sessions_brand_order_fk
      foreign key (brand_id, order_id) references orders (brand_id, id) on delete cascade;
  end if;
  if not exists (select 1 from pg_constraint where conname = 'payment_checkout_sessions_brand_reservation_fk') then
    alter table payment_checkout_sessions add constraint payment_checkout_sessions_brand_reservation_fk
      foreign key (brand_id, reservation_id) references reservations (brand_id, id) on delete cascade;
  end if;
  if not exists (select 1 from pg_constraint where conname = 'integration_connections_brand_store_fk') then
    alter table integration_connections add constraint integration_connections_brand_store_fk
      foreign key (brand_id, store_id) references stores (brand_id, id) on delete cascade;
  end if;
  if not exists (select 1 from pg_constraint where conname = 'loyalty_vouchers_brand_customer_fk') then
    alter table loyalty_vouchers add constraint loyalty_vouchers_brand_customer_fk
      foreign key (brand_id, customer_id) references customers (brand_id, id) on delete cascade;
  end if;
end $$;

-- -----------------------------------------------------------------------------
-- 2. schema for the Toast menu details kept per restaurant
-- -----------------------------------------------------------------------------
alter table catalog_item_overlays add column if not exists availability_jsonb jsonb;   -- Toast menu schedule; null = always
alter table catalog_item_overlays add column if not exists stock_source text not null default 'APP';
alter table catalog_item_overlays drop constraint if exists catalog_item_overlays_stock_source_check;
alter table catalog_item_overlays add constraint catalog_item_overlays_stock_source_check check (stock_source in ('APP', 'TOAST'));
alter table catalog_item_overlays drop constraint if exists catalog_item_overlays_availability_check;
alter table catalog_item_overlays add constraint catalog_item_overlays_availability_check
  check (availability_jsonb is null or jsonb_typeof(availability_jsonb) = 'array');
alter table toast_sim_catalogs add column if not exists stock jsonb not null default '[]'::jsonb;   -- Toast Stock API shape

-- -----------------------------------------------------------------------------
-- helpers
-- -----------------------------------------------------------------------------
-- Toast dollars -> integer cents (null stays null; absurd values become null so they are never published)
create or replace function app.toast_cents(p numeric) returns integer
language sql immutable as $$
  select case when p is null or p < 0 or p > 1000000 then null else round(p * 100)::int end;
$$;

create or replace function app.toast_num(p jsonb) returns numeric
language plpgsql immutable as $$
begin
  if p is null or jsonb_typeof(p) not in ('number', 'string') then return null; end if;
  return (p #>> '{}')::numeric;
exception when others then return null;
end $$;

-- Is a Toast entity visible to one of the channels? A missing visibility field counts as visible
-- (older exports and the simulator); an empty list means "nowhere".
create or replace function app.toast_visible(p_vis jsonb, p_channels text[]) returns boolean
language sql immutable as $$
  select case when p_vis is null or jsonb_typeof(p_vis) <> 'array' then true
              else exists (select 1 from jsonb_array_elements_text(p_vis) v where upper(v) = any(p_channels) or upper(v) = 'ALL') end;
$$;

-- Toast reference (number, numeric string or {"referenceId": n}) -> key of the references map
create or replace function app.toast_ref_key(p jsonb) returns text
language sql immutable as $$
  select case when p is null then null when jsonb_typeof(p) = 'object' then p ->> 'referenceId' else p #>> '{}' end;
$$;

-- Menu settings for a restaurant. TOAST connection settings (store connection first, then brand):
--   menu_include   ["Dinner", ...]  only menus whose name contains one of these (case-insensitive)
--   menu_exclude   [...]            leave out menus whose name contains one of these (used when menu_include is empty)
--   menu_channels  ["ORDERING_PARTNERS", "TOAST_ONLINE_ORDERING"]
--   menu_filters   {"<store uuid>": {menu_include, menu_exclude, menu_channels}}  per restaurant on a brand-wide connection
create or replace function app.toast_menu_config(p_brand uuid, p_store uuid) returns jsonb
language plpgsql stable security definer set search_path = public, app as $$
declare c integration_connections; st jsonb; per jsonb;
begin
  c := app.connection(p_brand, p_store, 'TOAST');
  st := coalesce(c.settings, '{}'::jsonb);
  per := coalesce(st #> array['menu_filters', p_store::text], '{}'::jsonb);
  if jsonb_typeof(per) <> 'object' then per := '{}'::jsonb; end if;
  return jsonb_build_object(
    'include', coalesce(case when jsonb_typeof(per -> 'menu_include') = 'array' then per -> 'menu_include' end,
                        case when jsonb_typeof(st -> 'menu_include') = 'array' then st -> 'menu_include' end, '[]'::jsonb),
    'exclude', coalesce(case when jsonb_typeof(per -> 'menu_exclude') = 'array' then per -> 'menu_exclude' end,
                        case when jsonb_typeof(st -> 'menu_exclude') = 'array' then st -> 'menu_exclude' end,
                        '["banquet", "deposit", "misc", "do not remove", "appfront", "pharma"]'::jsonb),
    'channels', coalesce(case when jsonb_typeof(per -> 'menu_channels') = 'array' and jsonb_array_length(per -> 'menu_channels') > 0 then per -> 'menu_channels' end,
                         case when jsonb_typeof(st -> 'menu_channels') = 'array' and jsonb_array_length(st -> 'menu_channels') > 0 then st -> 'menu_channels' end,
                         '["ORDERING_PARTNERS", "TOAST_ONLINE_ORDERING"]'::jsonb));
end $$;

-- null = the menu goes to the app; otherwise the reason it does not
create or replace function app.toast_menu_skip_reason(p_name text, p_cfg jsonb) returns text
language plpgsql immutable as $$
declare n text := lower(coalesce(p_name, '')); w text;
begin
  if jsonb_array_length(coalesce(p_cfg -> 'include', '[]'::jsonb)) > 0 then
    for w in select lower(btrim(x)) from jsonb_array_elements_text(p_cfg -> 'include') x loop
      if w <> '' and strpos(n, w) > 0 then return null; end if;
    end loop;
    return 'not one of the menus picked for the app';
  end if;
  for w in select lower(btrim(x)) from jsonb_array_elements_text(coalesce(p_cfg -> 'exclude', '[]'::jsonb)) x loop
    if w <> '' and strpos(n, w) > 0 then return format('kept off the app (name contains "%s")', w); end if;
  end loop;
  return null;
end $$;

-- Toast availability -> null (always) or the schedule list [{days:[...], timeRanges:[{start,end}]}]
create or replace function app.toast_schedule(p_avail jsonb) returns jsonb
language sql immutable as $$
  select case when p_avail is null or jsonb_typeof(p_avail) <> 'object' then null
              when coalesce((p_avail ->> 'alwaysAvailable')::boolean, true) then null
              when jsonb_typeof(p_avail -> 'schedule') = 'array' then p_avail -> 'schedule'
              else '[]'::jsonb end;
$$;

-- Is a schedule open at a moment, in the restaurant's own time zone? Ranges whose end is not after
-- the start run past midnight.
create or replace function app.menu_open_at(p_sched jsonb, p_tz text, p_ts timestamptz default now()) returns boolean
language plpgsql stable as $$
declare lt timestamp := p_ts at time zone coalesce(nullif(p_tz, ''), 'America/New_York'); t time := lt::time;
  today text := to_char(lt, 'FMDAY'); yday text := to_char(lt - interval '1 day', 'FMDAY');
  e jsonb; r jsonb; v_start time; v_end time; days text[];
begin
  if p_sched is null or jsonb_typeof(p_sched) <> 'array' then return true; end if;
  for e in select value from jsonb_array_elements(p_sched) loop
    select coalesce(array_agg(upper(d)), '{}') into days
      from jsonb_array_elements_text(case when jsonb_typeof(e -> 'days') = 'array' then e -> 'days' else '[]'::jsonb end) d;
    for r in select value from jsonb_array_elements(case when jsonb_typeof(e -> 'timeRanges') = 'array' then e -> 'timeRanges' else '[]'::jsonb end) loop
      begin
        v_start := (r ->> 'start')::time; v_end := (r ->> 'end')::time;
      exception when others then continue;
      end;
      if v_start < v_end then
        if today = any(days) and t >= v_start and t < v_end then return true; end if;
      else
        if today = any(days) and t >= v_start then return true; end if;
        if yday = any(days) and t < v_end then return true; end if;
      end if;
    end loop;
  end loop;
  return false;
end $$;

-- Short guest-facing text for a schedule, e.g. "Served 11 AM–3 PM" or "Served Fri, Sat 10 PM–1 AM".
create or replace function app.menu_hours_label(p_sched jsonb) returns text
language plpgsql immutable as $$
declare rng text[] := '{}'; days text[] := '{}'; e jsonb; r jsonb; v_start time; v_end time; d text;
  fmt constant text := 'FMHH12:MI AM';
begin
  if p_sched is null or jsonb_typeof(p_sched) <> 'array' then return null; end if;
  if jsonb_array_length(p_sched) = 0 then return 'Not served online right now'; end if;
  for e in select value from jsonb_array_elements(p_sched) loop
    for r in select value from jsonb_array_elements(case when jsonb_typeof(e -> 'timeRanges') = 'array' then e -> 'timeRanges' else '[]'::jsonb end) loop
      begin
        v_start := (r ->> 'start')::time; v_end := (r ->> 'end')::time;
      exception when others then continue;
      end;
      d := replace(to_char(v_start, fmt), ':00 ', ' ') || '–' || replace(to_char(v_end, fmt), ':00 ', ' ');
      if not d = any(rng) then rng := rng || d; end if;
    end loop;
    for d in select upper(x) from jsonb_array_elements_text(case when jsonb_typeof(e -> 'days') = 'array' then e -> 'days' else '[]'::jsonb end) x loop
      if not d = any(days) then days := days || d; end if;
    end loop;
  end loop;
  if cardinality(rng) = 0 then return 'Not served online right now'; end if;
  if cardinality(rng) > 1 then return 'Served at set times'; end if;
  if cardinality(days) >= 7 then return 'Served ' || rng[1]; end if;
  return 'Served ' || (select string_agg(initcap(left(x, 3)), ', ' order by array_position(
            array['MONDAY', 'TUESDAY', 'WEDNESDAY', 'THURSDAY', 'FRIDAY', 'SATURDAY', 'SUNDAY'], x)) from unnest(days) x) || ' ' || rng[1];
end $$;

-- Is an item on the menu of this restaurant right now (serving times)? For quote / place_order.
create or replace function app.item_available_at(p_store uuid, p_item uuid, p_ts timestamptz default now()) returns boolean
language sql stable security definer set search_path = public, app as $$
  select coalesce((select app.menu_open_at(ov.availability_jsonb, s.timezone, p_ts)
                     from catalog_item_overlays ov join stores s on s.id = ov.store_id
                    where ov.store_id = p_store and ov.catalog_item_id = p_item), true);
$$;

-- -----------------------------------------------------------------------------
-- shared validation: room for real POS menus (Toast groups with 30 options, bottles over $100)
-- -----------------------------------------------------------------------------
create or replace function app.check_option_group(p_group jsonb, p_path text) returns jsonb
language plpgsql immutable set search_path = public, app as $$
declare errs jsonb := '[]'::jsonb; o jsonb; v text; n integer; mn integer; mx integer; defaults integer := 0; names text[] := '{}';
  p text := case when p_path = '' then '' else p_path || ': ' end;
begin
  if jsonb_typeof(p_group) <> 'object' then return jsonb_build_array(p || 'must be an object'); end if;
  v := btrim(coalesce(p_group ->> 'name', ''));
  if length(v) < 2 or length(v) > 40 then errs := errs || to_jsonb(p || 'name must be 2–40 characters'); end if;
  if jsonb_typeof(p_group -> 'options') <> 'array' then return errs || to_jsonb(p || 'options must be a list'); end if;
  n := jsonb_array_length(p_group -> 'options');
  if n < 1 or n > 100 then errs := errs || to_jsonb(p || 'needs 1 to 100 options'); end if;
  if coalesce(p_group ->> 'min', '0') !~ '^\d{1,2}$' or coalesce(p_group ->> 'max', '1') !~ '^\d{1,2}$' then
    return errs || to_jsonb(p || 'min and max must be whole numbers');
  end if;
  mn := coalesce((p_group ->> 'min')::int, 0); mx := coalesce((p_group ->> 'max')::int, 1);
  if mx < 1 then errs := errs || to_jsonb(p || 'max must be at least 1'); end if;
  if mn > mx then errs := errs || to_jsonb(p || 'min can''t be more than max'); end if;
  if mx > n then errs := errs || to_jsonb(p || 'max can''t be more than the number of options'); end if;
  for o in select value from jsonb_array_elements(p_group -> 'options') loop
    v := btrim(coalesce(o ->> 'name', ''));
    if length(v) < 1 or length(v) > 40 then errs := errs || to_jsonb(p || 'every option needs a name of 1–40 characters'); end if;
    if lower(v) = any(names) then errs := errs || to_jsonb(p || 'option "' || v || '" is listed twice'); end if;
    names := names || lower(v);
    if coalesce(o ->> 'price_cents', '0') !~ '^\d{1,6}$' or coalesce((o ->> 'price_cents')::int, 0) > 100000 then
      errs := errs || to_jsonb(p || 'option prices must be 0 to 100000 cents');
    end if;
    if coalesce(o ->> 'is_default', o ->> 'default', 'false') = 'true' then defaults := defaults + 1; end if;
  end loop;
  if defaults > mx then errs := errs || to_jsonb(p || 'more options are pre-selected than max allows'); end if;
  return errs;
end $$;

create or replace function app.check_menu_item(p_brand uuid, p_item jsonb, p_path text, p_from_api boolean)
returns jsonb language plpgsql stable security definer set search_path = public, app as $$
declare errs jsonb := '[]'::jsonb; v text; n integer; a text; seen text[] := '{}'; v_diet text[];
  p text := case when p_path = '' then '' else p_path || ': ' end;
begin
  if jsonb_typeof(p_item) <> 'object' then return jsonb_build_array(p || 'must be an object'); end if;
  v := btrim(coalesce(p_item ->> 'name', ''));
  if length(v) < 2 or length(v) > 60 then errs := errs || to_jsonb(p || 'name must be 2–60 characters'); end if;
  v := btrim(coalesce(p_item ->> 'description', ''));
  if length(v) > 300 then errs := errs || to_jsonb(p || 'description must be 300 characters or fewer'); end if;
  if not p_from_api and length(v) < 10 then errs := errs || to_jsonb(p || 'add a description customers will see (at least 10 characters)'); end if;
  if coalesce(p_item ->> 'price_cents', '') !~ '^\d{1,6}$' or (p_item ->> 'price_cents')::int > 100000 then
    errs := errs || to_jsonb(p || 'price_cents must be a whole number of cents from 0 to 100000');
  end if;
  if p_item ? 'calories' and coalesce(p_item ->> 'calories', '') !~ '^\d{1,4}$' then
    errs := errs || to_jsonb(p || 'calories must be a whole number from 0 to 9999');
  end if;
  if p_item ? 'spice' and coalesce(p_item ->> 'spice', '') !~ '^[0-3]$' then errs := errs || to_jsonb(p || 'spice must be 0, 1, 2 or 3'); end if;
  if p_item ? 'prep' and coalesce(p_item ->> 'prep', '') !~ '^[1-5]$' then errs := errs || to_jsonb(p || 'prep must be 1 to 5'); end if;
  v := p_item ->> 'tag';
  if v is not null and length(btrim(v)) > 20 then errs := errs || to_jsonb(p || 'tag must be 20 characters or fewer'); end if;
  if coalesce(v, '') ~* '(guaranteed|best in|cheapest|#1|lowest price)' then errs := errs || to_jsonb(p || 'tag uses a claim that isn''t allowed'); end if;
  v := p_item ->> 'art';
  if v is not null and v not in ('burger', 'chicken', 'fries', 'shake', 'salad', 'bowl', 'plate') then
    errs := errs || to_jsonb(p || 'art must be one of burger, chicken, fries, shake, salad, bowl, plate');
  end if;
  v := p_item ->> 'image_url';
  if v is not null and v <> '' then
    if p_from_api then
      if v !~ '^https://[^\s]+$' or length(v) > 500 then errs := errs || to_jsonb(p || 'image_url must be an https link of 500 characters or fewer'); end if;
    elsif v !~ ('^https://[a-z0-9.-]+/storage/v1/object/public/menu-images/' || p_brand::text || '/[A-Za-z0-9_-]{8,80}\.(jpg|png|webp)$') then
      errs := errs || to_jsonb(p || 'the photo must be uploaded from this app');
    end if;
  end if;
  if p_item ? 'allergens' then
    if jsonb_typeof(p_item -> 'allergens') <> 'array' then errs := errs || to_jsonb(p || 'allergens must be a list');
    else
      for a in select x from jsonb_array_elements_text(p_item -> 'allergens') x loop
        if app.canonical_allergen(a) is null then
          errs := errs || to_jsonb(p || 'unknown allergen "' || left(a, 30) || '" (use Dairy, Egg, Gluten, Soy, Sesame, Peanut, Tree nut, Fish, Shellfish)');
        end if;
      end loop;
    end if;
  end if;
  if p_item ? 'diet' then
    if jsonb_typeof(p_item -> 'diet') <> 'array' then errs := errs || to_jsonb(p || 'diet must be a list');
    else
      select array_agg(x) into v_diet from jsonb_array_elements_text(p_item -> 'diet') x;
      if exists (select 1 from unnest(coalesce(v_diet, '{}')) d where d not in ('v', 'vg', 'ch')) then
        errs := errs || to_jsonb(p || 'diet can only contain v (vegetarian), vg (vegan) and ch (chicken)');
      elsif 'ch' = any(coalesce(v_diet, '{}')) and ('v' = any(v_diet) or 'vg' = any(v_diet)) then
        errs := errs || to_jsonb(p || 'an item with chicken can''t be vegetarian or vegan');
      end if;
    end if;
  end if;
  if p_item ? 'option_groups' and jsonb_typeof(p_item -> 'option_groups') <> 'array' then
    errs := errs || to_jsonb(p || 'option_groups must be a list');
  elsif jsonb_array_length(coalesce(p_item -> 'option_groups', '[]'::jsonb)) > 25 then
    errs := errs || to_jsonb(p || 'an item can have at most 25 option groups');
  end if;
  if p_item ? 'pricing_strategy' and coalesce(p_item ->> 'pricing_strategy', '') not in ('BASE_PRICE', 'SIZE_PRICE', 'SEQUENCE_PRICE', 'SIZE_SEQUENCE_PRICE') then
    errs := errs || to_jsonb(p || 'pricing_strategy must be BASE_PRICE, SIZE_PRICE, SEQUENCE_PRICE or SIZE_SEQUENCE_PRICE');
  end if;
  return errs;
end $$;

-- -----------------------------------------------------------------------------
-- menu import (menu API + Toast). Same contract as before, plus optional fields:
--   option_groups[].pricing_strategy  BASE_PRICE | SIZE_PRICE | SEQUENCE_PRICE | SIZE_SEQUENCE_PRICE
--   option_groups[].sequence_prices   [cents for the 1st, 2nd, ... choice]
--   option_groups[].options[].size_prices  {"Large": 150, ...}
--   option_groups[].options[].nested       id of another option group (choices inside a choice)
--   items[].pricing_strategy
-- Limits: 200 categories, 500 option groups, 2000 items (1 MB body cap stays on the menu API).
-- -----------------------------------------------------------------------------
create or replace function app.import_menu(p_brand uuid, p_menu jsonb) returns jsonb
language plpgsql volatile security definer set search_path = public, app as $$
declare errs jsonb := '[]'::jsonb; v_mode text; c jsonb; g jsonb; o jsonb; it jsonb; i integer; j integer;
  cat_ids text[] := '{}'; grp_ids text[] := '{}'; item_ids text[] := '{}'; v text; x text;
  id_re constant text := '^[A-Za-z0-9._:-]{1,64}$';
  v_menu uuid; v_cat uuid; v_grp uuid; v_opt uuid; keep uuid[]; v_item uuid; inserted boolean;
  n_cat integer := 0; n_grp integer := 0; n_new integer := 0; n_upd integer := 0; n_rm integer := 0;
  v_allergens text[]; v_diet text[]; v_links uuid[]; v_seq integer[]; v_sizes jsonb;
begin
  if jsonb_typeof(p_menu) <> 'object' then
    return jsonb_build_object('ok', false, 'errors', jsonb_build_array('The body must be a JSON object with categories and items.'));
  end if;
  v_mode := upper(coalesce(p_menu ->> 'mode', 'full'));
  if v_mode not in ('FULL', 'PARTIAL') then errs := errs || to_jsonb('mode must be "full" or "partial"'::text); end if;

  -- categories
  if jsonb_typeof(p_menu -> 'categories') is distinct from 'array' then
    errs := errs || to_jsonb('categories must be a list'::text);
  elsif jsonb_array_length(p_menu -> 'categories') > 200 then
    errs := errs || to_jsonb('at most 200 categories'::text);
  else
    i := 0;
    for c in select value from jsonb_array_elements(p_menu -> 'categories') loop
      i := i + 1; v := coalesce(c ->> 'id', '');
      if v !~ id_re then errs := errs || to_jsonb(format('categories[%s]: id must be 1–64 letters, numbers or . _ : -', i));
      elsif v = any(cat_ids) then errs := errs || to_jsonb(format('categories[%s]: id "%s" is used twice', i, v));
      end if;
      cat_ids := cat_ids || v;
      if length(btrim(coalesce(c ->> 'name', ''))) not between 2 and 40 then errs := errs || to_jsonb(format('categories[%s]: name must be 2–40 characters', i)); end if;
      if c ? 'sort' and coalesce(c ->> 'sort', '') !~ '^\d{1,4}$' then errs := errs || to_jsonb(format('categories[%s]: sort must be a whole number', i)); end if;
    end loop;
  end if;

  -- option groups (optional)
  if p_menu ? 'option_groups' then
    if jsonb_typeof(p_menu -> 'option_groups') <> 'array' then errs := errs || to_jsonb('option_groups must be a list'::text);
    elsif jsonb_array_length(p_menu -> 'option_groups') > 500 then errs := errs || to_jsonb('at most 500 option groups'::text);
    else
      i := 0;
      for g in select value from jsonb_array_elements(p_menu -> 'option_groups') loop
        i := i + 1; v := coalesce(g ->> 'id', '');
        if v !~ id_re then errs := errs || to_jsonb(format('option_groups[%s]: id must be 1–64 letters, numbers or . _ : -', i));
        elsif v = any(grp_ids) then errs := errs || to_jsonb(format('option_groups[%s]: id "%s" is used twice', i, v));
        end if;
        grp_ids := grp_ids || v;
      end loop;
      i := 0;
      for g in select value from jsonb_array_elements(p_menu -> 'option_groups') loop
        i := i + 1;
        errs := errs || app.check_option_group(g, format('option_groups[%s]', i));
        if g ? 'pricing_strategy' and coalesce(g ->> 'pricing_strategy', '') not in ('BASE_PRICE', 'SIZE_PRICE', 'SEQUENCE_PRICE', 'SIZE_SEQUENCE_PRICE') then
          errs := errs || to_jsonb(format('option_groups[%s]: pricing_strategy must be BASE_PRICE, SIZE_PRICE, SEQUENCE_PRICE or SIZE_SEQUENCE_PRICE', i));
        end if;
        if g ? 'sequence_prices' and (jsonb_typeof(g -> 'sequence_prices') <> 'array' or jsonb_array_length(g -> 'sequence_prices') > 20
            or exists (select 1 from jsonb_array_elements(g -> 'sequence_prices') sp where sp #>> '{}' !~ '^\d{1,6}$' or (sp #>> '{}')::int > 100000)) then
          errs := errs || to_jsonb(format('option_groups[%s]: sequence_prices must be up to 20 whole numbers of cents (0 to 100000)', i));
        end if;
        if jsonb_typeof(g -> 'options') = 'array' then
          j := 0; item_ids := '{}';
          for o in select value from jsonb_array_elements(g -> 'options') loop
            j := j + 1; x := coalesce(o ->> 'id', '');
            if x !~ id_re then errs := errs || to_jsonb(format('option_groups[%s].options[%s]: id must be 1–64 letters, numbers or . _ : -', i, j));
            elsif x = any(item_ids) then errs := errs || to_jsonb(format('option_groups[%s].options[%s]: id "%s" is used twice', i, j, x));
            end if;
            item_ids := item_ids || x;
            if o ? 'size_prices' and (jsonb_typeof(o -> 'size_prices') <> 'object'
                or (select count(*) from jsonb_object_keys(o -> 'size_prices')) > 20
                or exists (select 1 from jsonb_each(o -> 'size_prices') sp where length(sp.key) not between 1 and 40
                           or sp.value #>> '{}' !~ '^\d{1,6}$' or (sp.value #>> '{}')::int > 100000)) then
              errs := errs || to_jsonb(format('option_groups[%s].options[%s]: size_prices must map size names to cents (0 to 100000)', i, j));
            end if;
            if coalesce(o ->> 'nested', '') <> '' and not (o ->> 'nested' = any(grp_ids))
               and not exists (select 1 from modifier_groups where brand_id = p_brand and external_id = o ->> 'nested') then
              errs := errs || to_jsonb(format('option_groups[%s].options[%s]: nested group "%s" is not in option_groups', i, j, left(o ->> 'nested', 64)));
            end if;
          end loop;
        end if;
        exit when jsonb_array_length(errs) >= 50;
      end loop;
    end if;
  end if;

  -- items
  item_ids := '{}';
  if jsonb_typeof(p_menu -> 'items') is distinct from 'array' then
    errs := errs || to_jsonb('items must be a list'::text);
  elsif jsonb_array_length(p_menu -> 'items') > 2000 then
    errs := errs || to_jsonb('at most 2000 items'::text);
  elsif v_mode = 'FULL' and jsonb_array_length(p_menu -> 'items') = 0 then
    errs := errs || to_jsonb('a full import needs at least one item (it replaces the whole menu)'::text);
  else
    i := 0;
    for it in select value from jsonb_array_elements(p_menu -> 'items') loop
      i := i + 1; v := coalesce(it ->> 'id', '');
      if v !~ id_re then errs := errs || to_jsonb(format('items[%s]: id (your POS item code) must be 1–64 letters, numbers or . _ : -', i));
      elsif v = any(item_ids) then errs := errs || to_jsonb(format('items[%s]: id "%s" is used twice', i, v));
      end if;
      item_ids := item_ids || v;
      errs := errs || app.check_menu_item(p_brand, it, format('items[%s]', i), true);
      x := coalesce(it ->> 'category', '');
      if not (x = any(cat_ids)) and not exists (select 1 from menu_groups where brand_id = p_brand and external_id = x) then
        errs := errs || to_jsonb(format('items[%s]: category "%s" is not in categories', i, left(x, 64)));
      end if;
      if jsonb_typeof(it -> 'option_groups') = 'array' then
        for x in select y from jsonb_array_elements_text(it -> 'option_groups') y loop
          if not (x = any(grp_ids)) and not exists (select 1 from modifier_groups where brand_id = p_brand and external_id = x) then
            errs := errs || to_jsonb(format('items[%s]: option group "%s" is not in option_groups', i, left(x, 64)));
          end if;
        end loop;
      end if;
      exit when jsonb_array_length(errs) >= 50;
    end loop;
  end if;

  if jsonb_array_length(errs) > 0 then
    return jsonb_build_object('ok', false, 'mode', v_mode, 'errors', (select jsonb_agg(e) from (select e from jsonb_array_elements(errs) e limit 50) z));
  end if;

  -- apply ------------------------------------------------------------------------------
  v_menu := app.default_menu_id(p_brand);
  for c in select value from jsonb_array_elements(p_menu -> 'categories') loop
    insert into menu_groups (brand_id, menu_id, name, sort_order, external_id, is_active)
    values (p_brand, v_menu, btrim(c ->> 'name'), coalesce((c ->> 'sort')::int, 0), c ->> 'id', true)
    on conflict (brand_id, external_id) where external_id is not null
      do update set name = excluded.name, sort_order = excluded.sort_order, is_active = true;
    n_cat := n_cat + 1;
  end loop;

  for g in select value from jsonb_array_elements(coalesce(p_menu -> 'option_groups', '[]'::jsonb)) loop
    select coalesce(array_agg((sp #>> '{}')::int order by ord), '{}') into v_seq
      from jsonb_array_elements(case when jsonb_typeof(g -> 'sequence_prices') = 'array' then g -> 'sequence_prices' else '[]'::jsonb end) with ordinality q(sp, ord);
    insert into modifier_groups (brand_id, name, min_selections, max_selections, external_id, pricing_strategy, sequence_prices_cents)
    values (p_brand, btrim(g ->> 'name'), coalesce((g ->> 'min')::int, 0), coalesce((g ->> 'max')::int, 1), g ->> 'id',
            coalesce(g ->> 'pricing_strategy', 'BASE_PRICE'), v_seq)
    on conflict (brand_id, external_id) where external_id is not null
      do update set name = excluded.name, min_selections = excluded.min_selections, max_selections = excluded.max_selections,
                    pricing_strategy = excluded.pricing_strategy, sequence_prices_cents = excluded.sequence_prices_cents
    returning id into v_grp;
    keep := '{}'; j := 0;
    for o in select value from jsonb_array_elements(g -> 'options') loop
      j := j + 1;
      v_sizes := coalesce((select jsonb_object_agg(sp.key, (sp.value #>> '{}')::int)
                             from jsonb_each(case when jsonb_typeof(o -> 'size_prices') = 'object' then o -> 'size_prices' else '{}'::jsonb end) sp), '{}'::jsonb);
      insert into modifier_options (brand_id, modifier_group_id, name, price_cents, is_default, sort_order, external_id, size_prices_jsonb)
      values (p_brand, v_grp, btrim(o ->> 'name'), coalesce((o ->> 'price_cents')::int, 0),
              coalesce((o ->> 'default')::boolean, (o ->> 'is_default')::boolean, false), j, o ->> 'id', v_sizes)
      on conflict (modifier_group_id, external_id) where external_id is not null
        do update set name = excluded.name, price_cents = excluded.price_cents, is_default = excluded.is_default,
                      sort_order = excluded.sort_order, size_prices_jsonb = excluded.size_prices_jsonb
      returning id into v_opt;
      keep := keep || v_opt;
    end loop;
    delete from modifier_options where modifier_group_id = v_grp and id <> all(keep);
    n_grp := n_grp + 1;
  end loop;
  -- choices inside a choice (second pass: every group exists now)
  for g in select value from jsonb_array_elements(coalesce(p_menu -> 'option_groups', '[]'::jsonb)) loop
    select id into v_grp from modifier_groups where brand_id = p_brand and external_id = g ->> 'id';
    for o in select value from jsonb_array_elements(g -> 'options') loop
      update modifier_options set nested_modifier_group_id =
          case when coalesce(o ->> 'nested', '') = '' then null
               else (select id from modifier_groups where brand_id = p_brand and external_id = o ->> 'nested') end
       where modifier_group_id = v_grp and external_id = o ->> 'id'
         and nested_modifier_group_id is distinct from
             case when coalesce(o ->> 'nested', '') = '' then null
                  else (select id from modifier_groups where brand_id = p_brand and external_id = o ->> 'nested') end;
    end loop;
  end loop;

  i := 0;
  for it in select value from jsonb_array_elements(p_menu -> 'items') loop
    i := i + 1;
    select id into v_cat from menu_groups where brand_id = p_brand and external_id = it ->> 'category';
    select coalesce(array_agg(distinct app.canonical_allergen(a)), '{}') into v_allergens
      from jsonb_array_elements_text(coalesce(it -> 'allergens', '[]'::jsonb)) a;
    select coalesce(array_agg(distinct d), '{}') into v_diet from jsonb_array_elements_text(coalesce(it -> 'diet', '[]'::jsonb)) d;
    if 'vg' = any(v_diet) and not 'v' = any(v_diet) then v_diet := v_diet || 'v'::text; end if;
    insert into catalog_items (brand_id, menu_group_id, name, description, base_price_cents, calories, art_key, image_url,
      dietary_tags, spice_level, allergens, promo_tag, prep_complexity_points, pos_reference_code, sort_order, is_active, pricing_strategy)
    values (p_brand, v_cat, btrim(it ->> 'name'), btrim(coalesce(it ->> 'description', '')), (it ->> 'price_cents')::int,
      coalesce((it ->> 'calories')::int, 0), coalesce(it ->> 'art', 'plate'), nullif(it ->> 'image_url', ''), v_diet,
      coalesce((it ->> 'spice')::int, 0), v_allergens, nullif(btrim(coalesce(it ->> 'tag', '')), ''),
      coalesce((it ->> 'prep')::int, 1), it ->> 'id', i, coalesce((it ->> 'available')::boolean, true),
      coalesce(it ->> 'pricing_strategy', 'BASE_PRICE'))
    on conflict (brand_id, pos_reference_code) where pos_reference_code is not null do update set
      menu_group_id = excluded.menu_group_id, name = excluded.name, description = excluded.description,
      base_price_cents = excluded.base_price_cents, calories = excluded.calories,
      art_key = case when it ? 'art' then excluded.art_key else catalog_items.art_key end,
      image_url = excluded.image_url, dietary_tags = excluded.dietary_tags, spice_level = excluded.spice_level,
      allergens = excluded.allergens, promo_tag = excluded.promo_tag, prep_complexity_points = excluded.prep_complexity_points,
      sort_order = excluded.sort_order, is_active = excluded.is_active, pricing_strategy = excluded.pricing_strategy, updated_at = now()
    returning id, (xmax = 0) into v_item, inserted;
    if inserted then n_new := n_new + 1; else n_upd := n_upd + 1; end if;
    if it ? 'option_groups' then
      select coalesce(array_agg(m.id order by u.ord), '{}') into v_links
        from jsonb_array_elements_text(it -> 'option_groups') with ordinality u(ext, ord)
        join modifier_groups m on m.brand_id = p_brand and m.external_id = u.ext;
      delete from catalog_item_modifier_groups where catalog_item_id = v_item;
      insert into catalog_item_modifier_groups (brand_id, catalog_item_id, modifier_group_id, sort_order)
      select p_brand, v_item, gid, ord from unnest(v_links) with ordinality z(gid, ord) on conflict do nothing;
    end if;
  end loop;

  if v_mode = 'FULL' then
    -- The POS is the source of truth: anything it no longer sends leaves the menu (kept for order history).
    update catalog_items set is_active = false, updated_at = now()
     where brand_id = p_brand and is_active
       and (pos_reference_code is null or not (pos_reference_code = any(item_ids)));
    get diagnostics n_rm = row_count;
    update menu_groups set is_active = false
     where brand_id = p_brand and is_active and (external_id is null or not (external_id = any(cat_ids)));
  end if;

  return jsonb_build_object('ok', true, 'mode', v_mode, 'categories', n_cat, 'option_groups', n_grp,
    'items_created', n_new, 'items_updated', n_upd, 'items_removed', n_rm);
end $$;

-- -----------------------------------------------------------------------------
-- Toast Stock API -> sold out / count left at one restaurant.
--   p_inventory: [{guid, multiLocationId, status: IN_STOCK | QUANTITY | OUT_OF_STOCK, quantity}]
--   p_full: the list is the whole inventory (items Toast no longer lists are back in stock).
-- A sold-out set by staff in the app is not undone by Toast saying "in stock"; Toast sold-outs always win.
-- -----------------------------------------------------------------------------
create or replace function app.toast_apply_stock(p_store uuid, p_inventory jsonb, p_full boolean) returns jsonb
language plpgsql volatile security definer set search_path = public, app as $$
declare s stores; inv jsonb; e jsonb; v_item uuid; st text; q numeric; listed uuid[] := '{}';
  n_out integer := 0; n_qty integer := 0; n_in integer := 0; n_unknown integer := 0; n_back integer := 0; cur catalog_item_overlays;
begin
  select * into s from stores where id = p_store;
  if not found then raise exception 'Unknown location.'; end if;
  inv := case jsonb_typeof(p_inventory) when 'array' then p_inventory
           when 'object' then coalesce(case when jsonb_typeof(p_inventory -> 'inventory') = 'array' then p_inventory -> 'inventory' end,
                                       case when jsonb_typeof(p_inventory -> 'items') = 'array' then p_inventory -> 'items' end,
                                       jsonb_build_array(p_inventory))
           else '[]'::jsonb end;
  for e in select value from jsonb_array_elements(inv) loop
    continue when jsonb_typeof(e) <> 'object';
    select id into v_item from catalog_items
     where brand_id = s.brand_id and app.item_at_store(store_ids, s.id)
       and (pos_reference_code = e ->> 'guid' or (coalesce(e ->> 'multiLocationId', '') <> '' and multi_location_id = e ->> 'multiLocationId'))
     order by (pos_reference_code = e ->> 'guid') desc limit 1;
    if v_item is null then n_unknown := n_unknown + 1; continue; end if;
    listed := listed || v_item;
    st := upper(coalesce(e ->> 'status', 'IN_STOCK'));
    q := app.toast_num(e -> 'quantity');
    if st = 'OUT_OF_STOCK' or (q is not null and q <= 0) or (st = 'QUANTITY' and q is null) then
      st := 'OUT_OF_STOCK'; q := null; n_out := n_out + 1;
    elsif st = 'QUANTITY' then
      q := least(floor(q), 100000); n_qty := n_qty + 1;
    else
      st := 'IN_STOCK'; q := null; n_in := n_in + 1;
    end if;
    select * into cur from catalog_item_overlays where brand_id = s.brand_id and store_id = s.id and catalog_item_id = v_item;
    if st = 'IN_STOCK' and found and cur.stock_source = 'APP' and cur.stock_status <> 'IN_STOCK' then
      continue;   -- staff sold it out in the app; leave it until they put it back
    end if;
    insert into catalog_item_overlays (brand_id, store_id, catalog_item_id, stock_status, quantity, stock_source)
    values (s.brand_id, s.id, v_item, st, q::int, 'TOAST')
    on conflict (brand_id, store_id, catalog_item_id) do update set stock_status = excluded.stock_status, quantity = excluded.quantity,
      stock_source = 'TOAST', updated_at = now()
     where catalog_item_overlays.stock_status is distinct from excluded.stock_status
        or catalog_item_overlays.quantity is distinct from excluded.quantity
        or catalog_item_overlays.stock_source <> 'TOAST';
  end loop;
  if p_full then
    update catalog_item_overlays set stock_status = 'IN_STOCK', quantity = null, updated_at = now()
     where brand_id = s.brand_id and store_id = s.id and stock_source = 'TOAST' and stock_status <> 'IN_STOCK'
       and not (catalog_item_id = any(listed));
    get diagnostics n_back = row_count;
  end if;
  return jsonb_build_object('sold_out', n_out, 'counted', n_qty, 'in_stock', n_in + n_back, 'unknown', n_unknown);
end $$;

create or replace function public.toast_ingest_stock(p_store_id uuid, p_inventory jsonb, p_full boolean default false) returns jsonb
language plpgsql volatile security definer set search_path = public, app as $$
declare s stores; r jsonb;
begin
  select * into s from stores where id = p_store_id;
  if not found then raise exception 'Unknown location.'; end if;
  r := app.toast_apply_stock(s.id, p_inventory, coalesce(p_full, false));
  perform public.integration_report(s.brand_id, s.id, 'TOAST', 'STOCK_READ', true,
    format('Stock read: %s sold out, %s counted, %s in stock.', r ->> 'sold_out', r ->> 'counted', r ->> 'in_stock'), r);
  return jsonb_build_object('ok', true) || r;
end $$;

-- -----------------------------------------------------------------------------
-- Toast Menus v2 -> the app's menu for one restaurant
-- -----------------------------------------------------------------------------
drop function if exists public.toast_ingest_menu(uuid, jsonb, jsonb);
create or replace function public.toast_ingest_menu(p_store_id uuid, p_menus jsonb, p_discounts jsonb default null, p_stock jsonb default null)
returns jsonb language plpgsql volatile security definer set search_path = public, app as $$
#variable_conflict use_column
declare s stores; cfg jsonb; chans text[]; refs jsonb; orefs jsonb;
  rec record; it jsonb; why text; k text; kk text; x jsonb; o jsonb; grp jsonb; r jsonb; d jsonb; e jsonb;
  menus_in jsonb := '[]'::jsonb; menus_out jsonb := '[]'::jsonb;
  cand jsonb := '[]'::jsonb; cand_ix jsonb := '{}'::jsonb; c jsonb; i integer;
  todo text[] := '{}'; done text[] := '{}'; gmap jsonb := '{}'::jsonb;
  opts jsonb; names text[]; oguids text[]; v_name text; v_cents integer; szp jsonb; seq jsonb; nest_keys text[]; n integer; nm text;
  gs text; mn integer; mx integer; ndef integer; req boolean; multi boolean; warn jsonb := '[]'::jsonb;
  cats jsonb := '[]'::jsonb; cat_seen text[] := '{}'; items jsonb := '[]'::jsonb; groups jsonb := '[]'::jsonb; gids text[]; gout text[];
  out_keys text[] := '{}'; clones jsonb := '{}'::jsonb; reach text[]; pk text; base integer; strat text; v_img text; v_sched jsonb;
  skipped jsonb := '{}'::jsonb; skip_list jsonb := '[]'::jsonb; ids text[] := '{}'; mloc jsonb := '{}'::jsonb; prices jsonb := '{}'::jsonb;
  scheds jsonb := '{}'::jsonb; n_disc integer := 0; stock jsonb := null; v_allergens jsonb; v_diet jsonb;
begin
  select * into s from stores where id = p_store_id;
  if not found then raise exception 'Unknown location.'; end if;
  -- Menus API v2 returns {menus:[...], modifierGroupReferences:{}, modifierOptionReferences:{}} (or a bare array of menus)
  if jsonb_typeof(p_menus) = 'array' then p_menus := jsonb_build_object('menus', p_menus); end if;
  if jsonb_typeof(p_menus) is distinct from 'object' or jsonb_typeof(p_menus -> 'menus') is distinct from 'array' then
    perform public.integration_report(s.brand_id, s.id, 'TOAST', 'MENU_READ', false, 'Toast sent a menu we could not read.', '{}'::jsonb);
    return jsonb_build_object('ok', false, 'errors', jsonb_build_array('Toast sent a menu we could not read.'));
  end if;
  cfg := app.toast_menu_config(s.brand_id, s.id);
  select array_agg(upper(v)) into chans from jsonb_array_elements_text(cfg -> 'channels') v;
  refs := case when jsonb_typeof(p_menus -> 'modifierGroupReferences') = 'object' then p_menus -> 'modifierGroupReferences' else '{}'::jsonb end;
  orefs := case when jsonb_typeof(p_menus -> 'modifierOptionReferences') = 'object' then p_menus -> 'modifierOptionReferences' else '{}'::jsonb end;

  -- 1. which menus, groups and items can be shown --------------------------------------------
  for rec in
    with recursive m as (
      select x as menu, ord as mi, app.toast_menu_skip_reason(x ->> 'name', cfg) as menu_why,
             app.toast_visible(x -> 'visibility', chans) as menu_vis, app.toast_schedule(x -> 'availability') as sched
        from jsonb_array_elements(p_menus -> 'menus') with ordinality t(x, ord) where jsonb_typeof(x) = 'object'
    ), g as (
      select y as grp, m.mi, m.menu ->> 'name' as menu_name, m.menu_why, m.sched,
             m.menu_vis and app.toast_visible(y -> 'visibility', chans) as vis_ok, 1 as depth, array[m.mi, u.yo] as sk
        from m, jsonb_array_elements(case when jsonb_typeof(m.menu -> 'menuGroups') = 'array' then m.menu -> 'menuGroups' else '[]'::jsonb end) with ordinality u(y, yo)
      union all
      select z, g.mi, g.menu_name, g.menu_why, g.sched, g.vis_ok and app.toast_visible(z -> 'visibility', chans), g.depth + 1, g.sk || v.zo
        from g, jsonb_array_elements(case when jsonb_typeof(g.grp -> 'menuGroups') = 'array' then g.grp -> 'menuGroups' else '[]'::jsonb end) with ordinality v(z, zo)
       where g.depth < 8
    )
    select * from g order by sk
  loop
    continue when jsonb_typeof(rec.grp -> 'menuItems') is distinct from 'array';
    for it in select value from jsonb_array_elements(rec.grp -> 'menuItems') loop
      k := it ->> 'guid';
      continue when coalesce(k, '') = '' or k !~ '^[A-Za-z0-9._:-]{1,64}$';
      why := case when rec.menu_why is not null then 'menu ' || rec.menu_why
                  when rec.sched is not null and jsonb_array_length(rec.sched) = 0 then 'its menu has no serving times'
                  when not rec.vis_ok then 'its menu or group is not shown online'
                  when not app.toast_visible(it -> 'visibility', chans) then 'not shown online in Toast'
                  when coalesce(rec.grp ->> 'guid', '') !~ '^[A-Za-z0-9._:-]{1,64}$' then 'its group has no id' end;
      if why is not null then
        if not cand_ix ? k then skipped := skipped || jsonb_build_object(k, jsonb_build_object('name', it ->> 'name', 'menu', rec.menu_name, 'why', why)); end if;
        continue;
      end if;
      if cand_ix ? k then
        -- the same item in several menus: it is served whenever any of them is open
        v_sched := scheds -> k;
        if v_sched is not null and jsonb_typeof(v_sched) = 'array' then
          scheds := jsonb_set(scheds, array[k], case when rec.sched is null then 'null'::jsonb else v_sched || rec.sched end);
        end if;
        continue;
      end if;
      skipped := skipped - k;
      cand_ix := cand_ix || jsonb_build_object(k, jsonb_array_length(cand));
      cand := cand || jsonb_build_object('item', it, 'cat', rec.grp ->> 'guid', 'cat_name', rec.grp ->> 'name', 'menu', rec.menu_name);
      scheds := scheds || jsonb_build_object(k, coalesce(rec.sched, 'null'::jsonb));
      for x in select value from jsonb_array_elements(case when jsonb_typeof(it -> 'modifierGroupReferences') = 'array' then it -> 'modifierGroupReferences' else '[]'::jsonb end) loop
        kk := app.toast_ref_key(x);
        if kk is not null and not kk = any(todo) then todo := todo || kk; end if;
      end loop;
    end loop;
  end loop;
  select coalesce(jsonb_agg(jsonb_build_object('name', z.name, 'why', z.why) order by z.ord) filter (where z.why is not null), '[]'::jsonb),
         coalesce(jsonb_agg(to_jsonb(z.name) order by z.ord) filter (where z.why is null), '[]'::jsonb)
    into menus_out, menus_in
    from (select mm ->> 'name' as name, ord,
                 coalesce(app.toast_menu_skip_reason(mm ->> 'name', cfg),
                          case when not app.toast_visible(mm -> 'visibility', chans) then 'not shown online in Toast'
                               when jsonb_array_length(coalesce(app.toast_schedule(mm -> 'availability'), '[1]'::jsonb)) = 0 then 'no serving times' end) as why
            from jsonb_array_elements(p_menus -> 'menus') with ordinality t(mm, ord) where jsonb_typeof(mm) = 'object') z;

  -- 2. option groups (and the groups inside options), kept apart by Toast GUID -------------------
  while cardinality(todo) > 0 loop
    k := todo[1]; todo := todo[2:];
    continue when k = any(done);
    done := done || k;
    grp := refs -> k;
    if grp is null or jsonb_typeof(grp) <> 'object' or coalesce(grp ->> 'guid', '') !~ '^[A-Za-z0-9._:-]{1,64}$' then continue; end if;
    if not app.toast_visible(grp -> 'visibility', chans) then
      gmap := gmap || jsonb_build_object(k, jsonb_build_object('invalid', 'not shown online', 'required', coalesce(grp ->> 'requiredMode', '') = 'REQUIRED' or coalesce((grp ->> 'minSelections')::int, 0) > 0));
      continue;
    end if;
    gs := upper(coalesce(grp ->> 'pricingStrategy', 'NONE'));
    -- group-level prices: [{sizeName, sequencePrices:[{sequence, price}]}]
    seq := '[]'::jsonb; szp := '{}'::jsonb;
    for x in select value from jsonb_array_elements(case when jsonb_typeof(grp #> '{pricingRules,sizeSequencePricingRules}') = 'array'
                                                          then grp #> '{pricingRules,sizeSequencePricingRules}' else '[]'::jsonb end) loop
      if coalesce(x ->> 'sizeName', '') = '' then
        select coalesce(jsonb_agg(to_jsonb(app.toast_cents(app.toast_num(sp -> 'price'))) order by app.toast_num(sp -> 'sequence')), '[]'::jsonb) into seq
          from jsonb_array_elements(case when jsonb_typeof(x -> 'sequencePrices') = 'array' then x -> 'sequencePrices' else '[]'::jsonb end) sp;
      else
        szp := szp || jsonb_build_object(left(btrim(x ->> 'sizeName'), 40),
          (select app.toast_cents(app.toast_num(sp -> 'price')) from jsonb_array_elements(case when jsonb_typeof(x -> 'sequencePrices') = 'array' then x -> 'sequencePrices' else '[]'::jsonb end) sp
            order by app.toast_num(sp -> 'sequence') limit 1));
      end if;
    end loop;
    if jsonb_typeof(grp #> '{pricingRules,sequencePrices}') = 'array' and jsonb_array_length(seq) = 0 then
      select coalesce(jsonb_agg(to_jsonb(app.toast_cents(app.toast_num(sp -> 'price'))) order by app.toast_num(sp -> 'sequence')), '[]'::jsonb) into seq
        from jsonb_array_elements(grp #> '{pricingRules,sequencePrices}') sp;
    end if;
    szp := coalesce((select jsonb_object_agg(key, value) from jsonb_each(szp) where jsonb_typeof(value) = 'number'), '{}'::jsonb);
    if exists (select 1 from jsonb_array_elements(seq) q where jsonb_typeof(q) <> 'number') then seq := '[]'::jsonb; end if;

    opts := '[]'::jsonb; names := '{}'; oguids := '{}'; nest_keys := '{}';
    for x in select value from jsonb_array_elements(case when jsonb_typeof(grp -> 'modifierOptionReferences') = 'array' then grp -> 'modifierOptionReferences' else '[]'::jsonb end) loop
      o := orefs -> app.toast_ref_key(x);
      continue when o is null or jsonb_typeof(o) <> 'object' or coalesce(o ->> 'guid', '') !~ '^[A-Za-z0-9._:-]{1,64}$' or (o ->> 'guid') = any(oguids);
      continue when not app.toast_visible(o -> 'visibility', chans);
      v_name := left(btrim(regexp_replace(coalesce(o ->> 'name', ''), '\s+', ' ', 'g')), 40);
      continue when v_name = '';
      -- option's own size / sequence prices
      d := '{}'::jsonb;
      for e in select value from jsonb_array_elements(case when jsonb_typeof(o #> '{pricingRules,sizeSequencePricingRules}') = 'array'
                                                            then o #> '{pricingRules,sizeSequencePricingRules}' else '[]'::jsonb end) loop
        if coalesce(e ->> 'sizeName', '') <> '' then
          d := d || jsonb_build_object(left(btrim(e ->> 'sizeName'), 40),
            (select app.toast_cents(app.toast_num(sp -> 'price')) from jsonb_array_elements(case when jsonb_typeof(e -> 'sequencePrices') = 'array' then e -> 'sequencePrices' else '[]'::jsonb end) sp
              order by app.toast_num(sp -> 'sequence') limit 1));
        end if;
      end loop;
      d := coalesce((select jsonb_object_agg(key, value) from jsonb_each(d) where jsonb_typeof(value) = 'number'), '{}'::jsonb);
      if d = '{}'::jsonb and szp <> '{}'::jsonb then d := szp; end if;
      v_cents := app.toast_cents(app.toast_num(o -> 'price'));
      if v_cents is null and d <> '{}'::jsonb then v_cents := (select min((value #>> '{}')::int) from jsonb_each(d)); end if;
      if v_cents is null and jsonb_array_length(seq) > 0 then v_cents := (seq ->> 0)::int; end if;
      if v_cents is null and o ? 'price' and jsonb_typeof(o -> 'price') not in ('null') then
        warn := warn || to_jsonb(format('Option "%s" in "%s" has a price we could not read, so it was left out.', v_name, grp ->> 'name'));
        continue;
      end if;
      if v_cents is null and upper(coalesce(o ->> 'pricingStrategy', 'BASE_PRICE')) not in ('BASE_PRICE', 'NONE') then
        warn := warn || to_jsonb(format('Option "%s" in "%s" has no price in Toast, so it was left out.', v_name, grp ->> 'name'));
        continue;
      end if;
      v_cents := coalesce(v_cents, 0);
      if v_cents > 100000 or exists (select 1 from jsonb_each(d) where (value #>> '{}')::int > 100000) then
        warn := warn || to_jsonb(format('Option "%s" in "%s" costs over $1,000, so it was left out.', v_name, grp ->> 'name'));
        continue;
      end if;
      -- same name, different Toast option: keep both, tell them apart
      nm := v_name; n := 1;
      while lower(nm) = any(names) loop
        n := n + 1; nm := left(v_name, 40 - length(' (' || n || ')')) || ' (' || n || ')';
      end loop;
      names := names || lower(nm); oguids := oguids || (o ->> 'guid');
      kk := null;
      if jsonb_typeof(o -> 'modifierGroupReferences') = 'array' and jsonb_array_length(o -> 'modifierGroupReferences') > 0 then
        kk := app.toast_ref_key(o -> 'modifierGroupReferences' -> 0);
        if jsonb_array_length(o -> 'modifierGroupReferences') > 1 then
          warn := warn || to_jsonb(format('Option "%s" has more than one group of choices inside it; only the first is shown.', v_name));
        end if;
        if kk is not null and not kk = any(done) and not kk = any(todo) then todo := todo || kk; end if;
      end if;
      opts := opts || jsonb_strip_nulls(jsonb_build_object('id', o ->> 'guid', 'name', nm, 'price_cents', v_cents,
        'default', coalesce((o ->> 'isDefault')::boolean, false), 'size_prices', case when d <> '{}'::jsonb then d end, 'nested_ref', kk));
    end loop;
    req := upper(coalesce(grp ->> 'requiredMode', '')) = 'REQUIRED' or coalesce(app.toast_num(grp -> 'minSelections'), 0) > 0;
    n := jsonb_array_length(opts);
    if n = 0 then
      gmap := gmap || jsonb_build_object(k, jsonb_build_object('invalid', 'no choices are shown online', 'required', req));
      continue;
    end if;
    if n > 100 then
      warn := warn || to_jsonb(format('"%s" has %s choices; the first 100 are shown.', grp ->> 'name', n));
      opts := (select jsonb_agg(value order by ord) from jsonb_array_elements(opts) with ordinality q(value, ord) where ord <= 100);
      n := 100;
    end if;
    multi := coalesce((grp ->> 'isMultiSelect')::boolean, true);
    mx := case when not multi then 1 else coalesce(nullif(app.toast_num(grp -> 'maxSelections'), 0)::int, n) end;
    mx := least(greatest(mx, 1), n, 99);
    mn := least(greatest(coalesce(app.toast_num(grp -> 'minSelections')::int, 0), case when req then 1 else 0 end), mx);
    -- never more pre-selected choices than allowed
    ndef := 0;
    opts := (select jsonb_agg(case when (q.value ->> 'default')::boolean and q.rn > mx then q.value || '{"default": false}'::jsonb else q.value end order by q.ord)
               from (select value, ord, sum(case when (value ->> 'default')::boolean then 1 else 0 end) over (order by ord) as rn
                       from jsonb_array_elements(opts) with ordinality z(value, ord)) q);
    v_name := left(btrim(coalesce(grp ->> 'name', '')), 40);
    if length(v_name) < 2 then v_name := 'Options'; end if;
    gs := case when gs in ('SEQUENCE_PRICE') and jsonb_array_length(seq) > 0 then 'SEQUENCE_PRICE'
               when gs = 'SIZE_SEQUENCE_PRICE' and jsonb_array_length(seq) > 0 then 'SIZE_SEQUENCE_PRICE'
               when exists (select 1 from jsonb_array_elements(opts) q where q ? 'size_prices') then 'SIZE_PRICE'
               else 'BASE_PRICE' end;
    gmap := gmap || jsonb_build_object(k, jsonb_strip_nulls(jsonb_build_object('id', grp ->> 'guid', 'name', v_name, 'min', mn, 'max', mx,
      'pricing_strategy', gs, 'sequence_prices', case when gs in ('SEQUENCE_PRICE', 'SIZE_SEQUENCE_PRICE') then seq end,
      'options', opts, 'required', req)));
  end loop;

  -- 3. items: prices, required choices, "from" prices for sizes --------------------------------
  for c in select value from jsonb_array_elements(cand) loop
    it := c -> 'item'; k := it ->> 'guid';
    gids := '{}'; why := null;
    for x in select value from jsonb_array_elements(case when jsonb_typeof(it -> 'modifierGroupReferences') = 'array' then it -> 'modifierGroupReferences' else '[]'::jsonb end) loop
      kk := app.toast_ref_key(x);
      continue when kk is null or kk = any(gids);
      if gmap -> kk ? 'options' then gids := gids || kk;
      elsif coalesce((gmap -> kk ->> 'required')::boolean, false) then why := 'a choice it needs is not shown online';
      end if;
    end loop;
    strat := upper(coalesce(it ->> 'pricingStrategy', 'BASE_PRICE'));
    v_cents := app.toast_cents(app.toast_num(it -> 'price'));
    if why is null and strat = 'OPEN_PRICE' then why := 'the price is set at the register (open price)'; end if;
    if why is null and cardinality(gids) > 25 then why := 'it has more than 25 groups of choices'; end if;
    if why is null and v_cents is not null and v_cents > 100000 then why := 'it costs over $1,000'; end if;
    pk := null; base := v_cents;
    if why is null and coalesce(v_cents, 0) = 0 then
      -- price comes from a required single choice (Toast sizes, or "pick your cut"): show the smallest as "from"
      select q.kk into pk from unnest(gids) with ordinality q(kk, ord)
       where gmap -> q.kk ->> 'id' = it #>> '{pricingRules,sizeSpecificPricingGuid}' limit 1;
      if pk is null then
        select q.kk into pk from unnest(gids) with ordinality q(kk, ord)
         where (gmap -> q.kk ->> 'min')::int >= 1 and (gmap -> q.kk ->> 'max')::int = 1
           and not exists (select 1 from jsonb_array_elements(gmap -> q.kk -> 'options') op where (op ->> 'price_cents')::int <= 0)
         order by (gmap -> q.kk ->> 'name') ~* 'size' desc, q.ord limit 1;
      end if;
      if pk is not null and ((gmap -> pk ->> 'min')::int < 1 or (gmap -> pk ->> 'max')::int <> 1
          or exists (select 1 from jsonb_array_elements(gmap -> pk -> 'options') op where (op ->> 'price_cents')::int <= 0)) then
        pk := null;
      end if;
      if pk is null then
        why := case when v_cents is null then 'it has no price in Toast' else 'it is priced at $0' end;
      else
        base := (select min((op ->> 'price_cents')::int) from jsonb_array_elements(gmap -> pk -> 'options') op);
        kk := 'sz:' || k;   -- this item's own copy of the size choice, priced as "+ extra over the smallest"
        clones := clones || jsonb_build_object(kk, gmap -> pk ->> 'id');
        gmap := gmap || jsonb_build_object(kk, ((gmap -> pk) || jsonb_build_object('id', kk, 'pricing_strategy', 'BASE_PRICE',
          'options', (select jsonb_agg((op - 'size_prices') || jsonb_build_object('price_cents', (op ->> 'price_cents')::int - base) order by ord)
                        from jsonb_array_elements(gmap -> pk -> 'options') with ordinality z(op, ord)))) - 'sequence_prices');
        gids := array_replace(gids, pk, kk);
        strat := 'SIZE_PRICE';
      end if;
    end if;
    if why is not null then
      skipped := skipped || jsonb_build_object(k, jsonb_build_object('name', it ->> 'name', 'menu', c ->> 'menu', 'why', why));
      continue;
    end if;
    if not (c ->> 'cat') = any(cat_seen) then
      cat_seen := cat_seen || (c ->> 'cat');
      v_name := left(btrim(coalesce(c ->> 'cat_name', 'Menu')), 40);
      if length(v_name) < 2 then v_name := 'Menu'; end if;
      cats := cats || jsonb_build_object('id', c ->> 'cat', 'name', v_name, 'sort', least(jsonb_array_length(cats) + 1, 9999));
    end if;
    v_img := coalesce(nullif(it ->> 'image', ''), it #>> '{images,0,url}');
    v_img := case when coalesce(v_img, '') ~ '^https://\S+$' and length(v_img) <= 500 then v_img end;
    v_name := left(btrim(regexp_replace(coalesce(it ->> 'name', ''), '\s+', ' ', 'g')), 60);
    if length(v_name) < 2 then v_name := rpad(coalesce(nullif(v_name, ''), 'Item'), 2, '.'); end if;
    select coalesce(jsonb_agg(distinct to_jsonb(app.canonical_allergen(coalesce(a ->> 'name', a #>> '{}')))), '[]'::jsonb) into v_allergens
      from jsonb_array_elements(case when jsonb_typeof(it -> 'allergens') = 'array' then it -> 'allergens' else '[]'::jsonb end) a
     where app.canonical_allergen(coalesce(a ->> 'name', a #>> '{}')) is not null;
    select coalesce(jsonb_agg(distinct to_jsonb(t)), '[]'::jsonb) into v_diet from (
      select case when lower(coalesce(a ->> 'name', a #>> '{}')) ~ '\mvegan\M' then 'vg'
                  when lower(coalesce(a ->> 'name', a #>> '{}')) ~ '\mvegetarian\M' then 'v' end t
        from jsonb_array_elements(case when jsonb_typeof(it -> 'itemTags') = 'array' then it -> 'itemTags' else '[]'::jsonb end) a) z where t is not null;
    items := items || jsonb_strip_nulls(jsonb_build_object('id', k, 'name', v_name, 'category', c ->> 'cat',
      'description', left(btrim(coalesce(it ->> 'description', '')), 300),
      'price_cents', base, 'pricing_strategy', case when strat = 'SIZE_PRICE' then 'SIZE_PRICE' else 'BASE_PRICE' end,
      'calories', case when app.toast_num(it -> 'calories') between 0 and 9999 then app.toast_num(it -> 'calories')::int end,
      'image_url', v_img, 'allergens', v_allergens, 'diet', v_diet,
      'option_groups', (select coalesce(jsonb_agg(gmap -> q ->> 'id' order by ord), '[]'::jsonb) from unnest(gids) with ordinality z(q, ord)),
      'available', true));
    ids := ids || k;
    out_keys := out_keys || gids;
    prices := prices || jsonb_build_object(k, base);
    if coalesce(it ->> 'multiLocationId', '') <> '' then mloc := mloc || jsonb_build_object(k, it ->> 'multiLocationId'); end if;
  end loop;

  if jsonb_array_length(items) = 0 then
    perform public.integration_report(s.brand_id, s.id, 'TOAST', 'MENU_READ', false,
      'Nothing from Toast can be shown in the app, so the menu was left as it was.',
      jsonb_build_object('menus_excluded', menus_out, 'skipped', (select coalesce(jsonb_agg(value), '[]'::jsonb) from (select value from jsonb_each(skipped) limit 50) z)));
    return jsonb_build_object('ok', false, 'errors', jsonb_build_array('Nothing from Toast can be shown in the app, so the menu was left as it was.'),
      'menus_excluded', menus_out);
  end if;

  -- every option group the published items reach (directly or inside a choice)
  reach := '{}';
  while cardinality(out_keys) > 0 loop
    kk := out_keys[1]; out_keys := out_keys[2:];
    continue when kk = any(reach) or not (gmap -> kk ? 'options');
    reach := reach || kk;
    for o in select value from jsonb_array_elements(gmap -> kk -> 'options') loop
      if o ? 'nested_ref' and gmap -> (o ->> 'nested_ref') ? 'options' then out_keys := out_keys || (o ->> 'nested_ref'); end if;
    end loop;
  end loop;
  gout := '{}';
  foreach kk in array reach loop
    continue when (gmap -> kk ->> 'id') = any(gout);
    gout := gout || (gmap -> kk ->> 'id');
    groups := groups || jsonb_strip_nulls(jsonb_build_object('id', gmap -> kk ->> 'id', 'name', gmap -> kk ->> 'name',
      'min', (gmap -> kk ->> 'min')::int, 'max', (gmap -> kk ->> 'max')::int, 'pricing_strategy', gmap -> kk ->> 'pricing_strategy',
      'sequence_prices', gmap -> kk -> 'sequence_prices',
      'options', (select jsonb_agg(jsonb_strip_nulls(jsonb_build_object('id', op ->> 'id', 'name', op ->> 'name',
                    'price_cents', (op ->> 'price_cents')::int, 'default', (op ->> 'default')::boolean, 'size_prices', op -> 'size_prices',
                    'nested', case when op ? 'nested_ref' and gmap -> (op ->> 'nested_ref') ? 'options' then gmap -> (op ->> 'nested_ref') ->> 'id' end)) order by ord)
                    from jsonb_array_elements(gmap -> kk -> 'options') with ordinality z(op, ord))));
  end loop;

  r := app.import_menu(s.brand_id, jsonb_build_object('mode', 'partial', 'categories', cats, 'option_groups', groups, 'items', items));
  if not coalesce((r ->> 'ok')::boolean, false) then
    perform public.integration_report(s.brand_id, s.id, 'TOAST', 'MENU_READ', false, 'Menu from Toast was not accepted: ' || coalesce(r #>> '{errors,0}', '?'), r);
    return r;
  end if;

  -- 4. this restaurant's items, Toast GUIDs, its own prices and serving times ---------------------
  update catalog_items set store_ids = array_append(array_remove(coalesce(store_ids, '{}'), s.id), s.id),
         toast_item_guid = case when pos_reference_code ~* '^[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}$' then pos_reference_code::uuid else toast_item_guid end,
         multi_location_id = coalesce(mloc ->> pos_reference_code, multi_location_id)
   where brand_id = s.brand_id and pos_reference_code = any(ids);
  update catalog_items set store_ids = array_remove(store_ids, s.id),
         is_active = case when cardinality(array_remove(store_ids, s.id)) = 0 then false else is_active end
   where brand_id = s.brand_id and s.id = any(store_ids) and not (pos_reference_code = any(ids));
  update menu_groups set toast_group_guid = external_id::uuid
   where brand_id = s.brand_id and external_id = any(cat_seen) and external_id ~* '^[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}$';
  update modifier_groups set toast_group_guid = external_id::uuid
   where brand_id = s.brand_id and external_id = any(gout) and external_id ~* '^[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}$';
  update modifier_groups g set toast_group_guid = (clones ->> g.external_id)::uuid
   where g.brand_id = s.brand_id and clones ? g.external_id and (clones ->> g.external_id) ~* '^[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}$';
  update modifier_options o set toast_option_guid = o.external_id::uuid
    from modifier_groups g
   where g.id = o.modifier_group_id and g.brand_id = s.brand_id and g.external_id = any(gout)
     and o.external_id ~* '^[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}$';
  insert into catalog_item_overlays (brand_id, store_id, catalog_item_id, price_override_cents, availability_jsonb)
  select s.brand_id, s.id, ci.id, (prices ->> ci.pos_reference_code)::int, case when jsonb_typeof(scheds -> ci.pos_reference_code) = 'array' then scheds -> ci.pos_reference_code end
    from catalog_items ci where ci.brand_id = s.brand_id and ci.pos_reference_code = any(ids)
  on conflict (brand_id, store_id, catalog_item_id) do update set price_override_cents = excluded.price_override_cents,
    availability_jsonb = excluded.availability_jsonb, updated_at = now()
   where catalog_item_overlays.price_override_cents is distinct from excluded.price_override_cents
      or catalog_item_overlays.availability_jsonb is distinct from excluded.availability_jsonb;

  -- discounts become offers waiting for the restaurant to switch them on
  for d in select value from jsonb_array_elements(case when jsonb_typeof(p_discounts) = 'array' then p_discounts else '[]'::jsonb end) loop
    continue when coalesce(d ->> 'guid', '') = '' or not coalesce((d ->> 'active')::boolean, true);
    continue when upper(coalesce(d ->> 'type', '')) not in ('PERCENT', 'FIXED', 'BOGO');
    continue when upper(d ->> 'type') = 'PERCENT' and coalesce(app.toast_num(d -> 'percentage'), 0) not between 0.01 and 100;
    continue when upper(d ->> 'type') = 'FIXED' and coalesce(app.toast_cents(app.toast_num(d -> 'amount')), 0) <= 0;
    insert into promotional_campaigns (brand_id, store_id, title, subtitle, kind, percent_off_bps, amount_off_cents, source, external_ref,
      hq_approved, is_active, auto_apply, show_in_app, description)
    values (s.brand_id, s.id, left(coalesce(d ->> 'name', 'Toast discount'), 60), 'From Toast',
      case upper(d ->> 'type') when 'PERCENT' then 'PERCENT_OFF' when 'BOGO' then 'BOGO' else 'AMOUNT_OFF' end,
      case when upper(d ->> 'type') = 'PERCENT' then round(app.toast_num(d -> 'percentage') * 100)::int when upper(d ->> 'type') = 'BOGO' then 10000 end,
      case when upper(d ->> 'type') = 'FIXED' then app.toast_cents(app.toast_num(d -> 'amount')) end,
      'TOAST', d ->> 'guid', false, true, false, false, 'Imported from Toast. Review and switch on to show it in the app.')
    on conflict (brand_id, source, external_ref) where external_ref is not null do update set
      title = excluded.title, percent_off_bps = excluded.percent_off_bps, amount_off_cents = excluded.amount_off_cents, updated_at = now();
    n_disc := n_disc + 1;
  end loop;

  if p_stock is not null then stock := app.toast_apply_stock(s.id, p_stock, true); end if;

  skip_list := (select coalesce(jsonb_agg(value), '[]'::jsonb) from (select value from jsonb_each(skipped)
    order by (value ->> 'why' like 'menu %' or value ->> 'why' = 'its menu or group is not shown online'), value ->> 'menu', value ->> 'name' limit 200) z);
  r := r || jsonb_build_object('discounts', n_disc, 'store_id', s.id, 'items_published', jsonb_array_length(items),
    'menus_included', menus_in, 'menus_excluded', menus_out,
    'skipped', (select coalesce(jsonb_object_agg(why, n), '{}'::jsonb) from (select value ->> 'why' as why, count(*) as n from jsonb_each(skipped) group by 1) z),
    'skipped_items', skip_list, 'warnings', (select coalesce(jsonb_agg(w), '[]'::jsonb) from (select distinct w from jsonb_array_elements(warn) w limit 50) z),
    'stock', stock);
  perform public.integration_report(s.brand_id, s.id, 'TOAST', 'MENU_READ', true,
    format('Menu read: %s items in the app from %s menu(s); %s left out; %s option groups; %s discounts.',
      jsonb_array_length(items), jsonb_array_length(menus_in), (select count(*) from jsonb_object_keys(skipped)), jsonb_array_length(groups), n_disc), r);
  update pos_integrations set last_menu_sync_at = now() where store_id = s.id;
  return r;
end $$;

-- Read the menu now (simulator answers at once; live goes through the toast-sync Edge Function).
create or replace function app.toast_read_menu(p_store uuid) returns jsonb
language plpgsql volatile security definer set search_path = public, app as $$
declare s stores; c integration_connections; sim toast_sim_catalogs; req bigint;
begin
  select * into s from stores where id = p_store;
  if not found then return jsonb_build_object('ok', false, 'errors', jsonb_build_array('Unknown location.')); end if;
  c := app.connection(s.brand_id, s.id, 'TOAST');
  if c.id is null or c.mode = 'OFF' then return jsonb_build_object('ok', false, 'errors', jsonb_build_array('Toast is not connected for this location.')); end if;
  update integration_connections set last_sync_at = now() where id = c.id;
  if c.mode = 'SIMULATED' then
    select * into sim from toast_sim_catalogs where store_id = s.id;
    if not found then return jsonb_build_object('ok', false, 'errors', jsonb_build_array('The Toast simulator has no menu for this location.')); end if;
    return public.toast_ingest_menu(s.id, sim.menus, sim.discounts, sim.stock);
  end if;
  req := app.call_function('toast-sync', jsonb_build_object('store_id', s.id, 'brand_id', s.brand_id));
  if req is null then
    perform public.integration_report(s.brand_id, s.id, 'TOAST', 'MENU_READ', false, 'Edge Functions are not set up yet (see docs/INTEGRATIONS.md).');
    return jsonb_build_object('ok', false, 'errors', jsonb_build_array('Edge Functions are not set up yet.'));
  end if;
  return jsonb_build_object('ok', true, 'queued', true, 'request_id', req);
end $$;

create or replace function public.op_sync_toast_menu(p_store_id uuid) returns jsonb
language plpgsql volatile security definer set search_path = public, app as $$
declare s stores;
begin
  select * into s from stores where id = p_store_id;
  if not found then raise exception 'FORBIDDEN: unknown location'; end if;
  perform app.require_operator(s.brand_id, s.id, 'STORE_MANAGER');
  return app.toast_read_menu(s.id);
end $$;

-- Menu check from PCD Kitchen ("Sync menu"): reads Toast first when it is connected, then checks the
-- result for unmapped items and option-group loops, for this restaurant's items only.
create or replace function public.op_run_menu_sync(p_store_id uuid) returns jsonb
language plpgsql volatile security definer set search_path = public, app as $$
declare s stores; op operator_users; run pos_menu_sync_runs; cycles jsonb; unmapped integer; items integer; toast jsonb := null;
begin
  select * into s from stores where id = p_store_id;
  if not found then raise exception 'FORBIDDEN: unknown location'; end if;
  op := app.require_operator(s.brand_id, s.id, 'SHIFT_LEAD');
  if app.connection_mode(s.brand_id, s.id, 'TOAST') <> 'OFF' and (select menu_source from brands where id = s.brand_id) = 'POS_API' then
    toast := app.toast_read_menu(s.id);
  end if;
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
    from catalog_items where brand_id = s.brand_id and is_active and app.item_at_store(store_ids, s.id);
  update pos_menu_sync_runs set status = case when jsonb_array_length(cycles) > 0 or unmapped > 0
                                                   or (toast is not null and not coalesce((toast ->> 'ok')::boolean, false)) then 'SUCCEEDED_WITH_WARNINGS' else 'SUCCEEDED' end,
    items_synced = items - unmapped, unmapped_items = unmapped, cycle_warnings_jsonb = cycles, finished_at = now()
   where id = run.id returning * into run;
  update pos_integrations set last_menu_sync_at = now() where store_id = s.id;
  perform app.outbox(s.brand_id, 'POS', run.id, 'pos.events', 'pos.menu_synced', jsonb_build_object('unmapped', unmapped, 'cycles', jsonb_array_length(cycles)));
  return to_jsonb(run) || jsonb_build_object('toast', toast);
end $$;

-- 1-tap Stock/86 (Toast Stock API mirror: quantity <= 0 -> OUT_OF_STOCK). Staff changes are marked as
-- the app's, so a later Toast stock read does not quietly undo a sold-out.
create or replace function public.op_set_stock(p_store_id uuid, p_item_id uuid, p_status text, p_quantity integer default null)
returns jsonb language plpgsql volatile security definer set search_path = public, app as $$
declare s stores; op operator_users; before catalog_item_overlays; after catalog_item_overlays; v_status text := upper(btrim(coalesce(p_status, '')));
begin
  select * into s from stores where id = p_store_id;
  if not found then raise exception 'FORBIDDEN: unknown location'; end if;
  op := app.require_operator(s.brand_id, s.id, 'SHIFT_LEAD');
  if v_status not in ('IN_STOCK', 'QUANTITY', 'OUT_OF_STOCK') then raise exception 'Pick in stock, sold out or a number left.'; end if;
  if v_status = 'QUANTITY' and (p_quantity is null or p_quantity < 0 or p_quantity > 9999) then
    raise exception 'Enter how many are left (0 to 9999).';
  end if;
  if not exists (select 1 from catalog_items where brand_id = s.brand_id and id = p_item_id and app.item_at_store(store_ids, s.id)) then
    raise exception 'That item is not on this restaurant''s menu.';
  end if;
  select * into before from catalog_item_overlays where brand_id = s.brand_id and store_id = s.id and catalog_item_id = p_item_id;
  insert into catalog_item_overlays (brand_id, store_id, catalog_item_id, stock_status, quantity, updated_by_operator_id, stock_source)
  values (s.brand_id, s.id, p_item_id, v_status, case when v_status = 'QUANTITY' then p_quantity end, op.id, 'APP')
  on conflict (brand_id, store_id, catalog_item_id) do update set stock_status = excluded.stock_status,
    quantity = excluded.quantity, updated_by_operator_id = op.id, stock_source = 'APP', updated_at = now()
  returning * into after;
  perform app.audit(s.brand_id, 'OPERATOR_STOCK_86', 'OPERATOR', op.id, 'catalog_items', p_item_id, 'INTERNAL',
    jsonb_build_object('before', jsonb_build_object('status', before.stock_status, 'quantity', before.quantity),
                       'after', jsonb_build_object('status', after.stock_status, 'quantity', after.quantity)));
  perform app.outbox(s.brand_id, 'STOCK', p_item_id, 'stock.events', 'stock.updated',
    jsonb_build_object('store_id', s.id, 'status', after.stock_status, 'quantity', after.quantity));
  return to_jsonb(after);
end $$;

-- Kitchen menu screen: only this restaurant's items (PCD has six restaurants on one brand).
create or replace function public.op_menu(p_store_id uuid) returns jsonb
language plpgsql stable security definer set search_path = public, app as $$
declare s stores; op operator_users;
begin
  select * into s from stores where id = p_store_id;
  if not found then raise exception 'FORBIDDEN: unknown location'; end if;
  op := app.require_operator(s.brand_id, s.id, 'KITCHEN_STAFF');
  return jsonb_build_object(
    'role', op.role,
    'menu_source', (select menu_source from brands where id = s.brand_id),
    'groups', (select coalesce(jsonb_agg(jsonb_build_object('id', g.id, 'name', g.name) order by g.sort_order), '[]'::jsonb)
                 from menu_groups g join menus m on m.id = g.menu_id where g.brand_id = s.brand_id and m.is_active and g.is_active
                  and (not exists (select 1 from catalog_items gi where gi.menu_group_id = g.id and gi.is_active)
                       or exists (select 1 from catalog_items gi where gi.menu_group_id = g.id and gi.is_active and app.item_at_store(gi.store_ids, s.id)))),
    'items', (select coalesce(jsonb_agg(jsonb_build_object(
        'id', ci.id, 'group_id', ci.menu_group_id, 'name', ci.name, 'description', ci.description, 'art_key', ci.art_key, 'image_url', ci.image_url,
        'base_price_cents', ci.base_price_cents, 'price_cents', coalesce(ov.price_override_cents, ci.base_price_cents),
        'price_override_cents', ov.price_override_cents, 'calories', ci.calories, 'dietary_tags', ci.dietary_tags,
        'spice_level', ci.spice_level, 'allergens', ci.allergens, 'promo_tag', ci.promo_tag, 'is_combo', ci.is_combo,
        'pos_reference_code', ci.pos_reference_code, 'prep', ci.prep_complexity_points,
        'pricing_strategy', ci.pricing_strategy, 'price_is_from', ci.pricing_strategy = 'SIZE_PRICE',
        'option_group_ids', (select coalesce(jsonb_agg(l.modifier_group_id order by l.sort_order), '[]'::jsonb)
                               from catalog_item_modifier_groups l where l.catalog_item_id = ci.id),
        'stock_status', coalesce(ov.stock_status, 'IN_STOCK'), 'quantity', ov.quantity,
        'stock_source', coalesce(ov.stock_source, 'APP'),
        'available_now', app.menu_open_at(ov.availability_jsonb, s.timezone, now()),
        'available_label', app.menu_hours_label(ov.availability_jsonb),
        'is_visible', coalesce(ov.is_visible, true), 'is_secret_menu', coalesce(ov.is_secret_menu, false))
        order by ci.sort_order), '[]'::jsonb)
      from catalog_items ci left join catalog_item_overlays ov on ov.catalog_item_id = ci.id and ov.store_id = s.id
     where ci.brand_id = s.brand_id and ci.is_active and app.item_at_store(ci.store_ids, s.id)),
    'promos', (select coalesce(jsonb_agg(jsonb_build_object(
        'id', p.id, 'code', p.code, 'title', p.title, 'subtitle', p.subtitle, 'kind', p.kind, 'percent_off_bps', p.percent_off_bps,
        'amount_off_cents', p.amount_off_cents, 'max_discount_cents', p.max_discount_cents, 'min_subtotal_cents', p.min_subtotal_cents,
        'art_key', p.art_key, 'theme_variant', p.theme_variant, 'hq_approved', p.hq_approved, 'is_active', p.is_active,
        'store_id', p.store_id, 'redemptions', (select count(*) from promo_redemptions r where r.promo_campaign_id = p.id))
        order by p.sort_order), '[]'::jsonb)
      from promotional_campaigns p where p.brand_id = s.brand_id and (p.store_id is null or p.store_id = s.id)),
    'loyalty', (select jsonb_build_object('program', to_jsonb(lp),
        'rewards', (select coalesce(jsonb_agg(jsonb_build_object('id', r.id, 'name', r.name, 'points_cost', r.points_cost,
            'reward_item_id', r.reward_item_id, 'required_tier', r.required_tier, 'is_active', r.is_active) order by r.sort_order), '[]'::jsonb)
          from loyalty_rewards r where r.program_id = lp.id),
        'members', (select count(*) from loyalty_accounts a where a.brand_id = s.brand_id),
        'points_outstanding', (select coalesce(sum(a.points_balance), 0) from loyalty_accounts a where a.brand_id = s.brand_id))
      from loyalty_programs lp where lp.brand_id = s.brand_id and lp.is_active limit 1));
end $$;

-- -----------------------------------------------------------------------------
-- customer_boot: same shape as before; each item now also carries
--   available_now (bool), available_label (e.g. "Served 11 AM–3 PM", null = always),
--   pricing_strategy, price_is_from (price is the smallest size: show "from $27")
-- -----------------------------------------------------------------------------
CREATE OR REPLACE FUNCTION public.customer_boot(p_brand_id uuid, p_store_id uuid DEFAULT NULL::uuid, p_theme_etag text DEFAULT NULL::text)
 RETURNS jsonb
 LANGUAGE plpgsql
 STABLE SECURITY DEFINER
 SET search_path TO 'public', 'app'
AS $function$
declare v_store uuid; v_customer uuid; v_tier text; theme brand_themes; result jsonb; v_tz text;
begin
  if not exists (select 1 from brands where id = p_brand_id and status <> 'SUSPENDED') then
    raise exception 'BRAND_NOT_FOUND';
  end if;
  v_customer := app.current_customer_id(p_brand_id);
  if v_customer is not null then
    select tier into v_tier from loyalty_accounts where brand_id = p_brand_id and customer_id = v_customer;
  end if;
  v_store := coalesce(p_store_id,
    (select preferred_store_id from customers where id = v_customer),
    (select id from stores where brand_id = p_brand_id and not is_training_mode order by created_at limit 1));
  select timezone into v_tz from stores where id = v_store and brand_id = p_brand_id;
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
        'pricing_strategy', i.pricing_strategy, 'price_is_from', i.pricing_strategy = 'SIZE_PRICE',
        'available_now', app.menu_open_at(ov.availability_jsonb, v_tz, now()),
        'available_label', app.menu_hours_label(ov.availability_jsonb),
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
end $function$;

-- -----------------------------------------------------------------------------
-- grants
-- -----------------------------------------------------------------------------
revoke execute on function app.toast_cents(numeric), app.toast_num(jsonb), app.toast_visible(jsonb, text[]), app.toast_ref_key(jsonb),
  app.toast_menu_config(uuid, uuid), app.toast_menu_skip_reason(text, jsonb), app.toast_schedule(jsonb),
  app.toast_apply_stock(uuid, jsonb, boolean), app.item_available_at(uuid, uuid, timestamptz),
  app.check_menu_item(uuid, jsonb, text, boolean), app.check_option_group(jsonb, text), app.import_menu(uuid, jsonb), app.toast_read_menu(uuid)
  from public, anon, authenticated;
-- pure display helpers used inside customer_boot / op_menu
grant execute on function app.menu_open_at(jsonb, text, timestamptz), app.menu_hours_label(jsonb) to anon, authenticated;

revoke execute on function public.toast_ingest_menu(uuid, jsonb, jsonb, jsonb), public.toast_ingest_stock(uuid, jsonb, boolean) from public, anon, authenticated;
grant execute on function public.toast_ingest_menu(uuid, jsonb, jsonb, jsonb), public.toast_ingest_stock(uuid, jsonb, boolean) to service_role;

revoke execute on function public.op_sync_toast_menu(uuid), public.op_run_menu_sync(uuid), public.op_menu(uuid),
  public.op_set_stock(uuid, uuid, text, integer) from public, anon;
grant execute on function public.op_sync_toast_menu(uuid), public.op_run_menu_sync(uuid), public.op_menu(uuid),
  public.op_set_stock(uuid, uuid, text, integer) to authenticated;

revoke execute on function public.customer_boot(uuid, uuid, text) from public;
grant execute on function public.customer_boot(uuid, uuid, text) to anon, authenticated;
