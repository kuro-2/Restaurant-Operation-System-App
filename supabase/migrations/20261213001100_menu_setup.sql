-- =============================================================================
-- MENU MANAGEMENT: one menu method per brand
--   POS_API: the menu comes only from the restaurant's POS / own system through the menu API.
--   MANUAL : the owner (Brand HQ admin) builds the menu in the restaurant app: items, photos,
--            categories and options. Orders go straight to the in-app kitchen board (no POS).
-- Only one method is active at a time, and every write path checks it on the server.
-- =============================================================================

-- ---------- schema ------------------------------------------------------------------
alter table brands add column if not exists menu_source text not null default 'POS_API'
  check (menu_source in ('POS_API', 'MANUAL'));
alter table brands add column if not exists menu_source_changed_at timestamptz;

alter table menu_groups add column if not exists external_id text;
alter table menu_groups add column if not exists is_active boolean not null default true;
alter table modifier_groups add column if not exists external_id text;
alter table modifier_options add column if not exists external_id text;
create unique index if not exists menu_groups_brand_external_uq on menu_groups (brand_id, external_id) where external_id is not null;
create unique index if not exists modifier_groups_brand_external_uq on modifier_groups (brand_id, external_id) where external_id is not null;
create unique index if not exists modifier_options_group_external_uq on modifier_options (modifier_group_id, external_id) where external_id is not null;
-- The POS item code is the item's identity in the API, and what POS handoff maps on.
create unique index if not exists catalog_items_brand_pos_code_uq on catalog_items (brand_id, pos_reference_code) where pos_reference_code is not null;

-- 'plate' is a neutral picture for items without a photo that are not burgers, fries, etc.
alter table catalog_items drop constraint if exists catalog_items_art_key_check;
alter table catalog_items add constraint catalog_items_art_key_check
  check (art_key in ('burger', 'chicken', 'fries', 'shake', 'salad', 'bowl', 'plate'));

alter table privacy_erasure_and_audit_logs drop constraint if exists privacy_erasure_and_audit_logs_event_domain_check;
alter table privacy_erasure_and_audit_logs add constraint privacy_erasure_and_audit_logs_event_domain_check
  check (event_domain in ('GDPR_CCPA_ERASURE', 'OPERATOR_STOCK_86', 'OPERATOR_REFUND', 'PROMO_APPROVAL', 'LOYALTY_ADJUST',
                          'THEME_PUBLISH', 'FRAUD_BLOCK', 'POS_FALLBACK_RETRY', 'MENU_CHANGE', 'TEAM_CHANGE'));

create table if not exists menu_api_keys (
  id uuid primary key default gen_random_uuid(),
  brand_id uuid not null references brands(id) on delete cascade,
  label text not null,
  key_hash text not null unique,
  key_last4 text not null,
  created_by_operator_id uuid,
  created_at timestamptz not null default now(),
  last_used_at timestamptz,
  revoked_at timestamptz,
  unique (brand_id, id),
  foreign key (brand_id, created_by_operator_id) references operator_users(brand_id, id) on delete set null (created_by_operator_id)
);
create table if not exists menu_import_runs (
  id uuid primary key default gen_random_uuid(),
  brand_id uuid not null references brands(id) on delete cascade,
  api_key_id uuid references menu_api_keys(id) on delete set null,
  status text not null check (status in ('SUCCEEDED', 'REJECTED')),
  mode text not null default 'FULL' check (mode in ('FULL', 'PARTIAL')),
  categories integer not null default 0,
  option_groups integer not null default 0,
  items_created integer not null default 0,
  items_updated integer not null default 0,
  items_removed integer not null default 0,
  errors_jsonb jsonb not null default '[]'::jsonb,
  created_at timestamptz not null default now()
);
create index if not exists menu_import_runs_key_time_idx on menu_import_runs (api_key_id, created_at desc);
create index if not exists menu_import_runs_brand_time_idx on menu_import_runs (brand_id, created_at desc);
-- Only reachable through the functions below (no table access for app users).
alter table menu_api_keys enable row level security;
alter table menu_api_keys force row level security;
alter table menu_import_runs enable row level security;
alter table menu_import_runs force row level security;
revoke all on menu_api_keys, menu_import_runs from anon, authenticated;

-- ---------- photo storage ---------------------------------------------------------------
-- Public read (photos are shown to every customer); only that brand's HQ admins can write,
-- and only under their own brand folder: menu-images/<brand_id>/<file>.
insert into storage.buckets (id, name, public, file_size_limit, allowed_mime_types)
values ('menu-images', 'menu-images', true, 3145728, array['image/jpeg', 'image/png', 'image/webp'])
on conflict (id) do update set public = true, file_size_limit = excluded.file_size_limit, allowed_mime_types = excluded.allowed_mime_types;

create or replace function app.can_edit_menu_folder(p_name text) returns boolean
language plpgsql stable security definer set search_path = public, app as $$
declare v_folder text := split_part(coalesce(p_name, ''), '/', 1);
begin
  if v_folder !~ '^[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}$' then return false; end if;
  if coalesce(p_name, '') !~ '^[0-9a-f-]{36}/[A-Za-z0-9_-]{8,80}\.(jpg|png|webp)$' then return false; end if;
  return app.is_operator(v_folder::uuid, null, 'BRAND_HQ_ADMIN');
end $$;
revoke all on function app.can_edit_menu_folder(text) from public, anon;
grant execute on function app.can_edit_menu_folder(text) to authenticated;

drop policy if exists menu_images_select on storage.objects;
drop policy if exists menu_images_insert on storage.objects;
drop policy if exists menu_images_update on storage.objects;
drop policy if exists menu_images_delete on storage.objects;
-- (customers read photos through the public URL; this lets HQ list/delete its own files)
create policy menu_images_select on storage.objects for select to authenticated
  using (bucket_id = 'menu-images' and app.can_edit_menu_folder(name));
create policy menu_images_insert on storage.objects for insert to authenticated
  with check (bucket_id = 'menu-images' and app.can_edit_menu_folder(name));
create policy menu_images_update on storage.objects for update to authenticated
  using (bucket_id = 'menu-images' and app.can_edit_menu_folder(name))
  with check (bucket_id = 'menu-images' and app.can_edit_menu_folder(name));
create policy menu_images_delete on storage.objects for delete to authenticated
  using (bucket_id = 'menu-images' and app.can_edit_menu_folder(name));

-- ---------- shared validation ----------------------------------------------------------
-- US "Big 9" allergens, in the spelling the customer app's allergy filter uses.
create or replace function app.canonical_allergen(p text) returns text
language sql immutable set search_path = public, app as $$
  select case regexp_replace(lower(btrim(coalesce(p, ''))), 's$', '')
    when 'dairy' then 'Dairy' when 'milk' then 'Dairy' when 'egg' then 'Egg' when 'gluten' then 'Gluten'
    when 'wheat' then 'Gluten' when 'soy' then 'Soy' when 'sesame' then 'Sesame' when 'peanut' then 'Peanut'
    when 'tree nut' then 'Tree nut' when 'fish' then 'Fish' when 'shellfish' then 'Shellfish' else null end;
$$;

create or replace function app.menu_mode_guard(p_brand uuid, p_needed text) returns void
language plpgsql stable security definer set search_path = public, app as $$
declare v_mode text;
begin
  select menu_source into v_mode from brands where id = p_brand;
  if v_mode is distinct from p_needed then
    if p_needed = 'MANUAL' then
      raise exception 'Your menu comes from your POS through the menu API, so it can''t be edited here. Change it in your POS, or switch to the manual menu in Menu → Menu setup.';
    else
      raise exception 'This restaurant uses the manual menu. Switch to the API method in Menu → Menu setup first.';
    end if;
  end if;
end $$;

create or replace function app.default_menu_id(p_brand uuid) returns uuid
language plpgsql volatile security definer set search_path = public, app as $$
declare v_id uuid;
begin
  select id into v_id from menus where brand_id = p_brand and is_active order by name limit 1;
  if v_id is null then
    insert into menus (brand_id, name) values (p_brand, 'All day') returning id into v_id;
  end if;
  return v_id;
