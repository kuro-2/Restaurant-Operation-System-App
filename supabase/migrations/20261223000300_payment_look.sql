-- Each app can give the card page its own look: colours, corners, font and logo. An app without one gets
-- the look the restaurant chose in its own Stripe account. Checked in supabase/functions/pay (cleanLook).
alter table pay.apps add column if not exists look jsonb not null default '{}'::jsonb check (jsonb_typeof(look) = 'object');

create or replace function public.pay_app_look(p_app_id uuid) returns jsonb
language sql stable security definer set search_path = pay as $$ select look from pay.apps where id = p_app_id $$;

create or replace function public.pay_admin_app_looks(p_live boolean) returns jsonb
language sql stable security definer set search_path = pay as $$
  select coalesce(jsonb_object_agg(id, look), '{}'::jsonb) from pay.apps where live = p_live;
$$;

create or replace function public.pay_admin_app_look(p_actor text, p_live boolean, p_id uuid, p_look jsonb) returns jsonb
language plpgsql security definer set search_path = pay as $$
declare a pay.apps;
begin
  update pay.apps set look = coalesce(p_look, '{}'::jsonb), updated_at = now() where id = p_id and live = p_live returning * into a;
  if not found then raise exception 'bad_request: App not found.'; end if;
  perform pay.log(p_actor, 'app.look', a.name, a.look);
  return a.look;
end $$;

-- starting looks; both can be changed on the payments page
update pay.apps set look = '{"background": "#171717", "button": "#F70206", "corners": "pill", "font": "montserrat", "logo": "https://kuro-2.github.io/Restaurant-Operation-System-App/payments/img/pcd-logo.png"}'
 where name = 'PCD' and look = '{}'::jsonb;
update pay.apps set look = '{"background": "#12352D", "button": "#12352D", "corners": "rounded", "font": "nunito"}'
 where name = 'Demo shop' and look = '{}'::jsonb;

do $$
declare f regprocedure;
begin
  for f in select p.oid::regprocedure from pg_proc p join pg_namespace n on n.oid = p.pronamespace
            where n.nspname = 'public' and p.proname in ('pay_app_look', 'pay_admin_app_looks', 'pay_admin_app_look') loop
    execute format('revoke execute on function %s from public, anon, authenticated', f);
    execute format('grant execute on function %s to service_role', f);
  end loop;
end $$;
