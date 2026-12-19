-- =============================================================================
-- Connections to Toast (menu / offers / prices read, order write, hosted checkout),
-- OpenTable (availability read, reservation write, 2–4 minute sync) and Nexora Guest 360.
--
-- Every connection has a mode:
--   OFF         not used
--   SIMULATED   a built-in simulator answers (works today, no credentials needed)
--   SANDBOX     the provider's sandbox, through the Edge Functions
--   PRODUCTION  the provider's live API, through the Edge Functions
-- Credentials are typed in the restaurant app and kept in Supabase Vault; they are never
-- returned to any app. Edge Functions read them with the service role only.
-- =============================================================================

create extension if not exists pg_net;

-- ---------------------------------------------------------------------------
-- connections, credentials, run log
-- ---------------------------------------------------------------------------
create table if not exists integration_connections (
  id uuid primary key default gen_random_uuid(),
  brand_id uuid not null references brands(id) on delete cascade,
  store_id uuid references stores(id) on delete cascade,          -- null = every location of the brand
  provider text not null check (provider in ('TOAST', 'TOAST_CHECKOUT', 'OPENTABLE', 'NEXORA')),
  mode text not null default 'SIMULATED' check (mode in ('OFF', 'SIMULATED', 'SANDBOX', 'PRODUCTION')),
  settings jsonb not null default '{}'::jsonb,
  status text not null default 'NOT_CONNECTED' check (status in ('NOT_CONNECTED', 'CONNECTED', 'ERROR')),
  sync_interval_minutes integer not null default 3 check (sync_interval_minutes between 1 and 1440),
  last_sync_at timestamptz,
  last_ok_at timestamptz,
  last_error text,
  updated_at timestamptz not null default now(),
  updated_by_operator_id uuid
);
create unique index if not exists integration_connections_key on integration_connections (brand_id, provider, coalesce(store_id, '00000000-0000-0000-0000-000000000000'::uuid));
alter table integration_connections enable row level security;
drop policy if exists integration_connections_read on integration_connections;
create policy integration_connections_read on integration_connections for select using (app.is_operator(brand_id, store_id, 'STORE_MANAGER'));

-- which credentials are set (names only; values live in vault.secrets)
create table if not exists integration_secret_refs (
  brand_id uuid not null references brands(id) on delete cascade,
  store_id uuid,
  provider text not null,
  key text not null check (key ~ '^[a-z_]{2,40}$'),
  vault_secret_id uuid not null,
  hint text,                                -- last 4 characters, to recognise it
  updated_at timestamptz not null default now(),
  primary key (brand_id, provider, key, vault_secret_id)
);
create unique index if not exists integration_secret_refs_key on integration_secret_refs (brand_id, provider, key, coalesce(store_id, '00000000-0000-0000-0000-000000000000'::uuid));
alter table integration_secret_refs enable row level security;

create table if not exists integration_runs (
  id bigserial primary key,
  brand_id uuid not null references brands(id) on delete cascade,
  store_id uuid,
  provider text not null,
  kind text not null,
  ok boolean not null,
  mode text,
  summary text not null default '',
  detail jsonb not null default '{}'::jsonb,
  created_at timestamptz not null default now()
);
create index if not exists integration_runs_idx on integration_runs (brand_id, provider, created_at desc);
alter table integration_runs enable row level security;
drop policy if exists integration_runs_read on integration_runs;
create policy integration_runs_read on integration_runs for select using (app.is_operator(brand_id, store_id, 'STORE_MANAGER'));

create or replace function app.log_run(p_brand uuid, p_store uuid, p_provider text, p_kind text, p_ok boolean, p_mode text, p_summary text,
  p_detail jsonb default '{}'::jsonb) returns void
language sql volatile security definer set search_path = public, app as $$
  insert into integration_runs (brand_id, store_id, provider, kind, ok, mode, summary, detail)
  values (p_brand, p_store, p_provider, p_kind, p_ok, p_mode, left(coalesce(p_summary, ''), 500), coalesce(p_detail, '{}'::jsonb));
$$;

-- The connection that applies to a store: its own, else the brand-wide one.
create or replace function app.connection(p_brand uuid, p_store uuid, p_provider text) returns integration_connections
language sql stable security definer set search_path = public, app as $$
  select * from integration_connections
   where brand_id = p_brand and provider = p_provider and (store_id = p_store or store_id is null)
   order by (store_id is null) limit 1;
$$;

create or replace function app.connection_mode(p_brand uuid, p_store uuid, p_provider text) returns text
language sql stable security definer set search_path = public, app as $$
  select coalesce((select mode from app.connection(p_brand, p_store, p_provider)), 'OFF');
$$;

-- ---------------------------------------------------------------------------
-- calling the Edge Functions from the database (pg_net). The functions check an
-- internal token that only the database knows (kept in Vault, made here).
-- ---------------------------------------------------------------------------
do $$
begin
  if not exists (select 1 from vault.secrets where name = 'platform:internal_token') then
    perform vault.create_secret(encode(extensions.gen_random_bytes(32), 'hex'), 'platform:internal_token', 'Edge Function ← database calls');
  end if;
  if not exists (select 1 from vault.secrets where name = 'platform:functions_url') then
    perform vault.create_secret('https://mjuxzellwtompiojnhph.supabase.co/functions/v1', 'platform:functions_url', 'Edge Functions base URL');
  end if;
end $$;

create or replace function public.internal_token_ok(p_token text) returns boolean
language sql stable security definer set search_path = public, app as $$
  select p_token is not null and exists (select 1 from vault.decrypted_secrets where name = 'platform:internal_token' and decrypted_secret = p_token);
$$;

create or replace function app.call_function(p_name text, p_body jsonb) returns bigint
language plpgsql volatile security definer set search_path = public, app as $$
declare url text; tok text;
begin
  select decrypted_secret into url from vault.decrypted_secrets where name = 'platform:functions_url';
  select decrypted_secret into tok from vault.decrypted_secrets where name = 'platform:internal_token';
  if url is null or tok is null then return null; end if;
  return net.http_post(url := rtrim(url, '/') || '/' || p_name, body := p_body,
    headers := jsonb_build_object('Content-Type', 'application/json', 'x-internal-token', tok), timeout_milliseconds := 25000);
end $$;

-- Credentials for an Edge Function (service role only).
create or replace function public.integration_credentials(p_brand_id uuid, p_store_id uuid, p_provider text) returns jsonb
language sql stable security definer set search_path = public, app as $$
  select jsonb_build_object('connection', to_jsonb(c), 'secrets',
    (select coalesce(jsonb_object_agg(r.key, d.decrypted_secret), '{}'::jsonb)
       from integration_secret_refs r join vault.decrypted_secrets d on d.id = r.vault_secret_id
      where r.brand_id = p_brand_id and r.provider = p_provider
        and (r.store_id is not distinct from c.store_id)),
    'store', (select jsonb_build_object('id', s.id, 'name', s.name, 'timezone', s.timezone, 'toast_restaurant_guid', s.toast_restaurant_guid)
                from stores s where s.id = p_store_id))
  from app.connection(p_brand_id, p_store_id, p_provider) c;
$$;

-- ---------------------------------------------------------------------------
-- restaurant app: see and change connections
-- ---------------------------------------------------------------------------
create or replace function public.op_integrations(p_brand_id uuid) returns jsonb
language plpgsql stable security definer set search_path = public, app as $$
declare op operator_users;
begin
  op := app.require_operator(p_brand_id, null, 'STORE_MANAGER');
  return jsonb_build_object(
    'can_edit', app.role_rank(op.role) >= app.role_rank('BRAND_HQ_ADMIN'),
    'functions_ready', exists (select 1 from vault.secrets where name = 'platform:internal_token'),
    'stores', (select coalesce(jsonb_agg(jsonb_build_object('id', s.id, 'name', s.name, 'toast_restaurant_guid', s.toast_restaurant_guid)
                order by s.created_at), '[]'::jsonb) from stores s where s.brand_id = p_brand_id and not s.is_training_mode),
    'connections', (select coalesce(jsonb_agg(to_jsonb(c) || jsonb_build_object(
        'store_name', (select name from stores where id = c.store_id),
        'secrets', (select coalesce(jsonb_object_agg(r.key, coalesce(r.hint, 'set')), '{}'::jsonb) from integration_secret_refs r
                     where r.brand_id = c.brand_id and r.provider = c.provider and r.store_id is not distinct from c.store_id))
      order by c.provider, c.store_id nulls first), '[]'::jsonb) from integration_connections c where c.brand_id = p_brand_id),
    'runs', (select coalesce(jsonb_agg(to_jsonb(r) order by r.created_at desc), '[]'::jsonb) from (
        select id, store_id, provider, kind, ok, mode, summary, detail, created_at from integration_runs
         where brand_id = p_brand_id order by created_at desc limit 60) r),
    'guest360', (select jsonb_build_object('pending', count(*) filter (where status in ('PENDING', 'SENDING')),
        'sent', count(*) filter (where status = 'SENT'), 'failed', count(*) filter (where status = 'FAILED'),
        'skipped', count(*) filter (where status = 'SKIPPED'), 'last_sent_at', max(sent_at))
      from guest360_outbox where brand_id = p_brand_id));
end $$;

create or replace function public.op_save_integration(p_brand_id uuid, p_store_id uuid, p_provider text, p_mode text, p_settings jsonb,
  p_interval integer default null) returns jsonb
language plpgsql volatile security definer set search_path = public, app as $$
declare op operator_users; c integration_connections;
begin
  op := app.require_operator(p_brand_id, null, 'BRAND_HQ_ADMIN');
  if p_store_id is not null and not exists (select 1 from stores where id = p_store_id and brand_id = p_brand_id) then raise exception 'Unknown location.'; end if;
  if p_provider = 'OPENTABLE' and coalesce(p_interval, 3) not between 2 and 4 then raise exception 'OpenTable sync runs every 2 to 4 minutes.'; end if;
  if jsonb_typeof(coalesce(p_settings, '{}'::jsonb)) <> 'object' then raise exception 'Settings must be an object.'; end if;
  select * into c from integration_connections where brand_id = p_brand_id and provider = p_provider and store_id is not distinct from p_store_id;
  if found then
    update integration_connections set mode = coalesce(p_mode, mode), settings = coalesce(p_settings, settings),
      sync_interval_minutes = coalesce(p_interval, sync_interval_minutes), updated_at = now(), updated_by_operator_id = op.id,
      status = case when coalesce(p_mode, mode) = 'OFF' then 'NOT_CONNECTED' when coalesce(p_mode, mode) = 'SIMULATED' then 'CONNECTED' else status end,
      last_error = case when coalesce(p_mode, mode) in ('OFF', 'SIMULATED') then null else last_error end
     where id = c.id returning * into c;
  else
    insert into integration_connections (brand_id, store_id, provider, mode, settings, sync_interval_minutes, status, updated_by_operator_id)
    values (p_brand_id, p_store_id, p_provider, coalesce(p_mode, 'SIMULATED'), coalesce(p_settings, '{}'::jsonb), coalesce(p_interval, 3),
      case when coalesce(p_mode, 'SIMULATED') = 'SIMULATED' then 'CONNECTED' else 'NOT_CONNECTED' end, op.id)
    returning * into c;
  end if;
  -- Toast order writes follow the Toast connection
  if p_provider = 'TOAST' then
    update pos_integrations set environment = case when c.mode = 'PRODUCTION' then 'PRODUCTION' when c.mode = 'SANDBOX' then 'SANDBOX' else 'SIMULATED' end,
      provider = case when c.mode = 'OFF' then 'NONE' else 'TOAST' end,
      connection_status = case when c.mode = 'OFF' then 'NOT_CONNECTED' else 'CONNECTED' end, updated_at = now()
     where brand_id = p_brand_id and (p_store_id is null or store_id = p_store_id);
  end if;
  perform app.audit(p_brand_id, 'INTEGRATION_CHANGE', 'OPERATOR', op.id, 'integration_connections', c.id, 'INTERNAL',
    jsonb_build_object('provider', p_provider, 'mode', c.mode, 'store_id', p_store_id));
  return to_jsonb(c);
end $$;

-- Save a credential (client id, secret, token…). Stored in Vault; only its last 4 characters are shown again.
create or replace function public.op_set_integration_secret(p_brand_id uuid, p_store_id uuid, p_provider text, p_key text, p_value text) returns jsonb
language plpgsql volatile security definer set search_path = public, app, vault as $$
declare op operator_users; ref integration_secret_refs; sid uuid; v_name text;
begin
  op := app.require_operator(p_brand_id, null, 'BRAND_HQ_ADMIN');
  if p_provider not in ('TOAST', 'TOAST_CHECKOUT', 'OPENTABLE', 'NEXORA') then raise exception 'Unknown connection.'; end if;
  if p_key !~ '^[a-z_]{2,40}$' then raise exception 'Unknown credential.'; end if;
  select * into ref from integration_secret_refs where brand_id = p_brand_id and provider = p_provider and key = p_key and store_id is not distinct from p_store_id;
  if coalesce(p_value, '') = '' then
    if found then
      delete from vault.secrets where id = ref.vault_secret_id;
      delete from integration_secret_refs where vault_secret_id = ref.vault_secret_id;
    end if;
    return jsonb_build_object('key', p_key, 'set', false);
  end if;
  if length(p_value) > 4000 then raise exception 'That value is too long.'; end if;
  v_name := 'int:' || p_brand_id || ':' || coalesce(p_store_id::text, 'all') || ':' || p_provider || ':' || p_key;
  if found then
    perform vault.update_secret(ref.vault_secret_id, p_value);
    update integration_secret_refs set hint = '…' || right(p_value, 4), updated_at = now() where vault_secret_id = ref.vault_secret_id;
  else
    sid := vault.create_secret(p_value, v_name, p_provider || ' ' || p_key);
    insert into integration_secret_refs (brand_id, store_id, provider, key, vault_secret_id, hint) values (p_brand_id, p_store_id, p_provider, p_key, sid, '…' || right(p_value, 4));
  end if;
  perform app.audit(p_brand_id, 'INTEGRATION_CHANGE', 'OPERATOR', op.id, 'integration_secret_refs', coalesce(ref.vault_secret_id, sid), 'INTERNAL',
    jsonb_build_object('provider', p_provider, 'credential', p_key, 'store_id', p_store_id));
  return jsonb_build_object('key', p_key, 'set', true, 'hint', '…' || right(p_value, 4));