end $$;

-- Validates one item payload. Returns a list of problems (empty = fine) and, through p_clean,
-- the normalised values. Shared by the manual editor and the menu API so both follow one rule set.
create or replace function app.check_menu_item(p_brand uuid, p_item jsonb, p_path text, p_from_api boolean)
returns jsonb language plpgsql stable security definer set search_path = public, app as $$
declare errs jsonb := '[]'::jsonb; v text; n integer; a text; seen text[] := '{}'; v_diet text[];
  uuid_re constant text := '^[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}$';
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
  elsif jsonb_array_length(coalesce(p_item -> 'option_groups', '[]'::jsonb)) > 10 then
    errs := errs || to_jsonb(p || 'an item can have at most 10 option groups');
  end if;
  return errs;
end $$;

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
  if n < 1 or n > 20 then errs := errs || to_jsonb(p || 'needs 1 to 20 options'); end if;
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
    if coalesce(o ->> 'price_cents', '0') !~ '^\d{1,5}$' or coalesce((o ->> 'price_cents')::int, 0) > 10000 then
      errs := errs || to_jsonb(p || 'option prices must be 0 to 10000 cents');
    end if;
    if coalesce(o ->> 'is_default', o ->> 'default', 'false') = 'true' then defaults := defaults + 1; end if;
  end loop;
  if defaults > mx then errs := errs || to_jsonb(p || 'more options are pre-selected than max allows'); end if;
  return errs;
end $$;

-- ---------- read model for the Menu setup screen --------------------------------------
create or replace function public.op_menu_setup(p_store_id uuid) returns jsonb
language plpgsql stable security definer set search_path = public, app as $$
declare s stores; op operator_users; b brands; hq boolean;
begin
  select * into s from stores where id = p_store_id;
  op := app.require_operator(s.brand_id, s.id, 'SHIFT_LEAD');
  select * into b from brands where id = s.brand_id;
  hq := op.role = 'BRAND_HQ_ADMIN';
  return jsonb_build_object(
    'mode', b.menu_source, 'mode_changed_at', b.menu_source_changed_at, 'can_edit', hq, 'brand_id', b.id,
    'categories', (select coalesce(jsonb_agg(jsonb_build_object('id', g.id, 'name', g.name, 'sort', g.sort_order,
        'external_id', g.external_id,
        'items', (select count(*) from catalog_items i where i.menu_group_id = g.id and i.is_active)) order by g.sort_order, g.name), '[]'::jsonb)
      from menu_groups g where g.brand_id = b.id and g.is_active),
    'option_groups', (select coalesce(jsonb_agg(jsonb_build_object('id', g.id, 'name', g.name, 'min', g.min_selections,
        'max', g.max_selections, 'external_id', g.external_id,
        'used_by', (select count(*) from catalog_item_modifier_groups l join catalog_items i on i.id = l.catalog_item_id
                     where l.modifier_group_id = g.id and i.is_active),
        'options', (select coalesce(jsonb_agg(jsonb_build_object('id', o.id, 'name', o.name, 'price_cents', o.price_cents,
                      'is_default', o.is_default) order by o.sort_order, o.name), '[]'::jsonb)
                    from modifier_options o where o.modifier_group_id = g.id)) order by g.sort_order, g.name), '[]'::jsonb)
      from modifier_groups g where g.brand_id = b.id),
    'removed_items', (select coalesce(jsonb_agg(jsonb_build_object('id', i.id, 'name', i.name, 'art_key', i.art_key,
        'image_url', i.image_url, 'updated_at', i.updated_at) order by i.updated_at desc), '[]'::jsonb)
      from (select * from catalog_items where brand_id = b.id and not is_active order by updated_at desc limit 100) i),
    'api_keys', case when hq then (select coalesce(jsonb_agg(jsonb_build_object('id', k.id, 'label', k.label, 'last4', k.key_last4,
        'created_at', k.created_at, 'last_used_at', k.last_used_at, 'revoked_at', k.revoked_at) order by k.created_at desc), '[]'::jsonb)
      from menu_api_keys k where k.brand_id = b.id) else '[]'::jsonb end,
    'imports', (select coalesce(jsonb_agg(jsonb_build_object('id', r.id, 'status', r.status, 'mode', r.mode,
        'categories', r.categories, 'option_groups', r.option_groups, 'items_created', r.items_created,
        'items_updated', r.items_updated, 'items_removed', r.items_removed, 'errors', r.errors_jsonb,
        'created_at', r.created_at) order by r.created_at desc), '[]'::jsonb)
      from (select * from menu_import_runs where brand_id = b.id order by created_at desc limit 10) r),
    'pos', (select jsonb_build_object('provider', pi.provider, 'connection_status', pi.connection_status, 'environment', pi.environment)
              from pos_integrations pi where pi.store_id = s.id));
end $$;

-- ---------- choose the menu method (Brand HQ admin) ---------------------------------
create or replace function public.op_set_menu_source(p_store_id uuid, p_source text) returns jsonb
language plpgsql volatile security definer set search_path = public, app as $$
declare s stores; op operator_users; old text;
begin
  select * into s from stores where id = p_store_id;
  op := app.require_operator(s.brand_id, s.id, 'BRAND_HQ_ADMIN');
  if p_source not in ('POS_API', 'MANUAL') then raise exception 'Choose the API method or the manual menu.'; end if;
  select menu_source into old from brands where id = s.brand_id for update;
  if old = p_source then return jsonb_build_object('mode', p_source, 'changed', false); end if;
  update brands set menu_source = p_source, menu_source_changed_at = now() where id = s.brand_id;
  perform app.audit(s.brand_id, 'MENU_CHANGE', 'OPERATOR', op.id, 'brands', s.brand_id, 'INTERNAL',
    jsonb_build_object('menu_source', jsonb_build_object('from', old, 'to', p_source)));
  return jsonb_build_object('mode', p_source, 'changed', true);
end $$;

-- ---------- manual editor: items -------------------------------------------------------
create or replace function public.op_save_menu_item(p_store_id uuid, p_item jsonb) returns jsonb
language plpgsql volatile security definer set search_path = public, app as $$
declare s stores; op operator_users; errs jsonb; v_id uuid; v_group uuid; ci catalog_items; v_groups uuid[]; g text; n integer;
  uuid_re constant text := '^[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}$';
  v_allergens text[]; v_diet text[]; v_name text := btrim(coalesce(p_item ->> 'name', ''));
