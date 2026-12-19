-- Menu pickers in App studio (offer targets, free-item rewards) list every location's menu; add which
-- location each category/item is at, so two "Antipasti" categories can be told apart.
create or replace function public.op_loyalty_settings(p_brand_id uuid) returns jsonb
language plpgsql stable security definer set search_path = public, app as $$
declare op operator_users; lp loyalty_programs;
begin
  op := app.require_operator(p_brand_id, null, 'STORE_MANAGER');
  select * into lp from loyalty_programs where brand_id = p_brand_id and is_active;
  if not found then return null; end if;
  return to_jsonb(lp) || jsonb_build_object(
    'can_edit', app.role_rank(op.role) >= app.role_rank('BRAND_HQ_ADMIN'),
    'rewards', (select coalesce(jsonb_agg(to_jsonb(r) || jsonb_build_object('item_name', ci.name,
                  'redeemed_30d', (select count(*) from loyalty_ledger_entries le join orders o on o.id = le.order_id
                                     join order_items oi on oi.order_id = o.id and oi.is_reward
                                    where le.entry_type = 'REDEEM_COMMIT' and le.created_at > now() - interval '30 days'
                                      and oi.catalog_item_id = r.reward_item_id and le.brand_id = p_brand_id))
                  order by r.is_active desc, r.sort_order, r.points_cost), '[]'::jsonb)
                  from loyalty_rewards r left join catalog_items ci on ci.id = r.reward_item_id where r.program_id = lp.id),
    'stats', (select jsonb_build_object('members', count(*), 'points_outstanding', coalesce(sum(points_balance - points_held), 0),
                'liability_cents', case when lp.redeem_points_per_dollar > 0
                                        then floor(coalesce(sum(points_balance - points_held), 0) * 100.0 / lp.redeem_points_per_dollar) else 0 end,
                'by_tier', (select coalesce(jsonb_object_agg(t, n), '{}'::jsonb) from (select tier t, count(*) n from loyalty_accounts
                              where brand_id = p_brand_id group by tier) x))
              from loyalty_accounts where brand_id = p_brand_id),
    'menu', (select coalesce(jsonb_agg(jsonb_build_object('id', i.id, 'name', i.name, 'group_id', i.menu_group_id, 'price_cents', i.base_price_cents,
                'where', (select string_agg(s.name, ', ' order by s.name) from stores s where s.id = any(i.store_ids)))
              order by i.name), '[]'::jsonb) from catalog_items i where i.brand_id = p_brand_id and i.is_active),
    'groups', (select coalesce(jsonb_agg(jsonb_build_object('id', g.id, 'name', g.name,
                 'where', (select string_agg(distinct s.name, ', ') from catalog_items ci join stores s on s.id = any(ci.store_ids)
                            where ci.menu_group_id = g.id and ci.is_active)) order by g.sort_order), '[]'::jsonb)
               from menu_groups g where g.brand_id = p_brand_id and g.is_active));
end $$;
