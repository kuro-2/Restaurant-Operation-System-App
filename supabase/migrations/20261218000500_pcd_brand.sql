-- =============================================================================
-- Prime Concepts Detroit (PCD): the brand behind the PCD app and PCD Kitchen.
--   6 restaurants (each its own Toast restaurant and OpenTable listing)
--   Toast simulator menus + discounts, read into the app through the Toast mapper
--   OpenTable simulator tables, Toast checkout simulator, Guest 360 (simulated)
--   rewards ("1 point for every $1"), offers, and every app setting (branding,
--   holiday themes, content, concierge knowledge, features) as editable data.
-- Test accounts are created separately (credentials are not kept in the repo).
-- Idempotent: fixed ids + on conflict.
-- =============================================================================

-- Reservation hours can differ from ordering hours: OPENTABLE settings.service_hours
-- {"0":["16:00","21:00"], ...} (Sunday = 0); without it the store hours are used.
create or replace function app.ot_sim_availability(p_store uuid, p_date date, p_party integer, p_settings jsonb) returns jsonb
language plpgsql stable security definer set search_path = public, app as $$
declare s stores; h store_hours; t time; slot integer := coalesce((p_settings ->> 'slot_minutes')::int, 15);
  lead integer := coalesce((p_settings ->> 'lead_minutes')::int, 60); last_seat integer := coalesce((p_settings ->> 'last_seating_before_close')::int, 60);
  st timestamptz; dur integer := app.turn_minutes(p_settings, p_party); out jsonb := '[]'::jsonb; opens time; closes time; last_t time;
  sh jsonb := p_settings #> array['service_hours', extract(dow from p_date)::int::text];
begin
  select * into s from stores where id = p_store;
  if p_settings ? 'service_hours' then
    if sh is null or jsonb_typeof(sh) <> 'array' or jsonb_array_length(sh) < 2 then return out; end if;
    opens := (sh ->> 0)::time; closes := (sh ->> 1)::time;
  else
    select * into h from store_hours where store_id = p_store and day_of_week = extract(dow from p_date)::int;
    if not found then return out; end if;
    opens := h.opens_at; closes := h.closes_at;
  end if;
  last_t := closes - make_interval(mins => last_seat);
  t := opens;
  while t <= last_t and t >= opens loop
    st := (p_date + t) at time zone s.timezone;
    out := out || jsonb_build_object('time', to_char(t, 'HH24:MI'), 'label', to_char(t, 'FMHH12:MI AM'), 'start_at', st,
      'available', st > now() + make_interval(mins => lead) and app.ot_sim_free_table(p_store, st, st + make_interval(mins => dur), p_party) is not null);
    exit when t + make_interval(mins => slot) <= t;
    t := t + make_interval(mins => slot);
  end loop;
  return out;
end $$;

-- ---------------------------------------------------------------------------
-- brand + restaurants
-- ---------------------------------------------------------------------------
insert into brands (id, slug, name, legal_name, support_email, status, default_timezone, menu_source)
values ('b0000000-0000-4000-8000-000000000003', 'pcd', 'Prime Concepts Detroit', 'Prime Concepts Detroit LLC', 'hello@primeconceptsdetroit.com', 'DEMO',
        'America/Detroit', 'POS_API')
on conflict (id) do update set menu_source = 'POS_API', default_timezone = 'America/Detroit';

insert into stores (id, brand_id, name, address_line, city, state_code, postal_code, phone, timezone, location,
  toast_restaurant_guid, tax_rate_bps, base_prep_minutes, fulfillment_modes, is_training_mode) values
  ('e0000000-0000-4000-8000-000000000001', 'b0000000-0000-4000-8000-000000000003', 'Prime29 Steakhouse', '6545 Orchard Lake Rd', 'West Bloomfield', 'MI', '48322',
   '(248) 737-7463', 'America/Detroit', 'SRID=4326;POINT(-83.3633 42.5404)', 'f0000000-0000-4000-8000-000000000001', 600, 25, array['PICKUP', 'DELIVERY'], false),
  ('e0000000-0000-4000-8000-000000000002', 'b0000000-0000-4000-8000-000000000003', 'Sexy Steak', '1942 Grand River Ave', 'Detroit', 'MI', '48226',
   '(313) 403-1000', 'America/Detroit', 'SRID=4326;POINT(-83.0533 42.3367)', 'f0000000-0000-4000-8000-000000000002', 600, 25, array['PICKUP', 'DELIVERY'], false),
  ('e0000000-0000-4000-8000-000000000003', 'b0000000-0000-4000-8000-000000000003', 'Aurora Italiana · West Bloomfield', '6199 Orchard Lake Rd', 'West Bloomfield', 'MI', '48322',
   '(248) 782-3000', 'America/Detroit', 'SRID=4326;POINT(-83.3626 42.5377)', 'f0000000-0000-4000-8000-000000000003', 600, 20, array['PICKUP', 'DELIVERY'], false),
  ('e0000000-0000-4000-8000-000000000004', 'b0000000-0000-4000-8000-000000000003', 'Aurora Italiana · Commerce', '2323 Union Lake Rd', 'Commerce Twp', 'MI', '48382',
   '(248) 360-6650', 'America/Detroit', 'SRID=4326;POINT(-83.4417 42.5953)', 'f0000000-0000-4000-8000-000000000004', 600, 20, array['PICKUP', 'DELIVERY'], false),
  ('e0000000-0000-4000-8000-000000000005', 'b0000000-0000-4000-8000-000000000003', 'Nara Sushi & Hibachi', '5656 W Maple Rd', 'West Bloomfield', 'MI', '48322',
   '(248) 847-0000', 'America/Detroit', 'SRID=4326;POINT(-83.3594 42.5401)', 'f0000000-0000-4000-8000-000000000005', 600, 20, array['PICKUP', 'DELIVERY'], false),
  ('e0000000-0000-4000-8000-000000000006', 'b0000000-0000-4000-8000-000000000003', 'Stoli’s Tavern', '6203 Orchard Lake Rd', 'West Bloomfield', 'MI', '48322',
   '(248) 555-0160', 'America/Detroit', 'SRID=4326;POINT(-83.3628 42.5380)', 'f0000000-0000-4000-8000-000000000006', 600, 15, array['PICKUP', 'DELIVERY'], false)
