-- =============================================================================
-- PCD menu from Toast (Menus v2 + Stock API) — what guests may see, and nothing else.
-- Runs in a transaction and ROLLS BACK.
--   psql "$DATABASE_URL" -v ON_ERROR_STOP=1 -f supabase/tests/pcd_menu_import_test.sql
-- Optional: also check a real Toast Menus v2 export (never commit it — menus are private):
--   psql ... -v toast_menus=/path/to/menus_v2_menus.json -f supabase/tests/pcd_menu_import_test.sql
-- A clean run ends with "PCD MENU IMPORT: ALL CHECKS PASSED".
-- =============================================================================
\set ON_ERROR_STOP 1
\set QUIET 1
begin;

create function pg_temp.ok(cond boolean, msg text) returns text language plpgsql as $$
begin
  if cond is not true then raise exception 'CHECK FAILED: %', msg; end if;
  return 'ok  ' || msg;
end $$;
create function pg_temp.as_user(uid uuid, brand uuid) returns void language sql as $$
  select set_config('request.jwt.claims', json_build_object('sub', uid, 'role', 'authenticated')::text, true),
         set_config('request.headers', json_build_object('x-brand-id', brand)::text, true);
$$;
create function pg_temp.as_anon(brand uuid) returns void language sql as $$
  select set_config('request.jwt.claims', '{"role":"anon"}', true),
         set_config('request.headers', json_build_object('x-brand-id', brand)::text, true);
$$;
-- Toast-shaped helpers for the synthetic fixture
create function pg_temp.g(n integer) returns text language sql immutable as $$ select 'aa000000-0000-4000-8000-' || lpad(n::text, 12, '0') $$;
create function pg_temp.item(n integer, name text, price numeric, extra jsonb default '{}') returns jsonb language sql immutable as $$
  select jsonb_build_object('guid', pg_temp.g(n), 'name', name, 'price', price, 'pricingStrategy', 'BASE_PRICE',
    'visibility', '["ORDERING_PARTNERS","TOAST_ONLINE_ORDERING","POS"]'::jsonb, 'modifierGroupReferences', '[]'::jsonb,
    'multiLocationId', '9000' || n) || extra $$;
create function pg_temp.opt(n integer, name text, price numeric, extra jsonb default '{}') returns jsonb language sql immutable as $$
  select jsonb_build_object('referenceId', n, 'guid', pg_temp.g(n), 'name', name, 'price', price, 'pricingStrategy', 'BASE_PRICE',
    'visibility', '["ORDERING_PARTNERS","TOAST_ONLINE_ORDERING","POS"]'::jsonb, 'isDefault', false, 'modifierGroupReferences', '[]'::jsonb) || extra $$;
create function pg_temp.grp(n integer, name text, opts integer[], extra jsonb default '{}') returns jsonb language sql immutable as $$
  select jsonb_build_object('referenceId', n, 'guid', pg_temp.g(n), 'name', name, 'pricingStrategy', 'NONE', 'minSelections', 0,
    'maxSelections', null, 'requiredMode', 'OPTIONAL', 'isMultiSelect', true,
    'visibility', '["ORDERING_PARTNERS","TOAST_ONLINE_ORDERING","POS"]'::jsonb, 'modifierOptionReferences', to_jsonb(opts)) || extra $$;

\set store '''e0000000-0000-4000-8000-000000000001'''
\set brand '''b0000000-0000-4000-8000-000000000003'''

-- a PCD manager at Prime 29 for the staff-side checks
insert into auth.users (instance_id, id, aud, role, email, encrypted_password, email_confirmed_at, raw_app_meta_data, raw_user_meta_data, created_at, updated_at)
values ('00000000-0000-0000-0000-000000000000', 'a0000000-0000-4000-8000-0000000000c1', 'authenticated', 'authenticated', 'menu-test@pcd.test', '', now(), '{}', '{}', now(), now());
insert into operator_users (brand_id, auth_user_id, store_id, display_name, email, role)
values (:brand, 'a0000000-0000-4000-8000-0000000000c1', :store, 'Menu Test', 'menu-test@pcd.test', 'STORE_MANAGER');

