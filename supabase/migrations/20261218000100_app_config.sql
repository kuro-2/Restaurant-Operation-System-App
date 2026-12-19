-- =============================================================================
-- Configurable apps: one JSON document per brand per section, read by both apps.
--   branding   logo, names, fonts, colour palettes (customer + restaurant), shape
--   holidays   holiday themes (dates, colours, effect, banner), on/off, auto by date
--   content    everything the customer app shows: nav labels, home reel, venues,
--              The Edit stories & specials, private-event venues, socials, membership copy, links
--   concierge  assistant name, greeting, tone, knowledge base (FAQ entries), suggestions
--   features   which parts of the app are switched on
-- Every save is versioned (brand_app_config_history) so a change can be rolled back.
-- =============================================================================

create table if not exists brand_app_config (
  brand_id uuid not null references brands(id) on delete cascade,
  section text not null check (section in ('branding', 'holidays', 'content', 'concierge', 'features')),
  data jsonb not null default '{}'::jsonb,
  version integer not null default 1,
  updated_at timestamptz not null default now(),
  updated_by_operator_id uuid,
  primary key (brand_id, section)
);

create table if not exists brand_app_config_history (
  id bigserial primary key,
  brand_id uuid not null references brands(id) on delete cascade,
  section text not null,
  version integer not null,
  data jsonb not null,
  saved_at timestamptz not null default now(),
  saved_by_operator_id uuid,
  note text
);
create index if not exists brand_app_config_history_idx on brand_app_config_history (brand_id, section, version desc);

alter table brand_app_config enable row level security;
alter table brand_app_config_history enable row level security;
-- Readable by anyone (it is what the public app shows); written only through op_save_app_config.
drop policy if exists brand_app_config_read on brand_app_config;
create policy brand_app_config_read on brand_app_config for select using (true);
drop policy if exists brand_app_config_history_read on brand_app_config_history;
create policy brand_app_config_history_read on brand_app_config_history for select using (app.is_operator(brand_id, null, 'BRAND_HQ_ADMIN'));

-- ---------------------------------------------------------------------------
-- Holiday resolution: the theme that is on right now for this brand.
--   manual "active" wins; else with "auto" on, the first enabled theme whose
--   MM-DD window contains today (windows may wrap the new year).
-- ---------------------------------------------------------------------------
create or replace function app.active_holiday(p_holidays jsonb, p_today date) returns jsonb
language plpgsql immutable as $$
declare k text; t jsonb; md text := to_char(p_today, 'MM-DD'); s text; e text;
begin
  if p_holidays is null then return null; end if;
  if coalesce(p_holidays ->> 'active', '') <> '' and p_holidays -> 'themes' ? (p_holidays ->> 'active') then
    return (p_holidays -> 'themes' -> (p_holidays ->> 'active')) || jsonb_build_object('key', p_holidays ->> 'active', 'reason', 'manual');
  end if;
  if not coalesce((p_holidays ->> 'auto')::boolean, false) then return null; end if;
  for k, t in select key, value from jsonb_each(coalesce(p_holidays -> 'themes', '{}'::jsonb)) order by (value ->> 'start') loop
    continue when not coalesce((t ->> 'enabled')::boolean, false);
    s := t ->> 'start'; e := t ->> 'end';
    continue when s is null or e is null;
    if (s <= e and md between s and e) or (s > e and (md >= s or md <= e)) then
      return t || jsonb_build_object('key', k, 'reason', 'auto');
    end if;
  end loop;
  return null;
end $$;