begin
  select * into s from stores where id = p_store_id;
  op := app.require_operator(s.brand_id, s.id, 'BRAND_HQ_ADMIN');
  perform app.menu_mode_guard(s.brand_id, 'MANUAL');
  errs := app.check_menu_item(s.brand_id, p_item, '', false);
  if jsonb_array_length(errs) > 0 then raise exception '%', upper(left(errs ->> 0, 1)) || substr(errs ->> 0, 2) || '.'; end if;

  if coalesce(p_item ->> 'category_id', '') !~ uuid_re then raise exception 'Pick a category.'; end if;
  select id into v_group from menu_groups where brand_id = s.brand_id and id = (p_item ->> 'category_id')::uuid and is_active;
  if v_group is null then raise exception 'That category no longer exists. Pick another one.'; end if;

  if p_item ? 'id' and p_item ->> 'id' is not null then
    if (p_item ->> 'id') !~ uuid_re then raise exception 'Item not found.'; end if;
    v_id := (p_item ->> 'id')::uuid;
    if not exists (select 1 from catalog_items where brand_id = s.brand_id and id = v_id) then raise exception 'Item not found.'; end if;
  end if;
  if exists (select 1 from catalog_items where brand_id = s.brand_id and is_active and lower(name) = lower(v_name)
               and id is distinct from v_id) then
    raise exception 'There is already an item called "%". Use a different name.', v_name;
  end if;

  v_groups := '{}';
  for g in select x from jsonb_array_elements_text(coalesce(p_item -> 'option_groups', '[]'::jsonb)) x loop
    if g !~ uuid_re or not exists (select 1 from modifier_groups where brand_id = s.brand_id and id = g::uuid) then
      raise exception 'One of the option groups no longer exists. Reopen the item and try again.';
    end if;
    if g::uuid <> all(v_groups) then v_groups := v_groups || g::uuid; end if;
  end loop;

  select coalesce(array_agg(distinct app.canonical_allergen(x)), '{}') into v_allergens
    from jsonb_array_elements_text(coalesce(p_item -> 'allergens', '[]'::jsonb)) x;
  select coalesce(array_agg(distinct x), '{}') into v_diet from jsonb_array_elements_text(coalesce(p_item -> 'diet', '[]'::jsonb)) x;
  if 'vg' = any(v_diet) and not 'v' = any(v_diet) then v_diet := v_diet || 'v'::text; end if;  -- vegan is also vegetarian

  if v_id is null then
    insert into catalog_items (brand_id, menu_group_id, name, description, base_price_cents, calories, art_key, image_url,
      dietary_tags, spice_level, allergens, promo_tag, prep_complexity_points, is_combo, sort_order, is_active)
    values (s.brand_id, v_group, v_name, btrim(p_item ->> 'description'), (p_item ->> 'price_cents')::int,
      coalesce((p_item ->> 'calories')::int, 0), coalesce(p_item ->> 'art', 'plate'), nullif(p_item ->> 'image_url', ''),
      v_diet, coalesce((p_item ->> 'spice')::int, 0), v_allergens, nullif(btrim(coalesce(p_item ->> 'tag', '')), ''),
      coalesce((p_item ->> 'prep')::int, 1), false,
      coalesce((select max(sort_order) + 1 from catalog_items where brand_id = s.brand_id), 1),
      coalesce((p_item ->> 'is_active')::boolean, true))
    returning * into ci;
  else
    update catalog_items set menu_group_id = v_group, name = v_name, description = btrim(p_item ->> 'description'),
      base_price_cents = (p_item ->> 'price_cents')::int, calories = coalesce((p_item ->> 'calories')::int, 0),
      art_key = coalesce(p_item ->> 'art', art_key), image_url = nullif(p_item ->> 'image_url', ''),
      dietary_tags = v_diet, spice_level = coalesce((p_item ->> 'spice')::int, 0), allergens = v_allergens,
      promo_tag = nullif(btrim(coalesce(p_item ->> 'tag', '')), ''), prep_complexity_points = coalesce((p_item ->> 'prep')::int, 1),
      is_active = coalesce((p_item ->> 'is_active')::boolean, is_active), updated_at = now()
     where brand_id = s.brand_id and id = v_id
    returning * into ci;
  end if;

  delete from catalog_item_modifier_groups where catalog_item_id = ci.id;
  insert into catalog_item_modifier_groups (brand_id, catalog_item_id, modifier_group_id, sort_order)
  select s.brand_id, ci.id, gid, ord from unnest(v_groups) with ordinality u(gid, ord);

  perform app.audit(s.brand_id, 'MENU_CHANGE', 'OPERATOR', op.id, 'catalog_items', ci.id, 'INTERNAL',
    jsonb_build_object('action', case when v_id is null then 'create_item' else 'update_item' end, 'name', ci.name,
      'price_cents', ci.base_price_cents, 'allergens', ci.allergens));
  return to_jsonb(ci);
end $$;

-- Remove from the menu. Items that were never ordered are deleted; ordered ones are archived
-- (order history keeps pointing at them) and can be restored.
create or replace function public.op_remove_menu_item(p_store_id uuid, p_item_id uuid) returns jsonb
language plpgsql volatile security definer set search_path = public, app as $$
declare s stores; op operator_users; ci catalog_items; v_reward text; v_offer text;
begin
  select * into s from stores where id = p_store_id;
  op := app.require_operator(s.brand_id, s.id, 'BRAND_HQ_ADMIN');
  perform app.menu_mode_guard(s.brand_id, 'MANUAL');
  select * into ci from catalog_items where brand_id = s.brand_id and id = p_item_id for update;
  if not found then raise exception 'Item not found.'; end if;
  select name into v_reward from loyalty_rewards where brand_id = s.brand_id and reward_item_id = ci.id and is_active limit 1;
  if v_reward is not null then raise exception 'This item is the reward "%". Turn that reward off in Menu → Rewards first.', v_reward; end if;
  select title into v_offer from promotional_campaigns where brand_id = s.brand_id and is_active
     and (bundle_item_id = ci.id or free_item_id = ci.id) limit 1;
  if v_offer is not null then raise exception 'This item is part of the offer "%". Turn that offer off first.', v_offer; end if;
  perform app.audit(s.brand_id, 'MENU_CHANGE', 'OPERATOR', op.id, 'catalog_items', ci.id, 'INTERNAL',
    jsonb_build_object('action', 'remove_item', 'name', ci.name));
  if exists (select 1 from order_items where catalog_item_id = ci.id) or exists (select 1 from loyalty_rewards where reward_item_id = ci.id)
     or exists (select 1 from promotional_campaigns where bundle_item_id = ci.id or free_item_id = ci.id) then
    update catalog_items set is_active = false, updated_at = now() where id = ci.id;
    return jsonb_build_object('removed', 'archived');
  end if;
  delete from catalog_items where id = ci.id;
  -- the app deletes the photo file through the Storage API (a SQL delete would leave the file behind)
  return jsonb_build_object('removed', 'deleted', 'image_url', ci.image_url);
end $$;

create or replace function public.op_restore_menu_item(p_store_id uuid, p_item_id uuid) returns jsonb
language plpgsql volatile security definer set search_path = public, app as $$
declare s stores; op operator_users; ci catalog_items;
begin
  select * into s from stores where id = p_store_id;
  op := app.require_operator(s.brand_id, s.id, 'BRAND_HQ_ADMIN');
  perform app.menu_mode_guard(s.brand_id, 'MANUAL');
  select * into ci from catalog_items where brand_id = s.brand_id and id = p_item_id;
  if not found then raise exception 'Item not found.'; end if;
  if exists (select 1 from catalog_items where brand_id = s.brand_id and is_active and lower(name) = lower(ci.name) and id <> ci.id) then
    raise exception 'There is already an item called "%" on the menu.', ci.name;
  end if;
  update menu_groups set is_active = true where id = ci.menu_group_id;
  update catalog_items set is_active = true, updated_at = now() where id = ci.id returning * into ci;
  perform app.audit(s.brand_id, 'MENU_CHANGE', 'OPERATOR', op.id, 'catalog_items', ci.id, 'INTERNAL',
    jsonb_build_object('action', 'restore_item', 'name', ci.name));
  return to_jsonb(ci);
end $$;

-- ---------- manual editor: categories ---------------------------------------------------
create or replace function public.op_save_menu_category(p_store_id uuid, p_category jsonb) returns jsonb
language plpgsql volatile security definer set search_path = public, app as $$
declare s stores; op operator_users; v_name text := btrim(coalesce(p_category ->> 'name', '')); g menu_groups; v_id uuid;
begin
  select * into s from stores where id = p_store_id;
  op := app.require_operator(s.brand_id, s.id, 'BRAND_HQ_ADMIN');
  perform app.menu_mode_guard(s.brand_id, 'MANUAL');
  if length(v_name) < 2 or length(v_name) > 40 then raise exception 'Category names must be 2–40 characters.'; end if;
  if coalesce(p_category ->> 'id', '') ~ '^[0-9a-f-]{36}$' then v_id := (p_category ->> 'id')::uuid; end if;
  if exists (select 1 from menu_groups where brand_id = s.brand_id and is_active and lower(name) = lower(v_name) and id is distinct from v_id) then
    raise exception 'There is already a category called "%".', v_name;
  end if;
  if v_id is not null then
    update menu_groups set name = v_name where brand_id = s.brand_id and id = v_id returning * into g;
    if not found then raise exception 'Category not found.'; end if;
  else
    -- bring back a hidden category with the same name rather than making a twin
    update menu_groups set is_active = true, name = v_name
     where id = (select id from menu_groups where brand_id = s.brand_id and not is_active and lower(name) = lower(v_name) limit 1)
    returning * into g;
    if g.id is null then
      insert into menu_groups (brand_id, menu_id, name, sort_order)
      values (s.brand_id, app.default_menu_id(s.brand_id), v_name,
              coalesce((select max(sort_order) + 1 from menu_groups where brand_id = s.brand_id), 1))
      returning * into g;
    end if;
  end if;
  perform app.audit(s.brand_id, 'MENU_CHANGE', 'OPERATOR', op.id, 'menu_groups', g.id, 'INTERNAL',
    jsonb_build_object('action', 'save_category', 'name', g.name));
  return to_jsonb(g);