\echo '--- 1. synthetic Toast export: menus, visibility, prices, sizes, nested choices'
-- references: 10 Size (item-priced sizes) · 11 Sauces (26 choices, two called "Medium") · 12 Add-ons (one POS-only,
-- one with choices inside) · 13 Lobster prep · 14 POS-only staff group · 15 required group with only POS-only choices ·
-- 16 sequence-priced dips
select jsonb_build_object(
  'restaurantGuid', pg_temp.g(1), 'restaurantTimeZone', 'America/Detroit',
  'menus', jsonb_build_array(
    jsonb_build_object('guid', pg_temp.g(2), 'name', 'Dinner', 'visibility', '["ORDERING_PARTNERS","POS"]'::jsonb,
      'availability', '{"alwaysAvailable": true}'::jsonb,
      'menuGroups', jsonb_build_array(
        jsonb_build_object('guid', pg_temp.g(3), 'name', 'Starters', 'visibility', '["ORDERING_PARTNERS","POS"]'::jsonb,
          'menuGroups', jsonb_build_array(
             jsonb_build_object('guid', pg_temp.g(4), 'name', 'Happy Hour', 'visibility', '["POS"]'::jsonb, 'menuItems', '[]'::jsonb,
               'menuGroups', jsonb_build_array(jsonb_build_object('guid', pg_temp.g(5), 'name', 'HH Food',
                  'visibility', '["ORDERING_PARTNERS","POS"]'::jsonb, 'menuGroups', '[]'::jsonb,
                  'menuItems', jsonb_build_array(pg_temp.item(110, 'Calamari H', 9)))))),
          'menuItems', jsonb_build_array(
            pg_temp.item(101, 'Crab Cake', 18.5, '{"allergens":[{"name":"Shellfish"},{"name":"Glitter"}],"description":"Jumbo lump crab, remoulade."}'),
            pg_temp.item(102, 'Staff Meal', 5, '{"visibility":["POS"]}'),
            pg_temp.item(103, 'Carry-Out Flatware', 0, '{"visibility":[]}'),
            pg_temp.item(104, 'Chef Special', 0),
            pg_temp.item(105, 'Market Fish', null, '{"pricingStrategy":"OPEN_PRICE"}'),
            pg_temp.item(106, 'Champagne 1818', null, jsonb_build_object('pricingStrategy', 'SIZE_PRICE',
               'pricingRules', jsonb_build_object('sizeSpecificPricingGuid', pg_temp.g(10)), 'modifierGroupReferences', '[10]'::jsonb)),
            pg_temp.item(107, 'Prime Ribeye', 60, '{"modifierGroupReferences":[11,12,14],"itemTags":[{"name":"Chef pick"}]}'),
            pg_temp.item(108, 'Secret Burger', 20, '{"modifierGroupReferences":[15]}'),
            pg_temp.item(109, 'Bottle Service', 1500),
            pg_temp.item(112, 'Truffle Fries', 12, '{"modifierGroupReferences":[16],"itemTags":[{"name":"Vegetarian"}]}'))))),
    jsonb_build_object('guid', pg_temp.g(20), 'name', 'Lunch', 'visibility', '["TOAST_ONLINE_ORDERING","POS"]'::jsonb,
      'availability', jsonb_build_object('alwaysAvailable', false, 'schedule', jsonb_build_array(jsonb_build_object(
         'days', '["MONDAY","TUESDAY","WEDNESDAY","THURSDAY","FRIDAY","SATURDAY","SUNDAY"]'::jsonb,
         'timeRanges', '[{"start":"11:00","end":"15:00"}]'::jsonb))),
      'menuGroups', jsonb_build_array(jsonb_build_object('guid', pg_temp.g(21), 'name', 'Lunch Plates', 'menuGroups', '[]'::jsonb,
        'menuItems', jsonb_build_array(pg_temp.item(111, 'Lunch Burger', 16), pg_temp.item(112, 'Truffle Fries', 12, '{"modifierGroupReferences":[16]}'))))),
    jsonb_build_object('guid', pg_temp.g(30), 'name', 'BANQUET FOOD', 'visibility', '["ORDERING_PARTNERS","POS"]'::jsonb,
      'menuGroups', jsonb_build_array(jsonb_build_object('guid', pg_temp.g(31), 'name', 'Private Menus', 'menuGroups', '[]'::jsonb,
        'menuItems', jsonb_build_array(pg_temp.item(130, 'Private Menu 1', 85))))),
    jsonb_build_object('guid', pg_temp.g(32), 'name', 'Banquet Deposit & Misc', 'visibility', '["ORDERING_PARTNERS","POS"]'::jsonb,
      'menuGroups', jsonb_build_array(jsonb_build_object('guid', pg_temp.g(33), 'name', 'Deposits', 'menuGroups', '[]'::jsonb,
        'menuItems', jsonb_build_array(pg_temp.item(131, 'Received Deposit', 100)))))),
  'modifierGroupReferences', jsonb_build_object(
    '10', pg_temp.grp(10, 'Size', array[200, 201], '{"minSelections":1,"maxSelections":1,"requiredMode":"REQUIRED","isMultiSelect":false}'),
    '11', pg_temp.grp(11, 'Sauces', (select array_agg(n) from generate_series(210, 235) n)),
    '12', pg_temp.grp(12, 'Add-ons', array[240, 241, 242], '{"maxSelections":2}'),
    '13', pg_temp.grp(13, 'Lobster prep', array[250, 251], '{"minSelections":1,"maxSelections":1,"requiredMode":"REQUIRED","isMultiSelect":false}'),
    '14', pg_temp.grp(14, 'Staff extras', array[260], '{"visibility":["POS"]}'),
    '15', pg_temp.grp(15, 'Off-menu build', array[270], '{"minSelections":1,"requiredMode":"REQUIRED"}'),
    '16', pg_temp.grp(16, 'Dips', array[280, 281], '{"pricingStrategy":"SEQUENCE_PRICE","pricingRules":{"sizeSequencePricingRules":[{"sizeName":null,"sequencePrices":[{"sequence":1,"price":0},{"sequence":2,"price":1.5}]}]}}')),
  'modifierOptionReferences', (
    jsonb_build_object('200', pg_temp.opt(200, 'Glass', 27), '201', pg_temp.opt(201, 'Bottle', 108),
      '240', pg_temp.opt(240, 'Lobster tail', 24, '{"modifierGroupReferences":[13]}'), '241', pg_temp.opt(241, 'Lump crab', 12),
      '242', pg_temp.opt(242, 'Shaved truffle', 15, '{"visibility":["POS"]}'),
      '250', pg_temp.opt(250, 'Grilled', 0), '251', pg_temp.opt(251, 'Fried', 2),
      '260', pg_temp.opt(260, 'Family discount', 0), '270', pg_temp.opt(270, 'Off-menu patty', 4, '{"visibility":["POS"]}'),
      '280', pg_temp.opt(280, 'Ranch', 0.75), '281', pg_temp.opt(281, 'BBQ', 0.75))
    || (select jsonb_object_agg(n::text, pg_temp.opt(n, case when n in (234, 235) then 'Medium' else 'Sauce ' || (n - 209) end, 0.5))
          from generate_series(210, 235) n))) as menus \gset