end $$;

-- Edge Functions report back: connection health + run log.
create or replace function public.integration_report(p_brand_id uuid, p_store_id uuid, p_provider text, p_kind text, p_ok boolean,
  p_summary text, p_detail jsonb default '{}'::jsonb) returns void
language plpgsql volatile security definer set search_path = public, app as $$
declare c integration_connections;
begin
  c := app.connection(p_brand_id, p_store_id, p_provider);
  perform app.log_run(p_brand_id, p_store_id, p_provider, p_kind, p_ok, c.mode, p_summary, p_detail);
  update integration_connections set status = case when p_ok then 'CONNECTED' else 'ERROR' end,
    last_ok_at = case when p_ok then now() else last_ok_at end, last_error = case when p_ok then null else left(p_summary, 500) end,
    last_sync_at = case when p_kind in ('MENU_READ', 'SYNC', 'PUSH') then now() else last_sync_at end
   where id = c.id;
end $$;

-- ---------------------------------------------------------------------------
-- menu items can belong to some locations only (each restaurant has its own Toast menu)
-- ---------------------------------------------------------------------------
alter table catalog_items add column if not exists store_ids uuid[];
create index if not exists catalog_items_store_ids_idx on catalog_items using gin (store_ids);

create or replace function app.item_at_store(p_store_ids uuid[], p_store uuid) returns boolean
language sql immutable as $$ select p_store_ids is null or cardinality(p_store_ids) = 0 or p_store = any(p_store_ids) $$;

-- =============================================================================
-- TOAST · READ  (menus, prices, discounts)
-- One mapper for both paths: the Edge Function passes Toast's Menus API v2 and
-- Config API discounts JSON here; the simulator passes the same shape.
-- =============================================================================
create table if not exists toast_sim_catalogs (
  store_id uuid primary key references stores(id) on delete cascade,
  menus jsonb not null,              -- Toast Menus API v2 response shape
  discounts jsonb not null default '[]'::jsonb,   -- Toast Config API /discounts shape
  updated_at timestamptz not null default now()
);
alter table toast_sim_catalogs enable row level security;

create or replace function public.toast_ingest_menu(p_store_id uuid, p_menus jsonb, p_discounts jsonb default null) returns jsonb
language plpgsql volatile security definer set search_path = public, app as $$
declare s stores; g jsonb; it jsonb; grp jsonb; o jsonb; cats jsonb := '[]'::jsonb; items jsonb := '[]'::jsonb; groups jsonb := '[]'::jsonb;
  seen text[] := '{}'; seen_groups text[] := '{}'; ids text[] := '{}'; refs jsonb; orefs jsonb; opts jsonb; gref text; r jsonb; n integer := 0;
  v_name text; v_price numeric; d jsonb; n_disc integer := 0; mx integer; v_img text;