end $$;

create or replace function public.op_reorder_menu_categories(p_store_id uuid, p_ids uuid[]) returns jsonb
language plpgsql volatile security definer set search_path = public, app as $$
declare s stores; op operator_users;
begin
  select * into s from stores where id = p_store_id;
  op := app.require_operator(s.brand_id, s.id, 'BRAND_HQ_ADMIN');
  perform app.menu_mode_guard(s.brand_id, 'MANUAL');
  update menu_groups g set sort_order = u.ord from unnest(p_ids) with ordinality u(id, ord)
   where g.brand_id = s.brand_id and g.id = u.id;
  return jsonb_build_object('ok', true);
end $$;

create or replace function public.op_remove_menu_category(p_store_id uuid, p_category_id uuid) returns jsonb
language plpgsql volatile security definer set search_path = public, app as $$
declare s stores; op operator_users; g menu_groups; n integer;
begin
  select * into s from stores where id = p_store_id;
  op := app.require_operator(s.brand_id, s.id, 'BRAND_HQ_ADMIN');
  perform app.menu_mode_guard(s.brand_id, 'MANUAL');
  select * into g from menu_groups where brand_id = s.brand_id and id = p_category_id;
  if not found then raise exception 'Category not found.'; end if;
  select count(*) into n from catalog_items where menu_group_id = g.id and is_active;
  if n > 0 then raise exception 'Move or remove the % item(s) in "%" first.', n, g.name; end if;
  perform app.audit(s.brand_id, 'MENU_CHANGE', 'OPERATOR', op.id, 'menu_groups', g.id, 'INTERNAL',
    jsonb_build_object('action', 'remove_category', 'name', g.name));
  if exists (select 1 from catalog_items where menu_group_id = g.id) then
    update menu_groups set is_active = false where id = g.id;   -- keeps removed items' history intact
    return jsonb_build_object('removed', 'hidden');
  end if;
  delete from menu_groups where id = g.id;
  return jsonb_build_object('removed', 'deleted');
end $$;

-- ---------- manual editor: option groups -----------------------------------------------
create or replace function public.op_save_option_group(p_store_id uuid, p_group jsonb) returns jsonb
language plpgsql volatile security definer set search_path = public, app as $$
declare s stores; op operator_users; errs jsonb; mg modifier_groups; v_id uuid; o jsonb; ord integer := 0; keep uuid[] := '{}'; v_opt uuid;
begin
  select * into s from stores where id = p_store_id;
  op := app.require_operator(s.brand_id, s.id, 'BRAND_HQ_ADMIN');
  perform app.menu_mode_guard(s.brand_id, 'MANUAL');
  errs := app.check_option_group(p_group, '');
  if jsonb_array_length(errs) > 0 then raise exception '%', upper(left(errs ->> 0, 1)) || substr(errs ->> 0, 2) || '.'; end if;
  if coalesce(p_group ->> 'id', '') ~ '^[0-9a-f-]{36}$' then v_id := (p_group ->> 'id')::uuid; end if;
  if v_id is not null then
    update modifier_groups set name = btrim(p_group ->> 'name'), min_selections = coalesce((p_group ->> 'min')::int, 0),
      max_selections = coalesce((p_group ->> 'max')::int, 1)
     where brand_id = s.brand_id and id = v_id returning * into mg;
    if not found then raise exception 'Option group not found.'; end if;
  else
    insert into modifier_groups (brand_id, name, min_selections, max_selections, sort_order)
    values (s.brand_id, btrim(p_group ->> 'name'), coalesce((p_group ->> 'min')::int, 0), coalesce((p_group ->> 'max')::int, 1),
            coalesce((select max(sort_order) + 1 from modifier_groups where brand_id = s.brand_id), 1))
    returning * into mg;
  end if;
  for o in select value from jsonb_array_elements(p_group -> 'options') loop
    ord := ord + 1;
    v_opt := null;
    if coalesce(o ->> 'id', '') ~ '^[0-9a-f-]{36}$' then
      update modifier_options set name = btrim(o ->> 'name'), price_cents = coalesce((o ->> 'price_cents')::int, 0),
        is_default = coalesce((o ->> 'is_default')::boolean, false), sort_order = ord
       where modifier_group_id = mg.id and id = (o ->> 'id')::uuid returning id into v_opt;
    end if;
    if v_opt is null then
      insert into modifier_options (brand_id, modifier_group_id, name, price_cents, is_default, sort_order)
      values (s.brand_id, mg.id, btrim(o ->> 'name'), coalesce((o ->> 'price_cents')::int, 0),
              coalesce((o ->> 'is_default')::boolean, false), ord)
      returning id into v_opt;
    end if;
    keep := keep || v_opt;
  end loop;
  delete from modifier_options where modifier_group_id = mg.id and id <> all(keep);
  perform app.audit(s.brand_id, 'MENU_CHANGE', 'OPERATOR', op.id, 'modifier_groups', mg.id, 'INTERNAL',
    jsonb_build_object('action', 'save_option_group', 'name', mg.name));
  return to_jsonb(mg);
end $$;

create or replace function public.op_remove_option_group(p_store_id uuid, p_group_id uuid) returns jsonb
language plpgsql volatile security definer set search_path = public, app as $$
declare s stores; op operator_users; mg modifier_groups; n integer;
begin
  select * into s from stores where id = p_store_id;
  op := app.require_operator(s.brand_id, s.id, 'BRAND_HQ_ADMIN');
  perform app.menu_mode_guard(s.brand_id, 'MANUAL');
  select * into mg from modifier_groups where brand_id = s.brand_id and id = p_group_id;
  if not found then raise exception 'Option group not found.'; end if;
  select count(*) into n from catalog_item_modifier_groups l join catalog_items i on i.id = l.catalog_item_id
   where l.modifier_group_id = mg.id and i.is_active;
  if n > 0 then raise exception '"%" is used by % item(s). Take it off those items first.', mg.name, n; end if;
  delete from modifier_groups where id = mg.id;
  perform app.audit(s.brand_id, 'MENU_CHANGE', 'OPERATOR', op.id, 'modifier_groups', mg.id, 'INTERNAL',
    jsonb_build_object('action', 'remove_option_group', 'name', mg.name));
  return jsonb_build_object('removed', 'deleted');
end $$;

-- ---------- API method: keys --------------------------------------------------------------
create or replace function public.op_create_menu_api_key(p_store_id uuid, p_label text) returns jsonb
language plpgsql volatile security definer set search_path = public, app, extensions as $$
declare s stores; op operator_users; v_key text; k menu_api_keys; v_label text := btrim(coalesce(p_label, ''));
begin
  select * into s from stores where id = p_store_id;
  op := app.require_operator(s.brand_id, s.id, 'BRAND_HQ_ADMIN');
  if length(v_label) < 2 or length(v_label) > 40 then raise exception 'Name the key (2–40 characters), for example "Toast" or "Our POS".'; end if;
  if (select count(*) from menu_api_keys where brand_id = s.brand_id and revoked_at is null) >= 5 then
    raise exception 'You already have 5 active keys. Revoke one first.';
  end if;
  v_key := 'pipmenu_' || encode(gen_random_bytes(24), 'hex');
  insert into menu_api_keys (brand_id, label, key_hash, key_last4, created_by_operator_id)
  values (s.brand_id, v_label, app.sha256_hex(v_key), right(v_key, 4), op.id) returning * into k;
  perform app.audit(s.brand_id, 'MENU_CHANGE', 'OPERATOR', op.id, 'menu_api_keys', k.id, 'INTERNAL',
    jsonb_build_object('action', 'create_api_key', 'label', v_label, 'last4', k.key_last4));
  return jsonb_build_object('id', k.id, 'label', k.label, 'key', v_key, 'last4', k.key_last4);
