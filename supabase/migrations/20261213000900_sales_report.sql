-- Sales & settlement report for the restaurant app (manager+).
-- Read-only summary of a store-local date range, plus the store's settlement history.
-- Settlement rows themselves are still written by op_generate_settlement (royalty 5%, NAF 3%, PSP 2.9% + 30c).

create or replace function public.op_sales_report(p_store_id uuid, p_from date, p_to date) returns jsonb
language plpgsql stable security definer set search_path = public, app as $$
declare s stores; op operator_users; t0 timestamptz; t1 timestamptz;
begin
  select * into s from stores where id = p_store_id;
  if s.id is null then raise exception 'Store not found.'; end if;
  op := app.require_operator(s.brand_id, s.id, 'STORE_MANAGER');
  if p_to < p_from then raise exception 'The end date is before the start date.'; end if;
  if p_to - p_from > 92 then raise exception 'Pick a range of 3 months or less.'; end if;
  t0 := p_from::timestamp at time zone s.timezone;
  t1 := (p_to + 1)::timestamp at time zone s.timezone;

  return jsonb_build_object(
    'store', jsonb_build_object('id', s.id, 'name', s.name, 'timezone', s.timezone),
    'from', p_from, 'to', p_to,
    'totals', (select jsonb_build_object(
        'orders', count(*) filter (where status not in ('CANCELLED', 'REFUNDED')),
        'cancelled', count(*) filter (where status in ('CANCELLED', 'REFUNDED')),
        'subtotal_cents', coalesce(sum(subtotal_cents) filter (where status not in ('CANCELLED', 'REFUNDED')), 0),
        'discount_cents', coalesce(sum(discount_cents) filter (where status not in ('CANCELLED', 'REFUNDED')), 0),
        'tax_cents', coalesce(sum(tax_cents) filter (where status not in ('CANCELLED', 'REFUNDED')), 0),
        'tip_cents', coalesce(sum(tip_cents) filter (where status not in ('CANCELLED', 'REFUNDED')), 0),
        'total_cents', coalesce(sum(total_cents) filter (where status not in ('CANCELLED', 'REFUNDED')), 0),
        'gift_card_cents', coalesce(sum(gift_card_applied_cents) filter (where status not in ('CANCELLED', 'REFUNDED')), 0),
        'avg_ticket_cents', coalesce(avg(total_cents) filter (where status not in ('CANCELLED', 'REFUNDED')), 0)::int)
      from orders where store_id = s.id and placed_at >= t0 and placed_at < t1),
    'refunds', (select jsonb_build_object(
        'count', count(*) filter (where refund_scope <> 'MAKE_GOOD_CREDIT'),
        'cents', coalesce(sum(refund_amount_cents) filter (where refund_scope <> 'MAKE_GOOD_CREDIT'), 0),
        'make_good_count', count(*) filter (where refund_scope = 'MAKE_GOOD_CREDIT'))
      from order_refunds_and_disputes where store_id = s.id and created_at >= t0 and created_at < t1),
    'by_day', (select coalesce(jsonb_agg(x order by x.day), '[]'::jsonb) from (
        select (placed_at at time zone s.timezone)::date as day, count(*)::int as orders, sum(total_cents)::bigint as total_cents
          from orders where store_id = s.id and placed_at >= t0 and placed_at < t1 and status not in ('CANCELLED', 'REFUNDED')
         group by 1) x),
    'by_mode', (select coalesce(jsonb_agg(x order by x.total_cents desc), '[]'::jsonb) from (
        select fulfillment_mode as mode, count(*)::int as orders, sum(total_cents)::bigint as total_cents
          from orders where store_id = s.id and placed_at >= t0 and placed_at < t1 and status not in ('CANCELLED', 'REFUNDED')
         group by 1) x),
    'by_payment', (select coalesce(jsonb_agg(x order by x.cents desc), '[]'::jsonb) from (
        select case when p.provider = 'GIFT_CARD' then 'Gift card' else split_part(p.method_label, ' ', 1) end as method,
               count(*)::int as count, sum(p.amount_cents - p.refunded_cents)::bigint as cents
          from payment_intents p join orders o on o.id = p.order_id
         where o.store_id = s.id and p.captured_at >= t0 and p.captured_at < t1 group by 1) x),
    'top_items', (select coalesce(jsonb_agg(x order by x.qty desc), '[]'::jsonb) from (
        select oi.item_name as name, sum(oi.quantity)::int as qty, sum(oi.line_total_cents)::bigint as cents
          from order_items oi join orders o on o.id = oi.order_id
         where o.store_id = s.id and o.placed_at >= t0 and o.placed_at < t1 and o.status not in ('CANCELLED', 'REFUNDED')
         group by 1 order by 2 desc limit 8) x),
    'settlements', (select coalesce(jsonb_agg(x order by x.period_starts_at desc), '[]'::jsonb) from (
        select period_code, period_starts_at, period_ends_at, gross_digital_sales_cents, refunds_and_voids_cents,
               net_royalty_base_cents, royalty_due_cents, naf_due_cents, psp_fees_cents, erp_sync_status
          from franchise_settlement_ledgers where store_id = s.id order by period_starts_at desc limit 12) x));
end $$;

revoke all on function public.op_sales_report(uuid, date, date) from public, anon;
grant execute on function public.op_sales_report(uuid, date, date) to authenticated;