on conflict (id) do nothing;

-- Ordering is open all day in the demo (so it can be tried from any time zone); the restaurant
-- sets real hours in PCD Kitchen → More → Hours. Reservation times use the OpenTable service hours.
insert into store_hours (brand_id, store_id, day_of_week, opens_at, closes_at)
select s.brand_id, s.id, d, '00:00', '23:59' from stores s cross join generate_series(0, 6) d
 where s.brand_id = 'b0000000-0000-4000-8000-000000000003'
on conflict do nothing;

insert into delivery_zones (brand_id, store_id, name, area, delivery_fee_cents)
select s.brand_id, s.id, '6 mile radius',
  extensions.st_buffer(s.location, 9600)::extensions.geography(Polygon, 4326), 599
  from stores s where s.brand_id = 'b0000000-0000-4000-8000-000000000003'
   and not exists (select 1 from delivery_zones z where z.store_id = s.id);

insert into store_capacity_throttling_rules (brand_id, store_id, max_orders_per_slot, max_complexity_points_per_slot)
select s.brand_id, s.id, 12, 60 from stores s where s.brand_id = 'b0000000-0000-4000-8000-000000000003'
on conflict do nothing;

insert into pos_integrations (brand_id, store_id, provider, environment, connection_status, auto_send_orders)
select s.brand_id, s.id, 'TOAST', 'SIMULATED', 'CONNECTED', true from stores s
 where s.brand_id = 'b0000000-0000-4000-8000-000000000003' and not exists (select 1 from pos_integrations p where p.store_id = s.id);

-- ---------------------------------------------------------------------------
-- Toast simulator: each restaurant's menu in Toast Menus API v2 shape
-- ---------------------------------------------------------------------------
create or replace function app.pcd_uuid(p text) returns uuid language sql immutable as $$ select md5('pcd:' || p)::uuid $$;

create or replace function app.pcd_toast_menu(p_key text, p_menu_name text, p_rows jsonb) returns jsonb
language plpgsql immutable as $$
-- p_rows: [{g:"Group", n:"Name", d:"Description", p:12.5, i:"image.jpg", c:480, m:["temp","steak_add"]}]
declare img_base text := 'https://kuro-2.github.io/Restaurant-Operation-System-App/assets/assets/pcd/';
  groups jsonb := '[]'::jsonb; gname text; r jsonb; items jsonb; mg jsonb; mo jsonb; refs jsonb := '{}'::jsonb; orefs jsonb := '{}'::jsonb;
  defs jsonb := '{
    "temp": {"name": "Temperature", "min": 1, "max": 1, "opts": [["Rare",0],["Medium Rare",0],["Medium",0],["Medium Well",0],["Well Done",0]]},
    "steak_add": {"name": "Make it", "min": 0, "max": 2, "opts": [["Oscar style",14],["Au Poivre",6],["Gorgonzola crust",5],["Truffle butter",7]]},
    "side": {"name": "Choose a side", "min": 1, "max": 1, "opts": [["Truffle Fries",0],["Whipped Potatoes",0],["Grilled Asparagus",2],["Mac & Cheese",3]]},
    "roll": {"name": "Make it", "min": 0, "max": 2, "opts": [["Soy paper",1],["Brown rice",1],["Extra spicy mayo",0],["No sesame",0]]},
    "hibachi": {"name": "Hibachi add-ons", "min": 0, "max": 3, "opts": [["Fried rice upgrade",4],["Extra shrimp",9],["Lobster tail",24]]},
    "burger": {"name": "Cook", "min": 1, "max": 1, "opts": [["Medium",0],["Medium Well",0],["Well Done",0]]},
    "pasta": {"name": "Add a protein", "min": 0, "max": 1, "opts": [["Chicken",7],["Shrimp",10],["Salmon",12]]}
  }'::jsonb; k text; ref integer := 0; oref integer := 0; o jsonb; gref jsonb := '{}'::jsonb;
