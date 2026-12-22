-- =============================================================================
-- SEED: pilot brand "Pip's" (from design_system/) + "Burger Bros" (isolation test brand)
-- Idempotent: fixed UUIDs + ON CONFLICT DO NOTHING. Safe to re-run.
--
-- TEST LOGINS (for a fresh database you seed yourself). The live pilot project's demo passwords were
-- changed after this repo went public: see TESTERS.local.md on the project PC (git-ignored).
--   password for every seeded account:  PipsDemo!2026
--   Operator app:  hq@pips.test (Brand HQ admin) · manager@pips.test (Store manager, Main St)
--                  lead@pips.test (Shift lead) · kitchen@pips.test (Kitchen) · runner@pips.test (Curbside runner)
--                  owner@burgerbros.test (HQ of the second brand — used for isolation tests)
--   Customer app:  alex@pips.test (Gold member with points; sees the secret menu)
-- =============================================================================

-- ---------- auth users (email/password, pre-confirmed) ------------------------
do $$
declare u record;
begin
  for u in select * from (values
    ('a0000000-0000-4000-8000-000000000001'::uuid, 'hq@pips.test', 'Jordan', 'Smith'),
    ('a0000000-0000-4000-8000-000000000002'::uuid, 'manager@pips.test', 'Sam', 'Carter'),
    ('a0000000-0000-4000-8000-000000000003'::uuid, 'lead@pips.test', 'Riley', 'Brooks'),
    ('a0000000-0000-4000-8000-000000000004'::uuid, 'kitchen@pips.test', 'Casey', 'Nguyen'),
    ('a0000000-0000-4000-8000-000000000005'::uuid, 'runner@pips.test', 'Taylor', 'Reed'),
    ('a0000000-0000-4000-8000-000000000006'::uuid, 'owner@burgerbros.test', 'Morgan', 'Bros'),
    ('a0000000-0000-4000-8000-000000000010'::uuid, 'alex@pips.test', 'Alex', 'Morgan')
  ) as t(id, email, first_name, last_name) loop
    insert into auth.users (instance_id, id, aud, role, email, encrypted_password, email_confirmed_at,
      raw_app_meta_data, raw_user_meta_data, created_at, updated_at,
      confirmation_token, recovery_token, email_change_token_new, email_change, email_change_token_current, phone_change, phone_change_token, reauthentication_token)
    values ('00000000-0000-0000-0000-000000000000', u.id, 'authenticated', 'authenticated', u.email,
      extensions.crypt('PipsDemo!2026', extensions.gen_salt('bf')), now(),
      '{"provider":"email","providers":["email"]}'::jsonb,
      jsonb_build_object('first_name', u.first_name, 'last_name', u.last_name),
      now(), now(), '', '', '', '', '', '', '', '')
    on conflict (id) do nothing;
    insert into auth.identities (id, user_id, provider_id, identity_data, provider, last_sign_in_at, created_at, updated_at)
    values (u.id, u.id, u.id::text, jsonb_build_object('sub', u.id::text, 'email', u.email, 'email_verified', true),
      'email', now(), now(), now())
    on conflict do nothing;
  end loop;
end $$;

-- ---------- brands ------------------------------------------------------------
insert into brands (id, slug, name, legal_name, support_email, status) values
  ('b0000000-0000-4000-8000-000000000001', 'pips', 'Pip''s', 'Pip''s Quick Service LLC', 'help@pips.test', 'DEMO'),
  ('b0000000-0000-4000-8000-000000000002', 'burger-bros', 'Burger Bros', 'Burger Bros Inc', 'help@burgerbros.test', 'DEMO')
on conflict do nothing;

-- ---------- stores, hours, zones ------------------------------------------------
insert into stores (id, brand_id, name, address_line, city, state_code, postal_code, phone, timezone, location,
  toast_restaurant_guid, tax_rate_bps, base_prep_minutes, fulfillment_modes, is_training_mode) values
  ('c0000000-0000-4000-8000-000000000001', 'b0000000-0000-4000-8000-000000000001', 'Main St', '120 Main St', 'New York', 'NY', '10001',
   '(555) 010-1200', 'America/New_York', 'SRID=4326;POINT(-73.9967 40.7484)', 'd0000000-0000-4000-8000-000000000001', 825, 12,
   array['PICKUP', 'CURBSIDE', 'DRIVE_THRU'], false),
  ('c0000000-0000-4000-8000-000000000002', 'b0000000-0000-4000-8000-000000000001', 'Oak Ave', '45 Oak Ave', 'Brooklyn', 'NY', '11201',
   '(555) 010-4500', 'America/New_York', 'SRID=4326;POINT(-73.9903 40.6928)', 'd0000000-0000-4000-8000-000000000002', 825, 10,
   array['PICKUP', 'CURBSIDE'], false),
  ('c0000000-0000-4000-8000-000000000003', 'b0000000-0000-4000-8000-000000000001', 'Training Kitchen', '1 Sandbox Way', 'New York', 'NY', '10001',
   null, 'America/New_York', 'SRID=4326;POINT(-73.99 40.75)', null, 825, 12, array['PICKUP', 'CURBSIDE', 'DRIVE_THRU'], true),
  ('c0000000-0000-4000-8000-000000000010', 'b0000000-0000-4000-8000-000000000002', 'Downtown', '9 Market St', 'Austin', 'TX', '78701',
   '(555) 020-0900', 'America/Chicago', 'SRID=4326;POINT(-97.7431 30.2672)', null, 825, 10, array['PICKUP'], false)