end $$;

create or replace function public.op_revoke_menu_api_key(p_store_id uuid, p_key_id uuid) returns jsonb
language plpgsql volatile security definer set search_path = public, app as $$
declare s stores; op operator_users; k menu_api_keys;
begin
  select * into s from stores where id = p_store_id;
  op := app.require_operator(s.brand_id, s.id, 'BRAND_HQ_ADMIN');
  update menu_api_keys set revoked_at = coalesce(revoked_at, now()) where brand_id = s.brand_id and id = p_key_id returning * into k;
  if not found then raise exception 'Key not found.'; end if;
  perform app.audit(s.brand_id, 'MENU_CHANGE', 'OPERATOR', op.id, 'menu_api_keys', k.id, 'INTERNAL',
    jsonb_build_object('action', 'revoke_api_key', 'label', k.label, 'last4', k.key_last4));
  return jsonb_build_object('revoked', true);
end $$;

-- ---------- API method: import ------------------------------------------------------------
-- Validates the whole payload first; nothing is changed unless every part is valid.
create or replace function app.import_menu(p_brand uuid, p_menu jsonb) returns jsonb
language plpgsql volatile security definer set search_path = public, app as $$
declare errs jsonb := '[]'::jsonb; v_mode text; c jsonb; g jsonb; o jsonb; it jsonb; i integer; j integer;
  cat_ids text[] := '{}'; grp_ids text[] := '{}'; item_ids text[] := '{}'; v text; x text;
  id_re constant text := '^[A-Za-z0-9._:-]{1,64}$';
  v_menu uuid; v_cat uuid; v_grp uuid; v_opt uuid; keep uuid[]; v_item uuid; inserted boolean;
  n_cat integer := 0; n_grp integer := 0; n_new integer := 0; n_upd integer := 0; n_rm integer := 0;
  v_allergens text[]; v_diet text[]; v_links uuid[];
begin
  if jsonb_typeof(p_menu) <> 'object' then
    return jsonb_build_object('ok', false, 'errors', jsonb_build_array('The body must be a JSON object with categories and items.'));
  end if;
  v_mode := upper(coalesce(p_menu ->> 'mode', 'full'));
  if v_mode not in ('FULL', 'PARTIAL') then errs := errs || to_jsonb('mode must be "full" or "partial"'::text); end if;

  -- categories
  if jsonb_typeof(p_menu -> 'categories') <> 'array' then
    errs := errs || to_jsonb('categories must be a list'::text);
  elsif jsonb_array_length(p_menu -> 'categories') > 50 then
    errs := errs || to_jsonb('at most 50 categories'::text);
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
    elsif jsonb_array_length(p_menu -> 'option_groups') > 100 then errs := errs || to_jsonb('at most 100 option groups'::text);
    else
      i := 0;
      for g in select value from jsonb_array_elements(p_menu -> 'option_groups') loop
        i := i + 1; v := coalesce(g ->> 'id', '');
        if v !~ id_re then errs := errs || to_jsonb(format('option_groups[%s]: id must be 1–64 letters, numbers or . _ : -', i));
        elsif v = any(grp_ids) then errs := errs || to_jsonb(format('option_groups[%s]: id "%s" is used twice', i, v));
        end if;
        grp_ids := grp_ids || v;
        errs := errs || app.check_option_group(g, format('option_groups[%s]', i));
        if jsonb_typeof(g -> 'options') = 'array' then
          j := 0; item_ids := '{}';
          for o in select value from jsonb_array_elements(g -> 'options') loop
            j := j + 1; x := coalesce(o ->> 'id', '');
            if x !~ id_re then errs := errs || to_jsonb(format('option_groups[%s].options[%s]: id must be 1–64 letters, numbers or . _ : -', i, j));
            elsif x = any(item_ids) then errs := errs || to_jsonb(format('option_groups[%s].options[%s]: id "%s" is used twice', i, j, x));
            end if;
            item_ids := item_ids || x;
          end loop;
        end if;
      end loop;
    end if;
  end if;

  -- items
  item_ids := '{}';
  if jsonb_typeof(p_menu -> 'items') <> 'array' then
    errs := errs || to_jsonb('items must be a list'::text);
  elsif jsonb_array_length(p_menu -> 'items') > 500 then
    errs := errs || to_jsonb('at most 500 items'::text);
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
    insert into modifier_groups (brand_id, name, min_selections, max_selections, external_id)
    values (p_brand, btrim(g ->> 'name'), coalesce((g ->> 'min')::int, 0), coalesce((g ->> 'max')::int, 1), g ->> 'id')
    on conflict (brand_id, external_id) where external_id is not null
      do update set name = excluded.name, min_selections = excluded.min_selections, max_selections = excluded.max_selections
    returning id into v_grp;
    keep := '{}'; j := 0;
    for o in select value from jsonb_array_elements(g -> 'options') loop
      j := j + 1;
      insert into modifier_options (brand_id, modifier_group_id, name, price_cents, is_default, sort_order, external_id)
      values (p_brand, v_grp, btrim(o ->> 'name'), coalesce((o ->> 'price_cents')::int, 0),
              coalesce((o ->> 'default')::boolean, (o ->> 'is_default')::boolean, false), j, o ->> 'id')
      on conflict (modifier_group_id, external_id) where external_id is not null
        do update set name = excluded.name, price_cents = excluded.price_cents, is_default = excluded.is_default, sort_order = excluded.sort_order
      returning id into v_opt;
      keep := keep || v_opt;
    end loop;
    delete from modifier_options where modifier_group_id = v_grp and id <> all(keep);
    n_grp := n_grp + 1;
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
      dietary_tags, spice_level, allergens, promo_tag, prep_complexity_points, pos_reference_code, sort_order, is_active)
    values (p_brand, v_cat, btrim(it ->> 'name'), btrim(coalesce(it ->> 'description', '')), (it ->> 'price_cents')::int,
      coalesce((it ->> 'calories')::int, 0), coalesce(it ->> 'art', 'plate'), nullif(it ->> 'image_url', ''), v_diet,
      coalesce((it ->> 'spice')::int, 0), v_allergens, nullif(btrim(coalesce(it ->> 'tag', '')), ''),
      coalesce((it ->> 'prep')::int, 1), it ->> 'id', i, coalesce((it ->> 'available')::boolean, true))
    on conflict (brand_id, pos_reference_code) where pos_reference_code is not null do update set
      menu_group_id = excluded.menu_group_id, name = excluded.name, description = excluded.description,
      base_price_cents = excluded.base_price_cents, calories = excluded.calories,
      art_key = case when it ? 'art' then excluded.art_key else catalog_items.art_key end,
      image_url = excluded.image_url, dietary_tags = excluded.dietary_tags, spice_level = excluded.spice_level,
      allergens = excluded.allergens, promo_tag = excluded.promo_tag, prep_complexity_points = excluded.prep_complexity_points,
      sort_order = excluded.sort_order, is_active = excluded.is_active, updated_at = now()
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