-- Public: everything the apps need to dress themselves. Small, cacheable by version.
create or replace function public.app_config(p_brand_id uuid) returns jsonb
language plpgsql stable security definer set search_path = public, app as $$
declare b brands; result jsonb := '{}'::jsonb; r brand_app_config; v integer := 0;
begin
  select * into b from brands where id = p_brand_id and status <> 'SUSPENDED';
  if not found then raise exception 'BRAND_NOT_FOUND'; end if;
  for r in select * from brand_app_config where brand_id = p_brand_id loop
    result := result || jsonb_build_object(r.section, r.data);
    v := v + r.version;
  end loop;
  return result || jsonb_build_object(
    'brand', jsonb_build_object('id', b.id, 'slug', b.slug, 'name', b.name, 'timezone', b.default_timezone),
    'version', v,
    'active_holiday', app.active_holiday(result -> 'holidays', (now() at time zone b.default_timezone)::date),
    'server_time', now());
end $$;

create or replace function public.app_config_by_slug(p_slug text) returns jsonb
language sql stable security definer set search_path = public, app as $$
  select public.app_config(id) from brands where slug = lower(p_slug) and status <> 'SUSPENDED';
$$;

-- Operators: read with versions (any team member can see how the app is set up).
create or replace function public.op_app_config(p_brand_id uuid) returns jsonb
language plpgsql stable security definer set search_path = public, app as $$
declare op operator_users;
begin
  op := app.require_operator(p_brand_id, null, 'CURBSIDE_RUNNER');
  return public.app_config(p_brand_id) || jsonb_build_object(
    'versions', (select coalesce(jsonb_object_agg(section, version), '{}'::jsonb) from brand_app_config where brand_id = p_brand_id),
    'can_edit', app.role_rank(op.role) >= app.role_rank('BRAND_HQ_ADMIN'),
    'can_edit_holidays', app.role_rank(op.role) >= app.role_rank('STORE_MANAGER'));
end $$;

-- Save one section. Optimistic concurrency: pass the version you loaded (null = overwrite).
create or replace function public.op_save_app_config(p_brand_id uuid, p_section text, p_data jsonb, p_expected_version integer default null,
  p_note text default null) returns jsonb