on conflict do nothing;

-- Demo stores are open all day so testing works from any time zone.
insert into store_hours (brand_id, store_id, day_of_week, opens_at, closes_at)
select s.brand_id, s.id, d, '00:00', '23:59' from stores s cross join generate_series(0, 6) d
on conflict do nothing;

insert into delivery_zones (id, brand_id, store_id, name, area, delivery_fee_cents) values
  ('c1000000-0000-4000-8000-000000000001', 'b0000000-0000-4000-8000-000000000001', 'c0000000-0000-4000-8000-000000000001', 'Midtown 2 mi',
   'SRID=4326;POLYGON((-74.03 40.72, -73.96 40.72, -73.96 40.78, -74.03 40.78, -74.03 40.72))', 399)
on conflict do nothing;

insert into store_capacity_throttling_rules (brand_id, store_id, max_orders_per_slot, max_complexity_points_per_slot) values
  ('b0000000-0000-4000-8000-000000000001', 'c0000000-0000-4000-8000-000000000001', 8, 40),
  ('b0000000-0000-4000-8000-000000000001', 'c0000000-0000-4000-8000-000000000002', 6, 30),
  ('b0000000-0000-4000-8000-000000000001', 'c0000000-0000-4000-8000-000000000003', 8, 40)
on conflict do nothing;

insert into pos_integrations (brand_id, store_id, provider, environment, connection_status, autofire_heartbeat_at, last_menu_sync_at) values
  ('b0000000-0000-4000-8000-000000000001', 'c0000000-0000-4000-8000-000000000001', 'TOAST', 'SIMULATED', 'CONNECTED', now(), now()),
  ('b0000000-0000-4000-8000-000000000001', 'c0000000-0000-4000-8000-000000000002', 'TOAST', 'SIMULATED', 'CONNECTED', now(), now()),
  ('b0000000-0000-4000-8000-000000000001', 'c0000000-0000-4000-8000-000000000003', 'TOAST', 'SIMULATED', 'CONNECTED', now(), now())
on conflict do nothing;

-- ---------- operators -----------------------------------------------------------
insert into operator_users (id, brand_id, auth_user_id, store_id, display_name, email, role) values
  ('e0000000-0000-4000-8000-000000000001', 'b0000000-0000-4000-8000-000000000001', 'a0000000-0000-4000-8000-000000000001', null, 'Jordan Smith', 'hq@pips.test', 'BRAND_HQ_ADMIN'),
  ('e0000000-0000-4000-8000-000000000002', 'b0000000-0000-4000-8000-000000000001', 'a0000000-0000-4000-8000-000000000002', 'c0000000-0000-4000-8000-000000000001', 'Sam Carter', 'manager@pips.test', 'STORE_MANAGER'),
  ('e0000000-0000-4000-8000-000000000003', 'b0000000-0000-4000-8000-000000000001', 'a0000000-0000-4000-8000-000000000003', 'c0000000-0000-4000-8000-000000000001', 'Riley Brooks', 'lead@pips.test', 'SHIFT_LEAD'),
  ('e0000000-0000-4000-8000-000000000004', 'b0000000-0000-4000-8000-000000000001', 'a0000000-0000-4000-8000-000000000004', 'c0000000-0000-4000-8000-000000000001', 'Casey Nguyen', 'kitchen@pips.test', 'KITCHEN_STAFF'),
  ('e0000000-0000-4000-8000-000000000005', 'b0000000-0000-4000-8000-000000000001', 'a0000000-0000-4000-8000-000000000005', 'c0000000-0000-4000-8000-000000000001', 'Taylor Reed', 'runner@pips.test', 'CURBSIDE_RUNNER'),
  ('e0000000-0000-4000-8000-000000000006', 'b0000000-0000-4000-8000-000000000002', 'a0000000-0000-4000-8000-000000000006', null, 'Morgan Bros', 'owner@burgerbros.test', 'BRAND_HQ_ADMIN')
on conflict do nothing;

insert into feature_flags (brand_id, flag_key, is_enabled, review_notes_disclosure) values
  ('b0000000-0000-4000-8000-000000000001', 'secret_menu', true, 'Gold/VIP loyalty members see an extra "Secret Melt" item. Demo account alex@pips.test is Gold.'),
  ('b0000000-0000-4000-8000-000000000001', 'group_ordering', true, 'Group order: host shares a code; up to 40 people add items; host pays.'),
  ('b0000000-0000-4000-8000-000000000001', 'gift_cards', true, 'Digital gift cards with PIN can be applied at checkout.'),
  ('b0000000-0000-4000-8000-000000000001', 'wallet_passes', true, 'Rewards card can be saved to Apple/Google Wallet once certificates are configured.')
on conflict do nothing;