select jsonb_build_array(
  jsonb_build_object('guid', pg_temp.g(101), 'status', 'OUT_OF_STOCK'),
  jsonb_build_object('guid', pg_temp.g(107), 'status', 'QUANTITY', 'quantity', 0),
  jsonb_build_object('multiLocationId', '9000111', 'status', 'QUANTITY', 'quantity', 3),
  jsonb_build_object('guid', pg_temp.g(999), 'status', 'OUT_OF_STOCK')) as stock \gset

set local role service_role;
select public.toast_ingest_menu(:store, :'menus'::jsonb, '[]'::jsonb, :'stock'::jsonb) as r \gset
reset role;
select id as crab from catalog_items where pos_reference_code = pg_temp.g(101) \gset
select id as champ from catalog_items where pos_reference_code = pg_temp.g(106) \gset
select id as ribeye from catalog_items where pos_reference_code = pg_temp.g(107) \gset
select id as burger from catalog_items where pos_reference_code = pg_temp.g(111) \gset
select id as fries from catalog_items where pos_reference_code = pg_temp.g(112) \gset

select pg_temp.ok(((:'r')::jsonb ->> 'ok')::boolean, 'import accepted: ' || left((:'r')::jsonb::text, 200));
select pg_temp.ok(((:'r')::jsonb ->> 'items_published')::int = 5, 'exactly 5 items published (got ' || ((:'r')::jsonb ->> 'items_published') || ')');
select pg_temp.ok((select count(*) from catalog_items where :store = any(store_ids) and is_active
                    and pos_reference_code like 'aa000000-%') = 5, 'only those 5 are on Prime 29''s menu');