begin
  select * into s from stores where id = p_store_id;
  if not found then raise exception 'Unknown location.'; end if;
  -- Menus API v2 returns either {menus:[...], modifierGroupReferences:{}, modifierOptionReferences:{}} or a bare array of menus
  if jsonb_typeof(p_menus) = 'array' then p_menus := jsonb_build_object('menus', p_menus); end if;
  refs := coalesce(p_menus -> 'modifierGroupReferences', '{}'::jsonb);
  orefs := coalesce(p_menus -> 'modifierOptionReferences', '{}'::jsonb);

  for g in select x from jsonb_path_query(p_menus, 'lax $.menus[*].** ? (exists(@.menuItems))') x loop
    continue when coalesce(g ->> 'guid', '') = '' or (g ->> 'guid') = any(seen_groups);
    seen_groups := seen_groups || (g ->> 'guid');
    v_name := left(btrim(coalesce(g ->> 'name', 'Menu')), 40);
    if length(v_name) < 2 then v_name := rpad(v_name, 2, '.'); end if;
    cats := cats || jsonb_build_object('id', g ->> 'guid', 'name', v_name, 'sort', jsonb_array_length(cats) + 1);
    for it in select value from jsonb_array_elements(coalesce(g -> 'menuItems', '[]'::jsonb)) loop
      continue when coalesce(it ->> 'guid', '') = '' or (it ->> 'guid') = any(seen);
      seen := seen || (it ->> 'guid'); ids := ids || (it ->> 'guid');
      v_price := coalesce((it ->> 'price')::numeric, 0);
      v_img := case when coalesce(it ->> 'image', '') ~ '^https://\S+$' and length(it ->> 'image') <= 500 then it ->> 'image' end;
      v_name := left(btrim(coalesce(it ->> 'name', 'Item')), 60);
      if length(v_name) < 2 then v_name := rpad(v_name, 2, '.'); end if;
      items := items || jsonb_strip_nulls(jsonb_build_object('id', it ->> 'guid', 'name', v_name, 'category', g ->> 'guid',
        'description', left(btrim(coalesce(it ->> 'description', '')), 300),
        'price_cents', least(greatest(round(v_price * 100), 0), 100000)::int,
        'calories', case when coalesce(it ->> 'calories', '') ~ '^\d{1,4}$' then (it ->> 'calories')::int end,
        'image_url', v_img,
        'option_groups', (select coalesce(jsonb_agg(refs -> (x #>> '{}') ->> 'guid'), '[]'::jsonb)
                            from jsonb_array_elements(coalesce(it -> 'modifierGroupReferences', '[]'::jsonb)) x
                           where refs ? (x #>> '{}') and jsonb_array_length(coalesce(refs -> (x #>> '{}') -> 'modifierOptionReferences', '[]'::jsonb)) > 0),
        'available', true));
    end loop;
  end loop;

  -- option groups that items use
  for gref in select distinct value from jsonb_array_elements_text((select coalesce(jsonb_agg(e), '[]'::jsonb) from jsonb_array_elements(items) i,
                jsonb_array_elements_text(i -> 'option_groups') e)) loop
    select value into grp from jsonb_each(refs) where value ->> 'guid' = gref limit 1;
    opts := '[]'::jsonb;
    for o in select orefs -> (x #>> '{}') from jsonb_array_elements(coalesce(grp -> 'modifierOptionReferences', '[]'::jsonb)) x
              where orefs ? (x #>> '{}') limit 20 loop
      continue when coalesce(o ->> 'guid', '') = '' or exists (select 1 from jsonb_array_elements(opts) q where lower(q ->> 'name') = lower(left(btrim(o ->> 'name'), 40)));
      opts := opts || jsonb_build_object('id', o ->> 'guid', 'name', left(btrim(coalesce(o ->> 'name', 'Option')), 40),
        'price_cents', least(greatest(round(coalesce((o ->> 'price')::numeric, 0) * 100), 0), 10000)::int);
    end loop;
    continue when jsonb_array_length(opts) = 0;
    mx := coalesce(nullif((grp ->> 'maxSelections')::int, 0), jsonb_array_length(opts));
    mx := least(greatest(mx, 1), jsonb_array_length(opts), 99);
    v_name := left(btrim(coalesce(grp ->> 'name', 'Options')), 40);
    if length(v_name) < 2 then v_name := 'Options'; end if;
    groups := groups || jsonb_build_object('id', gref, 'name', v_name, 'min', least(coalesce((grp ->> 'minSelections')::int, 0), mx), 'max', mx, 'options', opts);
  end loop;
  -- drop references to groups that had no usable options
  items := (select coalesce(jsonb_agg(i || jsonb_build_object('option_groups',
             (select coalesce(jsonb_agg(e), '[]'::jsonb) from jsonb_array_elements_text(i -> 'option_groups') e
               where exists (select 1 from jsonb_array_elements(groups) gg where gg ->> 'id' = e)))), '[]'::jsonb) from jsonb_array_elements(items) i);

  if jsonb_array_length(items) = 0 then
    perform public.integration_report(s.brand_id, s.id, 'TOAST', 'MENU_READ', false, 'Toast returned no menu items.', '{}'::jsonb);
    return jsonb_build_object('ok', false, 'errors', jsonb_build_array('Toast returned no menu items.'));
  end if;

  r := app.import_menu(s.brand_id, jsonb_build_object('mode', 'partial', 'categories', cats, 'option_groups', groups, 'items', items));
  if not coalesce((r ->> 'ok')::boolean, false) then
    perform public.integration_report(s.brand_id, s.id, 'TOAST', 'MENU_READ', false, 'Menu from Toast was not accepted: ' || coalesce(r #>> '{errors,0}', '?'), r);
    return r;
  end if;

  -- this location's items; keep Toast GUIDs for order writes
  update catalog_items set store_ids = array_append(array_remove(coalesce(store_ids, '{}'), s.id), s.id),
         toast_item_guid = case when pos_reference_code ~* '^[0-9a-f-]{36}$' then pos_reference_code::uuid else toast_item_guid end
   where brand_id = s.brand_id and pos_reference_code = any(ids);
  update catalog_items set store_ids = array_remove(store_ids, s.id),
         is_active = case when cardinality(array_remove(store_ids, s.id)) = 0 then false else is_active end
   where brand_id = s.brand_id and s.id = any(store_ids) and not (pos_reference_code = any(ids));
  update menu_groups set toast_group_guid = external_id::uuid where brand_id = s.brand_id and external_id = any(seen_groups) and external_id ~* '^[0-9a-f-]{36}$';
  update modifier_groups set toast_group_guid = external_id::uuid where brand_id = s.brand_id and external_id ~* '^[0-9a-f-]{36}$' and toast_group_guid is null;
  update modifier_options set toast_option_guid = external_id::uuid where brand_id = s.brand_id and external_id ~* '^[0-9a-f-]{36}$' and toast_option_guid is null;

  -- discounts become offers waiting for the restaurant to switch them on
  for d in select value from jsonb_array_elements(coalesce(p_discounts, '[]'::jsonb)) loop
    continue when coalesce(d ->> 'guid', '') = '' or not coalesce((d ->> 'active')::boolean, true);
    continue when upper(coalesce(d ->> 'type', '')) not in ('PERCENT', 'FIXED', 'BOGO');
    continue when upper(d ->> 'type') = 'PERCENT' and coalesce((d ->> 'percentage')::numeric, 0) <= 0;
    continue when upper(d ->> 'type') = 'FIXED' and coalesce((d ->> 'amount')::numeric, 0) <= 0;
    insert into promotional_campaigns (brand_id, store_id, title, subtitle, kind, percent_off_bps, amount_off_cents, source, external_ref,
      hq_approved, is_active, auto_apply, show_in_app, description)
    values (s.brand_id, s.id, left(coalesce(d ->> 'name', 'Toast discount'), 60), 'From Toast',
      case upper(d ->> 'type') when 'PERCENT' then 'PERCENT_OFF' when 'BOGO' then 'BOGO' else 'AMOUNT_OFF' end,
      case when upper(d ->> 'type') = 'PERCENT' then round((d ->> 'percentage')::numeric * 100)::int when upper(d ->> 'type') = 'BOGO' then 10000 end,
      case when upper(d ->> 'type') = 'FIXED' then round((d ->> 'amount')::numeric * 100)::int end,
      'TOAST', d ->> 'guid', false, true, false, false, 'Imported from Toast. Review and switch on to show it in the app.')
    on conflict (brand_id, source, external_ref) where external_ref is not null do update set
      title = excluded.title, percent_off_bps = excluded.percent_off_bps, amount_off_cents = excluded.amount_off_cents, updated_at = now();
    n_disc := n_disc + 1;
  end loop;

  perform public.integration_report(s.brand_id, s.id, 'TOAST', 'MENU_READ', true,
    format('Menu read: %s categories, %s items, %s option groups, %s discounts.', jsonb_array_length(cats), jsonb_array_length(items), jsonb_array_length(groups), n_disc),
    r || jsonb_build_object('discounts', n_disc));
  update pos_integrations set last_menu_sync_at = now() where store_id = s.id;
  return r || jsonb_build_object('discounts', n_disc, 'store_id', s.id);
end $$;

-- Read the menu now (simulator answers at once; live goes through the toast-sync Edge Function).
create or replace function app.toast_read_menu(p_store uuid) returns jsonb
language plpgsql volatile security definer set search_path = public, app as $$
declare s stores; c integration_connections; sim toast_sim_catalogs; req bigint;
begin
  select * into s from stores where id = p_store;
  c := app.connection(s.brand_id, s.id, 'TOAST');
  if c.id is null or c.mode = 'OFF' then return jsonb_build_object('ok', false, 'errors', jsonb_build_array('Toast is not connected for this location.')); end if;
  update integration_connections set last_sync_at = now() where id = c.id;
  if c.mode = 'SIMULATED' then
    select * into sim from toast_sim_catalogs where store_id = s.id;
    if not found then return jsonb_build_object('ok', false, 'errors', jsonb_build_array('The Toast simulator has no menu for this location.')); end if;
    return public.toast_ingest_menu(s.id, sim.menus, sim.discounts);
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
  perform app.require_operator(s.brand_id, s.id, 'STORE_MANAGER');
  return app.toast_read_menu(s.id);
end $$;

-- =============================================================================
-- TOAST · WRITE  (punch the paid order into Toast: Orders API v2)
-- =============================================================================
create or replace function public.toast_order_payload(p_order_id uuid) returns jsonb
language plpgsql stable security definer set search_path = public, app as $$
declare o orders; s stores; c integration_connections; sel jsonb := '[]'::jsonb; oi record; mods jsonb; m jsonb; n jsonb;
  dining text; settings jsonb; cust jsonb; first text; last text; disc jsonb := '[]'::jsonb; pays jsonb := '[]'::jsonb;
begin
  select * into o from orders where id = p_order_id;
  select * into s from stores where id = o.store_id;
  c := app.connection(o.brand_id, o.store_id, 'TOAST');
  settings := coalesce(c.settings, '{}'::jsonb);
  dining := settings #>> array['dining_options', o.fulfillment_mode];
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
  -- paid in the app: record it on the check as an "Other" tender (unless Toast checkout already attached the payment)
  if coalesce(settings ->> 'other_payment_guid', '') <> '' and not coalesce((settings ->> 'checkout_attaches_payment')::boolean, false) then
    pays := jsonb_build_array(jsonb_build_object('type', 'OTHER', 'otherPayment', jsonb_build_object('guid', settings ->> 'other_payment_guid'),
      'amount', (o.total_cents - o.tip_cents) / 100.0, 'tipAmount', o.tip_cents / 100.0,
      'externalReference', (select psp_reference from payment_intents where order_id = o.id and status = 'CAPTURED' order by captured_at desc limit 1)));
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

-- Edge Function reports the result of the Toast order write.
create or replace function public.toast_order_result(p_order_id uuid, p_ok boolean, p_toast_guid text, p_error text) returns void
language plpgsql volatile security definer set search_path = public, app as $$
declare o orders;
begin
  select * into o from orders where id = p_order_id for update;
  if not found then return; end if;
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
-- otherwise the original POS path.
create or replace function app.pos_handoff(p_order uuid) returns boolean
language plpgsql security definer set search_path = public, app as $$
declare o orders; pi pos_integrations; bad text; s stores; c integration_connections; req bigint; payload jsonb;
begin
  select * into o from orders where id = p_order for update;
  select * into s from stores where id = o.store_id;
  c := app.connection(o.brand_id, o.store_id, 'TOAST');

  if c.id is not null and c.mode in ('SANDBOX', 'PRODUCTION') then
    update orders set pos_status = 'SENT', pos_attempts = pos_attempts + 1, toast_business_date = app.business_date(opened_date, s.timezone) where id = o.id;
    req := app.call_function('toast-orders', jsonb_build_object('order_id', o.id, 'brand_id', o.brand_id, 'store_id', o.store_id));
    if req is null then
      perform public.toast_order_result(o.id, false, null, 'Edge Functions are not set up yet, so the order could not be sent to Toast.');
      return false;
    end if;
    return true;
  elsif c.id is not null and c.mode = 'SIMULATED' then
    payload := public.toast_order_payload(o.id);
    select ci.name into bad from order_items oi join catalog_items ci on ci.id = oi.catalog_item_id
     where oi.order_id = o.id and ci.toast_item_guid is null and ci.pos_reference_code is null limit 1;
    update orders set pos_attempts = pos_attempts + 1, toast_business_date = app.business_date(opened_date, s.timezone) where id = o.id;
    if bad is not null then
      perform public.toast_order_result(o.id, false, null, bad || ' is not on the Toast menu.');
      return false;
    end if;
    perform public.toast_order_result(o.id, true, gen_random_uuid()::text, null);
    update integration_runs set detail = detail || jsonb_build_object('payload', payload)
     where id = (select max(id) from integration_runs where brand_id = o.brand_id and kind = 'ORDER_WRITE');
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

-- =============================================================================
-- TOAST HOSTED CHECKOUT
-- An order (or a reservation deposit) waits in PENDING_PAYMENT until Toast says the
-- payment went through. Only then: the order goes to the kitchen and is written to
-- Toast, or the reservation is booked on OpenTable. Unpaid sessions expire.
--   SIMULATED  the app shows a sandbox checkout and calls checkout_simulate()
--   live       the app opens the Toast checkout page (URL from the toast-checkout
--              Edge Function); Toast's webhook / the verify call confirm it
-- =============================================================================
alter table payment_intents drop constraint if exists payment_intents_provider_check;
alter table payment_intents add constraint payment_intents_provider_check check (provider in ('MOCK', 'STRIPE', 'ADYEN', 'GIFT_CARD', 'TOAST'));

create table if not exists payment_checkout_sessions (
  id uuid primary key default gen_random_uuid(),
  brand_id uuid not null references brands(id) on delete cascade,
  store_id uuid not null references stores(id) on delete cascade,
  session_ref text not null unique default ('cs_' || encode(extensions.gen_random_bytes(16), 'hex')),
  purpose text not null check (purpose in ('ORDER', 'RESERVATION_DEPOSIT')),
  order_id uuid references orders(id) on delete cascade,
  reservation_id uuid,
  amount_cents integer not null check (amount_cents > 0),
  currency text not null default 'USD',
  mode text not null check (mode in ('SIMULATED', 'SANDBOX', 'PRODUCTION')),
  status text not null default 'CREATED' check (status in ('CREATED', 'OPEN', 'PAID', 'FAILED', 'CANCELLED', 'EXPIRED')),
  checkout_url text,
  provider_session_id text,
  provider_payment_id text,
  verification jsonb,
  failure_reason text,
  customer_id uuid,
  guest_session_id uuid,
  expires_at timestamptz not null default now() + interval '15 minutes',
  created_at timestamptz not null default now(),
  paid_at timestamptz,
  updated_at timestamptz not null default now()
);
create index if not exists payment_checkout_sessions_open_idx on payment_checkout_sessions (status, expires_at) where status in ('CREATED', 'OPEN');
alter table payment_checkout_sessions enable row level security;
drop policy if exists checkout_sessions_read on payment_checkout_sessions;
create policy checkout_sessions_read on payment_checkout_sessions for select
  using (customer_id = app.current_customer_id(brand_id) or app.is_operator(brand_id, store_id, 'SHIFT_LEAD'));

create or replace function app.checkout_required(p_brand uuid, p_store uuid) returns text
language sql stable security definer set search_path = public, app as $$
  select case when app.connection_mode(p_brand, p_store, 'TOAST_CHECKOUT') in ('SIMULATED', 'SANDBOX', 'PRODUCTION')
              then app.connection_mode(p_brand, p_store, 'TOAST_CHECKOUT') end;
$$;

create or replace function app.checkout_create(p_brand uuid, p_store uuid, p_purpose text, p_order uuid, p_reservation uuid, p_amount integer,
  p_customer uuid, p_guest uuid) returns payment_checkout_sessions
language plpgsql volatile security definer set search_path = public, app, extensions as $$
declare cs payment_checkout_sessions; m text := app.checkout_required(p_brand, p_store); ttl integer;
begin
  ttl := coalesce(((app.connection(p_brand, p_store, 'TOAST_CHECKOUT')).settings ->> 'session_minutes')::int, 15);
  insert into payment_checkout_sessions (brand_id, store_id, purpose, order_id, reservation_id, amount_cents, mode, customer_id, guest_session_id, expires_at)
  values (p_brand, p_store, p_purpose, p_order, p_reservation, p_amount, m, p_customer, p_guest, now() + make_interval(mins => greatest(5, least(ttl, 60))))
  returning * into cs;
  perform app.log_run(p_brand, p_store, 'TOAST_CHECKOUT', 'CHECKOUT_CREATE', true, m,
    format('Checkout %s for %s (%s).', cs.session_ref, app.fmt_cents(p_amount), lower(p_purpose)), jsonb_build_object('session_ref', cs.session_ref));
  return cs;
end $$;

create or replace function app.checkout_json(cs payment_checkout_sessions) returns jsonb
language sql stable as $$
  select jsonb_build_object('session_ref', cs.session_ref, 'status', cs.status, 'mode', cs.mode, 'amount_cents', cs.amount_cents,
    'purpose', cs.purpose, 'checkout_url', cs.checkout_url, 'expires_at', cs.expires_at, 'paid_at', cs.paid_at,
    'failure_reason', cs.failure_reason, 'order_id', cs.order_id, 'reservation_id', cs.reservation_id,
    'card', cs.verification -> 'card');
$$;

-- Anyone holding the (unguessable) session reference can see its state.
create or replace function public.checkout_status(p_session_ref text) returns jsonb
language plpgsql stable security definer set search_path = public, app as $$
declare cs payment_checkout_sessions;
begin
  select * into cs from payment_checkout_sessions where session_ref = p_session_ref;
  if not found then raise exception 'Checkout not found.'; end if;
  return app.checkout_json(cs) || jsonb_build_object(
    'order', case when cs.order_id is not null then (select jsonb_build_object('id', id, 'status', status, 'order_number', order_number, 'pos_status', pos_status)
                                                       from orders where id = cs.order_id) end,
    'reservation', case when cs.reservation_id is not null then (select jsonb_build_object('id', id, 'status', status, 'confirmation', ot_confirmation_number)
                                                                   from reservations where id = cs.reservation_id) end);
end $$;

-- Payment result → move the order / reservation on. Idempotent.
create or replace function app.checkout_finalize(p_session uuid, p_ok boolean, p_verification jsonb, p_reason text) returns payment_checkout_sessions
language plpgsql volatile security definer set search_path = public, app as $$
declare cs payment_checkout_sessions; o orders; ok boolean; earn integer; prog loyalty_programs;
begin
  select * into cs from payment_checkout_sessions where id = p_session for update;
  if cs.status in ('PAID', 'FAILED', 'CANCELLED', 'EXPIRED') then return cs; end if;
  if p_ok and p_verification ? 'amount_cents' and (p_verification ->> 'amount_cents')::int <> cs.amount_cents then
    p_ok := false; p_reason := 'Paid amount does not match the order total.';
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
      update payment_intents set status = 'CAPTURED', captured_at = now(), psp_reference = coalesce(p_verification ->> 'payment_id', cs.session_ref),
        method_label = coalesce(p_verification #>> '{card,label}', method_label)
       where order_id = o.id and provider = 'TOAST' and status = 'REQUIRES_ACTION';
      update orders set status = 'RECEIVED', placed_at = now() where id = o.id and status = 'PENDING_PAYMENT';
      perform app.order_event(o.brand_id, o.id, 'PENDING_PAYMENT', 'RECEIVED', 'SYSTEM', null, 'Payment verified by Toast');
      perform app.outbox(o.brand_id, 'ORDER', o.id, 'order.lifecycle.events', 'order.created',
        jsonb_build_object('order_number', o.order_number, 'store_id', o.store_id, 'total_cents', o.total_cents, 'external_id', o.external_id));
      if o.promo_campaign_id is not null then
        insert into promo_redemptions (brand_id, promo_campaign_id, order_id, customer_id, discount_cents)
        values (o.brand_id, o.promo_campaign_id, o.id, o.customer_id, o.discount_cents);
      end if;
      ok := app.pos_handoff(o.id);                  -- Toast WRITE
      perform app.settle_reward_hold(o.id, true);   -- paid: points are spent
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
      perform app.order_event(o.brand_id, o.id, 'PENDING_PAYMENT', 'CANCELLED', 'SYSTEM', null, 'Payment not completed');
      perform app.settle_reward_hold(o.id, false);
      -- put tracked stock back
      update catalog_item_overlays ov set quantity = ov.quantity + oi.quantity, stock_status = 'QUANTITY'
        from order_items oi where oi.order_id = o.id and ov.store_id = o.store_id and ov.catalog_item_id = oi.catalog_item_id
         and ov.stock_status in ('QUANTITY', 'OUT_OF_STOCK') and ov.quantity is not null;
    end if;
  elsif cs.purpose = 'RESERVATION_DEPOSIT' then
    perform app.reservation_after_payment(cs.reservation_id, p_ok, cs);
  end if;
  return cs;
end $$;

-- Simulated checkout: the in-app sandbox reports the shopper's choice.
create or replace function public.checkout_simulate(p_session_ref text, p_outcome text default 'PAID') returns jsonb
language plpgsql volatile security definer set search_path = public, app as $$
declare cs payment_checkout_sessions;
begin
  select * into cs from payment_checkout_sessions where session_ref = p_session_ref;
  if not found then raise exception 'Checkout not found.'; end if;
  if cs.mode <> 'SIMULATED' then raise exception 'This checkout is paid on the Toast page.'; end if;
  if cs.expires_at < now() and cs.status in ('CREATED', 'OPEN') then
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

-- Live: the toast-checkout Edge Function stores the hosted page it got from Toast …
create or replace function public.checkout_set_page(p_session_ref text, p_url text, p_provider_session_id text) returns jsonb
language plpgsql volatile security definer set search_path = public, app as $$
declare cs payment_checkout_sessions;
begin
  if p_url !~ '^https://' then raise exception 'Checkout URL must be https.'; end if;
  update payment_checkout_sessions set checkout_url = p_url, provider_session_id = p_provider_session_id, status = 'OPEN', updated_at = now()
   where session_ref = p_session_ref and status in ('CREATED', 'OPEN') returning * into cs;
  if not found then raise exception 'Checkout is no longer open.'; end if;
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
  cs := app.checkout_finalize(cs.id, p_paid, p_verification, p_reason);
  return app.checkout_json(cs);
end $$;

-- The shopper closed the checkout without paying.
create or replace function public.checkout_cancel(p_session_ref text) returns jsonb
language plpgsql volatile security definer set search_path = public, app as $$
declare cs payment_checkout_sessions;
begin
  select * into cs from payment_checkout_sessions where session_ref = p_session_ref;
  if not found then raise exception 'Checkout not found.'; end if;
  if cs.mode <> 'SIMULATED' and cs.status = 'OPEN' then
    -- a live page may still be paid in another tab; let it expire instead
    return public.checkout_status(p_session_ref);
  end if;
  cs := app.checkout_finalize(cs.id, false, null, 'CANCELLED');
  return public.checkout_status(p_session_ref);
end $$;

create or replace function app.sweep_checkouts() returns integer
language plpgsql volatile security definer set search_path = public, app as $$
declare cs payment_checkout_sessions; n integer := 0;
begin
  for cs in select * from payment_checkout_sessions where status in ('CREATED', 'OPEN') and expires_at < now() for update skip locked loop
    perform app.checkout_finalize(cs.id, false, null, 'EXPIRED');
    n := n + 1;
  end loop;
  return n;
end $$;

-- place_order: Toast hosted checkout branch, points paid as dollars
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
  v_checkout text; cs payment_checkout_sessions;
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
  -- Toast hosted checkout: when it is on for this location every card payment goes through it
  v_checkout := case when charge > 0 then app.checkout_required(v_brand, s.id) end;
  if v_checkout is not null and gc_apply > 0 then
    raise exception 'Gift cards are paid on the Toast checkout page. Remove the gift card here and use it there.';
  end if;
  if v_checkout is null and coalesce((p_payload #>> '{payment,simulate_decline}')::boolean, false) and charge > 0 then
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
    vehicle_description, special_instructions, toast_business_date, points_redeemed, points_discount_cents)
  values (v_brand, s.id, v_number, v_customer, g.id, nullif(p_payload ->> 'group_order_id', '')::uuid,
    coalesce(g.guest_name, c.first_name), coalesce(g.guest_phone_10d, c.phone_10d), coalesce(g.guest_email, c.email),
    p_payload -> 'delivery',
    coalesce(p_payload ->> 'fulfillment_mode', 'PICKUP'), case when v_checkout is not null then 'PENDING_PAYMENT' else 'RECEIVED' end, (q ->> 'is_scheduled')::boolean, (q ->> 'promised_at')::timestamptz,
    (q ->> 'promised_at')::timestamptz,   -- Toast: openedDate = promisedDate
    greatest(1, ceil(extract(epoch from (q ->> 'promised_at')::timestamptz - now()) / 60.0)::int),
    (q ->> 'subtotal_cents')::int, (q ->> 'discount_cents')::int, (q ->> 'tax_cents')::int, (q ->> 'tip_cents')::int,
    (q ->> 'delivery_fee_cents')::int, 0, gc_apply, (q ->> 'total_cents')::int, (q ->> 'promo_campaign_id')::uuid,
    coalesce((q ->> 'reward_points')::int, 0), v_key, nullif(trim(p_payload ->> 'vehicle'), ''),
    nullif(trim(p_payload ->> 'special_instructions'), ''), app.business_date(now(), s.timezone),
    coalesce((q ->> 'points_redeemed')::int, 0), coalesce((q ->> 'points_discount_cents')::int, 0))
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

  -- 7b'. Toast hosted checkout: wait for Toast to verify the payment (app.checkout_finalize moves the order on)
  if v_checkout is not null then
    insert into payment_intents (brand_id, order_id, provider, method_label, amount_cents, status, psp_reference)
    values (v_brand, o.id, 'TOAST', 'Toast checkout', charge, 'REQUIRES_ACTION', null);
    cs := app.checkout_create(v_brand, s.id, 'ORDER', o.id, null, charge, v_customer, g.id);
    if o.group_order_id is not null then
      update group_orders set status = 'SUBMITTED', submitted_order_id = o.id where id = o.group_order_id;
    end if;
    perform app.order_event(v_brand, o.id, null, 'PENDING_PAYMENT', 'CUSTOMER', coalesce(v_customer, g.id), 'Waiting for payment');
    return public.get_order(o.id, p_payload ->> 'guest_token') || jsonb_build_object('checkout', app.checkout_json(cs));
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
    if coalesce(prog.earn_on_guest_orders, true) then
      earn := coalesce((app.loyalty_points_for_order(o.id) ->> 'points')::int, 0);
      update orders set shadow_points_earned = earn where id = o.id;
    end if;
  end if;

  return public.get_order(o.id, p_payload ->> 'guest_token');
end $function$

;

-- =============================================================================
-- OPENTABLE · reservations
--   READ   availability (party size + date → open times)
--   WRITE  book / cancel / update (slot lock → reservation)
--   SYNC   every 2–4 minutes: whatever changed on OpenTable (new bookings made on
--          opentable.com or by phone, seated, finished, no-shows, cancellations)
--          is pulled into the app.
-- The simulator below plays OpenTable's side so all of this works before go-live.
-- =============================================================================
create table if not exists reservations (
  id uuid primary key default gen_random_uuid(),
  brand_id uuid not null references brands(id) on delete cascade,
  store_id uuid not null references stores(id) on delete cascade,
  customer_id uuid references customers(id) on delete set null,
  guest_session_id uuid,
  first_name text not null default '',
  last_name text not null default '',
  email text,
  phone_10d text,
  party_size integer not null check (party_size between 1 and 50),
  start_at timestamptz not null,
  duration_minutes integer not null default 90,
  status text not null default 'REQUESTED' check (status in ('PENDING_PAYMENT', 'REQUESTED', 'CONFIRMED', 'ARRIVED', 'LATE', 'SEATED',
                                                             'COMPLETED', 'CANCELLED', 'NO_SHOW', 'FAILED')),
  source text not null default 'APP' check (source in ('APP', 'OPENTABLE', 'PHONE', 'WALK_IN', 'STAFF')),
  occasion text,
  seating_preference text,
  special_request text,
  dietary text,
  table_label text,
  cancel_reason text,
  deposit_cents integer not null default 0,
  checkout_session_id uuid,
  ot_reservation_id text,
  ot_confirmation_number text,
  ot_version integer not null default 0,
  ot_slot_lock_id text,
  failure_reason text,
  idempotency_key text,
  version integer not null default 1,
  synced_at timestamptz,
  created_at timestamptz not null default now(),
  updated_at timestamptz not null default now(),
  unique (brand_id, idempotency_key)
);
create unique index if not exists reservations_ot_idx on reservations (store_id, ot_reservation_id) where ot_reservation_id is not null;
create index if not exists reservations_store_time_idx on reservations (store_id, start_at);
create index if not exists reservations_customer_idx on reservations (customer_id, start_at desc);
alter table reservations enable row level security;
drop policy if exists reservations_read on reservations;
create policy reservations_read on reservations for select
  using (customer_id = app.current_customer_id(brand_id) or app.is_operator(brand_id, store_id));

create or replace function app.touch_reservation() returns trigger language plpgsql as $$
begin
  new.updated_at := now();
  if tg_op = 'UPDATE' and (new.status, new.start_at, new.party_size, new.table_label) is distinct from (old.status, old.start_at, old.party_size, old.table_label) then
    new.version := old.version + 1;
  end if;
  return new;
end $$;
drop trigger if exists reservations_touch on reservations;
create trigger reservations_touch before update on reservations for each row execute function app.touch_reservation();

alter table payment_checkout_sessions drop constraint if exists payment_checkout_sessions_reservation_fk;
alter table payment_checkout_sessions add constraint payment_checkout_sessions_reservation_fk foreign key (reservation_id) references reservations(id) on delete cascade;

-- ---- OpenTable's side, simulated --------------------------------------------------
create table if not exists ot_sim_tables (
  id uuid primary key default gen_random_uuid(),
  store_id uuid not null references stores(id) on delete cascade,
  label text not null,
  min_party integer not null default 1,
  max_party integer not null default 4,
  unique (store_id, label)
);
create table if not exists ot_sim_reservations (
  id uuid primary key default gen_random_uuid(),
  store_id uuid not null references stores(id) on delete cascade,
  ot_reservation_id text not null unique default ('OT-' || upper(substr(md5(gen_random_uuid()::text), 1, 10))),
  confirmation_number text not null default (floor(random() * 900000 + 100000)::bigint::text),
  table_id uuid references ot_sim_tables(id) on delete set null,
  party_size integer not null,
  start_at timestamptz not null,
  end_at timestamptz not null,
  state text not null default 'Booked' check (state in ('Pending', 'Booked', 'Arrived', 'Seated', 'Done', 'Cancelled', 'NoShow')),
  guest jsonb not null default '{}'::jsonb,
  notes text,
  origin text not null default 'OpenTable',
  version integer not null default 1,
  updated_at timestamptz not null default now()
);
create index if not exists ot_sim_res_idx on ot_sim_reservations (store_id, start_at);
create index if not exists ot_sim_res_upd_idx on ot_sim_reservations (store_id, updated_at);
create table if not exists ot_sim_slot_locks (
  id text primary key default ('lock_' || substr(md5(gen_random_uuid()::text), 1, 16)),
  store_id uuid not null references stores(id) on delete cascade,
  table_id uuid not null references ot_sim_tables(id) on delete cascade,
  party_size integer not null,
  start_at timestamptz not null,
  end_at timestamptz not null,
  expires_at timestamptz not null,
  used boolean not null default false
);
alter table ot_sim_tables enable row level security;
alter table ot_sim_reservations enable row level security;
alter table ot_sim_slot_locks enable row level security;

create table if not exists integration_sync_state (
  store_id uuid not null references stores(id) on delete cascade,
  provider text not null,
  last_sync_at timestamptz,
  cursor_at timestamptz,
  primary key (store_id, provider)
);
alter table integration_sync_state enable row level security;

-- table time by party size (settings.turn_times: {"2":90,"4":105,"6":120,"99":150})
create or replace function app.turn_minutes(p_settings jsonb, p_party integer) returns integer
language sql immutable as $$
  select coalesce((select (value #>> '{}')::int from jsonb_each(coalesce(p_settings -> 'turn_times', '{"2":90,"4":105,"6":120,"99":150}'::jsonb))
                    where key::int >= p_party order by key::int limit 1), 150);
$$;

create or replace function app.ot_sim_free_table(p_store uuid, p_start timestamptz, p_end timestamptz, p_party integer) returns uuid
language sql stable security definer set search_path = public, app as $$
  select t.id from ot_sim_tables t
   where t.store_id = p_store and p_party between t.min_party and t.max_party
     and not exists (select 1 from ot_sim_reservations r where r.table_id = t.id and r.state in ('Pending', 'Booked', 'Arrived', 'Seated')
                      and tstzrange(r.start_at, r.end_at) && tstzrange(p_start, p_end))
     and not exists (select 1 from ot_sim_slot_locks l where l.table_id = t.id and not l.used and l.expires_at > now()
                      and tstzrange(l.start_at, l.end_at) && tstzrange(p_start, p_end))
   order by t.max_party, (t.label ilike 'patio%'), t.label limit 1;
$$;

-- READ (simulated): open times on a date for a party
create or replace function app.ot_sim_availability(p_store uuid, p_date date, p_party integer, p_settings jsonb) returns jsonb
language plpgsql stable security definer set search_path = public, app as $$
declare s stores; h store_hours; t time; slot integer := coalesce((p_settings ->> 'slot_minutes')::int, 15);
  lead integer := coalesce((p_settings ->> 'lead_minutes')::int, 60); last_seat integer := coalesce((p_settings ->> 'last_seating_before_close')::int, 60);
  st timestamptz; dur integer := app.turn_minutes(p_settings, p_party); out jsonb := '[]'::jsonb; last_t time;
begin
  select * into s from stores where id = p_store;
  select * into h from store_hours where store_id = p_store and day_of_week = extract(dow from p_date)::int;
  if not found then return out; end if;
  last_t := h.closes_at - make_interval(mins => last_seat);
  t := h.opens_at;
  while t <= last_t loop
    st := (p_date + t) at time zone s.timezone;
    out := out || jsonb_build_object('time', to_char(t, 'HH24:MI'), 'label', to_char(t, 'FMHH12:MI AM'), 'start_at', st,
      'available', st > now() + make_interval(mins => lead) and app.ot_sim_free_table(p_store, st, st + make_interval(mins => dur), p_party) is not null);
    exit when t + make_interval(mins => slot) <= t;   -- midnight wrap
    t := t + make_interval(mins => slot);
  end loop;
  return out;
end $$;

-- Public: what can this party book? (live mode → the app asks the opentable Edge Function)
create or replace function public.reservation_availability(p_store_id uuid, p_date date, p_party_size integer) returns jsonb
language plpgsql stable security definer set search_path = public, app as $$
declare s stores; c integration_connections; st jsonb; maxp integer;
begin
  select * into s from stores where id = p_store_id;
  if not found then raise exception 'Unknown location.'; end if;
  c := app.connection(s.brand_id, s.id, 'OPENTABLE');
  st := coalesce(c.settings, '{}'::jsonb);
  maxp := coalesce((st ->> 'max_party')::int, 10);
  if c.id is null or c.mode = 'OFF' then
    return jsonb_build_object('mode', 'OFF', 'slots', '[]'::jsonb, 'phone', s.phone,
      'message', coalesce(st ->> 'off_message', 'Online reservations are not open for this restaurant. Please call us.'));
  end if;
  if p_party_size < 1 or p_party_size > maxp then
    return jsonb_build_object('mode', c.mode, 'slots', '[]'::jsonb, 'max_party', maxp,
      'message', 'For parties over ' || maxp || ' please send an event inquiry.');
  end if;
  if p_date < (now() at time zone s.timezone)::date or p_date > (now() at time zone s.timezone)::date + coalesce((st ->> 'days_ahead')::int, 60) then
    return jsonb_build_object('mode', c.mode, 'slots', '[]'::jsonb, 'message', 'Pick a date within the next ' || coalesce((st ->> 'days_ahead')::int, 60) || ' days.');
  end if;
  if c.mode <> 'SIMULATED' then
    return jsonb_build_object('mode', c.mode, 'use_function', true, 'deposit_cents_per_guest', coalesce((st ->> 'deposit_cents_per_guest')::int, 0), 'max_party', maxp);
  end if;
  return jsonb_build_object('mode', c.mode, 'date', p_date, 'party_size', p_party_size,
    'slots', app.ot_sim_availability(s.id, p_date, p_party_size, st),
    'deposit_cents_per_guest', coalesce((st ->> 'deposit_cents_per_guest')::int, 0),
    'max_party', maxp, 'duration_minutes', app.turn_minutes(st, p_party_size));
end $$;

create or replace function app.reservation_json(r reservations) returns jsonb
language sql stable security definer set search_path = public, app as $$
  select jsonb_build_object('id', r.id, 'store_id', r.store_id, 'store_name', s.name, 'status', r.status, 'source', r.source,
    'party_size', r.party_size, 'start_at', r.start_at, 'local_time', to_char(r.start_at at time zone s.timezone, 'Dy, Mon FMDD · FMHH12:MI AM'),
    'local_date', to_char(r.start_at at time zone s.timezone, 'YYYY-MM-DD'), 'local_clock', to_char(r.start_at at time zone s.timezone, 'HH24:MI'),
    'duration_minutes', r.duration_minutes, 'first_name', r.first_name, 'last_name', r.last_name, 'email', r.email, 'phone', r.phone_10d,
    'occasion', r.occasion, 'seating_preference', r.seating_preference, 'special_request', r.special_request, 'dietary', r.dietary,
    'table_label', r.table_label, 'deposit_cents', r.deposit_cents, 'confirmation', r.ot_confirmation_number,
    'failure_reason', r.failure_reason, 'cancel_reason', r.cancel_reason, 'updated_at', r.updated_at,
    'checkout', (select app.checkout_json(cs) from payment_checkout_sessions cs where cs.id = r.checkout_session_id))
  from stores s where s.id = r.store_id;
$$;

-- WRITE: the booking itself (simulated → OpenTable simulator; live → opentable Edge Function)
create or replace function app.ot_commit(p_reservation uuid) returns reservations
language plpgsql volatile security definer set search_path = public, app as $$
declare r reservations; c integration_connections; l ot_sim_slot_locks; ot ot_sim_reservations; req bigint; tbl uuid;
begin
  select * into r from reservations where id = p_reservation for update;
  c := app.connection(r.brand_id, r.store_id, 'OPENTABLE');
  if c.mode = 'SIMULATED' then
    select * into l from ot_sim_slot_locks where id = r.ot_slot_lock_id;
    tbl := case when l.id is not null and not l.used and l.expires_at > now() then l.table_id
                else app.ot_sim_free_table(r.store_id, r.start_at, r.start_at + make_interval(mins => r.duration_minutes), r.party_size) end;
    if tbl is null then
      update reservations set status = 'FAILED', failure_reason = 'That time was taken while you were booking. Please pick another.' where id = r.id returning * into r;
      perform app.log_run(r.brand_id, r.store_id, 'OPENTABLE', 'BOOK', false, c.mode, 'Slot no longer available.', jsonb_build_object('reservation_id', r.id));
      return r;
    end if;
    insert into ot_sim_reservations (store_id, table_id, party_size, start_at, end_at, state, guest, notes, origin)
    values (r.store_id, tbl, r.party_size, r.start_at, r.start_at + make_interval(mins => r.duration_minutes), 'Booked',
      jsonb_build_object('firstName', r.first_name, 'lastName', r.last_name, 'email', r.email, 'phone', r.phone_10d),
      nullif(concat_ws(' · ', r.occasion, r.seating_preference, r.special_request, r.dietary), ''), 'App')
    returning * into ot;
    update ot_sim_slot_locks set used = true where id = l.id;
    update reservations set status = 'CONFIRMED', ot_reservation_id = ot.ot_reservation_id, ot_confirmation_number = ot.confirmation_number,
      ot_version = ot.version, table_label = (select label from ot_sim_tables where id = ot.table_id), synced_at = now(), failure_reason = null
     where id = r.id returning * into r;
    perform app.log_run(r.brand_id, r.store_id, 'OPENTABLE', 'BOOK', true, c.mode,
      format('Booked party of %s (confirmation %s).', r.party_size, r.ot_confirmation_number),
      jsonb_build_object('reservation_id', r.id, 'ot_reservation_id', ot.ot_reservation_id));
    return r;
  end if;
  update reservations set status = 'REQUESTED' where id = r.id returning * into r;
  req := app.call_function('opentable', jsonb_build_object('action', 'book', 'reservation_id', r.id, 'brand_id', r.brand_id, 'store_id', r.store_id));
  if req is null then
    update reservations set status = 'FAILED', failure_reason = 'Reservations are not connected yet. Please call the restaurant.' where id = r.id returning * into r;
    perform app.log_run(r.brand_id, r.store_id, 'OPENTABLE', 'BOOK', false, c.mode, 'Edge Functions are not set up yet.');
  end if;
  return r;
end $$;

-- Live booking result from the opentable Edge Function.
create or replace function public.opentable_booking_result(p_reservation_id uuid, p_ok boolean, p_ot_reservation_id text, p_confirmation text,
  p_error text, p_raw jsonb default '{}'::jsonb) returns jsonb
language plpgsql volatile security definer set search_path = public, app as $$
declare r reservations;
begin
  update reservations set status = case when p_ok then 'CONFIRMED' else 'FAILED' end, ot_reservation_id = coalesce(p_ot_reservation_id, ot_reservation_id),
    ot_confirmation_number = coalesce(p_confirmation, ot_confirmation_number), failure_reason = case when p_ok then null else left(p_error, 300) end,
    synced_at = now()
   where id = p_reservation_id returning * into r;
  perform public.integration_report(r.brand_id, r.store_id, 'OPENTABLE', 'BOOK', p_ok,
    case when p_ok then 'Booked on OpenTable (confirmation ' || coalesce(p_confirmation, '?') || ').' else 'OpenTable booking failed: ' || coalesce(p_error, '?') end,
    jsonb_build_object('reservation_id', r.id) || coalesce(p_raw, '{}'::jsonb));
  return app.reservation_json(r);
end $$;

-- Public: book a table. Signed-in members, or guests with a guest token.
create or replace function public.book_reservation(p jsonb) returns jsonb
language plpgsql volatile security definer set search_path = public, app as $$
declare v_brand uuid := (p ->> 'brand_id')::uuid; s stores; c integration_connections; st jsonb; v_customer uuid; g guest_sessions; cu customers;
  r reservations; v_start timestamptz := (p ->> 'start_at')::timestamptz; v_party integer := (p ->> 'party_size')::int; dur integer;
  tbl uuid; lock ot_sim_slot_locks; dep integer; cs payment_checkout_sessions; v_key text := nullif(btrim(p ->> 'idempotency_key'), '');
begin
  select * into s from stores where id = (p ->> 'store_id')::uuid and brand_id = v_brand;
  if not found then raise exception 'Pick a restaurant.'; end if;
  if v_key is not null then
    select * into r from reservations where brand_id = v_brand and idempotency_key = v_key;
    if found then return app.reservation_json(r) || jsonb_build_object('idempotent_replay', true); end if;
  end if;
  c := app.connection(v_brand, s.id, 'OPENTABLE');
  if c.id is null or c.mode = 'OFF' then raise exception 'Online reservations are not open for this restaurant. Please call us.'; end if;
  st := coalesce(c.settings, '{}'::jsonb);
  if v_party is null or v_party < 1 or v_party > coalesce((st ->> 'max_party')::int, 10) then
    raise exception 'Online bookings are for 1 to % guests.', coalesce((st ->> 'max_party')::int, 10);
  end if;
  if v_start is null or v_start < now() + make_interval(mins => coalesce((st ->> 'lead_minutes')::int, 60)) then
    raise exception 'Please pick a later time.';
  end if;
  v_customer := app.current_customer_id(v_brand);
  if v_customer is null then
    g := app.guest_from_token(v_brand, p ->> 'guest_token');
    if g.id is null then raise exception 'Sign in or continue as a guest first.'; end if;
  else
    select * into cu from customers where id = v_customer;
  end if;
  if (select count(*) from reservations where start_at > now() and status in ('REQUESTED', 'CONFIRMED', 'PENDING_PAYMENT')
        and ((v_customer is not null and customer_id = v_customer) or (g.id is not null and guest_session_id = g.id))) >= 5 then
    raise exception 'You already have 5 upcoming reservations.';
  end if;
  dur := app.turn_minutes(st, v_party);

  if c.mode = 'SIMULATED' then
    tbl := app.ot_sim_free_table(s.id, v_start, v_start + make_interval(mins => dur), v_party);
    if tbl is null then raise exception 'That time was just taken. Please pick another.'; end if;
    insert into ot_sim_slot_locks (store_id, table_id, party_size, start_at, end_at, expires_at)
    values (s.id, tbl, v_party, v_start, v_start + make_interval(mins => dur), now() + interval '15 minutes') returning * into lock;
  end if;

  dep := coalesce((st ->> 'deposit_cents_per_guest')::int, 0) * v_party;
  insert into reservations (brand_id, store_id, customer_id, guest_session_id, first_name, last_name, email, phone_10d, party_size, start_at,
    duration_minutes, status, source, occasion, seating_preference, special_request, dietary, deposit_cents, ot_slot_lock_id, idempotency_key)
  values (v_brand, s.id, v_customer, g.id,
    coalesce(nullif(btrim(p ->> 'first_name'), ''), cu.first_name, split_part(g.guest_name, ' ', 1), ''),
    coalesce(nullif(btrim(p ->> 'last_name'), ''), cu.last_name, nullif(btrim(substr(g.guest_name, length(split_part(g.guest_name, ' ', 1)) + 1)), ''), ''),
    coalesce(nullif(btrim(p ->> 'email'), ''), cu.email, g.guest_email), coalesce(app.phone_10d(p ->> 'phone'), cu.phone_10d, g.guest_phone_10d),
    v_party, v_start, dur, case when dep > 0 then 'PENDING_PAYMENT' else 'REQUESTED' end, 'APP',
    left(nullif(btrim(p ->> 'occasion'), ''), 60), left(nullif(btrim(p ->> 'seating_preference'), ''), 60),
    left(nullif(btrim(p ->> 'special_request'), ''), 500), left(nullif(btrim(p ->> 'dietary'), ''), 200), dep, lock.id, v_key)
  returning * into r;

  if dep > 0 then
    if app.checkout_required(v_brand, s.id) is null then
      raise exception 'This restaurant asks for a deposit, but payments are not set up yet. Please call us.';
    end if;
    cs := app.checkout_create(v_brand, s.id, 'RESERVATION_DEPOSIT', null, r.id, dep, v_customer, g.id);
    update reservations set checkout_session_id = cs.id where id = r.id returning * into r;
    return app.reservation_json(r);
  end if;
  r := app.ot_commit(r.id);
  return app.reservation_json(r);
end $$;

-- After a deposit payment: book it, or let the slot go.
create or replace function app.reservation_after_payment(p_reservation uuid, p_ok boolean, cs payment_checkout_sessions) returns void
language plpgsql volatile security definer set search_path = public, app as $$
declare r reservations;
begin
  select * into r from reservations where id = p_reservation for update;
  if r.status <> 'PENDING_PAYMENT' then return; end if;
  if p_ok then
    perform app.ot_commit(r.id);
  else
    update reservations set status = 'CANCELLED', cancel_reason = 'Deposit not paid' where id = r.id;
    update ot_sim_slot_locks set expires_at = now() where id = r.ot_slot_lock_id;
  end if;
end $$;

create or replace function public.my_reservations(p_brand_id uuid, p_guest_token text default null) returns jsonb
language plpgsql stable security definer set search_path = public, app as $$
declare v_customer uuid := app.current_customer_id(p_brand_id); g guest_sessions;
begin
  if v_customer is null then g := app.guest_from_token(p_brand_id, p_guest_token); end if;
  if v_customer is null and g.id is null then return '[]'::jsonb; end if;
  return (select coalesce(jsonb_agg(app.reservation_json(r) order by r.start_at desc), '[]'::jsonb) from reservations r
           where r.brand_id = p_brand_id and ((v_customer is not null and r.customer_id = v_customer) or (g.id is not null and r.guest_session_id = g.id))
             and r.start_at > now() - interval '180 days');
end $$;

create or replace function public.get_reservation(p_reservation_id uuid, p_guest_token text default null) returns jsonb
language plpgsql stable security definer set search_path = public, app as $$
declare r reservations; g guest_sessions;
begin
  select * into r from reservations where id = p_reservation_id;
  if not found then raise exception 'Reservation not found.'; end if;
  g := app.guest_from_token(r.brand_id, p_guest_token);
  if not (r.customer_id is not distinct from app.current_customer_id(r.brand_id) and r.customer_id is not null
          or (g.id is not null and r.guest_session_id = g.id) or app.is_operator(r.brand_id, r.store_id)) then
    raise exception 'Reservation not found.';
  end if;
  return app.reservation_json(r);
end $$;

-- WRITE: cancel (guest or staff) / change status or table (staff) — written back to OpenTable.
create or replace function app.ot_write_change(r reservations, p_action text) returns void
language plpgsql volatile security definer set search_path = public, app as $$
declare c integration_connections; req bigint;
begin
  c := app.connection(r.brand_id, r.store_id, 'OPENTABLE');
  if r.ot_reservation_id is null or c.id is null or c.mode = 'OFF' then return; end if;
  if c.mode = 'SIMULATED' then
    update ot_sim_reservations set state = case r.status when 'CANCELLED' then 'Cancelled' when 'SEATED' then 'Seated' when 'COMPLETED' then 'Done'
                                                       when 'NO_SHOW' then 'NoShow' when 'ARRIVED' then 'Arrived' when 'LATE' then 'Booked' else state end,
      party_size = r.party_size, start_at = r.start_at, end_at = r.start_at + make_interval(mins => r.duration_minutes),
      version = version + 1, updated_at = now()
     where ot_reservation_id = r.ot_reservation_id;
    update reservations set ot_version = (select version from ot_sim_reservations where ot_reservation_id = r.ot_reservation_id), synced_at = now() where id = r.id;
    perform app.log_run(r.brand_id, r.store_id, 'OPENTABLE', upper(p_action), true, c.mode,
      format('%s written to OpenTable (%s).', initcap(p_action), coalesce(r.ot_confirmation_number, r.ot_reservation_id)), jsonb_build_object('reservation_id', r.id));
  else
    req := app.call_function('opentable', jsonb_build_object('action', p_action, 'reservation_id', r.id, 'brand_id', r.brand_id, 'store_id', r.store_id));
    if req is null then perform app.log_run(r.brand_id, r.store_id, 'OPENTABLE', upper(p_action), false, c.mode, 'Edge Functions are not set up yet.'); end if;
  end if;
end $$;

create or replace function public.cancel_reservation(p_reservation_id uuid, p_guest_token text default null, p_reason text default null) returns jsonb
language plpgsql volatile security definer set search_path = public, app as $$
declare r reservations; g guest_sessions; cs payment_checkout_sessions;
begin
  select * into r from reservations where id = p_reservation_id for update;
  if not found then raise exception 'Reservation not found.'; end if;
  g := app.guest_from_token(r.brand_id, p_guest_token);
  if not ((r.customer_id is not null and r.customer_id = app.current_customer_id(r.brand_id)) or (g.id is not null and r.guest_session_id = g.id)) then
    raise exception 'Reservation not found.';
  end if;
  if r.status not in ('PENDING_PAYMENT', 'REQUESTED', 'CONFIRMED', 'FAILED') then raise exception 'This reservation can no longer be changed online.'; end if;
  if r.start_at < now() then raise exception 'This reservation has started. Please call the restaurant.'; end if;
  update reservations set status = 'CANCELLED', cancel_reason = coalesce(left(p_reason, 200), 'Cancelled by guest') where id = r.id returning * into r;
  update ot_sim_slot_locks set expires_at = now() where id = r.ot_slot_lock_id;
  if r.checkout_session_id is not null then
    select * into cs from payment_checkout_sessions where id = r.checkout_session_id;
    if cs.status in ('CREATED', 'OPEN') then perform app.checkout_finalize(cs.id, false, null, 'CANCELLED'); end if;
  end if;
  perform app.ot_write_change(r, 'cancel');
  return app.reservation_json(r);
end $$;

-- ---- restaurant app: reservation book -------------------------------------------
create or replace function public.op_reservations(p_store_id uuid, p_from date default null, p_days integer default 1) returns jsonb
language plpgsql stable security definer set search_path = public, app as $$
declare s stores; d date;
begin
  select * into s from stores where id = p_store_id;
  perform app.require_operator(s.brand_id, s.id, 'CURBSIDE_RUNNER');
  d := coalesce(p_from, (now() at time zone s.timezone)::date);
  return jsonb_build_object(
    'store_id', s.id, 'date', d, 'connection', (select jsonb_build_object('mode', c.mode, 'status', c.status,
        'interval', c.sync_interval_minutes, 'last_error', c.last_error) from app.connection(s.brand_id, s.id, 'OPENTABLE') c),
    'last_sync_at', (select last_sync_at from integration_sync_state where store_id = s.id and provider = 'OPENTABLE'),
    'reservations', (select coalesce(jsonb_agg(app.reservation_json(r) order by r.start_at), '[]'::jsonb) from reservations r
       where r.store_id = s.id and r.start_at >= (d::timestamp at time zone s.timezone)
         and r.start_at < ((d + greatest(1, least(p_days, 31)))::timestamp at time zone s.timezone)),
    'covers', (select coalesce(sum(party_size), 0) from reservations r where r.store_id = s.id and r.status in ('CONFIRMED', 'ARRIVED', 'SEATED', 'COMPLETED', 'LATE')
       and r.start_at >= (d::timestamp at time zone s.timezone) and r.start_at < ((d + 1)::timestamp at time zone s.timezone)));
end $$;

create or replace function public.op_update_reservation(p_reservation_id uuid, p_patch jsonb) returns jsonb
language plpgsql volatile security definer set search_path = public, app as $$
declare r reservations; op operator_users; v_status text := upper(nullif(p_patch ->> 'status', ''));
begin
  select * into r from reservations where id = p_reservation_id for update;
  if not found then raise exception 'Reservation not found.'; end if;
  op := app.require_operator(r.brand_id, r.store_id, 'SHIFT_LEAD');
  if v_status is not null and v_status not in ('CONFIRMED', 'ARRIVED', 'LATE', 'SEATED', 'COMPLETED', 'CANCELLED', 'NO_SHOW') then
    raise exception 'Unknown status.';
  end if;
  update reservations set status = coalesce(v_status, status), table_label = coalesce(nullif(p_patch ->> 'table_label', ''), table_label),
    party_size = coalesce((p_patch ->> 'party_size')::int, party_size),
    cancel_reason = case when v_status = 'CANCELLED' then coalesce(p_patch ->> 'reason', 'Cancelled by the restaurant') else cancel_reason end
   where id = r.id returning * into r;
  perform app.audit(r.brand_id, 'RESERVATION_CHANGE', 'OPERATOR', op.id, 'reservations', r.id, 'INTERNAL', p_patch);
  perform app.ot_write_change(r, case when v_status = 'CANCELLED' then 'cancel' else 'update' end);
  return app.reservation_json(r);
end $$;

-- =============================================================================
-- OPENTABLE · SYNC  (every 2–4 minutes)
-- One OpenTable record → our reservation. Record shape (the live Sync API is mapped to this
-- by the Edge Function; the simulator produces it directly):
--   {id, confirmationNumber, version, state, partySize, dateTime (ISO), durationMinutes,
--    guest:{firstName,lastName,email,phone}, notes, tableLabel, origin, updatedAt}
-- =============================================================================
create or replace function app.ot_upsert(p_store uuid, rec jsonb) returns text
language plpgsql volatile security definer set search_path = public, app as $$
declare s stores; r reservations; v_status text; v_cust uuid; v_ver integer := coalesce((rec ->> 'version')::int, 0);
begin
  select * into s from stores where id = p_store;
  v_status := case lower(coalesce(rec ->> 'state', ''))
    when 'pending' then 'REQUESTED' when 'booked' then 'CONFIRMED' when 'confirmed' then 'CONFIRMED' when 'arrived' then 'ARRIVED'
    when 'late' then 'LATE' when 'seated' then 'SEATED' when 'done' then 'COMPLETED' when 'finished' then 'COMPLETED' when 'completed' then 'COMPLETED'
    when 'cancelled' then 'CANCELLED' when 'canceled' then 'CANCELLED' when 'noshow' then 'NO_SHOW' when 'no_show' then 'NO_SHOW'
    else 'CONFIRMED' end;
  select * into r from reservations where store_id = p_store and ot_reservation_id = rec ->> 'id' for update;
  if found then
    if v_ver > 0 and v_ver <= r.ot_version then return 'same'; end if;
    update reservations set status = v_status, party_size = coalesce((rec ->> 'partySize')::int, party_size),
      start_at = coalesce((rec ->> 'dateTime')::timestamptz, start_at), duration_minutes = coalesce((rec ->> 'durationMinutes')::int, duration_minutes),
      table_label = coalesce(rec ->> 'tableLabel', table_label), ot_version = greatest(v_ver, ot_version), synced_at = now(),
      cancel_reason = case when v_status = 'CANCELLED' and cancel_reason is null then 'Cancelled on OpenTable' else cancel_reason end
     where id = r.id;
    return 'updated';
  end if;
  select id into v_cust from customers where brand_id = s.brand_id and not is_anonymized
     and (((rec #>> '{guest,email}') is not null and lower(email) = lower(rec #>> '{guest,email}'))
          or ((rec #>> '{guest,phone}') is not null and phone_10d = app.phone_10d(rec #>> '{guest,phone}')))
   order by created_at limit 1;
  insert into reservations (brand_id, store_id, customer_id, first_name, last_name, email, phone_10d, party_size, start_at, duration_minutes,
    status, source, special_request, table_label, ot_reservation_id, ot_confirmation_number, ot_version, synced_at)
  values (s.brand_id, s.id, v_cust, coalesce(rec #>> '{guest,firstName}', ''), coalesce(rec #>> '{guest,lastName}', ''), rec #>> '{guest,email}',
    app.phone_10d(rec #>> '{guest,phone}'), coalesce((rec ->> 'partySize')::int, 2), (rec ->> 'dateTime')::timestamptz,
    coalesce((rec ->> 'durationMinutes')::int, 90), v_status,
    case lower(coalesce(rec ->> 'origin', '')) when 'phone' then 'PHONE' when 'walkin' then 'WALK_IN' when 'app' then 'APP' else 'OPENTABLE' end,
    nullif(rec ->> 'notes', ''), rec ->> 'tableLabel', rec ->> 'id', rec ->> 'confirmationNumber', v_ver, now());
  return 'created';
end $$;

-- Live sync results from the opentable-sync Edge Function (and the simulator).
create or replace function public.opentable_ingest(p_store_id uuid, p_records jsonb, p_cursor timestamptz default null) returns jsonb
language plpgsql volatile security definer set search_path = public, app as $$
declare s stores; rec jsonb; res text; n_new integer := 0; n_upd integer := 0;
begin
  select * into s from stores where id = p_store_id;
  for rec in select value from jsonb_array_elements(coalesce(p_records, '[]'::jsonb)) loop
    res := app.ot_upsert(s.id, rec);
    if res = 'created' then n_new := n_new + 1; elsif res = 'updated' then n_upd := n_upd + 1; end if;
  end loop;
  insert into integration_sync_state (store_id, provider, last_sync_at, cursor_at) values (s.id, 'OPENTABLE', now(), coalesce(p_cursor, now()))
  on conflict (store_id, provider) do update set last_sync_at = now(), cursor_at = coalesce(p_cursor, integration_sync_state.cursor_at);
  perform public.integration_report(s.brand_id, s.id, 'OPENTABLE', 'SYNC', true, format('Synced: %s new, %s changed.', n_new, n_upd),
    jsonb_build_object('created', n_new, 'updated', n_upd));
  return jsonb_build_object('created', n_new, 'updated', n_upd);
end $$;

-- The simulator's OpenTable sees life between syncs: bookings made on opentable.com and by phone,
-- guests arriving and finishing, the odd no-show and cancellation.
create or replace function app.ot_sim_tick(p_store uuid) returns void
language plpgsql volatile security definer set search_path = public, app as $$
declare s stores; st jsonb; t timestamptz; d date; slot jsonb; tbl uuid; party integer; i integer;
  names text[] := array['Avery','Jordan','Morgan','Riley','Casey','Quinn','Taylor','Jamie','Drew','Reese'];
  lasts text[] := array['Hall','Patel','Nguyen','Kim','Rossi','Haddad','Brooks','Lopez','Khan','Bell'];
begin
  select * into s from stores where id = p_store;
  st := coalesce((app.connection(s.brand_id, s.id, 'OPENTABLE')).settings, '{}'::jsonb);
  update ot_sim_reservations set state = case when random() < 0.08 then 'NoShow' else 'Seated' end, version = version + 1, updated_at = now()
   where store_id = p_store and state in ('Booked', 'Arrived') and start_at < now() - interval '10 minutes';
  update ot_sim_reservations set state = 'Done', version = version + 1, updated_at = now()
   where store_id = p_store and state = 'Seated' and end_at < now();
  if random() < 0.04 then
    update ot_sim_reservations set state = 'Cancelled', version = version + 1, updated_at = now()
     where id = (select id from ot_sim_reservations where store_id = p_store and state = 'Booked' and origin <> 'App' and start_at > now() + interval '2 hours'
                  order by random() limit 1);
  end if;
  if random() < 0.12 then
    party := (array[2,2,2,3,4,4,5,6])[1 + floor(random() * 8)::int];
    for i in 1..6 loop
      d := (now() at time zone s.timezone)::date + floor(random() * 10)::int;
      select value into slot from jsonb_array_elements(app.ot_sim_availability(p_store, d, party, st)) where (value ->> 'available')::boolean order by random() limit 1;
      exit when slot is not null;
    end loop;
    if slot is not null then
      t := (slot ->> 'start_at')::timestamptz;
      tbl := app.ot_sim_free_table(p_store, t, t + make_interval(mins => app.turn_minutes(st, party)), party);
      if tbl is not null then
        insert into ot_sim_reservations (store_id, table_id, party_size, start_at, end_at, state, guest, origin)
        values (p_store, tbl, party, t, t + make_interval(mins => app.turn_minutes(st, party)), 'Booked',
          jsonb_build_object('firstName', names[1 + floor(random() * 10)::int], 'lastName', lasts[1 + floor(random() * 10)::int],
            'phone', '313555' || lpad(floor(random() * 10000)::int::text, 4, '0')),
          case when random() < 0.7 then 'OpenTable' else 'Phone' end);
      end if;
    end if;
  end if;
end $$;

create or replace function app.opentable_sync(p_store uuid) returns jsonb
language plpgsql volatile security definer set search_path = public, app as $$
declare s stores; c integration_connections; ss integration_sync_state; rec record; recs jsonb := '[]'::jsonb; req bigint;
begin
  select * into s from stores where id = p_store;
  c := app.connection(s.brand_id, s.id, 'OPENTABLE');
  if c.id is null or c.mode = 'OFF' then return jsonb_build_object('skipped', true); end if;
  select * into ss from integration_sync_state where store_id = s.id and provider = 'OPENTABLE';
  if c.mode = 'SIMULATED' then
    perform app.ot_sim_tick(s.id);
    for rec in select * from ot_sim_reservations where store_id = s.id and updated_at > coalesce(ss.cursor_at, '-infinity'::timestamptz) order by updated_at loop
      recs := recs || jsonb_build_object('id', rec.ot_reservation_id, 'confirmationNumber', rec.confirmation_number, 'version', rec.version,
        'state', rec.state, 'partySize', rec.party_size, 'dateTime', rec.start_at, 'durationMinutes', extract(epoch from rec.end_at - rec.start_at)::int / 60,
        'guest', rec.guest, 'notes', rec.notes, 'tableLabel', (select label from ot_sim_tables where id = rec.table_id), 'origin', rec.origin,
        'updatedAt', rec.updated_at);
    end loop;
    return public.opentable_ingest(s.id, recs, coalesce((select max(updated_at) from ot_sim_reservations where store_id = s.id), ss.cursor_at));
  end if;
  insert into integration_sync_state (store_id, provider, last_sync_at) values (s.id, 'OPENTABLE', now())
  on conflict (store_id, provider) do update set last_sync_at = now();
  req := app.call_function('opentable-sync', jsonb_build_object('store_id', s.id, 'brand_id', s.brand_id, 'since', ss.cursor_at));
  if req is null then
    perform public.integration_report(s.brand_id, s.id, 'OPENTABLE', 'SYNC', false, 'Edge Functions are not set up yet (see docs/INTEGRATIONS.md).');
  end if;
  return jsonb_build_object('queued', req is not null);
end $$;

create or replace function public.op_sync_opentable(p_store_id uuid) returns jsonb
language plpgsql volatile security definer set search_path = public, app as $$
declare s stores;
begin
  select * into s from stores where id = p_store_id;
  perform app.require_operator(s.brand_id, s.id, 'SHIFT_LEAD');
  return app.opentable_sync(s.id);
end $$;

-- =============================================================================
-- NEXORA GUEST 360
-- Sign-ups, profiles, rewards (points / level), orders and reservations made in the
-- app are queued here and pushed to Nexora in batches:
--   reservations → POST {base}/api/catering/guests/reservations/inbound   (existing)
--   guests+orders → POST {base}/api/catering/guests/app/inbound            (added in Nexora)
-- Sends go out with pg_net and are retried until Nexora accepts each record.
-- Connection settings: base_url, source ("pcd-app"), locations {store_id: Nexora location id}.
-- Credentials: api_token (Bearer; Nexora's RESERVATIONS_INBOUND_TOKEN / APP_INBOUND_TOKEN).
-- =============================================================================
create table if not exists guest360_outbox (
  id bigserial primary key,
  brand_id uuid not null references brands(id) on delete cascade,
  kind text not null check (kind in ('GUEST', 'ORDER', 'RESERVATION')),
  entity_id uuid not null,
  status text not null default 'PENDING' check (status in ('PENDING', 'SENDING', 'SENT', 'FAILED', 'SKIPPED', 'SIMULATED')),
  attempts integer not null default 0,
  request_id bigint,
  last_error text,
  payload jsonb,
  next_attempt_at timestamptz not null default now(),
  created_at timestamptz not null default now(),
  updated_at timestamptz not null default now(),
  sent_at timestamptz
);
create unique index if not exists guest360_outbox_pending on guest360_outbox (brand_id, kind, entity_id) where status = 'PENDING';
create index if not exists guest360_outbox_status on guest360_outbox (status, next_attempt_at);
alter table guest360_outbox enable row level security;
drop policy if exists guest360_outbox_read on guest360_outbox;
create policy guest360_outbox_read on guest360_outbox for select using (app.is_operator(brand_id, null, 'STORE_MANAGER'));

create or replace function app.g360_enqueue(p_brand uuid, p_kind text, p_entity uuid) returns void
language plpgsql volatile security definer set search_path = public, app as $$
begin
  if p_entity is null or app.connection_mode(p_brand, null, 'NEXORA') = 'OFF' then return; end if;
  insert into guest360_outbox (brand_id, kind, entity_id) values (p_brand, p_kind, p_entity)
  on conflict (brand_id, kind, entity_id) where status = 'PENDING' do update set updated_at = now();
end $$;

create or replace function app.g360_trg() returns trigger
language plpgsql security definer set search_path = public, app as $$
begin
  if tg_table_name = 'customers' then
    perform app.g360_enqueue(new.brand_id, 'GUEST', new.id);
  elsif tg_table_name = 'loyalty_accounts' then
    if tg_op = 'INSERT' or (new.points_balance, new.tier, new.lifetime_points) is distinct from (old.points_balance, old.tier, old.lifetime_points) then
      perform app.g360_enqueue(new.brand_id, 'GUEST', new.customer_id);
    end if;
  elsif tg_table_name = 'orders' then
    if new.status not in ('PENDING_PAYMENT') and (tg_op = 'INSERT' or new.status is distinct from old.status) then
      perform app.g360_enqueue(new.brand_id, 'ORDER', new.id);
    end if;
  elsif tg_table_name = 'reservations' then
    if new.status not in ('PENDING_PAYMENT') and (tg_op = 'INSERT' or new.version is distinct from old.version) then
      perform app.g360_enqueue(new.brand_id, 'RESERVATION', new.id);
    end if;
  end if;
  return new;
end $$;
drop trigger if exists g360_customers on customers;
create trigger g360_customers after insert or update on customers for each row execute function app.g360_trg();
drop trigger if exists g360_loyalty on loyalty_accounts;
create trigger g360_loyalty after insert or update on loyalty_accounts for each row execute function app.g360_trg();
drop trigger if exists g360_orders on orders;
create trigger g360_orders after insert or update of status on orders for each row execute function app.g360_trg();
drop trigger if exists g360_reservations on reservations;
create trigger g360_reservations after insert or update on reservations for each row execute function app.g360_trg();

create or replace function app.g360_location(p_settings jsonb, p_store uuid) returns text
language sql immutable as $$
  select coalesce(p_settings #>> array['locations', p_store::text], p_settings ->> 'default_location_id');
$$;

create or replace function app.g360_guest_json(c customers) returns jsonb
language sql stable security definer set search_path = public, app as $$
  select jsonb_strip_nulls(jsonb_build_object('id', c.id, 'firstName', c.first_name, 'lastName', c.last_name, 'email', lower(c.email),
    'phone', c.phone_10d, 'birthday', c.birthday, 'anniversary', c.anniversary,
    'allergies', nullif(array_to_string(c.allergen_profile, ', '), ''), 'dietaryNotes', c.dietary_notes, 'tags', c.guest_tags,
    'marketingEmail', c.marketing_email, 'marketingSms', c.marketing_sms, 'sourceSystem', 'pcd-app', 'sourceGuestId', c.id));
$$;

-- one queued record → what Nexora expects (null = nothing to send)
create or replace function app.g360_payload(o guest360_outbox, p_settings jsonb) returns jsonb
language plpgsql stable security definer set search_path = public, app as $$
declare c customers; la loyalty_accounts; lp loyalty_programs; r reservations; s stores; ord orders; loc text;
begin
  if o.kind = 'GUEST' then
    select * into c from customers where id = o.entity_id;
    if not found or c.is_anonymized then return null; end if;
    select * into la from loyalty_accounts where customer_id = c.id;
    select * into lp from loyalty_programs where id = la.program_id;
    return app.g360_guest_json(c) || jsonb_strip_nulls(jsonb_build_object('version', extract(epoch from greatest(c.updated_at, c.created_at))::bigint * 1000 + coalesce(la.version, 0) % 1000,
      'memberSince', c.created_at, 'homeLocationId', app.g360_location(p_settings, c.preferred_store_id),
      'loyalty', case when la.id is null then null else jsonb_build_object('memberId', la.toast_loyalty_identifier, 'program', lp.name,
        'tier', la.tier, 'tierName', app.tier_info(lp, la.tier) ->> 'name', 'points', la.points_balance - la.points_held,
        'lifetimePoints', la.lifetime_points, 'pointsLabel', lp.points_label,
        'pointsValueCents', case when lp.redeem_points_per_dollar > 0 then floor((la.points_balance - la.points_held) * 100.0 / lp.redeem_points_per_dollar)::int else 0 end,
        'lastActivityAt', la.last_activity_at) end));
  elsif o.kind = 'RESERVATION' then
    select * into r from reservations where id = o.entity_id;
    if not found or r.status in ('PENDING_PAYMENT') then return null; end if;
    select * into s from stores where id = r.store_id;
    loc := app.g360_location(p_settings, s.id);
    if r.customer_id is not null then select * into c from customers where id = r.customer_id; end if;
    return jsonb_strip_nulls(jsonb_build_object('id', r.id, 'version', r.version + r.ot_version * 0, 'deleted', r.status = 'FAILED',
      'venue', jsonb_build_object('id', s.id, 'name', s.name, 'locationId', loc, 'timezone', s.timezone),
      'status', case when r.status = 'FAILED' then 'CANCELLED' else r.status end,
      'channel', case r.source when 'APP' then 'APP' when 'OPENTABLE' then 'ONLINE' when 'PHONE' then 'PHONE' when 'WALK_IN' then 'WALK_IN' else r.source end,
      'partySize', r.party_size,
      'startLocal', to_char(r.start_at at time zone s.timezone, 'YYYY-MM-DD HH24:MI:SS'),
      'endLocal', to_char((r.start_at + make_interval(mins => r.duration_minutes)) at time zone s.timezone, 'YYYY-MM-DD HH24:MI:SS'),
      'startUtc', to_char(r.start_at at time zone 'UTC', 'YYYY-MM-DD"T"HH24:MI:SS"Z"'),
      'externalSource', case when r.ot_reservation_id is not null then 'opentable' else 'pcd-app' end,
      'externalId', coalesce(r.ot_reservation_id, r.id::text), 'tableLabel', r.table_label, 'occasion', r.occasion,
      'seatingPreference', r.seating_preference, 'dietary', r.dietary, 'notes', r.special_request, 'cancelReason', r.cancel_reason,
      'bookedAtLocal', to_char(r.created_at at time zone s.timezone, 'YYYY-MM-DD HH24:MI:SS'),
      'guest', case when c.id is not null then app.g360_guest_json(c)
                    else jsonb_strip_nulls(jsonb_build_object('firstName', r.first_name, 'lastName', r.last_name, 'email', lower(r.email), 'phone', r.phone_10d,
                           'sourceSystem', 'pcd-app')) end));
  else
    select * into ord from orders where id = o.entity_id;
    if not found or ord.status = 'PENDING_PAYMENT' then return null; end if;
    select * into s from stores where id = ord.store_id;
    if ord.customer_id is not null then select * into c from customers where id = ord.customer_id; end if;
    return jsonb_strip_nulls(jsonb_build_object('id', ord.id, 'version', extract(epoch from ord.updated_at)::bigint,
      'locationId', app.g360_location(p_settings, s.id), 'storeName', s.name, 'orderNumber', ord.order_number, 'status', ord.status,
      'orderedAtLocal', to_char(coalesce(ord.placed_at, ord.updated_at) at time zone s.timezone, 'YYYY-MM-DD HH24:MI:SS'),
      'orderedAtUtc', to_char(coalesce(ord.placed_at, ord.updated_at) at time zone 'UTC', 'YYYY-MM-DD"T"HH24:MI:SS"Z"'),
      'fulfillment', ord.fulfillment_mode, 'channel', 'APP',
      'guest', case when c.id is not null then app.g360_guest_json(c)
                    else jsonb_strip_nulls(jsonb_build_object('firstName', ord.guest_name, 'email', lower(ord.guest_email), 'phone', ord.guest_phone_10d, 'sourceSystem', 'pcd-app')) end,
      'items', (select coalesce(jsonb_agg(jsonb_build_object('name', item_name, 'quantity', quantity, 'lineTotalCents', line_total_cents,
                  'options', nullif(selections_summary, ''))), '[]'::jsonb) from order_items where order_id = ord.id),
      'subtotalCents', ord.subtotal_cents, 'discountCents', ord.discount_cents, 'taxCents', ord.tax_cents, 'tipCents', ord.tip_cents,
      'deliveryFeeCents', ord.delivery_fee_cents, 'totalCents', ord.total_cents,
      'payment', (select string_agg(method_label, ' + ') from payment_intents where order_id = ord.id and status = 'CAPTURED'),
      'pointsEarned', ord.loyalty_points_earned, 'pointsRedeemed', ord.points_redeemed + ord.loyalty_points_held,
      'toastOrderGuid', ord.toast_order_guid));
  end if;
end $$;

-- Send what is queued (called every minute). Live → pg_net; simulated → kept as a preview.
create or replace function app.g360_push() returns jsonb
language plpgsql volatile security definer set search_path = public, app as $$
declare c integration_connections; base text; tok text; src text; o guest360_outbox; p jsonb; res jsonb; app_guests jsonb; app_orders jsonb;
  ids_res bigint[]; ids_app bigint[]; req bigint; n_sent integer := 0;
begin
  for c in select * from integration_connections where provider = 'NEXORA' and store_id is null and mode <> 'OFF' loop
    res := '[]'::jsonb; app_guests := '[]'::jsonb; app_orders := '[]'::jsonb; ids_res := '{}'; ids_app := '{}';
    src := coalesce(nullif(c.settings ->> 'source', ''), 'pcd-app');
    -- records that were waiting for a store mapping go again once the restaurant is mapped
    update guest360_outbox x set status = 'PENDING', next_attempt_at = now(), last_error = null
     where x.brand_id = c.brand_id and x.status = 'FAILED' and x.last_error like 'Pick the Nexora store%'
       and app.g360_location(c.settings, (select store_id from reservations where id = x.entity_id)) is not null
       and not exists (select 1 from guest360_outbox y where y.brand_id = x.brand_id and y.kind = x.kind and y.entity_id = x.entity_id and y.status = 'PENDING');
    for o in select * from guest360_outbox where brand_id = c.brand_id and status = 'PENDING' and next_attempt_at <= now()
              order by id limit 200 for update skip locked loop
      p := app.g360_payload(o, c.settings);
      if p is null then
        update guest360_outbox set status = 'SKIPPED', last_error = 'Nothing to send', updated_at = now() where id = o.id;
        continue;
      end if;
      if o.kind = 'RESERVATION' and (p #>> '{venue,locationId}') is null then
        if c.mode = 'SIMULATED' then
          p := jsonb_set(p, '{venue,locationId}', to_jsonb('not-mapped-yet'::text));
        else
          update guest360_outbox set status = 'FAILED', payload = p, last_error = 'Pick the Nexora store for this restaurant in Integrations → Guest 360.', updated_at = now() where id = o.id;
          continue;
        end if;
      end if;
      update guest360_outbox set payload = p where id = o.id;
      if o.kind = 'RESERVATION' then res := res || p; ids_res := ids_res || o.id;
      elsif o.kind = 'GUEST' then app_guests := app_guests || p; ids_app := ids_app || o.id;
      else app_orders := app_orders || p; ids_app := ids_app || o.id; end if;
    end loop;
    continue when cardinality(ids_res) + cardinality(ids_app) = 0;

    if c.mode = 'SIMULATED' then
      update guest360_outbox set status = 'SIMULATED', sent_at = now(), updated_at = now(), last_error = null where id = any(ids_res || ids_app);
      perform app.log_run(c.brand_id, null, 'NEXORA', 'PUSH', true, c.mode,
        format('Guest 360 (simulated): %s guests, %s orders, %s reservations ready to send.', jsonb_array_length(app_guests), jsonb_array_length(app_orders), jsonb_array_length(res)),
        jsonb_build_object('sample', coalesce(app_guests -> 0, app_orders -> 0, res -> 0)));
      n_sent := n_sent + cardinality(ids_res) + cardinality(ids_app);
      continue;
    end if;

    base := rtrim(coalesce(c.settings ->> 'base_url', ''), '/');
    select d.decrypted_secret into tok from integration_secret_refs r join vault.decrypted_secrets d on d.id = r.vault_secret_id
     where r.brand_id = c.brand_id and r.provider = 'NEXORA' and r.key = 'api_token' and r.store_id is null;
    if base !~ '^https://' or tok is null then
      update guest360_outbox set status = 'PENDING', next_attempt_at = now() + interval '10 minutes', last_error = 'Add the Nexora address and token in Integrations → Guest 360.'
       where id = any(ids_res || ids_app);
      perform public.integration_report(c.brand_id, null, 'NEXORA', 'PUSH', false, 'Nexora address or token missing.');
      continue;
    end if;
    if cardinality(ids_res) > 0 then
      req := net.http_post(url := base || '/api/catering/guests/reservations/inbound',
        body := jsonb_build_object('source', src, 'reservations', res),
        headers := jsonb_build_object('Content-Type', 'application/json', 'Authorization', 'Bearer ' || tok), timeout_milliseconds := 30000);
      update guest360_outbox set status = 'SENDING', request_id = req, attempts = attempts + 1, updated_at = now() where id = any(ids_res);
    end if;
    if cardinality(ids_app) > 0 then
      req := net.http_post(url := base || '/api/catering/guests/app/inbound',
        body := jsonb_build_object('source', src, 'guests', app_guests, 'orders', app_orders),
        headers := jsonb_build_object('Content-Type', 'application/json', 'Authorization', 'Bearer ' || tok), timeout_milliseconds := 30000);
      update guest360_outbox set status = 'SENDING', request_id = req, attempts = attempts + 1, updated_at = now() where id = any(ids_app);
    end if;
    n_sent := n_sent + cardinality(ids_res) + cardinality(ids_app);
  end loop;
  return jsonb_build_object('queued', n_sent);
end $$;

-- Read Nexora's answers (pg_net keeps responses for a while) and settle each record.
create or replace function app.g360_collect() returns jsonb
language plpgsql volatile security definer set search_path = public, app, net as $$
declare rq record; resp record; body jsonb; r jsonb; ok_ids text[]; bad jsonb; n_ok integer := 0; n_bad integer := 0; brand uuid;
begin
  for rq in select distinct request_id, brand_id from guest360_outbox where status = 'SENDING' and request_id is not null loop
    select * into resp from net._http_response where id = rq.request_id;
    if not found then
      -- no answer yet; give up on it after 5 minutes and retry
      update guest360_outbox set status = 'PENDING', next_attempt_at = now() + interval '1 minute', last_error = 'No answer from Nexora yet'
       where request_id = rq.request_id and updated_at < now() - interval '5 minutes';
      continue;
    end if;
    brand := rq.brand_id;
    if resp.status_code between 200 and 299 then
      begin body := resp.content::jsonb; exception when others then body := '{}'::jsonb; end;
      ok_ids := array(select x ->> 'id' from jsonb_array_elements(coalesce(body -> 'results', '[]'::jsonb)) x where coalesce((x ->> 'ok')::boolean, false));
      bad := coalesce((select jsonb_object_agg(x ->> 'id', x ->> 'error') from jsonb_array_elements(coalesce(body -> 'results', '[]'::jsonb)) x
                        where not coalesce((x ->> 'ok')::boolean, false) and x ->> 'id' is not null), '{}'::jsonb);
      update guest360_outbox set status = case when bad ? entity_id::text then 'FAILED' else 'SENT' end,
        sent_at = case when bad ? entity_id::text then sent_at else now() end, last_error = bad ->> entity_id::text, updated_at = now()
       where request_id = rq.request_id;
      n_ok := n_ok + coalesce(cardinality(ok_ids), 0); n_bad := n_bad + (select count(*) from jsonb_object_keys(bad));
      perform public.integration_report(brand, null, 'NEXORA', 'PUSH', true, format('Guest 360: %s accepted, %s refused.', cardinality(ok_ids), (select count(*) from jsonb_object_keys(bad))),
        jsonb_build_object('refused', bad));
    else
      update guest360_outbox set status = case when attempts >= 8 then 'FAILED' else 'PENDING' end,
        next_attempt_at = now() + make_interval(mins => least(60, power(2, attempts)::int)),
        last_error = 'Nexora answered ' || coalesce(resp.status_code::text, 'nothing') || ': ' || left(coalesce(resp.content, resp.error_msg, ''), 200), updated_at = now()
       where request_id = rq.request_id;
      perform public.integration_report(brand, null, 'NEXORA', 'PUSH', false, 'Nexora answered ' || coalesce(resp.status_code::text, '?') || ' ' || left(coalesce(resp.content, resp.error_msg, ''), 160));
    end if;
  end loop;
  return jsonb_build_object('accepted', n_ok, 'refused', n_bad);
end $$;

-- Send everything again (first connection, or after fixing store mapping).
create or replace function public.op_guest360_backfill(p_brand_id uuid) returns jsonb
language plpgsql volatile security definer set search_path = public, app as $$
declare op operator_users; n integer := 0;
begin
  op := app.require_operator(p_brand_id, null, 'BRAND_HQ_ADMIN');
  insert into guest360_outbox (brand_id, kind, entity_id)
  select p_brand_id, 'GUEST', id from customers where brand_id = p_brand_id and not is_anonymized
  on conflict (brand_id, kind, entity_id) where status = 'PENDING' do nothing;
  get diagnostics n = row_count;
  insert into guest360_outbox (brand_id, kind, entity_id)
  select p_brand_id, 'RESERVATION', id from reservations where brand_id = p_brand_id and status <> 'PENDING_PAYMENT'
  on conflict (brand_id, kind, entity_id) where status = 'PENDING' do nothing;
  insert into guest360_outbox (brand_id, kind, entity_id)
  select p_brand_id, 'ORDER', id from orders where brand_id = p_brand_id and status <> 'PENDING_PAYMENT' and placed_at > now() - interval '400 days'
  on conflict (brand_id, kind, entity_id) where status = 'PENDING' do nothing;
  update guest360_outbox set status = 'PENDING', next_attempt_at = now() where brand_id = p_brand_id and status = 'FAILED'
    and not exists (select 1 from guest360_outbox x where x.brand_id = guest360_outbox.brand_id and x.kind = guest360_outbox.kind
                      and x.entity_id = guest360_outbox.entity_id and x.status = 'PENDING');
  return jsonb_build_object('queued', (select count(*) from guest360_outbox where brand_id = p_brand_id and status = 'PENDING'));
end $$;

create or replace function public.op_guest360_push_now(p_brand_id uuid) returns jsonb
language plpgsql volatile security definer set search_path = public, app as $$
begin
  perform app.require_operator(p_brand_id, null, 'STORE_MANAGER');
  return app.g360_push();
end $$;

-- =============================================================================
-- the minute job: payments that ran out of time, OpenTable syncs that are due,
-- Toast menu reads that are due, Guest 360 sends and answers.
-- =============================================================================
create or replace function app.integrations_tick() returns jsonb
language plpgsql volatile security definer set search_path = public, app as $$
declare st record; n_ot integer := 0; n_menu integer := 0; n_exp integer; g jsonb; k jsonb;
begin
  n_exp := app.sweep_checkouts();
  update ot_sim_slot_locks set expires_at = expires_at where false;   -- (locks expire by time; nothing to do)
  delete from ot_sim_slot_locks where expires_at < now() - interval '1 day';
  for st in
    select s.id, c.sync_interval_minutes, c.mode, ss.last_sync_at from stores s
      join lateral (select * from app.connection(s.brand_id, s.id, 'OPENTABLE')) c on c.id is not null and c.mode <> 'OFF'
      left join integration_sync_state ss on ss.store_id = s.id and ss.provider = 'OPENTABLE'
     where not s.is_training_mode
  loop
    if st.last_sync_at is null or st.last_sync_at < now() - make_interval(mins => st.sync_interval_minutes) + interval '10 seconds' then
      begin
        perform app.opentable_sync(st.id);
        n_ot := n_ot + 1;
      exception when others then
        perform app.log_run((select brand_id from stores where id = st.id), st.id, 'OPENTABLE', 'SYNC', false, st.mode, 'Sync error: ' || sqlerrm);
        insert into integration_sync_state (store_id, provider, last_sync_at) values (st.id, 'OPENTABLE', now())
        on conflict (store_id, provider) do update set last_sync_at = now();
      end;
    end if;
  end loop;
  for st in
    select s.id, coalesce((c.settings ->> 'menu_sync_minutes')::int, 0) as every, ss.last_sync_at from stores s
      join lateral (select * from app.connection(s.brand_id, s.id, 'TOAST')) c on c.id is not null and c.mode <> 'OFF'
      left join integration_sync_state ss on ss.store_id = s.id and ss.provider = 'TOAST'
     where not s.is_training_mode
  loop
    continue when st.every <= 0;
    if st.last_sync_at is null or st.last_sync_at < now() - make_interval(mins => st.every) then
      insert into integration_sync_state (store_id, provider, last_sync_at) values (st.id, 'TOAST', now())
      on conflict (store_id, provider) do update set last_sync_at = now();
      begin perform app.toast_read_menu(st.id); n_menu := n_menu + 1;
      exception when others then perform app.log_run((select brand_id from stores where id = st.id), st.id, 'TOAST', 'MENU_READ', false, null, 'Menu read error: ' || sqlerrm); end;
    end if;
  end loop;
  k := app.g360_collect();
  g := app.g360_push();
  delete from integration_runs where created_at < now() - interval '30 days';
  return jsonb_build_object('checkouts_expired', n_exp, 'opentable_synced', n_ot, 'menus_read', n_menu, 'guest360', g, 'guest360_answers', k);
end $$;

do $$
begin
  perform cron.unschedule(jobid) from cron.job where jobname in ('pcd-integrations-tick', 'pcd-loyalty-daily');
  perform cron.schedule('pcd-integrations-tick', '* * * * *', 'select app.integrations_tick()');
  perform cron.schedule('pcd-loyalty-daily', '15 13 * * *', 'select app.loyalty_daily()');
end $$;

-- =============================================================================
-- grants
-- =============================================================================
revoke execute on all functions in schema app from public, anon, authenticated;
grant execute on function app.current_brand_id(), app.current_customer_id(uuid), app.operator_row(uuid), app.role_rank(text),
  app.is_operator(uuid, uuid, text), app.customer_tier(uuid), app.is_secret_tier(uuid, text), app.tier_rank(uuid, text) to anon, authenticated;

revoke execute on function public.internal_token_ok(text), public.integration_credentials(uuid, uuid, text), public.integration_report(uuid, uuid, text, text, boolean, text, jsonb),
  public.toast_ingest_menu(uuid, jsonb, jsonb), public.toast_order_payload(uuid), public.toast_order_result(uuid, boolean, text, text),
  public.checkout_set_page(text, text, text), public.checkout_confirm(text, boolean, jsonb, text),
  public.opentable_booking_result(uuid, boolean, text, text, text, jsonb), public.opentable_ingest(uuid, jsonb, timestamptz)
  from public, anon, authenticated;
grant execute on function public.internal_token_ok(text), public.integration_credentials(uuid, uuid, text), public.integration_report(uuid, uuid, text, text, boolean, text, jsonb),
  public.toast_ingest_menu(uuid, jsonb, jsonb), public.toast_order_payload(uuid), public.toast_order_result(uuid, boolean, text, text),
  public.checkout_set_page(text, text, text), public.checkout_confirm(text, boolean, jsonb, text),
  public.opentable_booking_result(uuid, boolean, text, text, text, jsonb), public.opentable_ingest(uuid, jsonb, timestamptz)
  to service_role;

revoke execute on function public.checkout_status(text), public.checkout_simulate(text, text), public.checkout_cancel(text),
  public.reservation_availability(uuid, date, integer), public.book_reservation(jsonb), public.my_reservations(uuid, text),
  public.get_reservation(uuid, text), public.cancel_reservation(uuid, text, text), public.place_order(jsonb) from public;
grant execute on function public.checkout_status(text), public.checkout_simulate(text, text), public.checkout_cancel(text),
  public.reservation_availability(uuid, date, integer), public.book_reservation(jsonb), public.my_reservations(uuid, text),
  public.get_reservation(uuid, text), public.cancel_reservation(uuid, text, text), public.place_order(jsonb) to anon, authenticated;

revoke execute on function public.op_integrations(uuid), public.op_save_integration(uuid, uuid, text, text, jsonb, integer),
  public.op_set_integration_secret(uuid, uuid, text, text, text), public.op_sync_toast_menu(uuid), public.op_reservations(uuid, date, integer),
  public.op_update_reservation(uuid, jsonb), public.op_sync_opentable(uuid), public.op_guest360_backfill(uuid), public.op_guest360_push_now(uuid)
  from public, anon;
grant execute on function public.op_integrations(uuid), public.op_save_integration(uuid, uuid, text, text, jsonb, integer),
  public.op_set_integration_secret(uuid, uuid, text, text, text), public.op_sync_toast_menu(uuid), public.op_reservations(uuid, date, integer),
  public.op_update_reservation(uuid, jsonb), public.op_sync_opentable(uuid), public.op_guest360_backfill(uuid), public.op_guest360_push_now(uuid)
  to authenticated;

-- the earlier migrations' grants for functions redefined here
revoke execute on function public.app_config(uuid), public.app_config_by_slug(text) from public;
grant execute on function public.app_config(uuid), public.app_config_by_slug(text) to anon, authenticated;
revoke execute on function public.op_loyalty_settings(uuid), public.op_save_loyalty(uuid, jsonb), public.op_save_reward(uuid, jsonb),
  public.op_use_voucher(uuid, text), public.op_offers(uuid), public.op_save_offer(uuid, jsonb), public.redeem_reward_voucher(uuid, uuid),
  public.my_vouchers(uuid), public.op_app_config(uuid), public.op_save_app_config(uuid, text, jsonb, integer, text),
  public.op_app_config_history(uuid, text), public.op_restore_app_config(uuid, text, integer) from public, anon;

do $$
begin
  if exists (select 1 from pg_publication where pubname = 'supabase_realtime') then
    if not exists (select 1 from pg_publication_tables where pubname = 'supabase_realtime' and tablename = 'reservations') then
      alter publication supabase_realtime add table reservations;
    end if;
    if not exists (select 1 from pg_publication_tables where pubname = 'supabase_realtime' and tablename = 'payment_checkout_sessions') then
      alter publication supabase_realtime add table payment_checkout_sessions;
    end if;
  end if;
end $$;