-- ---------- catalog (Toast Menus V3 mirror) ---------------------------------------
insert into menus (id, brand_id, name) values
  ('f0000000-0000-4000-8000-000000000001', 'b0000000-0000-4000-8000-000000000001', 'All day'),
  ('f0000000-0000-4000-8000-000000000002', 'b0000000-0000-4000-8000-000000000002', 'All day')
on conflict do nothing;

insert into menu_groups (id, brand_id, menu_id, name, sort_order) values
  ('f1000000-0000-4000-8000-000000000001', 'b0000000-0000-4000-8000-000000000001', 'f0000000-0000-4000-8000-000000000001', 'Burgers', 1),
  ('f1000000-0000-4000-8000-000000000002', 'b0000000-0000-4000-8000-000000000001', 'f0000000-0000-4000-8000-000000000001', 'Chicken', 2),
  ('f1000000-0000-4000-8000-000000000003', 'b0000000-0000-4000-8000-000000000001', 'f0000000-0000-4000-8000-000000000001', 'Sides', 3),
  ('f1000000-0000-4000-8000-000000000004', 'b0000000-0000-4000-8000-000000000001', 'f0000000-0000-4000-8000-000000000001', 'Drinks', 4),
  ('f1000000-0000-4000-8000-000000000005', 'b0000000-0000-4000-8000-000000000001', 'f0000000-0000-4000-8000-000000000001', 'Deals', 0),
  ('f1000000-0000-4000-8000-000000000010', 'b0000000-0000-4000-8000-000000000002', 'f0000000-0000-4000-8000-000000000002', 'Burgers', 1)
on conflict do nothing;

insert into catalog_items (id, brand_id, menu_group_id, name, description, base_price_cents, calories, art_key, dietary_tags,
  spice_level, allergens, promo_tag, prep_complexity_points, is_combo, pos_reference_code, sort_order, multi_location_id) values
  ('10000000-0000-4000-8000-000000000001', 'b0000000-0000-4000-8000-000000000001', 'f1000000-0000-4000-8000-000000000001', 'Smash Burger',
   'Two smashed beef patties, American cheese, pickles, Pip sauce.', 649, 540, 'burger', '{}', 0, '{Dairy,Gluten,Egg,Sesame}', 'Fan favorite', 3, false, 'BRG-01', 1, 'ML-BRG-01'),
  ('10000000-0000-4000-8000-000000000002', 'b0000000-0000-4000-8000-000000000001', 'f1000000-0000-4000-8000-000000000002', 'Crispy Chicken',
   'Buttermilk fried chicken, slaw, pickles on a potato bun.', 599, 490, 'chicken', '{ch}', 1, '{Gluten,Egg,Soy}', 'Best seller', 3, false, 'CHK-02', 2, 'ML-CHK-02'),
  ('10000000-0000-4000-8000-000000000003', 'b0000000-0000-4000-8000-000000000001', 'f1000000-0000-4000-8000-000000000003', 'Seasoned Fries',
   'Skin-on fries with Pip''s seasoning.', 299, 320, 'fries', '{vg}', 0, '{}', null, 1, false, 'SDE-01', 3, 'ML-SDE-01'),
  ('10000000-0000-4000-8000-000000000004', 'b0000000-0000-4000-8000-000000000001', 'f1000000-0000-4000-8000-000000000004', 'Vanilla Shake',
   'Hand-spun vanilla shake with whipped cream.', 399, 580, 'shake', '{v}', 0, '{Dairy}', null, 1, false, 'DRK-04', 4, 'ML-DRK-04'),
  ('10000000-0000-4000-8000-000000000005', 'b0000000-0000-4000-8000-000000000001', 'f1000000-0000-4000-8000-000000000001', 'Plant Burger',
   'Plant-based patty, lettuce, tomato, vegan mayo.', 699, 480, 'burger', '{vg}', 0, '{Gluten,Soy,Sesame}', 'New', 3, false, 'BRG-05', 5, 'ML-BRG-05'),
  ('10000000-0000-4000-8000-000000000006', 'b0000000-0000-4000-8000-000000000001', 'f1000000-0000-4000-8000-000000000002', 'Nashville Hot Chicken',
   'Cayenne-glazed fried chicken, pickles, comeback sauce.', 749, 620, 'chicken', '{ch}', 3, '{Gluten,Egg,Soy,Dairy}', 'Spicy', 3, false, 'CHK-06', 6, 'ML-CHK-06'),
  ('10000000-0000-4000-8000-000000000007', 'b0000000-0000-4000-8000-000000000001', 'f1000000-0000-4000-8000-000000000003', 'Garden Salad',
   'Greens, cucumber, cherry tomato, toasted almonds, lemon vinaigrette.', 549, 260, 'salad', '{vg}', 0, '{Tree nuts}', null, 1, false, null, 7, 'ML-SDE-07'),
  ('10000000-0000-4000-8000-000000000008', 'b0000000-0000-4000-8000-000000000001', 'f1000000-0000-4000-8000-000000000002', 'Grilled Chicken Bowl',
   'Grilled chicken, rice, black beans, pico, chipotle crema.', 699, 610, 'bowl', '{ch}', 1, '{Soy,Dairy}', null, 2, false, 'BWL-08', 8, 'ML-BWL-08'),
  ('10000000-0000-4000-8000-000000000009', 'b0000000-0000-4000-8000-000000000001', 'f1000000-0000-4000-8000-000000000001', 'Pip''s Secret Melt',
   'Members-only: double smash, grilled onions, pepper jack on Texas toast.', 899, 760, 'burger', '{}', 1, '{Dairy,Gluten,Egg}', 'Gold members', 3, false, 'BRG-09', 9, 'ML-BRG-09'),
  ('10000000-0000-4000-8000-000000000011', 'b0000000-0000-4000-8000-000000000001', 'f1000000-0000-4000-8000-000000000005', 'Smash Combo',
   'Smash Burger, Seasoned Fries and a Vanilla Shake. Save $3.48.', 999, 1440, 'burger', '{}', 0, '{Dairy,Gluten,Egg,Sesame}', 'Deal', 5, true, 'CMB-11', 11, 'ML-CMB-11'),
  ('10000000-0000-4000-8000-000000000012', 'b0000000-0000-4000-8000-000000000001', 'f1000000-0000-4000-8000-000000000005', 'Chicken Meal',
   'Crispy Chicken, Seasoned Fries and a Vanilla Shake. Save $3.48.', 949, 1390, 'chicken', '{ch}', 1, '{Dairy,Gluten,Egg,Soy}', 'Deal', 5, true, 'CMB-12', 12, 'ML-CMB-12'),
  ('10000000-0000-4000-8000-000000000013', 'b0000000-0000-4000-8000-000000000001', 'f1000000-0000-4000-8000-000000000005', 'Shake Duo',
   'Two Vanilla Shakes. Save $1.98.', 600, 1160, 'shake', '{v}', 0, '{Dairy}', 'Deal', 2, true, 'CMB-13', 13, 'ML-CMB-13'),
  ('10000000-0000-4000-8000-000000000014', 'b0000000-0000-4000-8000-000000000001', 'f1000000-0000-4000-8000-000000000005', 'Family Box',
   '4 Smash Burgers and 4 Seasoned Fries. Save $7.93.', 2999, 3440, 'fries', '{}', 0, '{Dairy,Gluten,Egg,Sesame}', 'Deal', 10, true, 'CMB-14', 14, 'ML-CMB-14'),
  -- second brand (isolation)
  ('10000000-0000-4000-8000-000000000101', 'b0000000-0000-4000-8000-000000000002', 'f1000000-0000-4000-8000-000000000010', 'Bros Burger',
   'Quarter-pound burger.', 799, 650, 'burger', '{}', 0, '{Gluten,Dairy}', null, 3, false, 'BB-01', 1, null)
