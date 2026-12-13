-- =============================================================================
-- Operator read models (BFF list endpoints for the Restaurant app)
-- Every function resolves the caller's operator row; cross-brand calls fail.
-- =============================================================================

-- Kitchen / curbside board. p_scope: ACTIVE (RECEIVED, PREPARING, READY, FAILED_POS_HANDOFF) | HISTORY | ALL
create or replace function public.op_orders(p_store_id uuid, p_scope text default 'ACTIVE', p_limit integer default 60)
returns jsonb language plpgsql stable security definer set search_path = public, app as $$
declare s stores; op operator_users;
begin
  select * into s from stores where id = p_store_id;
  op := app.require_operator(s.brand_id, s.id, 'CURBSIDE_RUNNER');
  return (select coalesce(jsonb_agg(x order by x.sort_key), '[]'::jsonb) from (
    select case when upper(p_scope) = 'ACTIVE' then extract(epoch from o.promised_at) else -extract(epoch from o.placed_at) end as sort_key,
      o.id, o.order_number, o.status, o.pos_status, o.fulfillment_mode, o.placed_at, o.promised_at, o.is_scheduled,
      o.total_cents, o.subtotal_cents, o.tip_cents, o.discount_cents, o.special_instructions,
      coalesce(o.guest_name, c.first_name, 'Guest') as customer_name, o.customer_id is not null as is_member,
      la.tier as tier, o.vehicle_description as vehicle, o.parking_spot, o.arrived_at, o.pos_failure_reason, o.pos_attempts,
      o.courier_name, o.courier_sealed_at, o.toast_order_guid, o.toast_business_date,
      (select coalesce(sum(r.refund_amount_cents), 0) from order_refunds_and_disputes r where r.order_id = o.id) as refunded_cents,
      (select coalesce(jsonb_agg(jsonb_build_object('name', i.item_name, 'qty', i.quantity, 'summary', i.selections_summary,
          'art_key', i.art_key, 'line_total_cents', i.line_total_cents, 'is_reward', i.is_reward, 'is_promo_free_item', i.is_promo_free_item)
          order by i.id), '[]'::jsonb) from order_items i where i.order_id = o.id) as items,
      (select coalesce(sum(i.prep_complexity_points * i.quantity), 0) from order_items i where i.order_id = o.id) as complexity,
      (select jsonb_build_object('category', t.issue_category, 'status', t.status) from customer_support_tickets t
         where t.order_id = o.id order by t.created_at desc limit 1) as ticket
    from orders o
    left join customers c on c.id = o.customer_id
    left join loyalty_accounts la on la.customer_id = o.customer_id
   where o.store_id = s.id
     and case upper(p_scope)
           when 'ACTIVE' then o.status in ('RECEIVED', 'PREPARING', 'READY', 'FAILED_POS_HANDOFF')
           when 'HISTORY' then o.status in ('COMPLETED', 'CANCELLED', 'REFUNDED')
           else true end
   order by o.placed_at desc
   limit greatest(1, least(p_limit, 200))) x);
end $$;

-- Menu, stock, offers, loyalty: everything the Menu & Offers tab needs.
create or replace function public.op_menu(p_store_id uuid) returns jsonb
language plpgsql stable security definer set search_path = public, app as $$
declare s stores; op operator_users;
begin
  select * into s from stores where id = p_store_id;
  op := app.require_operator(s.brand_id, s.id, 'KITCHEN_STAFF');
  return jsonb_build_object(
    'role', op.role,
    'groups', (select coalesce(jsonb_agg(jsonb_build_object('id', g.id, 'name', g.name) order by g.sort_order), '[]'::jsonb)
                 from menu_groups g join menus m on m.id = g.menu_id where g.brand_id = s.brand_id and m.is_active),
    'items', (select coalesce(jsonb_agg(jsonb_build_object(
        'id', ci.id, 'group_id', ci.menu_group_id, 'name', ci.name, 'description', ci.description, 'art_key', ci.art_key,
        'base_price_cents', ci.base_price_cents, 'price_cents', coalesce(ov.price_override_cents, ci.base_price_cents),
        'price_override_cents', ov.price_override_cents, 'calories', ci.calories, 'dietary_tags', ci.dietary_tags,
        'spice_level', ci.spice_level, 'allergens', ci.allergens, 'promo_tag', ci.promo_tag, 'is_combo', ci.is_combo,
        'pos_reference_code', ci.pos_reference_code,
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
            'reward_item_id', r.reward_item_id, 'is_active', r.is_active) order by r.sort_order), '[]'::jsonb)
          from loyalty_rewards r where r.program_id = lp.id),
        'members', (select count(*) from loyalty_accounts a where a.brand_id = s.brand_id),
        'points_outstanding', (select coalesce(sum(a.points_balance), 0) from loyalty_accounts a where a.brand_id = s.brand_id))
      from loyalty_programs lp where lp.brand_id = s.brand_id and lp.is_active limit 1));