-- PUBLIC ENDPOINT:  POST {SUPABASE_URL}/rest/v1/rpc/menu_api_import
--   headers: apikey: <publishable key>, Content-Type: application/json
--   body:    {"p_api_key": "pipmenu_…", "p_menu": { "mode": "full", "categories": [...], "option_groups": [...], "items": [...] }}
-- Without a valid, unrevoked key it does nothing. Limits: 1 MB body, 30 imports per key per hour.
create or replace function public.menu_api_import(p_api_key text, p_menu jsonb) returns jsonb
language plpgsql volatile security definer set search_path = public, app, extensions as $$
declare k menu_api_keys; v_mode text; r jsonb; v_status text;
begin
  if coalesce(p_api_key, '') !~ '^pipmenu_[0-9a-f]{48}$' then
    return jsonb_build_object('ok', false, 'errors', jsonb_build_array('Missing or malformed API key.'));
  end if;
  select * into k from menu_api_keys where key_hash = app.sha256_hex(p_api_key) and revoked_at is null for update;
  if not found then return jsonb_build_object('ok', false, 'errors', jsonb_build_array('This API key is not valid or was revoked.')); end if;
  if (select count(*) from menu_import_runs where api_key_id = k.id and created_at > now() - interval '1 hour') >= 30 then
    return jsonb_build_object('ok', false, 'errors', jsonb_build_array('Too many imports with this key in the last hour (limit 30). Try again later.'));
  end if;
  update menu_api_keys set last_used_at = now() where id = k.id;
  v_mode := case when upper(coalesce(p_menu ->> 'mode', 'full')) = 'PARTIAL' then 'PARTIAL' else 'FULL' end;
  if pg_column_size(p_menu) > 1048576 then
    r := jsonb_build_object('ok', false, 'errors', jsonb_build_array('The menu is larger than 1 MB. Send it in parts with "mode": "partial".'));
  elsif (select menu_source from brands where id = k.brand_id) <> 'POS_API' then
    r := jsonb_build_object('ok', false, 'errors', jsonb_build_array(
      'This restaurant uses the manual menu, so imports are switched off. An admin can switch to the API method in the restaurant app (Menu → Menu setup).'));
  else
    r := app.import_menu(k.brand_id, p_menu);
  end if;
  v_status := case when (r ->> 'ok')::boolean then 'SUCCEEDED' else 'REJECTED' end;
  insert into menu_import_runs (brand_id, api_key_id, status, mode, categories, option_groups, items_created, items_updated, items_removed, errors_jsonb)
  values (k.brand_id, k.id, v_status, v_mode, coalesce((r ->> 'categories')::int, 0), coalesce((r ->> 'option_groups')::int, 0),
    coalesce((r ->> 'items_created')::int, 0), coalesce((r ->> 'items_updated')::int, 0), coalesce((r ->> 'items_removed')::int, 0),
    coalesce(r -> 'errors', '[]'::jsonb));
  return r;
end $$;

-- ---------- rewards: HQ can add rewards from the app ------------------------------------
create or replace function public.op_add_reward(p_brand_id uuid, p_reward jsonb) returns jsonb
language plpgsql volatile security definer set search_path = public, app as $$
declare op operator_users; lp loyalty_programs; ci catalog_items; rw loyalty_rewards; v_name text := btrim(coalesce(p_reward ->> 'name', ''));
  v_cost integer; v_tier text := upper(coalesce(p_reward ->> 'required_tier', 'MEMBER'));
begin
  op := app.require_operator(p_brand_id, null, 'BRAND_HQ_ADMIN');
  select * into lp from loyalty_programs where brand_id = p_brand_id and is_active limit 1;
  if not found then raise exception 'There is no active loyalty program.'; end if;
  if length(v_name) < 2 or length(v_name) > 40 then raise exception 'Reward names must be 2–40 characters.'; end if;
  if coalesce(p_reward ->> 'points_cost', '') !~ '^\d{2,6}$' then raise exception 'Points must be a whole number from 10 to 100000.'; end if;
  v_cost := (p_reward ->> 'points_cost')::int;
  if v_cost < 10 or v_cost > 100000 then raise exception 'Points must be a whole number from 10 to 100000.'; end if;
  if v_tier not in ('MEMBER', 'SILVER', 'GOLD', 'VIP') then raise exception 'Unknown member level.'; end if;
  if coalesce(p_reward ->> 'item_id', '') !~ '^[0-9a-f-]{36}$' then raise exception 'Pick the menu item the guest gets.'; end if;
  select * into ci from catalog_items where brand_id = p_brand_id and id = (p_reward ->> 'item_id')::uuid and is_active;
  if not found then raise exception 'Pick an item that is on the menu.'; end if;
  insert into loyalty_rewards (brand_id, program_id, name, reward_item_id, points_cost, required_tier, sort_order)
  values (p_brand_id, lp.id, v_name, ci.id, v_cost, v_tier,
          coalesce((select max(sort_order) + 1 from loyalty_rewards where program_id = lp.id), 1))
  returning * into rw;
  perform app.audit(p_brand_id, 'LOYALTY_ADJUST', 'OPERATOR', op.id, 'loyalty_rewards', rw.id, 'INTERNAL',
    jsonb_build_object('action', 'add_reward', 'name', v_name, 'points_cost', v_cost, 'item', ci.name));
  return to_jsonb(rw);
end $$;

-- ---------- data fixes -------------------------------------------------------------------
-- Allergen spelling must match the customer filter ("Tree nuts" slipped past "tree nut").
update catalog_items set allergens = (select coalesce(array_agg(distinct coalesce(app.canonical_allergen(a), a)), '{}') from unnest(allergens) a)
 where exists (select 1 from unnest(allergens) a where app.canonical_allergen(a) is distinct from a);
-- The second demo brand shows the manual method; Pip's keeps the (simulated) Toast POS.
update brands set menu_source = 'MANUAL', menu_source_changed_at = now() where slug = 'burger-bros' and menu_source <> 'MANUAL';

-- ---------- existing functions, updated for the menu method and photos ----------------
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
      from menu_groups g join menus m on m.id = g.menu_id where g.brand_id = p_brand_id and m.is_active and g.is_active),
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
                    where r.program_id = lp.id and r.is_active and ci.is_active))
      from loyalty_programs lp where lp.brand_id = p_brand_id and lp.is_active),
    'flags', (select coalesce(jsonb_object_agg(f.flag_key, f.is_enabled), '{}'::jsonb) from feature_flags f where f.brand_id = p_brand_id),
    'me', case when v_customer is null then null else public.my_profile(p_brand_id) end,
    'server_time', now());
  return result;
end $$;