on conflict do nothing;

-- modifier groups (3-level nesting: Patty → Double patty cheese → Melt)
insert into modifier_groups (id, brand_id, name, min_selections, max_selections, pricing_strategy, sequence_prices_cents, allows_premodifiers, sort_order) values
  ('20000000-0000-4000-8000-000000000001', 'b0000000-0000-4000-8000-000000000001', 'Patty', 1, 1, 'BASE_PRICE', '{}', false, 1),
  ('20000000-0000-4000-8000-000000000002', 'b0000000-0000-4000-8000-000000000001', 'Double patty cheese', 0, 1, 'BASE_PRICE', '{}', false, 2),
  ('20000000-0000-4000-8000-000000000003', 'b0000000-0000-4000-8000-000000000001', 'Melt', 0, 1, 'BASE_PRICE', '{}', false, 3),
  ('20000000-0000-4000-8000-000000000004', 'b0000000-0000-4000-8000-000000000001', 'Burger extras', 0, 3, 'BASE_PRICE', '{}', true, 4),
  ('20000000-0000-4000-8000-000000000005', 'b0000000-0000-4000-8000-000000000001', 'Chicken options', 0, 3, 'BASE_PRICE', '{}', true, 5),
  ('20000000-0000-4000-8000-000000000006', 'b0000000-0000-4000-8000-000000000001', 'Size', 1, 1, 'SIZE_PRICE', '{}', false, 6),
  ('20000000-0000-4000-8000-000000000007', 'b0000000-0000-4000-8000-000000000001', 'Fries extras', 0, 2, 'BASE_PRICE', '{}', false, 7),
  ('20000000-0000-4000-8000-000000000008', 'b0000000-0000-4000-8000-000000000001', 'Dipping sauces (first one free)', 0, 3, 'SEQUENCE_PRICE', '{0,50,75}', false, 8),
  ('20000000-0000-4000-8000-000000000009', 'b0000000-0000-4000-8000-000000000001', 'Shake extras', 0, 1, 'BASE_PRICE', '{}', false, 9),
  ('20000000-0000-4000-8000-000000000010', 'b0000000-0000-4000-8000-000000000001', 'Heat', 0, 1, 'BASE_PRICE', '{}', false, 10),
  ('20000000-0000-4000-8000-000000000011', 'b0000000-0000-4000-8000-000000000001', 'Salad dressing', 1, 1, 'BASE_PRICE', '{}', true, 11)
on conflict do nothing;