end $$;

-- Support tickets & refunds for the Customers tab.
create or replace function public.op_tickets(p_store_id uuid) returns jsonb
language plpgsql stable security definer set search_path = public, app as $$
declare s stores; op operator_users;
begin
  select * into s from stores where id = p_store_id;
  op := app.require_operator(s.brand_id, s.id, 'SHIFT_LEAD');
  return jsonb_build_object(
    'tickets', (select coalesce(jsonb_agg(jsonb_build_object('id', t.id, 'order_id', t.order_id, 'order_number', o.order_number,
        'category', t.issue_category, 'status', t.status, 'resolution', t.resolution_type, 'description', t.description,
        'credit_cents', t.auto_credit_cents, 'created_at', t.created_at,
        'customer', coalesce(c.first_name || ' ' || coalesce(c.last_name, ''), o.guest_name, 'Guest'),
        'phone', coalesce(c.phone_10d, o.guest_phone_10d)) order by t.created_at desc), '[]'::jsonb)
      from customer_support_tickets t left join orders o on o.id = t.order_id left join customers c on c.id = t.customer_id
     where t.brand_id = s.brand_id and (t.store_id = s.id or t.store_id is null)),
    'refunds', (select coalesce(jsonb_agg(jsonb_build_object('id', r.id, 'order_id', r.order_id, 'order_number', o.order_number,
        'amount_cents', r.refund_amount_cents, 'scope', r.refund_scope, 'reason', r.reason_code, 'psp', r.psp_refund_status,
        'toast', r.toast_void_refund_status, 'created_at', r.created_at) order by r.created_at desc), '[]'::jsonb)
      from order_refunds_and_disputes r join orders o on o.id = r.order_id where o.store_id = s.id));
end $$;

-- Store settings: capacity, hours, POS, themes, flags.
create or replace function public.op_store_admin(p_store_id uuid) returns jsonb
language plpgsql stable security definer set search_path = public, app as $$
declare s stores; op operator_users;
begin
  select * into s from stores where id = p_store_id;
  op := app.require_operator(s.brand_id, s.id, 'SHIFT_LEAD');
  return jsonb_build_object(
    'role', op.role,
    'store', to_jsonb(s) - 'location',
    'capacity', (select to_jsonb(r) from store_capacity_throttling_rules r where r.store_id = s.id and r.is_active limit 1),
    'hours', (select coalesce(jsonb_agg(jsonb_build_object('day', h.day_of_week, 'opens', h.opens_at, 'closes', h.closes_at) order by h.day_of_week), '[]'::jsonb)
                from store_hours h where h.store_id = s.id),
    'themes', (select coalesce(jsonb_agg(jsonb_build_object('id', t.id, 'version', t.version, 'status', t.status,
        'display_name', t.display_name, 'published_at', t.published_at, 'tokens', t.dtcg_tokens_jsonb) order by t.version desc), '[]'::jsonb)
      from brand_themes t where t.brand_id = s.brand_id),
    'flags', (select coalesce(jsonb_object_agg(f.flag_key, f.is_enabled), '{}'::jsonb) from feature_flags f where f.brand_id = s.brand_id),
    'team', (select coalesce(jsonb_agg(jsonb_build_object('name', u.display_name, 'role', u.role, 'email', u.email)), '[]'::jsonb)
               from operator_users u where u.brand_id = s.brand_id and (u.store_id = s.id or u.store_id is null) and u.is_active));
end $$;

revoke execute on function public.op_orders(uuid, text, integer), public.op_menu(uuid), public.op_tickets(uuid),
  public.op_store_admin(uuid) from public, anon;
grant execute on function public.op_orders(uuid, text, integer), public.op_menu(uuid), public.op_tickets(uuid),
  public.op_store_admin(uuid) to authenticated;