select pg_temp.ok((:'r')::jsonb -> 'menus_excluded' @> '[{"name":"BANQUET FOOD"},{"name":"Banquet Deposit & Misc"}]'::jsonb
   and (:'r')::jsonb -> 'menus_included' @> '["Dinner","Lunch"]'::jsonb, 'banquet and deposit menus are kept off the app');
select pg_temp.ok(not exists (select 1 from catalog_items where pos_reference_code in (pg_temp.g(130), pg_temp.g(131)) and is_active and :store = any(store_ids)),
  'no banquet / deposit items published');
select pg_temp.ok(not exists (select 1 from catalog_items where pos_reference_code in (pg_temp.g(102), pg_temp.g(103), pg_temp.g(110)) and :store = any(store_ids)),
  'POS-only items, empty visibility and items under a POS-only group stay off');
select pg_temp.ok(not exists (select 1 from catalog_items where pos_reference_code in (pg_temp.g(104), pg_temp.g(105), pg_temp.g(109)) and :store = any(store_ids)),
  '$0, open-priced and over-$1,000 items are not published');
select pg_temp.ok(not exists (select 1 from catalog_items where pos_reference_code = pg_temp.g(108) and :store = any(store_ids)),
  'an item whose required choice is POS-only is not published');
select pg_temp.ok((:'r')::jsonb -> 'skipped' ? 'it is priced at $0' and (:'r')::jsonb -> 'skipped' ? 'the price is set at the register (open price)'
   and (:'r')::jsonb -> 'skipped' ? 'not shown online in Toast' and (:'r')::jsonb -> 'skipped' ? 'a choice it needs is not shown online',
  'every left-out item is listed with a plain reason');

-- prices: integer cents, store price, sizes shown "from"
select pg_temp.ok((select base_price_cents from catalog_items where id = :'crab') = 1850, 'Crab Cake $18.50 = 1850 cents');
select pg_temp.ok((select price_override_cents from catalog_item_overlays where store_id = :store and catalog_item_id = :'champ') = 2700
   and (select pricing_strategy from catalog_items where id = :'champ') = 'SIZE_PRICE', 'size-priced bottle shows from $27 (the glass)');
select pg_temp.ok((select jsonb_agg(jsonb_build_object(o.name, o.price_cents) order by o.sort_order) from catalog_item_modifier_groups l
                     join modifier_groups g on g.id = l.modifier_group_id join modifier_options o on o.modifier_group_id = g.id
                    where l.catalog_item_id = :'champ') = '[{"Glass":0},{"Bottle":8100}]'::jsonb
   and (select bool_and(g.min_selections = 1 and g.max_selections = 1 and g.toast_group_guid = pg_temp.g(10)::uuid)
          from catalog_item_modifier_groups l join modifier_groups g on g.id = l.modifier_group_id where l.catalog_item_id = :'champ'),
  'size is a required single choice priced as the extra over the glass, still mapped to the Toast size group');
select pg_temp.ok((select allergens from catalog_items where id = :'crab') = '{Shellfish}', 'Toast allergens mapped (unknown ones dropped)');
select pg_temp.ok((select dietary_tags @> '{v}' from catalog_items where id = :'fries'), 'Vegetarian tag mapped');

-- choices
select pg_temp.ok((select count(*) from catalog_item_modifier_groups where catalog_item_id = :'ribeye') = 2, 'ribeye keeps its 2 online option groups (POS-only group dropped)');
select pg_temp.ok((select count(*) from modifier_options o join modifier_groups g on g.id = o.modifier_group_id
                    where g.brand_id = :brand and g.external_id = pg_temp.g(11)) = 26
   and (select max_selections from modifier_groups where brand_id = :brand and external_id = pg_temp.g(11)) = 26, 'a 26-choice group keeps all 26 choices');
select pg_temp.ok((select array_agg(o.name order by o.sort_order) from modifier_options o join modifier_groups g on g.id = o.modifier_group_id
                    where g.brand_id = :brand and g.external_id = pg_temp.g(11) and o.name like 'Medium%') = '{Medium,"Medium (2)"}',
  'two different Toast choices with the same name are both kept');