insert into modifier_options (id, brand_id, modifier_group_id, name, price_cents, size_prices_jsonb, nested_modifier_group_id, is_default, sort_order) values
  ('21000000-0000-4000-8000-000000000001', 'b0000000-0000-4000-8000-000000000001', '20000000-0000-4000-8000-000000000001', 'Single', 0, '{}', null, false, 1),
  ('21000000-0000-4000-8000-000000000002', 'b0000000-0000-4000-8000-000000000001', '20000000-0000-4000-8000-000000000001', 'Double', 250, '{}', '20000000-0000-4000-8000-000000000002', true, 2),
  ('21000000-0000-4000-8000-000000000003', 'b0000000-0000-4000-8000-000000000001', '20000000-0000-4000-8000-000000000002', 'American', 0, '{}', '20000000-0000-4000-8000-000000000003', true, 1),
  ('21000000-0000-4000-8000-000000000004', 'b0000000-0000-4000-8000-000000000001', '20000000-0000-4000-8000-000000000002', 'Pepper jack', 50, '{}', '20000000-0000-4000-8000-000000000003', false, 2),
  ('21000000-0000-4000-8000-000000000005', 'b0000000-0000-4000-8000-000000000001', '20000000-0000-4000-8000-000000000003', 'Extra melty', 0, '{}', null, false, 1),
  ('21000000-0000-4000-8000-000000000006', 'b0000000-0000-4000-8000-000000000001', '20000000-0000-4000-8000-000000000003', 'Crispy edges', 0, '{}', null, false, 2),
  ('21000000-0000-4000-8000-000000000007', 'b0000000-0000-4000-8000-000000000001', '20000000-0000-4000-8000-000000000004', 'Extra cheese', 99, '{}', null, false, 1),
  ('21000000-0000-4000-8000-000000000008', 'b0000000-0000-4000-8000-000000000001', '20000000-0000-4000-8000-000000000004', 'Add bacon', 149, '{}', null, false, 2),
  ('21000000-0000-4000-8000-000000000009', 'b0000000-0000-4000-8000-000000000001', '20000000-0000-4000-8000-000000000004', 'Onions', 0, '{}', null, false, 3),
  ('21000000-0000-4000-8000-000000000010', 'b0000000-0000-4000-8000-000000000001', '20000000-0000-4000-8000-000000000005', 'Make it spicy', 0, '{}', null, false, 1),
  ('21000000-0000-4000-8000-000000000011', 'b0000000-0000-4000-8000-000000000001', '20000000-0000-4000-8000-000000000005', 'Pickles', 0, '{}', null, false, 2),
  ('21000000-0000-4000-8000-000000000012', 'b0000000-0000-4000-8000-000000000001', '20000000-0000-4000-8000-000000000005', 'Add cheese', 99, '{}', null, false, 3),
  ('21000000-0000-4000-8000-000000000013', 'b0000000-0000-4000-8000-000000000001', '20000000-0000-4000-8000-000000000006', 'Regular', 0, '{"Regular":0,"Large":100}', null, true, 1),
  ('21000000-0000-4000-8000-000000000014', 'b0000000-0000-4000-8000-000000000001', '20000000-0000-4000-8000-000000000006', 'Large', 100, '{"Regular":0,"Large":100}', null, false, 2),
  ('21000000-0000-4000-8000-000000000015', 'b0000000-0000-4000-8000-000000000001', '20000000-0000-4000-8000-000000000007', 'Cheese sauce', 89, '{}', null, false, 1),
  ('21000000-0000-4000-8000-000000000016', 'b0000000-0000-4000-8000-000000000001', '20000000-0000-4000-8000-000000000007', 'No salt', 0, '{}', null, false, 2),
  ('21000000-0000-4000-8000-000000000017', 'b0000000-0000-4000-8000-000000000001', '20000000-0000-4000-8000-000000000008', 'Ranch', 50, '{}', null, false, 1),
  ('21000000-0000-4000-8000-000000000018', 'b0000000-0000-4000-8000-000000000001', '20000000-0000-4000-8000-000000000008', 'BBQ', 50, '{}', null, false, 2),
  ('21000000-0000-4000-8000-000000000019', 'b0000000-0000-4000-8000-000000000001', '20000000-0000-4000-8000-000000000008', 'Honey mustard', 50, '{}', null, false, 3),
  ('21000000-0000-4000-8000-000000000020', 'b0000000-0000-4000-8000-000000000001', '20000000-0000-4000-8000-000000000008', 'Pip sauce', 50, '{}', null, false, 4),
  ('21000000-0000-4000-8000-000000000021', 'b0000000-0000-4000-8000-000000000001', '20000000-0000-4000-8000-000000000009', 'No whipped cream', 0, '{}', null, false, 1),
  ('21000000-0000-4000-8000-000000000022', 'b0000000-0000-4000-8000-000000000001', '20000000-0000-4000-8000-000000000010', 'Less spicy', 0, '{}', null, false, 1),
  ('21000000-0000-4000-8000-000000000023', 'b0000000-0000-4000-8000-000000000001', '20000000-0000-4000-8000-000000000010', 'Extra hot', 0, '{}', null, false, 2),
  ('21000000-0000-4000-8000-000000000024', 'b0000000-0000-4000-8000-000000000001', '20000000-0000-4000-8000-000000000011', 'Lemon vinaigrette', 0, '{}', null, true, 1),
  ('21000000-0000-4000-8000-000000000025', 'b0000000-0000-4000-8000-000000000001', '20000000-0000-4000-8000-000000000011', 'Ranch', 0, '{}', null, false, 2)