begin
  -- modifier groups (referenceIds are per menu, as Toast does)
  for k in select jsonb_object_keys(defs) loop
    ref := ref + 1;
    mo := '[]'::jsonb;
    for o in select value from jsonb_array_elements(defs -> k -> 'opts') loop
      oref := oref + 1;
      orefs := orefs || jsonb_build_object(oref::text, jsonb_build_object('referenceId', oref, 'guid', app.pcd_uuid(p_key || ':opt:' || k || ':' || (o ->> 0)),
        'name', o ->> 0, 'price', (o ->> 1)::numeric));
      mo := mo || to_jsonb(oref);
    end loop;
    refs := refs || jsonb_build_object(ref::text, jsonb_build_object('referenceId', ref, 'guid', app.pcd_uuid(p_key || ':mg:' || k),
      'name', defs -> k ->> 'name', 'minSelections', (defs -> k ->> 'min')::int, 'maxSelections', (defs -> k ->> 'max')::int,
      'modifierOptionReferences', mo));
    gref := gref || jsonb_build_object(k, ref);
  end loop;
  for gname in select g from (select x ->> 'g' g, min(n) n from jsonb_array_elements(p_rows) with ordinality as t(x, n) group by 1) z order by n loop
    items := '[]'::jsonb;
    for r in select x from jsonb_array_elements(p_rows) x where x ->> 'g' = gname loop
      items := items || jsonb_strip_nulls(jsonb_build_object('guid', app.pcd_uuid(p_key || ':item:' || (r ->> 'n')), 'name', r ->> 'n',
        'description', r ->> 'd', 'price', (r ->> 'p')::numeric, 'calories', (r ->> 'c')::int,
        'image', case when r ? 'i' then img_base || (r ->> 'i') end, 'visibility', jsonb_build_array('ALL'),
        'modifierGroupReferences', (select coalesce(jsonb_agg(gref -> (m #>> '{}')), '[]'::jsonb) from jsonb_array_elements(coalesce(r -> 'm', '[]'::jsonb)) m)));
    end loop;
    groups := groups || jsonb_build_object('guid', app.pcd_uuid(p_key || ':group:' || gname), 'name', gname, 'menuItems', items, 'menuGroups', '[]'::jsonb);
  end loop;
  return jsonb_build_object('restaurantGuid', app.pcd_uuid(p_key), 'lastUpdated', now(),
    'menus', jsonb_build_array(jsonb_build_object('guid', app.pcd_uuid(p_key || ':menu'), 'name', p_menu_name, 'menuGroups', groups)),
    'modifierGroupReferences', refs, 'modifierOptionReferences', orefs);
end $$;

insert into toast_sim_catalogs (store_id, menus, discounts) values
('e0000000-0000-4000-8000-000000000001', app.pcd_toast_menu('prime', 'Dinner', '[
  {"g":"Raw Bar & Starters","n":"Seafood Tower","d":"Chilled lobster, jumbo shrimp, oysters, crab and the cold bar classics. Serves two to four.","p":89,"i":"342cb5b52c4be3d2edea561df1d4b3bf.jpg"},
  {"g":"Raw Bar & Starters","n":"Beef Tartare","d":"Hand-cut prime beef, capers, shallot, quail egg and grilled bread.","p":24,"i":"cbc5ad7ee139d7ccb47f68ea8324e5a1.jpg","c":410},
  {"g":"Raw Bar & Starters","n":"Jumbo Shrimp Cocktail","d":"Four colossal shrimp, house cocktail sauce and lemon.","p":22,"c":220},
  {"g":"Raw Bar & Starters","n":"Oysters, Half Dozen","d":"East and West Coast oysters, mignonette and horseradish.","p":21,"c":150},
  {"g":"Steaks & Chops","n":"16 oz Ribeye au Poivre","d":"USDA Prime ribeye, cracked pepper crust and cognac cream.","p":68,"i":"a98002abc58296f0d56bc7322bb8130d.jpg","c":1180,"m":["temp","steak_add","side"]},
  {"g":"Steaks & Chops","n":"8 oz Filet Oscar","d":"Center-cut filet topped with lump crab, asparagus and béarnaise.","p":72,"i":"c4ab20546a6840001682b1051e70723a.jpg","c":890,"m":["temp","steak_add","side"]},
  {"g":"Steaks & Chops","n":"22 oz Bone-In New York","d":"Dry-aged on the bone for 28 days. Certified halal available.","p":79,"c":1420,"m":["temp","steak_add","side"]},
  {"g":"Sides","n":"Truffle Fries","d":"Parmesan, parsley and black truffle oil.","p":12,"c":560},
  {"g":"Sides","n":"Lobster Mac & Cheese","d":"Cavatappi, three cheeses and butter-poached lobster.","p":19,"c":780},
  {"g":"Dessert","n":"Chocolate Lava Cake","d":"Warm molten center, vanilla bean gelato and raspberry.","p":14,"i":"8d78bad7b7e80ac935fd5c3cac3f5d25.jpg","c":690}
]'::jsonb), '[{"guid":"7a1b0000-0000-4000-8000-000000000001","name":"Bar Happy Hour 15%","type":"PERCENT","percentage":15,"active":true},
              {"guid":"7a1b0000-0000-4000-8000-000000000002","name":"$20 Off Anniversary","type":"FIXED","amount":20,"active":true}]'::jsonb),
('e0000000-0000-4000-8000-000000000002', app.pcd_toast_menu('sexy', 'Dinner', '[
  {"g":"Oyster Bar & Starters","n":"Steak Tartare","d":"Prime beef, cured yolk, Calabrian chili and crostini.","p":25,"i":"cbc5ad7ee139d7ccb47f68ea8324e5a1.jpg","c":420},
  {"g":"Oyster Bar & Starters","n":"Wagyu Meatballs","d":"American wagyu, Sunday gravy, whipped ricotta and basil.","p":21,"c":640},
  {"g":"Oyster Bar & Starters","n":"Crab Grilled Oysters","d":"Fresh oysters topped with lump crab, seasoned bread crumbs and garlic butter, grilled.","p":24,"i":"342cb5b52c4be3d2edea561df1d4b3bf.jpg","c":380},
  {"g":"Steaks","n":"16 oz Prime Ribeye","d":"Prime and halal-certified, finished with herb butter.","p":69,"i":"a5b3559bd26450320208e3f7f29cdbe4.jpg","c":1190,"m":["temp","steak_add","side"]},
  {"g":"Steaks","n":"22 oz Bone-In New York","d":"The one to split. Dry-aged, charred, sliced to share.","p":82,"c":1450,"m":["temp","steak_add","side"]},
  {"g":"Pasta & Seafood","n":"Lobster Fra Diavolo","d":"5 oz split South African lobster tail and lobster chunks in a spicy tomato sauce with spaghetti.","p":58,"i":"46a76d5dea660cb27df973dc73a17747.jpg","c":980,"m":["pasta"]},
  {"g":"Dessert","n":"Fried Oreos","d":"Warm, powdered sugar, vanilla bean dipping cream.","p":12,"c":610}
]'::jsonb), '[]'::jsonb),
('e0000000-0000-4000-8000-000000000003', app.pcd_toast_menu('aurorawb', 'Dinner', '[
  {"g":"Antipasti","n":"Burrata al Pesto","d":"Creamy burrata, basil pesto, heirloom tomatoes and grilled focaccia.","p":18,"c":520},
  {"g":"Antipasti","n":"Fritto Misto","d":"Crispy calamari, shrimp and zucchini, lemon aioli.","p":22,"i":"1329521208d3693eeb7fdc0ee282de00.jpg","c":690},
  {"g":"Antipasti","n":"Meatball Siciliano","d":"Veal and pork meatballs, San Marzano sugo and pecorino.","p":23,"i":"8c3bdf7158497eb22e8b01dc2adf62b1.jpg","c":610},
  {"g":"Pasta","n":"Pasta Carbone","d":"Rigatoni, guanciale, black pepper and a pecorino cream.","p":29,"c":980,"m":["pasta"]},
  {"g":"Pasta","n":"Frutti di Mare","d":"Linguine with lobster, shrimp, scallops, mussels and clams in a white wine tomato broth.","p":44,"c":890},
  {"g":"Secondi","n":"Pan Seared Halibut","d":"Sweet corn, fresh spinach, cherry tomatoes and a creamy saffron sauce.","p":46,"i":"3454a777b15ef5f6053dd09dd46928b7.jpg","c":640},
  {"g":"Secondi","n":"Costolette d’Agnello con Risotto","d":"Char-broiled Colorado lamb chops with a red wine-braised lamb ragù risotto and mint jus.","p":52,"i":"4532ef933bdfb1cbb84c2b2ac6f582fc.jpg","c":1040},
  {"g":"Dolci","n":"Tiramisu","d":"Espresso-soaked ladyfingers and mascarpone.","p":13,"c":520}
]'::jsonb), '[{"guid":"7a1b0000-0000-4000-8000-000000000003","name":"Ladies Night 20%","type":"PERCENT","percentage":20,"active":true}]'::jsonb),
('e0000000-0000-4000-8000-000000000004', app.pcd_toast_menu('auroralake', 'Dinner', '[
  {"g":"Antipasti","n":"Fritto Misto","d":"Crispy calamari, shrimp and zucchini, lemon aioli.","p":22,"i":"1329521208d3693eeb7fdc0ee282de00.jpg","c":690},
  {"g":"Antipasti","n":"Meatball Siciliano","d":"Veal and pork meatballs, San Marzano sugo and pecorino.","p":23,"i":"8c3bdf7158497eb22e8b01dc2adf62b1.jpg","c":610},
  {"g":"Mains","n":"Truffle Risotto","d":"Carnaroli rice, wild mushrooms, parmigiano and shaved truffle.","p":31,"c":760,"m":["pasta"]},
  {"g":"Mains","n":"Whole Branzino","d":"Mediterranean sea bass, lemon, capers and charred broccolini.","p":42,"c":580},
  {"g":"Mains","n":"Aurora Prime Burger","d":"Prime blend, fontina, caramelized onion and truffle aioli on brioche.","p":19,"c":1020,"m":["burger"]},
  {"g":"Dolci","n":"Tiramisu","d":"Espresso-soaked ladyfingers and mascarpone.","p":13,"c":520}
]'::jsonb), '[]'::jsonb),
('e0000000-0000-4000-8000-000000000005', app.pcd_toast_menu('nara', 'Dinner', '[
  {"g":"Signature Rolls","n":"White Tiger Roll","d":"Shrimp tempura and cucumber topped with white tuna, spicy mayo and eel sauce.","p":19,"i":"9af97208342e4456c51bf7463a547ab4.jpg","c":480,"m":["roll"]},
  {"g":"Signature Rolls","n":"Red Dragon Roll","d":"Spicy tuna and avocado topped with seared tuna and sriracha.","p":18,"c":520,"m":["roll"]},
  {"g":"Signature Rolls","n":"NARA 101 Roll","d":"Lobster salad, mango and asparagus wrapped in soy paper.","p":20,"c":460,"m":["roll"]},
  {"g":"Signature Rolls","n":"Spring Hand Roll","d":"Salmon, avocado, cucumber and spring mix in a crisp nori cone.","p":9,"i":"96c649b16797baeac252fca84ff5a6f1.jpg","c":260},
  {"g":"Kitchen","n":"Chicken Katsu","d":"Panko-crusted chicken, katsu sauce, rice and slaw.","p":26,"i":"c76c0bc7a770d6143def6f03edaf2a26.jpg","c":820},
  {"g":"Kitchen","n":"Wagyu Beef Sliders","d":"Three wagyu sliders, miso aioli and pickled onion.","p":21,"c":740},
  {"g":"Hibachi","n":"Hibachi Filet","d":"Filet mignon with soup, salad, vegetables, rice and noodles.","p":42,"i":"2b964ef3dd0a63b87f35569d9e1bdc8a.jpg","c":1120,"m":["temp","hibachi"]},
  {"g":"Hibachi","n":"Hibachi Chicken","d":"Chicken with soup, salad, vegetables, rice and noodles.","p":28,"c":980,"m":["hibachi"]}
]'::jsonb), '[{"guid":"7a1b0000-0000-4000-8000-000000000004","name":"Industry Night $10","type":"FIXED","amount":10,"active":true}]'::jsonb),
('e0000000-0000-4000-8000-000000000006', app.pcd_toast_menu('stolis', 'All Day', '[
  {"g":"Shareables","n":"Spinach Dip","d":"Spinach, artichoke and three cheeses with warm tortilla chips.","p":14,"i":"a22ecaa9f54868b5089ab213f27e8f82.jpg","c":880},
  {"g":"Shareables","n":"Mussel Bar Pot","d":"PEI mussels in white wine garlic butter with grilled bread.","p":18,"c":640},
  {"g":"Shareables","n":"Filet Mignon Bites","d":"Seared filet tips, horseradish cream and crispy onions.","p":22,"c":560},
  {"g":"Handhelds","n":"Double Smashed Burger","d":"Two smashed patties, American cheese, pickles and Stoli sauce.","p":16,"c":1080,"m":["burger"]},
  {"g":"Handhelds","n":"Phil’s Reuben","d":"House corned beef, Swiss, sauerkraut and Russian on marbled rye.","p":17,"c":990},
  {"g":"Handhelds","n":"Tavern Wings","d":"Ten wings, buffalo or garlic parmesan, ranch or blue cheese.","p":15,"c":1100}
]'::jsonb), '[]'::jsonb)
on conflict (store_id) do update set menus = excluded.menus, discounts = excluded.discounts, updated_at = now();

-- ---------------------------------------------------------------------------
-- connections (all simulated until real credentials are added in PCD Kitchen)
-- ---------------------------------------------------------------------------
insert into integration_connections (brand_id, store_id, provider, mode, status, sync_interval_minutes, settings) values
  ('b0000000-0000-4000-8000-000000000003', null, 'TOAST', 'SIMULATED', 'CONNECTED', 3,
   '{"api_host":"https://ws-sandbox-api.eng.toasttab.com","menu_sync_minutes":60,
     "dining_options":{"PICKUP":"","DELIVERY":""},"other_payment_guid":"","app_discount_guid":"","checkout_attaches_payment":false}'::jsonb),
  ('b0000000-0000-4000-8000-000000000003', null, 'TOAST_CHECKOUT', 'SIMULATED', 'CONNECTED', 3,
   '{"session_minutes":15,"create_path":"/checkout/v1/sessions","status_path":"/checkout/v1/sessions/{id}",
     "return_url":"https://kuro-2.github.io/Restaurant-Operation-System-App/#/checkout/done"}'::jsonb),
  ('b0000000-0000-4000-8000-000000000003', null, 'NEXORA', 'SIMULATED', 'CONNECTED', 1,
   '{"base_url":"","source":"pcd-app","locations":{}}'::jsonb)
on conflict do nothing;

insert into integration_connections (brand_id, store_id, provider, mode, status, sync_interval_minutes, settings)
select s.brand_id, s.id, 'OPENTABLE', 'SIMULATED', 'CONNECTED', 3,
  jsonb_build_object('rid', '', 'slot_minutes', 15, 'lead_minutes', 60, 'days_ahead', 60, 'max_party', 10, 'deposit_cents_per_guest', 0,
    'last_seating_before_close', 60, 'turn_times', jsonb_build_object('2', 90, '4', 105, '6', 120, '99', 150),
    'service_hours', case s.id
      when 'e0000000-0000-4000-8000-000000000001' then '{"0":["16:00","21:00"],"1":["16:00","21:00"],"2":["16:00","22:00"],"3":["16:00","22:00"],"4":["16:00","22:00"],"5":["16:00","23:00"],"6":["16:00","23:00"]}'::jsonb
      when 'e0000000-0000-4000-8000-000000000002' then '{"0":["17:00","22:00"],"1":["17:00","22:00"],"2":["17:00","22:00"],"3":["17:00","22:00"],"4":["17:00","22:00"],"5":["17:00","23:00"],"6":["17:00","23:00"]}'::jsonb
      when 'e0000000-0000-4000-8000-000000000005' then '{"0":["15:00","22:00"],"1":["16:00","22:00"],"2":["16:00","22:00"],"3":["16:00","22:00"],"4":["16:00","22:00"],"5":["16:00","23:59"],"6":["16:00","23:59"]}'::jsonb
      when 'e0000000-0000-4000-8000-000000000006' then '{"0":["11:00","21:00"],"1":["11:00","22:00"],"2":["11:00","22:00"],"3":["11:00","22:00"],"4":["11:00","22:00"],"5":["11:00","23:59"],"6":["11:00","23:59"]}'::jsonb
      else '{"0":["16:00","22:00"],"1":["16:00","22:00"],"2":["16:00","23:00"],"3":["16:00","23:00"],"4":["16:00","23:00"],"5":["16:00","23:59"],"6":["16:00","23:59"]}'::jsonb end)
  from stores s where s.brand_id = 'b0000000-0000-4000-8000-000000000003'
on conflict do nothing;

-- OpenTable simulator floor plans
insert into ot_sim_tables (store_id, label, min_party, max_party)
select s.id, t.label, t.mn, t.mx from stores s
 cross join (values ('B1', 1, 2), ('B2', 1, 2), ('B3', 1, 2), ('T4', 2, 4), ('T5', 2, 4), ('T6', 2, 4), ('T7', 2, 4), ('T8', 3, 6), ('T9', 3, 6),
                    ('Booth 10', 4, 6), ('Round 11', 6, 10), ('Patio 12', 2, 4)) t(label, mn, mx)
 where s.brand_id = 'b0000000-0000-4000-8000-000000000003'
on conflict do nothing;

-- read every restaurant's menu from the Toast simulator
do $$
declare s record; r jsonb;
begin
  for s in select id, name from stores where brand_id = 'b0000000-0000-4000-8000-000000000003' order by id loop
    r := app.toast_read_menu(s.id);
    if not coalesce((r ->> 'ok')::boolean, false) then raise exception 'Menu for % failed: %', s.name, r; end if;
  end loop;
end $$;

-- ---------------------------------------------------------------------------
-- rewards: 1 point for every $1; 10 points = $1 off (100 points = $10)
-- ---------------------------------------------------------------------------
insert into loyalty_programs (id, brand_id, name, earn_points_per_dollar, signup_bonus_points, referral_bonus_points, birthday_bonus_points,
  points_label, earn_basis, redeem_points_per_dollar, min_redeem_points, max_redeem_percent, expiry_policy, expiry_days, tiers_jsonb, bonus_rules_jsonb)
values ('40000000-0000-4000-8000-000000000003', 'b0000000-0000-4000-8000-000000000003', 'The Cut Rewards', 1, 50, 100, 50,
  'points', 'NET_SUBTOTAL', 10, 50, 50, 'INACTIVITY', 365,
  '[{"key":"MEMBER","name":"Member","threshold":0,"multiplier":1,"color":"#C9C9C6","perks":["1 point for every $1","Birthday treat"]},
    {"key":"GOLD","name":"Gold","threshold":500,"multiplier":1.25,"color":"#E8B007","perks":["1.25 points for every $1","Priority waitlist"]},
    {"key":"DIAMOND","name":"Diamond","threshold":1500,"multiplier":1.5,"color":"#F70206","perks":["1.5 points for every $1","10% off every order","Priority seating","Members-only nights"]}]'::jsonb,
  '[{"id":"wine-wed","name":"Wine Wednesday 2x","active":true,"multiplier":2,"conditions":{"days":[3]}}]'::jsonb)
on conflict (id) do nothing;

insert into loyalty_rewards (brand_id, program_id, name, reward_type, reward_item_id, amount_off_cents, percent_off, points_cost, required_tier, description, sort_order, image_url)
select 'b0000000-0000-4000-8000-000000000003', '40000000-0000-4000-8000-000000000003', x.name, x.kind,
  (select id from catalog_items where brand_id = 'b0000000-0000-4000-8000-000000000003' and pos_reference_code = app.pcd_uuid(x.item)::text),
  x.amt, x.pct, x.cost, x.tier, x.descr, x.sort, x.img
from (values
  ('Chocolate Lava Cake', 'FREE_ITEM', 'prime:item:Chocolate Lava Cake', null::int, null::int, 150, 'MEMBER', 'Our warm lava cake, on us. Add it to any Prime29 order.', 1, null::text),
  ('$10 off', 'DOLLARS_OFF', null, 1000, null, 100, 'MEMBER', 'Take $10 off any order.', 2, null),
  ('$25 off', 'DOLLARS_OFF', null, 2500, null, 250, 'MEMBER', 'Take $25 off any order.', 3, null),
  ('15% off dinner', 'PERCENT_OFF', null, null, 15, 300, 'GOLD', '15% off your whole order.', 4, null),
  ('Chef’s Table for Two', 'EXPERIENCE', null, null, null, 1500, 'DIAMOND', 'A five-course chef’s table for two at any PCD restaurant. Show the code to your server.', 5,
   'https://kuro-2.github.io/Restaurant-Operation-System-App/assets/assets/pcd/c4ab20546a6840001682b1051e70723a.jpg')
) as x(name, kind, item, amt, pct, cost, tier, descr, sort, img)
where not exists (select 1 from loyalty_rewards r where r.program_id = '40000000-0000-4000-8000-000000000003' and r.name = x.name);

-- ---------------------------------------------------------------------------
-- offers (generic: conditions, artwork, terms)
-- ---------------------------------------------------------------------------
insert into promotional_campaigns (id, brand_id, store_id, code, title, subtitle, description, kind, percent_off_bps, amount_off_cents, max_discount_cents,
  min_subtotal_cents, free_item_id, hq_approved, is_active, auto_apply, stackable, conditions_jsonb, image_url, terms, badge, cta_label, cta_route,
  buy_qty, get_qty, points_multiplier, bonus_points, max_redemptions_per_customer, sort_order, art_key, theme_variant)
values
  ('5c000000-0000-4000-8000-000000000001', 'b0000000-0000-4000-8000-000000000003', null, 'WELCOME15', 'Welcome to PCD', '15% off your first order',
   'Use WELCOME15 on your first order from any PCD restaurant.', 'PERCENT_OFF', 1500, null, 2500, 2000, null, true, true, false, false,
   '{"first_order_only":true}', 'https://kuro-2.github.io/Restaurant-Operation-System-App/assets/assets/pcd/a98002abc58296f0d56bc7322bb8130d.jpg',
   'First order only. $20 minimum, up to $25 off. One per guest.', 'New', 'Order now', '/order', 1, 1, null, null, 1, 1, 'plate', 'default'),
  ('5c000000-0000-4000-8000-000000000002', 'b0000000-0000-4000-8000-000000000003', null, null, 'Free delivery over $75', 'Dinner comes to you',
   'Orders of $75 or more deliver free.', 'FREE_DELIVERY', null, null, null, 7500, null, true, true, true, true,
   '{"modes":["DELIVERY"]}', null, 'Within our delivery area. Before tax and tip.', 'Delivery', 'Order now', '/order', 1, 1, null, null, 0, 2, 'plate', 'default'),
  ('5c000000-0000-4000-8000-000000000003', 'b0000000-0000-4000-8000-000000000003', null, null, 'Double points Tuesdays', 'Earn 2x on every order',
   'Every Tuesday, every order earns double points.', 'POINTS_MULTIPLIER', null, null, null, 0, null, true, true, true, true,
   '{"days":[2],"members_only":true}', null, 'Members only. Points post when your order is complete.', '2x', 'Order now', '/order', 1, 1, 2, null, 0, 3, 'plate', 'gold'),
  ('5c000000-0000-4000-8000-000000000004', 'b0000000-0000-4000-8000-000000000003', 'e0000000-0000-4000-8000-000000000005', null, 'Hand Roll Fridays',
   'Buy one, get one Spring Hand Roll', 'Every Friday at Nara: buy a Spring Hand Roll, the second is on us.', 'BOGO', 10000, null, null, 0, null, true, true, true, true,
   jsonb_build_object('days', jsonb_build_array(5), 'item_ids', jsonb_build_array((select id from catalog_items where pos_reference_code = app.pcd_uuid('nara:item:Spring Hand Roll')::text))),
   'https://kuro-2.github.io/Restaurant-Operation-System-App/assets/assets/pcd/96c649b16797baeac252fca84ff5a6f1.jpg', 'Fridays at Nara only.', 'BOGO', 'Order from Nara', '/order', 1, 1, null, null, 0, 4, 'bowl', 'default'),
  ('5c000000-0000-4000-8000-000000000005', 'b0000000-0000-4000-8000-000000000003', null, null, 'Diamond 10%', '10% off every order',
   'Diamond members save 10% on every order, automatically.', 'PERCENT_OFF', 1000, null, null, 0, null, true, true, true, false,
   '{"tiers":["DIAMOND"]}', null, 'Diamond level only. Not combined with codes.', 'Diamond', null, null, 1, 1, null, null, 0, 5, 'plate', 'gold'),
  ('5c000000-0000-4000-8000-000000000006', 'b0000000-0000-4000-8000-000000000003', 'e0000000-0000-4000-8000-000000000001', null, 'Happy hour starters',
   '20% off starters, 4–6 PM', 'Sunday to Thursday, 4 to 6 PM: 20% off raw bar and starters for pickup.', 'PERCENT_OFF', 2000, null, null, 0, null, true, true, true, true,
   jsonb_build_object('days', jsonb_build_array(0,1,2,3,4), 'start_time', '16:00', 'end_time', '18:00',
     'group_ids', jsonb_build_array((select id from menu_groups where external_id = app.pcd_uuid('prime:group:Raw Bar & Starters')::text))),
   null, 'Prime29, Sunday–Thursday 4–6 PM.', 'Happy hour', 'Order from Prime29', '/order', 1, 1, null, null, 0, 6, 'plate', 'default')
on conflict (id) do nothing;

-- ---------------------------------------------------------------------------
-- app settings: branding, holiday themes, content, concierge, features
-- ---------------------------------------------------------------------------
insert into brand_app_config (brand_id, section, data) values
('b0000000-0000-4000-8000-000000000003', 'branding', '{
  "app_name": "Prime Concepts Detroit", "short_name": "PCD", "kitchen_name": "PCD Kitchen",
  "tagline": "Every table in Detroit worth having.",
  "logo_url": "asset:d4cb1bf237420c2b255c51825cfddeff.png", "mark_url": "asset:f7468b0926216ac0301ce86218b557c5.png",
  "fonts": {"display": "Poppins", "body": "Poppins"},
  "title_dot": true, "radius": {"card": 22, "button": 999, "input": 14},
  "customer": {
    "default_mode": "dark", "allow_toggle": false,
    "dark": {"bg": "#171717", "nav": "#111111", "card": "#222222", "raised": "#2E2E2E", "border": "#3A3A3A", "ink": "#F3F3F2",
             "mute": "#C9C9C6", "dim": "#A3A3A0", "faint": "#6B6B68", "accent": "#F70206", "on_accent": "#FFFFFF", "success": "#17804A", "gold": "#E8B007"},
    "light": {"bg": "#F6F5F2", "nav": "#FFFFFF", "card": "#FFFFFF", "raised": "#EEECE8", "border": "#DAD7D1", "ink": "#151515",
              "mute": "#3E3E3C", "dim": "#62625F", "faint": "#9A9A96", "accent": "#D60005", "on_accent": "#FFFFFF", "success": "#17804A", "gold": "#B88700"}},
  "restaurant": {
    "default_mode": "dark", "allow_toggle": true,
    "dark": {"bg": "#171717", "nav": "#111111", "card": "#222222", "raised": "#2E2E2E", "border": "#3A3A3A", "ink": "#F3F3F2",
             "mute": "#C9C9C6", "dim": "#A3A3A0", "faint": "#6B6B68", "accent": "#F70206", "on_accent": "#FFFFFF", "success": "#17804A", "gold": "#E8B007"},
    "light": {"bg": "#F6F5F2", "nav": "#FFFFFF", "card": "#FFFFFF", "raised": "#EEECE8", "border": "#DAD7D1", "ink": "#151515",
              "mute": "#3E3E3C", "dim": "#62625F", "faint": "#9A9A96", "accent": "#D60005", "on_accent": "#FFFFFF", "success": "#17804A", "gold": "#B88700"}}
}'::jsonb),
('b0000000-0000-4000-8000-000000000003', 'holidays', '{
  "auto": true, "active": null, "apply_to": ["customer", "restaurant"],
  "themes": {
    "new_year":     {"name": "New Year", "enabled": true, "start": "12-30", "end": "01-02", "effect": "fireworks", "emoji": "🎆",
                     "colors": {"accent": "#D4AF37", "accent2": "#FFFFFF"}, "banner": {"title": "Ring it in.", "subtitle": "New Year’s Eve tables are going fast.", "cta_label": "Reserve", "cta_route": "/reserve"}},
    "lunar_new_year": {"name": "Lunar New Year", "enabled": false, "start": "02-17", "end": "02-24", "effect": "lanterns", "emoji": "🏮",
                     "colors": {"accent": "#E0181B", "accent2": "#F5C542"}, "banner": {"title": "Happy Lunar New Year.", "subtitle": "Celebrate at Nara this week.", "cta_label": "Reserve at Nara", "cta_route": "/reserve"}},
    "valentines":   {"name": "Valentine’s Day", "enabled": true, "start": "02-07", "end": "02-14", "effect": "hearts", "emoji": "❤️",
                     "colors": {"accent": "#E8336D", "accent2": "#FFC2D4"}, "banner": {"title": "Date night, handled.", "subtitle": "Book a Valentine’s table for two.", "cta_label": "Reserve", "cta_route": "/reserve"}},
    "st_patricks":  {"name": "St. Patrick’s Day", "enabled": true, "start": "03-14", "end": "03-17", "effect": "shamrocks", "emoji": "☘️",
                     "colors": {"accent": "#1F9D55", "accent2": "#F5C542"}, "banner": {"title": "Get lucky at Stoli’s.", "subtitle": "Pints, Reubens and live music.", "cta_label": "Order now", "cta_route": "/order"}},
    "easter":       {"name": "Easter", "enabled": false, "start": "04-02", "end": "04-05", "effect": "petals", "emoji": "🌷",
                     "colors": {"accent": "#B57EDC", "accent2": "#FFE48A"}, "banner": {"title": "Easter brunch.", "subtitle": "Gather the family at Aurora.", "cta_label": "Reserve", "cta_route": "/reserve"}},
    "mothers_day":  {"name": "Mother’s Day", "enabled": true, "start": "05-04", "end": "05-10", "effect": "petals", "emoji": "💐",
                     "colors": {"accent": "#E07A9B", "accent2": "#FFFFFF"}, "banner": {"title": "For Mom.", "subtitle": "Brunch and dinner tables this weekend.", "cta_label": "Reserve", "cta_route": "/reserve"}},
    "fathers_day":  {"name": "Father’s Day", "enabled": true, "start": "06-15", "end": "06-21", "effect": "none", "emoji": "🥩",
                     "colors": {"accent": "#2C6FB7", "accent2": "#FFFFFF"}, "banner": {"title": "Steak for Dad.", "subtitle": "Prime29 and Sexy Steak, Sunday.", "cta_label": "Reserve", "cta_route": "/reserve"}},
    "july_4th":     {"name": "Fourth of July", "enabled": true, "start": "07-01", "end": "07-04", "effect": "fireworks", "emoji": "🎇",
                     "colors": {"accent": "#C8102E", "accent2": "#2B4C9B"}, "banner": {"title": "Happy Fourth.", "subtitle": "Patio tables on the lake.", "cta_label": "Reserve", "cta_route": "/reserve"}},
    "halloween":    {"name": "Halloween", "enabled": true, "start": "10-24", "end": "10-31", "effect": "bats", "emoji": "🎃",
                     "colors": {"accent": "#FF7518", "accent2": "#6B2FA3"}, "banner": {"title": "Something wicked.", "subtitle": "Costume night at Nara, Friday.", "cta_label": "See events", "cta_route": "/reserve?view=events"}},
    "diwali":       {"name": "Diwali", "enabled": false, "start": "11-06", "end": "11-10", "effect": "diyas", "emoji": "🪔",
                     "colors": {"accent": "#F4A100", "accent2": "#C2185B"}, "banner": {"title": "Happy Diwali.", "subtitle": "Celebrate with family at PCD.", "cta_label": "Reserve", "cta_route": "/reserve"}},
    "thanksgiving": {"name": "Thanksgiving", "enabled": true, "start": "11-20", "end": "11-27", "effect": "leaves", "emoji": "🍂",
                     "colors": {"accent": "#C0662B", "accent2": "#E8B007"}, "banner": {"title": "Give thanks.", "subtitle": "Thanksgiving dinner, no dishes.", "cta_label": "Reserve", "cta_route": "/reserve"}},
    "hanukkah":     {"name": "Hanukkah", "enabled": false, "start": "12-04", "end": "12-12", "effect": "sparkles", "emoji": "🕎",
                     "colors": {"accent": "#2E6BD9", "accent2": "#E8EEF9"}, "banner": {"title": "Happy Hanukkah.", "subtitle": "Eight nights, one great table.", "cta_label": "Reserve", "cta_route": "/reserve"}},
    "christmas":    {"name": "Christmas", "enabled": true, "start": "12-01", "end": "12-26", "effect": "snow", "emoji": "🎄",
                     "colors": {"accent": "#C8102E", "accent2": "#1E7B4A"}, "banner": {"title": "The holidays are here.", "subtitle": "Holiday parties, gift cards and Christmas Eve tables.", "cta_label": "Plan a party", "cta_route": "/events"}},
    "game_day":     {"name": "Game Day", "enabled": false, "start": "09-07", "end": "09-07", "effect": "confetti", "emoji": "🏈",
                     "colors": {"accent": "#0076B6", "accent2": "#B0B7BC"}, "banner": {"title": "Game day downtown.", "subtitle": "Dinner at Sexy Steak before kickoff.", "cta_label": "Reserve", "cta_route": "/reserve"}}
  }
}'::jsonb),
('b0000000-0000-4000-8000-000000000003', 'features', '{
  "ordering": true, "delivery": true, "pickup": true, "reservations": true, "concierge": true, "wallet": true, "rewards": true, "pay_with_points": true,
  "events": true, "the_edit": true, "socials": true, "gift_cards": true, "guest_checkout": true, "holiday_effects": true, "offers": true, "tips": true,
  "tip_presets": [15, 18, 20, 25], "default_tip": 18, "home_video": true
}'::jsonb)
on conflict (brand_id, section) do nothing;
