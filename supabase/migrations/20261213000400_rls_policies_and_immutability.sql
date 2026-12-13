-- =============================================================================
-- MULTI-TENANT RLS, RBAC HELPERS & IMMUTABLE LEDGERS
-- =============================================================================

-- ---------- identity helpers (SECURITY DEFINER to avoid RLS recursion) --------
create or replace function app.current_customer_id(p_brand_id uuid) returns uuid
language sql stable security definer set search_path = public, app as $$
  select c.id from customers c
   where c.brand_id = p_brand_id and c.auth_user_id = auth.uid() and not c.is_anonymized
   limit 1;
$$;

create or replace function app.operator_row(p_brand_id uuid)
returns operator_users
language sql stable security definer set search_path = public, app as $$
  select o.* from operator_users o
   where o.brand_id = p_brand_id and o.auth_user_id = auth.uid() and o.is_active
   order by (o.store_id is null) desc
   limit 1;
$$;

-- Role ladder: BRAND_HQ_ADMIN > FRANCHISE_OWNER > STORE_MANAGER > SHIFT_LEAD > KITCHEN_STAFF ~ CURBSIDE_RUNNER
create or replace function app.role_rank(p_role text) returns integer
language sql immutable as $$
  select case p_role
    when 'BRAND_HQ_ADMIN' then 60 when 'FRANCHISE_OWNER' then 50 when 'STORE_MANAGER' then 40
    when 'SHIFT_LEAD' then 30 when 'KITCHEN_STAFF' then 20 when 'CURBSIDE_RUNNER' then 20 else 0 end;
$$;

create or replace function app.is_operator(p_brand_id uuid, p_store_id uuid default null, p_min_role text default 'CURBSIDE_RUNNER')
returns boolean
language sql stable security definer set search_path = public, app as $$
  select exists (
    select 1 from operator_users o
     where o.brand_id = p_brand_id
       and o.auth_user_id = auth.uid()
       and o.is_active
       and app.role_rank(o.role) >= app.role_rank(p_min_role)
       and (o.store_id is null or p_store_id is null or o.store_id = p_store_id)
  );
$$;

create or replace function app.customer_tier(p_brand_id uuid) returns text
language sql stable security definer set search_path = public, app as $$
  select la.tier from loyalty_accounts la
   where la.brand_id = p_brand_id and la.customer_id = app.current_customer_id(p_brand_id);
$$;

grant execute on all functions in schema app to anon, authenticated, service_role;

-- ---------- install FORCE RLS + worker isolation on all 50 tenant tables ------
do $$
declare t text;
begin
  foreach t in array array[
    'brand_themes','stores','store_hours','delivery_zones','operator_users','feature_flags',
    'customers','customer_addresses','customer_passkeys','guest_sessions','customer_devices',
    'menus','menu_groups','catalog_items','modifier_groups','modifier_options',
    'catalog_item_modifier_groups','catalog_premodifiers','catalog_item_overlays','item_upsell_rules',
    'customer_favorites','carts','cart_items','promotional_campaigns','orders','order_items',
    'order_status_events','payment_intents','group_orders','group_order_participants',
    'delivery_dispatches','promo_redemptions','loyalty_programs','loyalty_accounts',
    'loyalty_ledger_entries','loyalty_rewards','pos_integrations','pos_menu_sync_runs',
    'toast_webhook_events','outbox_events',
    -- Enforce strict multi-tenant RLS & immutable protections on all 10 new tables
    'gift_cards','gift_card_ledger_entries','order_refunds_and_disputes','franchise_settlement_ledgers',
    'customer_consent_ledger','customer_wallet_passes','customer_referrals',
    'store_capacity_throttling_rules','customer_support_tickets','privacy_erasure_and_audit_logs'
  ] loop
    call enable_brand_rls(t);
  end loop;
end $$;

-- brands is the tenant root (no brand_id column)
alter table brands enable row level security;
alter table brands force row level security;
create policy tenant_isolation_workers on brands for all to qsr_app_user, qsr_webhook_ingestor, qsr_outbox_worker
  using (id = app.current_brand_id()) with check (id = app.current_brand_id());
grant select on brands to qsr_app_user, qsr_webhook_ingestor, qsr_outbox_worker;