select pg_temp.ok((select array_agg(o.name order by o.sort_order) from modifier_options o join modifier_groups g on g.id = o.modifier_group_id
                    where g.brand_id = :brand and g.external_id = pg_temp.g(12)) = '{"Lobster tail","Lump crab"}', 'POS-only choice is dropped');
select pg_temp.ok((select n.external_id from modifier_options o join modifier_groups g on g.id = o.modifier_group_id
                     join modifier_groups n on n.id = o.nested_modifier_group_id
                    where g.brand_id = :brand and o.external_id = pg_temp.g(240)) = pg_temp.g(13), 'Lobster tail has its prep choice inside it');
select pg_temp.ok((select pricing_strategy = 'SEQUENCE_PRICE' and sequence_prices_cents = '{0,150}' from modifier_groups
                    where brand_id = :brand and external_id = pg_temp.g(16)), 'sequence-priced dips: first free, second $1.50');
select pg_temp.ok((select bool_and(o.toast_option_guid = o.external_id::uuid) from modifier_options o join modifier_groups g on g.id = o.modifier_group_id
                    where g.brand_id = :brand and g.external_id = pg_temp.g(12)), 'choices keep their Toast GUIDs for the order');

-- serving times
select pg_temp.ok((select availability_jsonb is not null from catalog_item_overlays where store_id = :store and catalog_item_id = :'burger')
   and (select availability_jsonb is null from catalog_item_overlays where store_id = :store and catalog_item_id = :'fries'),
  'lunch-only item keeps its hours; an item on both menus is served whenever either is open');
select pg_temp.ok(app.menu_open_at((select availability_jsonb from catalog_item_overlays where store_id = :store and catalog_item_id = :'burger'),
                     'America/Detroit', '2026-12-22 12:30 America/Detroit')
   and not app.menu_open_at((select availability_jsonb from catalog_item_overlays where store_id = :store and catalog_item_id = :'burger'),
                     'America/Detroit', '2026-12-22 18:30 America/Detroit')
   and not app.item_available_at(:store, :'burger', '2026-12-22 10:59 America/Detroit')
   and app.item_available_at(:store, :'fries', '2026-12-22 03:00 America/Detroit'), 'serving times use the restaurant''s own clock');
select pg_temp.ok(app.menu_open_at('[{"days":["FRIDAY"],"timeRanges":[{"start":"22:00","end":"02:00"}]}]', 'America/Detroit', '2026-12-26 01:00 America/Detroit')
   and not app.menu_open_at('[{"days":["FRIDAY"],"timeRanges":[{"start":"22:00","end":"02:00"}]}]', 'America/Detroit', '2026-12-27 01:00 America/Detroit'),
  'late-night hours run past midnight');
select pg_temp.ok(app.menu_hours_label((select availability_jsonb from catalog_item_overlays where store_id = :store and catalog_item_id = :'burger')) = 'Served 11 AM–3 PM',
  'guest-facing hours text: ' || coalesce(app.menu_hours_label((select availability_jsonb from catalog_item_overlays where store_id = :store and catalog_item_id = :'burger')), 'null'));

\echo '--- 2. sold out from the Toast Stock API'
select pg_temp.ok((select stock_status from catalog_item_overlays where store_id = :store and catalog_item_id = :'crab') = 'OUT_OF_STOCK',
  'status OUT_OF_STOCK => sold out');
select pg_temp.ok((select stock_status from catalog_item_overlays where store_id = :store and catalog_item_id = :'ribeye') = 'OUT_OF_STOCK',
  'quantity 0 => sold out');
select pg_temp.ok((select stock_status = 'QUANTITY' and quantity = 3 and stock_source = 'TOAST' from catalog_item_overlays
                    where store_id = :store and catalog_item_id = :'burger'), 'quantity 3 => 3 left (matched by multiLocationId)');
