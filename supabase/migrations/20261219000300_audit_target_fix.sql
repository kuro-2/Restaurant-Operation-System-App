-- Audit rows need a target id: App studio saves and integration key changes passed none, so both failed.
-- Same bodies as 20261218000100 / 20261218000400 with the target filled in.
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

-- Settings written by seed migrations had no history row, so their first version could not be
-- restored from App studio. Record every current version that is missing.
insert into brand_app_config_history (brand_id, section, version, data, saved_by_operator_id, note)
select c.brand_id, c.section, c.version, c.data, c.updated_by_operator_id, 'Initial settings'
  from brand_app_config c
 where not exists (select 1 from brand_app_config_history h where h.brand_id = c.brand_id and h.section = c.section and h.version = c.version);