-- ---------- least-privilege grants for Supabase client roles ------------------
revoke all on all tables in schema public from anon, authenticated;
grant select on all tables in schema public to authenticated;
grant select on brands, brand_themes, stores, store_hours, delivery_zones, feature_flags, menus, menu_groups,
  catalog_items, modifier_groups, modifier_options, catalog_item_modifier_groups, catalog_premodifiers,
  catalog_item_overlays, item_upsell_rules, promotional_campaigns, loyalty_programs, loyalty_rewards to anon;
-- direct writes customers may make on their own rows (everything else goes through RPCs)
grant insert, delete on customer_favorites to authenticated;
grant insert, update, delete on customer_devices to authenticated;
grant insert, update, delete on customer_addresses to authenticated;

-- ---------- public catalog: readable inside the current brand ----------------
create policy brands_read on brands for select to anon, authenticated
  using (id = app.current_brand_id() or app.is_operator(id));

create policy themes_read on brand_themes for select to anon, authenticated
  using ((status = 'PUBLISHED' and brand_id = app.current_brand_id()) or app.is_operator(brand_id));

do $$
declare t text;
begin
  foreach t in array array['stores','store_hours','delivery_zones','feature_flags','menus','menu_groups',
    'modifier_groups','modifier_options','catalog_item_modifier_groups','catalog_premodifiers',
    'loyalty_programs','loyalty_rewards','item_upsell_rules'] loop
    execute format('create policy catalog_read on %I for select to anon, authenticated
                      using (brand_id = app.current_brand_id() or app.is_operator(brand_id))', t);
  end loop;
end $$;

create policy items_read on catalog_items for select to anon, authenticated
  using ((is_active and brand_id = app.current_brand_id()) or app.is_operator(brand_id));

-- Secret menu (Apple 2.5.19: documented in Review Notes) visible to GOLD/VIP members only
create policy overlays_read on catalog_item_overlays for select to anon, authenticated
  using ((brand_id = app.current_brand_id()
          and (not is_secret_menu or coalesce(app.customer_tier(brand_id), 'MEMBER') in ('GOLD', 'VIP')))
         or app.is_operator(brand_id, store_id));

-- Promo codes are never exposed; only approved carousel/auto offers are public
create policy promos_read on promotional_campaigns for select to anon, authenticated
  using ((brand_id = app.current_brand_id() and is_active and hq_approved and code is null
          and starts_at <= now() and (ends_at is null or ends_at > now()))
         or app.is_operator(brand_id, store_id));

-- ---------- operators ---------------------------------------------------------
create policy operators_self_or_manager on operator_users for select to authenticated
  using (auth_user_id = auth.uid() or app.is_operator(brand_id, store_id, 'STORE_MANAGER'));

do $$
declare t text;
begin
  foreach t in array array['pos_integrations','pos_menu_sync_runs','store_capacity_throttling_rules',
    'order_refunds_and_disputes'] loop
    execute format('create policy operator_store_read on %I for select to authenticated
                      using (app.is_operator(brand_id, store_id))', t);
  end loop;
end $$;
create policy operator_read on toast_webhook_events for select to authenticated using (app.is_operator(brand_id, store_id, 'SHIFT_LEAD'));
create policy operator_read on outbox_events for select to authenticated using (app.is_operator(brand_id, null, 'STORE_MANAGER'));
create policy operator_read on franchise_settlement_ledgers for select to authenticated
  using (app.is_operator(brand_id, store_id, 'STORE_MANAGER'));
create policy operator_read on privacy_erasure_and_audit_logs for select to authenticated
  using (app.is_operator(brand_id, null, 'STORE_MANAGER'));
create policy operator_read on guest_sessions for select to authenticated using (app.is_operator(brand_id, null, 'STORE_MANAGER'));

-- ---------- customer-owned data -----------------------------------------------
create policy customers_self on customers for select to authenticated
  using (auth_user_id = auth.uid() or app.is_operator(brand_id, null, 'SHIFT_LEAD'));

do $$
declare t text;
begin
  foreach t in array array['customer_addresses','customer_passkeys','customer_devices','customer_favorites',
    'customer_consent_ledger','customer_wallet_passes','loyalty_accounts'] loop
    execute format('create policy own_rows on %I for select to authenticated
                      using (customer_id = app.current_customer_id(brand_id) or app.is_operator(brand_id, null, ''SHIFT_LEAD''))', t);
  end loop;
end $$;

create policy own_insert on customer_favorites for insert to authenticated
  with check (customer_id = app.current_customer_id(brand_id));
create policy own_delete on customer_favorites for delete to authenticated
  using (customer_id = app.current_customer_id(brand_id));
create policy own_write on customer_devices for all to authenticated
  using (customer_id = app.current_customer_id(brand_id))
  with check (customer_id = app.current_customer_id(brand_id));
create policy own_write on customer_addresses for all to authenticated
  using (customer_id = app.current_customer_id(brand_id))
  with check (customer_id = app.current_customer_id(brand_id));

create policy ledger_own on loyalty_ledger_entries for select to authenticated
  using (exists (select 1 from loyalty_accounts a where a.brand_id = loyalty_ledger_entries.brand_id
                  and a.id = loyalty_ledger_entries.loyalty_account_id
                  and a.customer_id = app.current_customer_id(a.brand_id))
         or app.is_operator(brand_id, null, 'SHIFT_LEAD'));

create policy referrals_own on customer_referrals for select to authenticated
  using (referrer_customer_id = app.current_customer_id(brand_id) or app.is_operator(brand_id, null, 'STORE_MANAGER'));

create policy tickets_read on customer_support_tickets for select to authenticated
  using (customer_id = app.current_customer_id(brand_id) or app.is_operator(brand_id, store_id));

create policy gift_cards_read on gift_cards for select to authenticated
  using (owner_customer_id = app.current_customer_id(brand_id) or app.is_operator(brand_id, null, 'STORE_MANAGER'));
create policy gift_card_ledger_read on gift_card_ledger_entries for select to authenticated
  using (exists (select 1 from gift_cards g where g.brand_id = gift_card_ledger_entries.brand_id
                  and g.id = gift_card_ledger_entries.gift_card_id
                  and g.owner_customer_id = app.current_customer_id(g.brand_id))
         or app.is_operator(brand_id, null, 'STORE_MANAGER'));

create policy carts_read on carts for select to authenticated
  using (customer_id = app.current_customer_id(brand_id) or app.is_operator(brand_id, store_id));
create policy cart_items_read on cart_items for select to authenticated
  using (exists (select 1 from carts c where c.brand_id = cart_items.brand_id and c.id = cart_items.cart_id
                  and (c.customer_id = app.current_customer_id(c.brand_id) or app.is_operator(c.brand_id, c.store_id))));

create policy group_orders_read on group_orders for select to authenticated
  using (host_customer_id = app.current_customer_id(brand_id) or app.is_operator(brand_id, store_id));
create policy group_participants_read on group_order_participants for select to authenticated
  using (exists (select 1 from group_orders g where g.brand_id = group_order_participants.brand_id
                  and g.id = group_order_participants.group_order_id
                  and (g.host_customer_id = app.current_customer_id(g.brand_id) or app.is_operator(g.brand_id, g.store_id))));

-- ---------- orders ------------------------------------------------------------
create policy orders_read on orders for select to authenticated
  using (customer_id = app.current_customer_id(brand_id) or app.is_operator(brand_id, store_id));

do $$
declare t text;
begin
  foreach t in array array['order_items','order_status_events','payment_intents','delivery_dispatches','promo_redemptions'] loop
    execute format('create policy via_order on %I for select to authenticated
      using (exists (select 1 from orders o where o.brand_id = %I.brand_id and o.id = %I.order_id
                      and (o.customer_id = app.current_customer_id(o.brand_id) or app.is_operator(o.brand_id, o.store_id))))',
      t, t, t);
  end loop;
end $$;

-- ---------- immutable append-only ledgers ------------------------------------
-- Immutable append-only locks for financial, consent, and audit records
revoke update, delete, truncate on loyalty_ledger_entries from qsr_app_user, anon, authenticated, service_role;
revoke update, delete, truncate on gift_card_ledger_entries from qsr_app_user, anon, authenticated, service_role;
revoke update, delete, truncate on customer_consent_ledger from qsr_app_user, anon, authenticated, service_role;
revoke update, delete, truncate on privacy_erasure_and_audit_logs from qsr_app_user, anon, authenticated, service_role;

create trigger loyalty_ledger_immutable before update or delete on loyalty_ledger_entries
  for each row execute function app.forbid_mutation();
create trigger gift_card_ledger_immutable before update or delete on gift_card_ledger_entries
  for each row execute function app.forbid_mutation();
create trigger consent_ledger_immutable before update or delete on customer_consent_ledger
  for each row execute function app.forbid_mutation();
create trigger audit_logs_immutable before update or delete on privacy_erasure_and_audit_logs
  for each row execute function app.forbid_mutation();