on conflict do nothing;

insert into catalog_item_modifier_groups (brand_id, catalog_item_id, modifier_group_id, sort_order)
select 'b0000000-0000-4000-8000-000000000001'::uuid, i::uuid, g::uuid, o from (values
  ('10000000-0000-4000-8000-000000000001', '20000000-0000-4000-8000-000000000001', 1),
  ('10000000-0000-4000-8000-000000000001', '20000000-0000-4000-8000-000000000004', 2),
  ('10000000-0000-4000-8000-000000000005', '20000000-0000-4000-8000-000000000004', 1),
  ('10000000-0000-4000-8000-000000000009', '20000000-0000-4000-8000-000000000004', 1),
  ('10000000-0000-4000-8000-000000000002', '20000000-0000-4000-8000-000000000005', 1),
  ('10000000-0000-4000-8000-000000000002', '20000000-0000-4000-8000-000000000008', 2),
  ('10000000-0000-4000-8000-000000000006', '20000000-0000-4000-8000-000000000010', 1),
  ('10000000-0000-4000-8000-000000000006', '20000000-0000-4000-8000-000000000005', 2),
  ('10000000-0000-4000-8000-000000000006', '20000000-0000-4000-8000-000000000008', 3),
  ('10000000-0000-4000-8000-000000000003', '20000000-0000-4000-8000-000000000006', 1),
  ('10000000-0000-4000-8000-000000000003', '20000000-0000-4000-8000-000000000007', 2),
  ('10000000-0000-4000-8000-000000000003', '20000000-0000-4000-8000-000000000008', 3),
  ('10000000-0000-4000-8000-000000000004', '20000000-0000-4000-8000-000000000006', 1),
  ('10000000-0000-4000-8000-000000000004', '20000000-0000-4000-8000-000000000009', 2),
  ('10000000-0000-4000-8000-000000000007', '20000000-0000-4000-8000-000000000011', 1),
  ('10000000-0000-4000-8000-000000000008', '20000000-0000-4000-8000-000000000010', 1)
) v(i, g, o)
on conflict do nothing;

insert into catalog_premodifiers (brand_id, name, price_multiplier_bps, fixed_price_cents, sort_order) values
  ('b0000000-0000-4000-8000-000000000001', 'NO', 10000, 0, 1),
  ('b0000000-0000-4000-8000-000000000001', 'LIGHT', 10000, null, 2),
  ('b0000000-0000-4000-8000-000000000001', 'EXTRA', 20000, null, 3),
  ('b0000000-0000-4000-8000-000000000001', 'ON THE SIDE', 10000, null, 4)
on conflict do nothing;

-- store overlays: limited stock, secret menu
insert into catalog_item_overlays (brand_id, store_id, catalog_item_id, stock_status, quantity, is_secret_menu) values
  ('b0000000-0000-4000-8000-000000000001', 'c0000000-0000-4000-8000-000000000001', '10000000-0000-4000-8000-000000000006', 'QUANTITY', 12, false),
  ('b0000000-0000-4000-8000-000000000001', 'c0000000-0000-4000-8000-000000000001', '10000000-0000-4000-8000-000000000009', 'IN_STOCK', null, true),
  ('b0000000-0000-4000-8000-000000000001', 'c0000000-0000-4000-8000-000000000002', '10000000-0000-4000-8000-000000000009', 'IN_STOCK', null, true),
  ('b0000000-0000-4000-8000-000000000001', 'c0000000-0000-4000-8000-000000000003', '10000000-0000-4000-8000-000000000009', 'IN_STOCK', null, true)
on conflict do nothing;