language plpgsql volatile security definer set search_path = public, app as $$
declare op operator_users; cur brand_app_config; nv integer;
begin
  op := app.require_operator(p_brand_id, null, case when p_section = 'holidays' then 'STORE_MANAGER' else 'BRAND_HQ_ADMIN' end);
  if p_section not in ('branding', 'holidays', 'content', 'concierge', 'features') then raise exception 'Unknown section %', p_section; end if;
  if jsonb_typeof(p_data) <> 'object' then raise exception 'Settings must be a JSON object.'; end if;
  if octet_length(p_data::text) > 1000000 then raise exception 'Settings are too large (1 MB max).'; end if;
  -- colours must be #RRGGBB or #AARRGGBB wherever a key looks like a colour slot
  if p_section in ('branding', 'holidays') and exists (
      select 1 from jsonb_path_query(p_data, 'strict $.**') v
       where jsonb_typeof(v) = 'string' and (v #>> '{}') like '#%' and (v #>> '{}') !~ '^#([0-9A-Fa-f]{6}|[0-9A-Fa-f]{8})$') then
    raise exception 'Colours must look like #RRGGBB.';
  end if;
  select * into cur from brand_app_config where brand_id = p_brand_id and section = p_section for update;
  if found and p_expected_version is not null and cur.version <> p_expected_version then
    raise exception 'CONFLICT: someone saved % after you opened it. Reload and try again.', p_section;
  end if;
  nv := coalesce(cur.version, 0) + 1;
  insert into brand_app_config (brand_id, section, data, version, updated_at, updated_by_operator_id)
  values (p_brand_id, p_section, p_data, nv, now(), op.id)
  on conflict (brand_id, section) do update set data = excluded.data, version = excluded.version,
    updated_at = excluded.updated_at, updated_by_operator_id = excluded.updated_by_operator_id;
  insert into brand_app_config_history (brand_id, section, version, data, saved_by_operator_id, note)
  values (p_brand_id, p_section, nv, p_data, op.id, p_note);
  perform app.audit(p_brand_id, 'APP_CONFIG_SAVED', 'OPERATOR', op.id, 'brand_app_config', p_brand_id, 'INTERNAL',
    jsonb_build_object('section', p_section, 'version', nv));
  return jsonb_build_object('section', p_section, 'version', nv, 'saved_at', now());
end $$;

create or replace function public.op_app_config_history(p_brand_id uuid, p_section text) returns jsonb
language plpgsql stable security definer set search_path = public, app as $$
begin
  perform app.require_operator(p_brand_id, null, 'STORE_MANAGER');
  return (select coalesce(jsonb_agg(jsonb_build_object('version', h.version, 'saved_at', h.saved_at, 'note', h.note,
            'by', (select display_name from operator_users where id = h.saved_by_operator_id)) order by h.version desc), '[]'::jsonb)
            from (select * from brand_app_config_history where brand_id = p_brand_id and section = p_section order by version desc limit 30) h);
end $$;

create or replace function public.op_restore_app_config(p_brand_id uuid, p_section text, p_version integer) returns jsonb
language plpgsql volatile security definer set search_path = public, app as $$
declare d jsonb;
begin
  select data into d from brand_app_config_history where brand_id = p_brand_id and section = p_section and version = p_version;
  if not found then raise exception 'That version does not exist.'; end if;
  return public.op_save_app_config(p_brand_id, p_section, d, null, 'Restored version ' || p_version);
end $$;

-- ---------------------------------------------------------------------------
-- Storage: brand assets (logos, photos, videos) uploaded from the restaurant app.
-- Path: <brand_id>/<anything>. Public read; HQ admins write.
-- ---------------------------------------------------------------------------
insert into storage.buckets (id, name, public, file_size_limit, allowed_mime_types)
values ('brand-assets', 'brand-assets', true, 20971520,
        array['image/png', 'image/jpeg', 'image/webp', 'image/gif', 'image/svg+xml', 'video/mp4'])
on conflict (id) do update set public = true, file_size_limit = excluded.file_size_limit, allowed_mime_types = excluded.allowed_mime_types;

drop policy if exists brand_assets_read on storage.objects;
create policy brand_assets_read on storage.objects for select using (bucket_id = 'brand-assets');
drop policy if exists brand_assets_write on storage.objects;
create policy brand_assets_write on storage.objects for insert to authenticated
  with check (bucket_id = 'brand-assets' and (storage.foldername(name))[1] ~ '^[0-9a-f-]{36}$'
              and app.is_operator(((storage.foldername(name))[1])::uuid, null, 'STORE_MANAGER'));
drop policy if exists brand_assets_update on storage.objects;
create policy brand_assets_update on storage.objects for update to authenticated
  using (bucket_id = 'brand-assets' and (storage.foldername(name))[1] ~ '^[0-9a-f-]{36}$'
         and app.is_operator(((storage.foldername(name))[1])::uuid, null, 'STORE_MANAGER'));
drop policy if exists brand_assets_delete on storage.objects;
create policy brand_assets_delete on storage.objects for delete to authenticated
  using (bucket_id = 'brand-assets' and (storage.foldername(name))[1] ~ '^[0-9a-f-]{36}$'
         and app.is_operator(((storage.foldername(name))[1])::uuid, null, 'BRAND_HQ_ADMIN'));

grant execute on function public.app_config(uuid), public.app_config_by_slug(text) to anon, authenticated;
grant execute on function public.op_app_config(uuid), public.op_save_app_config(uuid, text, jsonb, integer, text),
  public.op_app_config_history(uuid, text), public.op_restore_app_config(uuid, text, integer) to authenticated;

do $$
begin
  if exists (select 1 from pg_publication where pubname = 'supabase_realtime')
     and not exists (select 1 from pg_publication_tables where pubname = 'supabase_realtime' and tablename = 'brand_app_config') then
    alter publication supabase_realtime add table brand_app_config;
  end if;
end $$;