select pg_temp.ok(((:'r')::jsonb #>> '{stock,unknown}')::int = 1, 'an unknown Toast item is counted, not guessed');

-- staff sell-out in the app is not undone by Toast; Toast sell-outs clear when Toast says so
select pg_temp.as_user('a0000000-0000-4000-8000-0000000000c1', :brand);
set local role authenticated;
select public.op_set_stock(:store, :'fries', 'OUT_OF_STOCK') as s86 \gset
do $$ begin
  perform public.op_set_stock('e0000000-0000-4000-8000-000000000001', (select id from catalog_items where pos_reference_code = 'aa000000-0000-4000-8000-000000000112'), 'GONE');
  raise exception 'bad stock status accepted';
exception when others then if sqlerrm not like 'Pick in stock%' then raise; end if; end $$;
do $$ begin
  perform public.op_set_stock('e0000000-0000-4000-8000-000000000001', '10000000-0000-4000-8000-000000000001', 'OUT_OF_STOCK');
  raise exception 'another brand''s item accepted';
exception when others then if sqlerrm not like 'That item is not on this restaurant%' then raise; end if; end $$;
select public.op_menu(:store) as opmenu \gset
reset role;
set local role service_role;
select public.toast_ingest_stock(:store, '[]'::jsonb, true) as st2 \gset
select (select stock_status from catalog_item_overlays where store_id = :store and catalog_item_id = :'ribeye') as ribeye_after_full \gset
-- a stock webhook (one item, not the full list) sells the ribeye out again
select public.toast_ingest_stock(:store, jsonb_build_object('guid', pg_temp.g(107), 'status', 'QUANTITY', 'quantity', -1)) as st3 \gset
reset role;
select pg_temp.ok(:'ribeye_after_full' = 'IN_STOCK' and (select stock_status from catalog_item_overlays where store_id = :store and catalog_item_id = :'ribeye') = 'OUT_OF_STOCK'
   and (select stock_status from catalog_item_overlays where store_id = :store and catalog_item_id = :'burger') = 'IN_STOCK',
  'a single-item stock update changes only that item (quantity below 0 => sold out)');
select pg_temp.ok((select stock_status from catalog_item_overlays where store_id = :store and catalog_item_id = :'crab') = 'IN_STOCK'
   and (select stock_status from catalog_item_overlays where store_id = :store and catalog_item_id = :'fries') = 'OUT_OF_STOCK',
  'full stock read: Toast sell-outs clear, the kitchen''s own sell-out stays');
select pg_temp.ok(jsonb_array_length((:'opmenu')::jsonb -> 'items') = (select count(*) from catalog_items where :store = any(store_ids) and is_active)
   and not exists (select 1 from jsonb_array_elements((:'opmenu')::jsonb -> 'items') i where i ->> 'name' = 'Spinach Dip'),
  'kitchen menu lists only this restaurant''s items');
select pg_temp.ok(exists (select 1 from jsonb_array_elements((:'opmenu')::jsonb -> 'items') i
                    where i ->> 'id' = :'fries' and i ->> 'stock_source' = 'APP' and i ->> 'stock_status' = 'OUT_OF_STOCK'),
  'kitchen menu shows who sold it out');

\echo '--- 3. what a guest sees (customer_boot) and pays (quote)'
select pg_temp.as_anon(:brand);
set local role anon;
select public.customer_boot(:brand, :store) as boot \gset
select public.quote_cart(jsonb_build_object('brand_id', :brand, 'store_id', :store, 'fulfillment_mode', 'PICKUP', 'items', jsonb_build_array(
  jsonb_build_object('catalog_item_id', :'champ', 'quantity', 1, 'selections', jsonb_build_array(jsonb_build_object(
     'group_id', (select l.modifier_group_id from catalog_item_modifier_groups l where l.catalog_item_id = :'champ'),
     'option_id', (select o.id from catalog_item_modifier_groups l join modifier_options o on o.modifier_group_id = l.modifier_group_id
                    where l.catalog_item_id = :'champ' and o.name = 'Bottle'))))))) as q1 \gset
reset role;
select pg_temp.ok(not exists (select 1 from jsonb_array_elements((:'boot')::jsonb -> 'items') i where (i ->> 'price_cents')::int <= 0),
  'no $0 item reaches the guest app');
select pg_temp.ok(exists (select 1 from jsonb_array_elements((:'boot')::jsonb -> 'items') i where i ->> 'id' = :'champ'
                    and (i ->> 'price_is_from')::boolean and (i ->> 'price_cents')::int = 2700), 'guest sees "from $27" for the champagne');
select pg_temp.ok(exists (select 1 from jsonb_array_elements((:'boot')::jsonb -> 'items') i where i ->> 'id' = :'burger'
                    and i ->> 'available_label' = 'Served 11 AM–3 PM' and i ? 'available_now'), 'guest sees the lunch hours');
select pg_temp.ok(exists (select 1 from jsonb_array_elements((:'boot')::jsonb -> 'items') i where i ->> 'id' = :'crab'
                    and i ->> 'available_label' is null and (i ->> 'available_now')::boolean), 'always-served items say nothing extra');
select pg_temp.ok(exists (select 1 from jsonb_array_elements((:'boot')::jsonb -> 'items') i where i ->> 'id' = :'ribeye' and i ->> 'stock_status' = 'OUT_OF_STOCK'),
  'guest sees the sold-out ribeye as sold out');
select pg_temp.ok(((:'q1')::jsonb ->> 'subtotal_cents')::int = 10800, 'a bottle costs exactly $108 (got ' || coalesce((:'q1')::jsonb ->> 'subtotal_cents', 'null') || ')');

\echo '--- 4. per-restaurant menu picks, safety, permissions'
update integration_connections set settings = settings || jsonb_build_object('menu_filters',
  jsonb_build_object('e0000000-0000-4000-8000-000000000001', jsonb_build_object('menu_include', '["lunch"]'::jsonb)))
 where brand_id = :brand and provider = 'TOAST' and store_id is null;
set local role service_role;
select public.toast_ingest_menu(:store, :'menus'::jsonb) as r2 \gset
select public.toast_ingest_menu(:store, jsonb_build_object('menus', jsonb_build_array(jsonb_build_object('name', 'Dinner', 'visibility', '["POS"]'::jsonb,
  'menuGroups', jsonb_build_array(jsonb_build_object('guid', pg_temp.g(3), 'name', 'Starters', 'menuItems', jsonb_build_array(pg_temp.item(101, 'Crab Cake', 18)))))))) as r3 \gset
reset role;
select pg_temp.ok(((:'r2')::jsonb ->> 'items_published')::int = 2 and (:'r2')::jsonb -> 'menus_included' = '["Lunch"]'::jsonb
   and not (select :store = any(store_ids) from catalog_items where id = :'crab'), 'a restaurant can pick which Toast menus the app shows');
select pg_temp.ok(not ((:'r3')::jsonb ->> 'ok')::boolean and (select :store = any(store_ids) from catalog_items where id = :'burger'),
  'a read that would empty the menu is refused and nothing changes');
select pg_temp.ok(not has_function_privilege('anon', 'public.toast_ingest_menu(uuid, jsonb, jsonb, jsonb)', 'execute')
   and not has_function_privilege('authenticated', 'public.toast_ingest_menu(uuid, jsonb, jsonb, jsonb)', 'execute')
   and not has_function_privilege('anon', 'public.toast_ingest_stock(uuid, jsonb, boolean)', 'execute')
   and not has_function_privilege('authenticated', 'public.toast_ingest_stock(uuid, jsonb, boolean)', 'execute')
   and not has_function_privilege('anon', 'public.op_set_stock(uuid, uuid, text, integer)', 'execute'),
  'only the server can write the menu or stock from Toast');
select pg_temp.as_user('a0000000-0000-4000-8000-000000000002', 'b0000000-0000-4000-8000-000000000001');
set local role authenticated;
do $$ begin
  perform public.op_set_stock('e0000000-0000-4000-8000-000000000001', (select id from catalog_items where pos_reference_code = 'aa000000-0000-4000-8000-000000000111'), 'OUT_OF_STOCK');
  raise exception 'cross-brand stock change';
exception when others then if sqlerrm not like 'FORBIDDEN%' then raise; end if; end $$;
do $$ begin
  perform public.op_sync_toast_menu('e0000000-0000-4000-8000-000000000001');
  raise exception 'cross-brand menu sync';
exception when others then if sqlerrm not like 'FORBIDDEN%' then raise; end if; end $$;
reset role;
select pg_temp.ok(true, 'another brand''s manager cannot change PCD stock or read its menu from Toast');
update integration_connections set settings = settings - 'menu_filters' where brand_id = :brand and provider = 'TOAST' and store_id is null;

\echo '--- 5. real Toast Menus v2 export (optional)'
\if :{?toast_menus}
select pg_read_file(:'toast_menus')::jsonb as real \gset
-- stock: first published food item sold out, second at 0, third 2 left
select jsonb_build_array(
  jsonb_build_object('guid', (select it ->> 'guid' from jsonb_path_query((:'real')::jsonb, '$.menus[0].menuGroups[*].menuItems[*]') it
                              where it -> 'visibility' ? 'ORDERING_PARTNERS' and (it ->> 'price')::numeric > 0 limit 1 offset 0), 'status', 'OUT_OF_STOCK'),
  jsonb_build_object('guid', (select it ->> 'guid' from jsonb_path_query((:'real')::jsonb, '$.menus[0].menuGroups[*].menuItems[*]') it
                              where it -> 'visibility' ? 'ORDERING_PARTNERS' and (it ->> 'price')::numeric > 0 limit 1 offset 1), 'status', 'QUANTITY', 'quantity', 0),
  jsonb_build_object('guid', (select it ->> 'guid' from jsonb_path_query((:'real')::jsonb, '$.menus[0].menuGroups[*].menuItems[*]') it
                              where it -> 'visibility' ? 'ORDERING_PARTNERS' and (it ->> 'price')::numeric > 0 limit 1 offset 2), 'status', 'QUANTITY', 'quantity', 2)) as rstock \gset
set local role service_role;
select public.toast_ingest_menu(:store, :'real'::jsonb, null, :'rstock'::jsonb) as rr \gset
reset role;
select pg_temp.as_anon(:brand);
set local role anon;
select public.customer_boot(:brand, :store) as rboot \gset
reset role;
select pg_temp.ok(((:'rr')::jsonb ->> 'ok')::boolean, 'real export accepted');
select pg_temp.ok((select count(*) from jsonb_array_elements((:'rr')::jsonb -> 'menus_excluded') m
                    where m ->> 'name' ~* '(banquet|deposit|pharma|do not remove)') = 4, 'real export: banquet, deposit, pharma and appfront menus excluded');
select pg_temp.ok(not exists (select 1 from jsonb_array_elements((:'rr')::jsonb -> 'menus_included') m where m #>> '{}' ~* '(banquet|deposit|misc|pharma|appfront)'),
  'real export: no excluded menu slipped in');
select pg_temp.ok(not exists (select 1 from jsonb_array_elements((:'rboot')::jsonb -> 'items') i where (i ->> 'price_cents')::int <= 0),
  'real export: no $0 item published');
select pg_temp.ok((select count(*) from catalog_items ci where :store = any(ci.store_ids) and ci.is_active
                     and exists (select 1 from catalog_item_modifier_groups l where l.catalog_item_id = ci.id)) > 0, 'real export: choices attached to items');
select pg_temp.ok((select count(*) from jsonb_array_elements((:'rboot')::jsonb -> 'items') i where i ->> 'stock_status' = 'OUT_OF_STOCK') = 2
   and (select count(*) from jsonb_array_elements((:'rboot')::jsonb -> 'items') i where i ->> 'stock_status' = 'QUANTITY' and (i ->> 'quantity')::int = 2) = 1,
  'real export: Toast stock mapped (OUT_OF_STOCK and quantity 0 are sold out)');
\echo 'Prime 29 — what PCD guests would see:'
select (:'rr')::jsonb ->> 'items_published' as items_guests_see, (:'rr')::jsonb -> 'menus_included' as menus_shown,
       (select jsonb_agg(m ->> 'name') from jsonb_array_elements((:'rr')::jsonb -> 'menus_excluded') m) as menus_left_out,
       (:'rr')::jsonb -> 'skipped' as left_out_by_reason;
select g.name as category, i ->> 'name' as item, to_char((i ->> 'price_cents')::int / 100.0, 'FM$999,990.00') as price,
       jsonb_array_length(i -> 'modifier_group_ids') as choice_groups, i ->> 'stock_status' as stock
  from jsonb_array_elements((:'rboot')::jsonb -> 'items') i join menu_groups g on g.id = (i ->> 'group_id')::uuid
 order by g.sort_order, i ->> 'name' limit 15;
\else
\echo 'real Toast export not given (psql -v toast_menus=/path/to/menus_v2_menus.json); skipped'
\endif

\echo 'PCD MENU IMPORT: ALL CHECKS PASSED'
rollback;