-- ---------- offers, promos, upsells ----------------------------------------------
insert into promotional_campaigns (id, brand_id, code, title, subtitle, kind, percent_off_bps, amount_off_cents, max_discount_cents,
  min_subtotal_cents, free_item_id, bundle_item_id, art_key, theme_variant, hq_approved, approved_by_operator_id, sort_order, max_redemptions_per_customer, store_id) values
  ('30000000-0000-4000-8000-000000000001', 'b0000000-0000-4000-8000-000000000001', null, 'Smash Combo', 'Burger, fries, shake. Save $3.48.', 'BUNDLE_OFFER', null, null, null, 0, null, '10000000-0000-4000-8000-000000000011', 'burger', 'default', true, 'e0000000-0000-4000-8000-000000000001', 1, 0, null),
  ('30000000-0000-4000-8000-000000000002', 'b0000000-0000-4000-8000-000000000001', null, 'Chicken Meal', 'Sandwich, fries, shake. Save $3.48.', 'BUNDLE_OFFER', null, null, null, 0, null, '10000000-0000-4000-8000-000000000012', 'chicken', 'alt', true, 'e0000000-0000-4000-8000-000000000001', 2, 0, null),
  ('30000000-0000-4000-8000-000000000003', 'b0000000-0000-4000-8000-000000000001', null, 'Shake Duo', 'Two vanilla shakes. Save $1.98.', 'BUNDLE_OFFER', null, null, null, 0, null, '10000000-0000-4000-8000-000000000013', 'shake', 'soft', true, 'e0000000-0000-4000-8000-000000000001', 3, 0, null),
  ('30000000-0000-4000-8000-000000000004', 'b0000000-0000-4000-8000-000000000001', null, 'Family Box', '4 burgers and 4 fries. Save $7.93.', 'BUNDLE_OFFER', null, null, null, 0, null, '10000000-0000-4000-8000-000000000014', 'fries', 'gold', true, 'e0000000-0000-4000-8000-000000000001', 4, 0, null),
  ('30000000-0000-4000-8000-000000000005', 'b0000000-0000-4000-8000-000000000001', null, 'Free fries on $15+', 'Spend $15 and fries are on us.', 'THRESHOLD_FREE_ITEM', null, null, null, 1500, '10000000-0000-4000-8000-000000000003', null, 'fries', 'gold', true, 'e0000000-0000-4000-8000-000000000001', 5, 0, null),
  ('30000000-0000-4000-8000-000000000006', 'b0000000-0000-4000-8000-000000000001', 'PIP10', 'PIP10: 10% off', '10% off, up to $5.', 'PERCENT_OFF', 1000, null, 500, 0, null, null, 'burger', 'default', true, 'e0000000-0000-4000-8000-000000000001', 6, 0, null),
  ('30000000-0000-4000-8000-000000000007', 'b0000000-0000-4000-8000-000000000001', 'WELCOME5', '$5 off your first order', 'On orders of $15 or more.', 'AMOUNT_OFF', null, 500, null, 1500, null, null, 'burger', 'default', true, 'e0000000-0000-4000-8000-000000000001', 7, 1, null),
  ('30000000-0000-4000-8000-000000000008', 'b0000000-0000-4000-8000-000000000001', 'LUNCH2', 'Main St lunch: $2 off', 'Local promo awaiting HQ approval.', 'AMOUNT_OFF', null, 200, null, 1000, null, null, 'burger', 'default', false, null, 8, 0, 'c0000000-0000-4000-8000-000000000001')
on conflict do nothing;

insert into item_upsell_rules (brand_id, rule_type, trigger_item_id, suggest_item_id, threshold_cents, message) values
  ('b0000000-0000-4000-8000-000000000001', 'GAP_THRESHOLD', null, '10000000-0000-4000-8000-000000000004', 1500, 'Add a Vanilla Shake for $3.99 to unlock free fries!'),
  ('b0000000-0000-4000-8000-000000000001', 'PAIRING', '10000000-0000-4000-8000-000000000001', '10000000-0000-4000-8000-000000000003', null, 'Fries with that? Seasoned Fries for $2.99.'),
  ('b0000000-0000-4000-8000-000000000001', 'PAIRING', '10000000-0000-4000-8000-000000000006', '10000000-0000-4000-8000-000000000004', null, 'Cool it down with a Vanilla Shake?')
on conflict do nothing;

-- ---------- loyalty -------------------------------------------------------------------
insert into loyalty_programs (id, brand_id, name, earn_points_per_dollar, signup_bonus_points, referral_bonus_points, expiry_policy,
  rules_ast_jsonb) values
  ('40000000-0000-4000-8000-000000000001', 'b0000000-0000-4000-8000-000000000001', 'Pip Points', 10, 100, 500, 'NEVER',
   '{"earn":{"op":"multiply","args":[{"var":"net_subtotal_dollars"},{"var":"earn_points_per_dollar"}]},"tiers":{"GOLD":1500,"VIP":5000}}'),
  ('40000000-0000-4000-8000-000000000002', 'b0000000-0000-4000-8000-000000000002', 'Bros Bucks', 10, 50, 200, 'NEVER', '{}')
on conflict do nothing;

insert into loyalty_rewards (brand_id, program_id, name, reward_item_id, points_cost, sort_order) values
  ('b0000000-0000-4000-8000-000000000001', '40000000-0000-4000-8000-000000000001', 'Free Seasoned Fries', '10000000-0000-4000-8000-000000000003', 300, 1),
  ('b0000000-0000-4000-8000-000000000001', '40000000-0000-4000-8000-000000000001', 'Free Vanilla Shake', '10000000-0000-4000-8000-000000000004', 450, 2),
  ('b0000000-0000-4000-8000-000000000001', '40000000-0000-4000-8000-000000000001', 'Free Smash Burger', '10000000-0000-4000-8000-000000000001', 700, 3)
on conflict do nothing;

-- ---------- theme (DTCG 2025.10 from design_system/tokens.json) ------------------------
insert into brand_themes (id, brand_id, version, status, display_name, published_at, contrast_audit_jsonb, dtcg_tokens_jsonb) values
  ('50000000-0000-4000-8000-000000000001', 'b0000000-0000-4000-8000-000000000001', 1, 'PUBLISHED', 'Pip''s', now(),
   '{"passes":true,"checked":"seed"}',
   '{"$schema":"https://www.designtokens.org/schemas/2025.10/format.json",
     "color":{"$type":"color",
       "magenta":{"$value":{"colorSpace":"srgb","hex":"#c2107a"}},
       "plum":{"$value":{"colorSpace":"srgb","hex":"#2b1a14"}},
       "ground":{"$value":{"colorSpace":"srgb","hex":"#fff8ef"}},
       "gold":{"$value":{"colorSpace":"srgb","hex":"#ffb703"}}}}')
