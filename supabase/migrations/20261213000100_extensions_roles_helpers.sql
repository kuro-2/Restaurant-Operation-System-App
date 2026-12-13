-- =============================================================================
-- 0. EXTENSIONS, RUNTIME ROLES & TENANCY HELPERS
-- Single-Brand QSR Mobile Platform — Supabase adaptation of the PG16+PostGIS spec
-- =============================================================================
create extension if not exists pgcrypto with schema extensions;
create extension if not exists postgis with schema extensions;

create schema if not exists app;
grant usage on schema app to anon, authenticated, service_role;

-- NOBYPASSRLS runtime roles from the audited spec (used by server-side workers
-- that connect directly through PgBouncer and `SET LOCAL app.current_brand_id`).
do $$
begin
  if not exists (select 1 from pg_roles where rolname = 'qsr_app_user') then
    create role qsr_app_user nologin nobypassrls;
  end if;
  if not exists (select 1 from pg_roles where rolname = 'qsr_webhook_ingestor') then
    create role qsr_webhook_ingestor nologin nobypassrls;
  end if;
  if not exists (select 1 from pg_roles where rolname = 'qsr_outbox_worker') then
    create role qsr_outbox_worker nologin nobypassrls;
  end if;
end $$;
grant usage on schema public, app, extensions to qsr_app_user, qsr_webhook_ingestor, qsr_outbox_worker;

-- Current tenant. Resolution order:
--   1. SET LOCAL app.current_brand_id (server transactions / PgBouncer safe)
--   2. x-brand-id request header (PostgREST clients; only narrows visibility,
--      every customer/operator policy additionally checks auth.uid()).
create or replace function app.current_brand_id() returns uuid
language plpgsql stable as $$
declare
  v text;
begin
  v := nullif(current_setting('app.current_brand_id', true), '');
  if v is null then
    begin
      v := nullif(current_setting('request.headers', true)::json ->> 'x-brand-id', '');
    exception when others then
      v := null;
    end;
  end if;
  if v is null then
    return null;
  end if;
  return v::uuid;
exception when invalid_text_representation then
  return null;
end $$;

-- Re-usable helper the NestJS/Go workers call at the start of every transaction.
create or replace function app.set_brand(p_brand_id uuid) returns void
language sql as $$
  select set_config('app.current_brand_id', p_brand_id::text, true);
$$;

-- Generic tenant-isolation installer from the spec. Enables + FORCES RLS and
-- installs the brand isolation policy for the NOBYPASSRLS worker roles.
-- Supabase client policies (anon/authenticated) are added per table later.
create or replace procedure enable_brand_rls(p_table text)
language plpgsql as $$
begin
  execute format('alter table public.%I enable row level security', p_table);
  execute format('alter table public.%I force row level security', p_table);
  execute format('drop policy if exists tenant_isolation_workers on public.%I', p_table);
  execute format(
    'create policy tenant_isolation_workers on public.%I as permissive for all
       to qsr_app_user, qsr_webhook_ingestor, qsr_outbox_worker
       using (brand_id = app.current_brand_id())
       with check (brand_id = app.current_brand_id())', p_table);
  execute format('grant select, insert, update, delete on public.%I to qsr_app_user, qsr_webhook_ingestor, qsr_outbox_worker', p_table);
end $$;

-- Append-only guard used on financial, consent and audit ledgers. Fires for
-- every role (including table owners), so it is enforced even when GRANTs drift.
create or replace function app.forbid_mutation() returns trigger
language plpgsql as $$
begin
  raise exception 'permission denied: % is append-only (insert compensating entries instead)', tg_table_name
    using errcode = '42501';
end $$;

create or replace function app.touch_updated_at() returns trigger
language plpgsql as $$
begin
  new.updated_at := now();
  return new;
end $$;

-- 10-digit US phone normaliser used by guest/customer flows.
create or replace function app.phone_10d(p text) returns text
language sql immutable as $$
  select case
    when length(regexp_replace(coalesce(p, ''), '\D', '', 'g')) = 11
         and left(regexp_replace(p, '\D', '', 'g'), 1) = '1'
      then right(regexp_replace(p, '\D', '', 'g'), 10)
    when length(regexp_replace(coalesce(p, ''), '\D', '', 'g')) = 10
      then regexp_replace(p, '\D', '', 'g')
    else null
  end;
$$;