create or replace function public.op_menu(p_store_id uuid) returns jsonb
language plpgsql stable security definer set search_path = public, app as $$
declare s stores; op operator_users;
begin
  select * into s from stores where id = p_store_id;
  op := app.require_operator(s.brand_id, s.id, 'KITCHEN_STAFF');
  return jsonb_build_object(
    'role', op.role,
    'menu_source', (select menu_source from brands where id = s.brand_id),
    'groups', (select coalesce(jsonb_agg(jsonb_build_object('id', g.id, 'name', g.name) order by g.sort_order), '[]'::jsonb)
                 from menu_groups g join menus m on m.id = g.menu_id where g.brand_id = s.brand_id and m.is_active and g.is_active),
    'items', (select coalesce(jsonb_agg(jsonb_build_object(
        'id', ci.id, 'group_id', ci.menu_group_id, 'name', ci.name, 'description', ci.description, 'art_key', ci.art_key, 'image_url', ci.image_url,
        'base_price_cents', ci.base_price_cents, 'price_cents', coalesce(ov.price_override_cents, ci.base_price_cents),
        'price_override_cents', ov.price_override_cents, 'calories', ci.calories, 'dietary_tags', ci.dietary_tags,
        'spice_level', ci.spice_level, 'allergens', ci.allergens, 'promo_tag', ci.promo_tag, 'is_combo', ci.is_combo,
        'pos_reference_code', ci.pos_reference_code, 'prep', ci.prep_complexity_points,
        'option_group_ids', (select coalesce(jsonb_agg(l.modifier_group_id order by l.sort_order), '[]'::jsonb)
                               from catalog_item_modifier_groups l where l.catalog_item_id = ci.id),
        'stock_status', coalesce(ov.stock_status, 'IN_STOCK'), 'quantity', ov.quantity,
        'is_visible', coalesce(ov.is_visible, true), 'is_secret_menu', coalesce(ov.is_secret_menu, false))
        order by ci.sort_order), '[]'::jsonb)
      from catalog_items ci left join catalog_item_overlays ov on ov.catalog_item_id = ci.id and ov.store_id = s.id
     where ci.brand_id = s.brand_id and ci.is_active),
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

create or replace function app.pos_handoff(p_order uuid) returns boolean
language plpgsql security definer set search_path = public, app as $$
declare o orders; pi pos_integrations; bad text; s stores;
begin
  select * into o from orders where id = p_order for update;
  select * into s from stores where id = o.store_id;
  select * into pi from pos_integrations where store_id = o.store_id;
  -- A restaurant on the manual menu has no POS in the loop: orders go straight to the in-app kitchen board.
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

-- ---------- store-level item changes only ---------------------------------------------------
-- Menu details (name, description, base price, allergens, photos, POS code…) now change only through the
-- brand's chosen method: the manual editor (op_save_menu_item) or the menu API. Each store can still set
-- its own price and hide an item; stock is op_set_stock.
create or replace function public.op_update_item(p_store_id uuid, p_item_id uuid, p_patch jsonb) returns jsonb
language plpgsql volatile security definer set search_path = public, app as $$
declare s stores; op operator_users; ci catalog_items; k text; v_price integer; v_mode text;
begin
  select * into s from stores where id = p_store_id;
  op := app.require_operator(s.brand_id, s.id, 'STORE_MANAGER');
  select * into ci from catalog_items where brand_id = s.brand_id and id = p_item_id;
  if not found then raise exception 'Item not found'; end if;
  for k in select jsonb_object_keys(coalesce(p_patch, '{}'::jsonb)) loop
    if k not in ('store_price_cents', 'is_visible') then
      select menu_source into v_mode from brands where id = s.brand_id;
      raise exception '%', case when v_mode = 'MANUAL'
        then 'Item details are changed by Brand HQ in Menu → item → Edit item.'
        else 'Item details come from your POS through the menu API. Change them in your POS.' end;
    end if;
  end loop;
  if p_patch ? 'store_price_cents' and jsonb_typeof(p_patch -> 'store_price_cents') <> 'null' then
    if coalesce(p_patch ->> 'store_price_cents', '') !~ '^\d{1,6}$' or (p_patch ->> 'store_price_cents')::int > 100000 then
      raise exception 'Enter a price from $0 to $1000.';
    end if;
    v_price := (p_patch ->> 'store_price_cents')::int;
    if v_price = ci.base_price_cents then v_price := null; end if;   -- same as the menu price: no override
  end if;
  insert into catalog_item_overlays (brand_id, store_id, catalog_item_id, price_override_cents, is_visible, updated_by_operator_id)
  values (s.brand_id, s.id, ci.id, v_price, coalesce((p_patch ->> 'is_visible')::boolean, true), op.id)
  on conflict (brand_id, store_id, catalog_item_id) do update set
    price_override_cents = case when p_patch ? 'store_price_cents' then v_price else catalog_item_overlays.price_override_cents end,
    is_visible = coalesce((p_patch ->> 'is_visible')::boolean, catalog_item_overlays.is_visible), updated_by_operator_id = op.id;
  return (select to_jsonb(x) from catalog_items x where id = ci.id);
end $$;

-- ---------- grants -------------------------------------------------------------------------
revoke all on function public.op_menu_setup(uuid), public.op_set_menu_source(uuid, text), public.op_save_menu_item(uuid, jsonb),
  public.op_remove_menu_item(uuid, uuid), public.op_restore_menu_item(uuid, uuid), public.op_save_menu_category(uuid, jsonb),
  public.op_reorder_menu_categories(uuid, uuid[]), public.op_remove_menu_category(uuid, uuid), public.op_save_option_group(uuid, jsonb),
  public.op_remove_option_group(uuid, uuid), public.op_create_menu_api_key(uuid, text), public.op_revoke_menu_api_key(uuid, uuid),
  public.op_add_reward(uuid, jsonb), public.menu_api_import(text, jsonb) from public, anon, authenticated;
grant execute on function public.op_menu_setup(uuid), public.op_set_menu_source(uuid, text), public.op_save_menu_item(uuid, jsonb),
  public.op_remove_menu_item(uuid, uuid), public.op_restore_menu_item(uuid, uuid), public.op_save_menu_category(uuid, jsonb),
  public.op_reorder_menu_categories(uuid, uuid[]), public.op_remove_menu_category(uuid, uuid), public.op_save_option_group(uuid, jsonb),
  public.op_remove_option_group(uuid, uuid), public.op_create_menu_api_key(uuid, text), public.op_revoke_menu_api_key(uuid, uuid),
  public.op_add_reward(uuid, jsonb) to authenticated;
-- the import endpoint is called by the restaurant's POS/server with the publishable key; the menu API key is the real credential
grant execute on function public.menu_api_import(text, jsonb) to anon, authenticated;
revoke all on function app.check_menu_item(uuid, jsonb, text, boolean), app.check_option_group(jsonb, text), app.import_menu(uuid, jsonb),
  app.menu_mode_guard(uuid, text), app.default_menu_id(uuid), app.canonical_allergen(text) from public, anon, authenticated;

-- =============================================================================
-- TEAM: managers add their staff from the app (invite code), and set opening hours
-- =============================================================================
alter table operator_users add column if not exists invite_code_hash text;
alter table operator_users add column if not exists invite_expires_at timestamptz;
alter table operator_users add column if not exists invited_by_operator_id uuid;

-- who may give which role
create or replace function app.can_assign_role(p_actor text, p_role text) returns boolean
language sql immutable set search_path = public, app as $$
  select case p_actor
    when 'BRAND_HQ_ADMIN' then p_role in ('BRAND_HQ_ADMIN', 'STORE_MANAGER', 'SHIFT_LEAD', 'KITCHEN_STAFF', 'CURBSIDE_RUNNER')
    when 'STORE_MANAGER' then p_role in ('SHIFT_LEAD', 'KITCHEN_STAFF', 'CURBSIDE_RUNNER')
    else false end;
$$;

create or replace function public.op_team(p_store_id uuid) returns jsonb
language plpgsql stable security definer set search_path = public, app as $$
declare s stores; op operator_users;
begin
  select * into s from stores where id = p_store_id;
  op := app.require_operator(s.brand_id, s.id, 'SHIFT_LEAD');
  return jsonb_build_object('my_role', op.role, 'my_id', op.id,
    'can_add', (select coalesce(jsonb_agg(r), '[]'::jsonb) from unnest(array['BRAND_HQ_ADMIN', 'STORE_MANAGER', 'SHIFT_LEAD', 'KITCHEN_STAFF', 'CURBSIDE_RUNNER']) r
                 where app.can_assign_role(op.role, r)),
    'members', (select coalesce(jsonb_agg(jsonb_build_object('id', u.id, 'name', u.display_name, 'email', u.email, 'role', u.role,
        'all_stores', u.store_id is null, 'pending', u.auth_user_id is null,
        'invite_expired', u.auth_user_id is null and coalesce(u.invite_expires_at, now()) <= now(),
        'can_remove', u.id <> op.id and app.can_assign_role(op.role, u.role))
        order by (u.auth_user_id is null), case u.role when 'BRAND_HQ_ADMIN' then 0 when 'STORE_MANAGER' then 1 when 'SHIFT_LEAD' then 2 else 3 end, u.display_name), '[]'::jsonb)
      from operator_users u where u.brand_id = s.brand_id and (u.store_id = s.id or u.store_id is null) and u.is_active));
end $$;

-- Adds (or re-invites) a team member and returns a one-time invite code. The person creates an
-- account with the same email in the restaurant app and enters the code. Email + code must both match.
create or replace function public.op_add_staff(p_store_id uuid, p_member jsonb) returns jsonb
language plpgsql volatile security definer set search_path = public, app, extensions as $$
declare s stores; op operator_users; u operator_users; v_email text := lower(btrim(coalesce(p_member ->> 'email', '')));
  v_name text := btrim(coalesce(p_member ->> 'name', '')); v_role text := upper(coalesce(p_member ->> 'role', ''));
  v_code text; alphabet constant text := 'ABCDEFGHJKLMNPQRSTUVWXYZ23456789'; b bytea; i integer;
begin
  select * into s from stores where id = p_store_id;
  op := app.require_operator(s.brand_id, s.id, 'STORE_MANAGER');
  if v_email !~ '^[^@\s]+@[^@\s]+\.[^@\s]+$' or length(v_email) > 200 then raise exception 'Enter a valid email address.'; end if;
  if length(v_name) < 2 or length(v_name) > 60 then raise exception 'Enter their name (2–60 characters).'; end if;
  if not app.can_assign_role(op.role, v_role) then raise exception 'FORBIDDEN: you can''t give the % role.', lower(replace(v_role, '_', ' ')); end if;
  select * into u from operator_users where brand_id = s.brand_id and lower(email) = v_email for update;
  if found and u.is_active and u.auth_user_id is not null then
    raise exception '% is already on the team.', v_email;
  end if;
  if found and u.is_active and not app.can_assign_role(op.role, u.role) then
    raise exception 'FORBIDDEN: that person was invited with a role you can''t change.';
  end if;
  b := gen_random_bytes(8); v_code := '';
  for i in 0..7 loop v_code := v_code || substr(alphabet, (get_byte(b, i) % 32) + 1, 1); end loop;
  if u.id is null then
    insert into operator_users (brand_id, store_id, display_name, email, role, is_active, invite_code_hash, invite_expires_at, invited_by_operator_id)
    values (s.brand_id, case when v_role = 'BRAND_HQ_ADMIN' then null else s.id end, v_name, v_email, v_role, true,
            app.sha256_hex(v_code), now() + interval '7 days', op.id)
    returning * into u;
  else
    -- re-invite (pending, or someone who left): their old account link is dropped until they accept again
    update operator_users set display_name = v_name, role = v_role, store_id = case when v_role = 'BRAND_HQ_ADMIN' then null else s.id end,
      is_active = true, auth_user_id = null, invite_code_hash = app.sha256_hex(v_code), invite_expires_at = now() + interval '7 days',
      invited_by_operator_id = op.id
     where id = u.id returning * into u;
  end if;
  perform app.audit(s.brand_id, 'TEAM_CHANGE', 'OPERATOR', op.id, 'operator_users', u.id, 'INTERNAL',
    jsonb_build_object('action', 'invite_staff', 'email', v_email, 'role', v_role));
  return jsonb_build_object('id', u.id, 'email', v_email, 'role', v_role, 'code', substr(v_code, 1, 4) || '-' || substr(v_code, 5, 4),
    'expires_at', u.invite_expires_at);
end $$;

create or replace function public.op_remove_staff(p_store_id uuid, p_operator_id uuid) returns jsonb
language plpgsql volatile security definer set search_path = public, app as $$
declare s stores; op operator_users; u operator_users;
begin
  select * into s from stores where id = p_store_id;
  op := app.require_operator(s.brand_id, s.id, 'STORE_MANAGER');
  select * into u from operator_users where brand_id = s.brand_id and id = p_operator_id and (store_id = s.id or store_id is null) for update;
  if not found then raise exception 'Team member not found.'; end if;
  if u.id = op.id then raise exception 'You can''t remove yourself.'; end if;
  if not app.can_assign_role(op.role, u.role) then raise exception 'FORBIDDEN: you can''t remove a %.', lower(replace(u.role, '_', ' ')); end if;
  if u.role = 'BRAND_HQ_ADMIN' and (select count(*) from operator_users where brand_id = s.brand_id and role = 'BRAND_HQ_ADMIN'
       and is_active and auth_user_id is not null and id <> u.id) = 0 then
    raise exception 'Keep at least one Brand HQ admin.';
  end if;
  update operator_users set is_active = false, invite_code_hash = null, invite_expires_at = null where id = u.id;
  perform app.audit(s.brand_id, 'TEAM_CHANGE', 'OPERATOR', op.id, 'operator_users', u.id, 'INTERNAL',
    jsonb_build_object('action', 'remove_staff', 'email', u.email, 'role', u.role));
  return jsonb_build_object('removed', true);
end $$;

-- Called by a signed-in person with the code their manager gave them.
create or replace function public.op_accept_invite(p_code text) returns jsonb
language plpgsql volatile security definer set search_path = public, app as $$
declare v_uid uuid := auth.uid(); v_email text; v_confirmed timestamptz; u operator_users;
  v_code text := upper(regexp_replace(coalesce(p_code, ''), '[^A-Za-z0-9]', '', 'g'));
begin
  if v_uid is null then raise exception 'Sign in first.'; end if;
  select lower(email), email_confirmed_at into v_email, v_confirmed from auth.users where id = v_uid;
  if length(v_code) <> 8 then raise exception 'Invite codes have 8 letters and numbers, like ABCD-2345.'; end if;
  select * into u from operator_users where lower(email) = v_email and auth_user_id is null and is_active
     and invite_code_hash = app.sha256_hex(v_code) for update;
  if not found then
    raise exception 'That code doesn''t match an invite for %. Check the code and that you signed in with the email your manager used.', v_email;
  end if;
  if u.invite_expires_at <= now() then raise exception 'This invite has expired. Ask your manager for a new code.'; end if;
  if exists (select 1 from operator_users where brand_id = u.brand_id and auth_user_id = v_uid and id <> u.id and is_active) then
    raise exception 'This account is already on this restaurant''s team.';
  end if;
  update operator_users set auth_user_id = v_uid, invite_code_hash = null, invite_expires_at = null where id = u.id returning * into u;
  return jsonb_build_object('brand_id', u.brand_id, 'role', u.role);
end $$;

-- Opening hours. A day without hours is closed.
create or replace function public.op_set_store_hours(p_store_id uuid, p_hours jsonb) returns jsonb
language plpgsql volatile security definer set search_path = public, app as $$
declare s stores; op operator_users; h jsonb; d integer; o time; c time; seen integer[] := '{}';
begin
  select * into s from stores where id = p_store_id;
  op := app.require_operator(s.brand_id, s.id, 'STORE_MANAGER');
  if jsonb_typeof(p_hours) <> 'array' then raise exception 'Hours must be a list of days.'; end if;
  for h in select value from jsonb_array_elements(p_hours) loop
    if coalesce(h ->> 'day', '') !~ '^[0-6]$' then raise exception 'Unknown day.'; end if;
    d := (h ->> 'day')::int;
    if d = any(seen) then raise exception 'A day is listed twice.'; end if;
    seen := seen || d;
    if coalesce(h ->> 'opens', '') !~ '^([01]\d|2[0-3]):[0-5]\d$' or coalesce(h ->> 'closes', '') !~ '^([01]\d|2[0-3]):[0-5]\d$' then
      raise exception 'Use times like 09:00 and 22:30.';
    end if;
    if (h ->> 'opens')::time >= (h ->> 'closes')::time then
      raise exception '% closes before it opens. Closing must be later the same day (at the latest 23:59).',
        (array['Sunday', 'Monday', 'Tuesday', 'Wednesday', 'Thursday', 'Friday', 'Saturday'])[d + 1];
    end if;
  end loop;
  delete from store_hours where store_id = s.id;
  insert into store_hours (brand_id, store_id, day_of_week, opens_at, closes_at)
  select s.brand_id, s.id, (x ->> 'day')::int, (x ->> 'opens')::time, (x ->> 'closes')::time from jsonb_array_elements(p_hours) x;
  return jsonb_build_object('ok', true, 'state', app.store_state(s.id));
end $$;

revoke all on function public.op_team(uuid), public.op_add_staff(uuid, jsonb), public.op_remove_staff(uuid, uuid),
  public.op_accept_invite(text), public.op_set_store_hours(uuid, jsonb) from public, anon, authenticated;
grant execute on function public.op_team(uuid), public.op_add_staff(uuid, jsonb), public.op_remove_staff(uuid, uuid),
  public.op_accept_invite(text), public.op_set_store_hours(uuid, jsonb) to authenticated;
revoke all on function app.can_assign_role(text, text) from public, anon, authenticated;