on conflict do nothing;

-- ---------- demo customer (Gold) ------------------------------------------------------
insert into customers (id, brand_id, auth_user_id, first_name, last_name, email, phone_10d, postal_code, referral_code, preferred_store_id) values
  ('60000000-0000-4000-8000-000000000001', 'b0000000-0000-4000-8000-000000000001', 'a0000000-0000-4000-8000-000000000010', 'Alex', 'Morgan',
   'alex@pips.test', '5550100142', '10001', 'ALEXPIPS', 'c0000000-0000-4000-8000-000000000001'),
  ('60000000-0000-4000-8000-000000000101', 'b0000000-0000-4000-8000-000000000002', null, 'Bea', 'Bros', 'bea@burgerbros.test', '5550200101', '78701', 'BEABROS', null)
on conflict do nothing;

do $$
declare acct loyalty_accounts;
begin
  if not exists (select 1 from loyalty_ledger_entries where idempotency_key = 'seed:alex:bonus') then
    acct := app.ensure_loyalty_account('b0000000-0000-4000-8000-000000000001', '60000000-0000-4000-8000-000000000001');
    perform app.loyalty_post(acct.brand_id, acct.id, null, 'SIGNUP_BONUS', 100, 0, 'Welcome reward', null, 'signup:60000000-0000-4000-8000-000000000001');
    perform app.loyalty_post(acct.brand_id, acct.id, null, 'OPERATOR_ADJUST', 1520, 0, 'Migrated points from legacy program', 'e0000000-0000-4000-8000-000000000001', 'seed:alex:bonus');
    insert into customer_consent_ledger (brand_id, customer_id, channel, consent_action, consent_source, consent_disclosure_version, exact_disclosure_text)
    values ('b0000000-0000-4000-8000-000000000001', '60000000-0000-4000-8000-000000000001', 'SMS_TRANSACTIONAL', 'OPT_IN', 'SIGNUP_FORM', 'v2026-11-25', 'Text me updates about my order only.');
    acct := app.ensure_loyalty_account('b0000000-0000-4000-8000-000000000002', '60000000-0000-4000-8000-000000000101');
    perform app.loyalty_post(acct.brand_id, acct.id, null, 'SIGNUP_BONUS', 50, 0, 'Welcome', null, 'signup:60000000-0000-4000-8000-000000000101');
  end if;
end $$;

-- a historical order for brand B (rows that brand A must never see)
insert into orders (id, brand_id, store_id, order_number, customer_id, fulfillment_mode, status, pos_status, promised_at, opened_date,
  quoted_ready_minutes, subtotal_cents, tax_cents, total_cents, idempotency_key, guest_name, placed_at)
values ('70000000-0000-4000-8000-000000000101', 'b0000000-0000-4000-8000-000000000002', 'c0000000-0000-4000-8000-000000000010', 41,
  '60000000-0000-4000-8000-000000000101', 'PICKUP', 'COMPLETED', 'NOT_INTEGRATED', now() - interval '1 day', now() - interval '1 day', 10,
  799, 66, 865, 'seed-brand-b-order-1', 'Bea', now() - interval '1 day')
on conflict do nothing;
insert into order_items (brand_id, order_id, catalog_item_id, item_name, quantity, unit_price_cents, line_total_cents)
select 'b0000000-0000-4000-8000-000000000002', '70000000-0000-4000-8000-000000000101', '10000000-0000-4000-8000-000000000101', 'Bros Burger', 1, 799, 799
where not exists (select 1 from order_items where order_id = '70000000-0000-4000-8000-000000000101');

-- one issued gift card for testing (number 6050000000004242, PIN 1234)
insert into gift_cards (id, brand_id, card_number_hash, card_last4, pin_hash, initial_balance_cents, current_balance_cents, issuing_state_code)
values ('80000000-0000-4000-8000-000000000001', 'b0000000-0000-4000-8000-000000000001', app.sha256_hex('6050000000004242'), '4242',
  app.sha256_hex('1234'), 2500, 2500, 'NY')
on conflict do nothing;
insert into gift_card_ledger_entries (brand_id, gift_card_id, entry_type, amount_delta_cents, balance_after_cents, idempotency_key)
values ('b0000000-0000-4000-8000-000000000001', '80000000-0000-4000-8000-000000000001', 'ISSUE', 2500, 2500, 'seed:gc:4242')
on conflict do nothing;

-- ---------- PCD demo: one invitation to The Cut (sign up as rachel@pcd.test, code CUT2026) ----------
insert into member_invitations (brand_id, email, code_hash, name, expires_at)
select 'b0000000-0000-4000-8000-000000000003', 'rachel@pcd.test', app.member_code_hash('CUT2026'), 'Rachel', now() + interval '365 days'
 where exists (select 1 from brands where id = 'b0000000-0000-4000-8000-000000000003')
on conflict (brand_id, code_hash) do nothing;
