-- =============================================================================
-- CORE SCHEMA — 41 TABLES ACROSS DOMAINS 1–6
-- Rules: brand_id UUID NOT NULL, UNIQUE (brand_id, id), composite
-- (brand_id, parent_id) FKs, integer minor units (cents), UTC timestamptz.
-- =============================================================================

-- -----------------------------------------------------------------------------
-- DOMAIN 1: TENANCY, BRAND, STORES & OPERATORS (7 tables)
-- -----------------------------------------------------------------------------
create table brands (                                             -- 1
  id uuid primary key default gen_random_uuid(),
  slug text not null unique check (slug ~ '^[a-z0-9-]{2,40}$'),
  name text not null,
  legal_name text,
  support_email text,
  default_currency char(3) not null default 'USD',
  default_timezone text not null default 'America/New_York',
  status text not null default 'ACTIVE' check (status in ('ACTIVE', 'SUSPENDED', 'DEMO')),
  created_at timestamptz not null default now()
);

create table brand_themes (                                       -- 2
  id uuid primary key default gen_random_uuid(),
  brand_id uuid not null references brands(id) on delete cascade,
  version integer not null default 1,
  status text not null default 'DRAFT' check (status in ('DRAFT', 'PUBLISHED', 'ARCHIVED')),
  -- W3C DTCG 2025.10 token document (data only — Apple 2.5.2: no executable code)
  dtcg_tokens_jsonb jsonb not null default '{}'::jsonb,
  display_name text not null,
  font_family_display text not null default 'Baloo 2',
  font_family_body text not null default 'Nunito Sans',
  corner_style text not null default 'SOFT' check (corner_style in ('SOFT', 'SLIGHT', 'SQUARE')),
  show_mascot boolean not null default true,
  logo_url text,
  etag text not null default encode(extensions.gen_random_bytes(8), 'hex'),
  contrast_audit_jsonb jsonb not null default '{}'::jsonb,
  published_at timestamptz,
  created_at timestamptz not null default now(),
  unique (brand_id, id),
  unique (brand_id, version)
);
create unique index brand_themes_one_published on brand_themes (brand_id) where status = 'PUBLISHED';

create table stores (                                             -- 3
  id uuid primary key default gen_random_uuid(),
  brand_id uuid not null references brands(id) on delete cascade,
  name text not null,
  address_line text not null,
  city text not null,
  state_code char(2) not null,
  postal_code text not null,
  phone text,
  timezone text not null default 'America/New_York',
  location extensions.geography(point, 4326),
  toast_restaurant_guid uuid,
  tax_rate_bps integer not null default 825 check (tax_rate_bps between 0 and 2500),
  base_prep_minutes integer not null default 12 check (base_prep_minutes between 1 and 120),
  busy_extra_minutes integer not null default 0 check (busy_extra_minutes in (0, 15, 30, 60)),
  is_open boolean not null default true,
  is_manually_paused boolean not null default false,
  snooze_until timestamptz,
  max_future_schedule_days integer not null default 7 check (max_future_schedule_days between 0 and 7),
  fulfillment_modes text[] not null default array['PICKUP', 'CURBSIDE', 'DRIVE_THRU'],
  is_training_mode boolean not null default false,
  created_at timestamptz not null default now(),
  updated_at timestamptz not null default now(),
  unique (brand_id, id)
);
create index stores_brand_idx on stores (brand_id);
create index stores_location_gix on stores using gist (location);

create table store_hours (                                        -- 4
  id uuid primary key default gen_random_uuid(),
  brand_id uuid not null references brands(id) on delete cascade,
  store_id uuid not null,
  day_of_week smallint not null check (day_of_week between 0 and 6), -- 0 = Sunday
  opens_at time not null,
  closes_at time not null,
  unique (brand_id, id),
  unique (brand_id, store_id, day_of_week),
  foreign key (brand_id, store_id) references stores(brand_id, id) on delete cascade
);

create table delivery_zones (                                     -- 5
  id uuid primary key default gen_random_uuid(),
  brand_id uuid not null references brands(id) on delete cascade,
  store_id uuid not null,
  name text not null,
  area extensions.geography(polygon, 4326) not null,
  delivery_fee_cents integer not null default 399 check (delivery_fee_cents >= 0),
  min_subtotal_cents integer not null default 1000,
  is_active boolean not null default true,
  unique (brand_id, id),
  foreign key (brand_id, store_id) references stores(brand_id, id) on delete cascade
);
create index delivery_zones_area_gix on delivery_zones using gist (area);

create table operator_users (                                     -- 6
  id uuid primary key default gen_random_uuid(),
  brand_id uuid not null references brands(id) on delete cascade,
  auth_user_id uuid references auth.users(id) on delete set null,
  store_id uuid,                     -- null = brand-wide (HQ / franchise owner)
  display_name text not null,
  email text not null,
  role text not null check (role in (
    'BRAND_HQ_ADMIN', 'FRANCHISE_OWNER', 'STORE_MANAGER', 'SHIFT_LEAD', 'KITCHEN_STAFF', 'CURBSIDE_RUNNER')),
  pin_hash text,
  is_active boolean not null default true,
  created_at timestamptz not null default now(),
  unique (brand_id, id),
  unique (brand_id, email),
  foreign key (brand_id, store_id) references stores(brand_id, id) on delete set null (store_id)
);
create index operator_users_auth_idx on operator_users (auth_user_id);

create table feature_flags (                                      -- 7
  id uuid primary key default gen_random_uuid(),
  brand_id uuid not null references brands(id) on delete cascade,
  flag_key text not null,
  is_enabled boolean not null default false,
  -- Apple 2.5.19: every flag must be documented for App Review Notes
  review_notes_disclosure text not null,
  updated_at timestamptz not null default now(),
  unique (brand_id, id),
  unique (brand_id, flag_key)
);

-- -----------------------------------------------------------------------------
-- DOMAIN 2: CUSTOMERS & IDENTITY (6 tables)
-- -----------------------------------------------------------------------------
create table customers (                                          -- 8
  id uuid primary key default gen_random_uuid(),
  brand_id uuid not null references brands(id) on delete cascade,
  auth_user_id uuid references auth.users(id) on delete set null,
  first_name text,
  last_name text,
  email text,
  phone_10d char(10),
  postal_code text,
  allergen_profile text[] not null default '{}',
  preferred_store_id uuid,
  referral_code text,
  is_anonymized boolean not null default false,
  anonymized_at timestamptz,
  created_at timestamptz not null default now(),
  updated_at timestamptz not null default now(),
  unique (brand_id, id),
  unique (brand_id, auth_user_id),
  unique (brand_id, referral_code),
  foreign key (brand_id, preferred_store_id) references stores(brand_id, id) on delete set null (preferred_store_id)
);
create index customers_brand_phone_idx on customers (brand_id, phone_10d);

create table customer_addresses (                                 -- 9
  id uuid primary key default gen_random_uuid(),
  brand_id uuid not null references brands(id) on delete cascade,
  customer_id uuid not null,
  label text not null default 'Home',
  line1 text not null,
  line2 text,
  city text not null,
  state_code char(2) not null,
  postal_code text not null,
  location extensions.geography(point, 4326),
  is_default boolean not null default false,
  created_at timestamptz not null default now(),
  unique (brand_id, id),
  foreign key (brand_id, customer_id) references customers(brand_id, id) on delete cascade
);

create table customer_passkeys (                                  -- 10
  id uuid primary key default gen_random_uuid(),
  brand_id uuid not null references brands(id) on delete cascade,
  customer_id uuid not null,
  credential_id text not null,
  public_key_cose text not null,
  sign_count bigint not null default 0,
  transports text[] not null default '{}',
  platform text check (platform in ('IOS', 'ANDROID', 'WEB')),
  created_at timestamptz not null default now(),
  last_used_at timestamptz,
  unique (brand_id, id),
  unique (brand_id, credential_id),
  foreign key (brand_id, customer_id) references customers(brand_id, id) on delete cascade
);

create table guest_sessions (                                     -- 11
  id uuid primary key default gen_random_uuid(),
  brand_id uuid not null references brands(id) on delete cascade,
  token_hash text not null,
  guest_name text,
  guest_phone_10d char(10),
  guest_email text,
  device_fingerprint_hash text,
  shadow_points integer not null default 0 check (shadow_points >= 0),
  claimed_by_customer_id uuid,
  claimed_at timestamptz,
  expires_at timestamptz not null default now() + interval '30 days',
  created_at timestamptz not null default now(),
  unique (brand_id, id),
  unique (brand_id, token_hash),
  foreign key (brand_id, claimed_by_customer_id) references customers(brand_id, id) on delete set null (claimed_by_customer_id)
);
create index guest_sessions_fp_idx on guest_sessions (brand_id, device_fingerprint_hash, created_at desc);

create table customer_devices (                                   -- 12
  id uuid primary key default gen_random_uuid(),
  brand_id uuid not null references brands(id) on delete cascade,
  customer_id uuid not null,
  platform text not null check (platform in ('IOS', 'ANDROID', 'WEB')),
  push_token text,
  live_activity_push_to_start_token text,
  app_version text,
  last_seen_at timestamptz not null default now(),
  unique (brand_id, id),
  foreign key (brand_id, customer_id) references customers(brand_id, id) on delete cascade
);

-- -----------------------------------------------------------------------------
-- DOMAIN 3: CATALOG — TOAST MENUS V3 MIRROR (9 tables)
-- -----------------------------------------------------------------------------
create table menus (                                              -- 13
  id uuid primary key default gen_random_uuid(),
  brand_id uuid not null references brands(id) on delete cascade,
  name text not null,
  toast_menu_guid uuid,
  daypart text not null default 'ALL_DAY' check (daypart in ('ALL_DAY', 'BREAKFAST', 'LUNCH', 'DINNER', 'LATE_NIGHT')),
  is_active boolean not null default true,
  unique (brand_id, id)
);

create table menu_groups (                                        -- 14
  id uuid primary key default gen_random_uuid(),
  brand_id uuid not null references brands(id) on delete cascade,
  menu_id uuid not null,
  name text not null,
  sort_order integer not null default 0,
  toast_group_guid uuid,
  unique (brand_id, id),
  foreign key (brand_id, menu_id) references menus(brand_id, id) on delete cascade
);

create table catalog_items (                                      -- 15
  id uuid primary key default gen_random_uuid(),
  brand_id uuid not null references brands(id) on delete cascade,
  menu_group_id uuid not null,
  name text not null,
  description text not null default '',
  base_price_cents integer not null check (base_price_cents >= 0),
  calories integer not null default 0 check (calories >= 0),
  art_key text not null default 'burger' check (art_key in ('burger', 'chicken', 'fries', 'shake', 'salad', 'bowl')),
  image_url text,
  dietary_tags text[] not null default '{}',     -- v | vg | ch
  spice_level smallint not null default 0 check (spice_level between 0 and 3),
  allergens text[] not null default '{}',
  nutrition_jsonb jsonb not null default '{}'::jsonb,
  pricing_strategy text not null default 'BASE_PRICE'
    check (pricing_strategy in ('BASE_PRICE', 'SIZE_PRICE', 'SEQUENCE_PRICE', 'SIZE_SEQUENCE_PRICE', 'OPEN_PRICE')),
  prep_complexity_points smallint not null default 1 check (prep_complexity_points between 0 and 10),
  is_combo boolean not null default false,
  promo_tag text,                                -- 'Your usual', 'Best seller', 'New', 'Spicy'
  sort_order integer not null default 0,
  toast_item_guid uuid,
  multi_location_id text,
  pos_reference_code text,                       -- mapping code shown in PosIntegration
  is_active boolean not null default true,
  created_at timestamptz not null default now(),
  updated_at timestamptz not null default now(),
  unique (brand_id, id),
  foreign key (brand_id, menu_group_id) references menu_groups(brand_id, id) on delete cascade
);
create index catalog_items_brand_group_idx on catalog_items (brand_id, menu_group_id);

create table modifier_groups (                                    -- 16
  id uuid primary key default gen_random_uuid(),
  brand_id uuid not null references brands(id) on delete cascade,
  name text not null,
  min_selections integer not null default 0 check (min_selections >= 0),
  max_selections integer not null default 1 check (max_selections >= 1),
  pricing_strategy text not null default 'BASE_PRICE'
    check (pricing_strategy in ('BASE_PRICE', 'SIZE_PRICE', 'SEQUENCE_PRICE', 'SIZE_SEQUENCE_PRICE')),
  sequence_prices_cents integer[] not null default '{}',    -- SEQUENCE_PRICE: nth pick price
  allows_premodifiers boolean not null default false,
  toast_group_guid uuid,
  sort_order integer not null default 0,
  unique (brand_id, id),
  check (max_selections >= min_selections)
);

create table modifier_options (                                   -- 17
  id uuid primary key default gen_random_uuid(),
  brand_id uuid not null references brands(id) on delete cascade,
  modifier_group_id uuid not null,
  name text not null,
  price_cents integer not null default 0 check (price_cents >= 0),
  size_prices_jsonb jsonb not null default '{}'::jsonb,     -- SIZE_PRICE: {"Small":0,"Large":100}
  nested_modifier_group_id uuid,                             -- 3+ level nesting (cycle-checked)
  is_default boolean not null default false,
  sort_order integer not null default 0,
  toast_option_guid uuid,
  unique (brand_id, id),
  foreign key (brand_id, modifier_group_id) references modifier_groups(brand_id, id) on delete cascade,
  foreign key (brand_id, nested_modifier_group_id) references modifier_groups(brand_id, id) on delete set null (nested_modifier_group_id)
);

create table catalog_item_modifier_groups (                       -- 18
  id uuid primary key default gen_random_uuid(),
  brand_id uuid not null references brands(id) on delete cascade,
  catalog_item_id uuid not null,
  modifier_group_id uuid not null,
  sort_order integer not null default 0,
  unique (brand_id, id),
  unique (brand_id, catalog_item_id, modifier_group_id),
  foreign key (brand_id, catalog_item_id) references catalog_items(brand_id, id) on delete cascade,
  foreign key (brand_id, modifier_group_id) references modifier_groups(brand_id, id) on delete cascade
);

create table catalog_premodifiers (                               -- 19
  id uuid primary key default gen_random_uuid(),
  brand_id uuid not null references brands(id) on delete cascade,
  name text not null,                      -- NO, LIGHT, EXTRA, ON THE SIDE
  price_multiplier_bps integer not null default 10000,   -- EXTRA = 20000 (2x)
  fixed_price_cents integer,
  toast_premodifier_guid uuid,
  sort_order integer not null default 0,
  unique (brand_id, id),
  unique (brand_id, name)
);

create table catalog_item_overlays (                              -- 20
  id uuid primary key default gen_random_uuid(),
  brand_id uuid not null references brands(id) on delete cascade,
  store_id uuid not null,
  catalog_item_id uuid not null,
  price_override_cents integer check (price_override_cents >= 0),
  stock_status text not null default 'IN_STOCK' check (stock_status in ('IN_STOCK', 'QUANTITY', 'OUT_OF_STOCK')),
  quantity integer,
  is_visible boolean not null default true,
  is_secret_menu boolean not null default false,
  required_loyalty_tier text,
  dietary_tags text[],                      -- HQ-only override (allergen governance)
  nutrition_jsonb jsonb,                    -- HQ-only override
  updated_by_operator_id uuid,
  updated_at timestamptz not null default now(),
  unique (brand_id, id),
  unique (brand_id, store_id, catalog_item_id),
  foreign key (brand_id, store_id) references stores(brand_id, id) on delete cascade,
  foreign key (brand_id, catalog_item_id) references catalog_items(brand_id, id) on delete cascade,
  foreign key (brand_id, updated_by_operator_id) references operator_users(brand_id, id) on delete set null (updated_by_operator_id),
  check (stock_status <> 'OUT_OF_STOCK' or quantity is null)
);

create table item_upsell_rules (                                  -- 21
  id uuid primary key default gen_random_uuid(),
  brand_id uuid not null references brands(id) on delete cascade,
  rule_type text not null check (rule_type in ('GAP_THRESHOLD', 'PAIRING', 'COMBO_UPGRADE')),
  trigger_item_id uuid,
  suggest_item_id uuid not null,
  threshold_cents integer,
  message text not null,
  is_active boolean not null default true,
  impressions integer not null default 0,
  conversions integer not null default 0,
  ab_variant text not null default 'A',
  unique (brand_id, id),
  foreign key (brand_id, trigger_item_id) references catalog_items(brand_id, id) on delete cascade,
  foreign key (brand_id, suggest_item_id) references catalog_items(brand_id, id) on delete cascade
);

-- -----------------------------------------------------------------------------
-- DOMAIN 4: ORDERING, CHECKOUT, PAYMENTS & PROMOTIONS (11 tables)
-- -----------------------------------------------------------------------------
create table customer_favorites (                                 -- 22 (identity ↔ catalog bridge)
  id uuid primary key default gen_random_uuid(),
  brand_id uuid not null references brands(id) on delete cascade,
  customer_id uuid not null,
  catalog_item_id uuid not null,
  created_at timestamptz not null default now(),
  unique (brand_id, id),
  unique (brand_id, customer_id, catalog_item_id),
  foreign key (brand_id, customer_id) references customers(brand_id, id) on delete cascade,
  foreign key (brand_id, catalog_item_id) references catalog_items(brand_id, id) on delete cascade
);

create table carts (                                              -- 23
  id uuid primary key default gen_random_uuid(),
  brand_id uuid not null references brands(id) on delete cascade,
  store_id uuid not null,
  customer_id uuid,
  guest_session_id uuid,
  status text not null default 'ACTIVE' check (status in ('ACTIVE', 'CHECKED_OUT', 'ABANDONED')),
  price_quote_jsonb jsonb,
  quoted_at timestamptz,
  created_at timestamptz not null default now(),
  updated_at timestamptz not null default now(),
  unique (brand_id, id),
  foreign key (brand_id, store_id) references stores(brand_id, id) on delete cascade,
  foreign key (brand_id, customer_id) references customers(brand_id, id) on delete cascade,
  foreign key (brand_id, guest_session_id) references guest_sessions(brand_id, id) on delete cascade
);

create table cart_items (                                         -- 24
  id uuid primary key default gen_random_uuid(),
  brand_id uuid not null references brands(id) on delete cascade,
  cart_id uuid not null,
  catalog_item_id uuid not null,
  quantity integer not null check (quantity between 1 and 50),
  selections_jsonb jsonb not null default '[]'::jsonb,
  special_instructions text,
  unique (brand_id, id),
  foreign key (brand_id, cart_id) references carts(brand_id, id) on delete cascade,
  foreign key (brand_id, catalog_item_id) references catalog_items(brand_id, id) on delete cascade
);

create table promotional_campaigns (                              -- 25
  id uuid primary key default gen_random_uuid(),
  brand_id uuid not null references brands(id) on delete cascade,
  store_id uuid,                         -- null = brand-wide HQ campaign
  code text,                             -- null = auto-applied / carousel offer
  title text not null,
  subtitle text not null default '',
  kind text not null check (kind in ('PERCENT_OFF', 'AMOUNT_OFF', 'THRESHOLD_FREE_ITEM', 'BUNDLE_OFFER')),
  percent_off_bps integer check (percent_off_bps between 0 and 10000),
  amount_off_cents integer check (amount_off_cents >= 0),
  max_discount_cents integer,
  min_subtotal_cents integer not null default 0,
  free_item_id uuid,
  bundle_item_id uuid,                   -- BUNDLE_OFFER points to the combo catalog item
  art_key text not null default 'burger',
  theme_variant text not null default 'default' check (theme_variant in ('default', 'alt', 'soft', 'gold')),
  hq_approved boolean not null default false,
  approved_by_operator_id uuid,
  created_by_operator_id uuid,
  is_active boolean not null default true,
  starts_at timestamptz not null default now(),
  ends_at timestamptz,
  max_redemptions_per_customer integer not null default 0,  -- 0 = unlimited
  sort_order integer not null default 0,
  created_at timestamptz not null default now(),
  unique (brand_id, id),
  foreign key (brand_id, store_id) references stores(brand_id, id) on delete cascade,
  foreign key (brand_id, free_item_id) references catalog_items(brand_id, id) on delete set null (free_item_id),
  foreign key (brand_id, bundle_item_id) references catalog_items(brand_id, id) on delete set null (bundle_item_id),
  foreign key (brand_id, approved_by_operator_id) references operator_users(brand_id, id) on delete set null (approved_by_operator_id),
  foreign key (brand_id, created_by_operator_id) references operator_users(brand_id, id) on delete set null (created_by_operator_id)
);
create unique index promo_code_unique on promotional_campaigns (brand_id, upper(code)) where code is not null;

create table orders (                                             -- 26
  id uuid primary key default gen_random_uuid(),
  brand_id uuid not null references brands(id) on delete cascade,
  store_id uuid not null,
  order_number integer not null,
  customer_id uuid,
  guest_session_id uuid,
  group_order_id uuid,
  -- PII snapshot (scrubbed by the GDPR/CCPA erasure pipeline)
  guest_name text,
  guest_phone_10d char(10),
  guest_email text,
  delivery_address_snapshot_jsonb jsonb,
  fulfillment_mode text not null check (fulfillment_mode in ('PICKUP', 'CURBSIDE', 'DRIVE_THRU', 'DINE_IN', 'DELIVERY')),
  status text not null default 'RECEIVED' check (status in (
    'PENDING_PAYMENT', 'RECEIVED', 'PREPARING', 'READY', 'COMPLETED', 'CANCELLED', 'REFUNDED', 'FAILED_POS_HANDOFF')),
  pos_status text not null default 'NOT_SENT' check (pos_status in (
    'NOT_SENT', 'SENT', 'ACCEPTED', 'FAILED', 'QUEUED_OFFLINE', 'FALLBACK_PRINTED', 'NOT_INTEGRATED')),
  pos_failure_reason text,
  pos_attempts integer not null default 0,
  is_scheduled boolean not null default false,
  promised_at timestamptz not null,
  opened_date timestamptz not null,          -- Toast rule: openedDate = promisedDate
  quoted_ready_minutes integer not null,
  subtotal_cents integer not null check (subtotal_cents >= 0),
  discount_cents integer not null default 0 check (discount_cents >= 0),
  tax_cents integer not null default 0 check (tax_cents >= 0),
  tip_cents integer not null default 0 check (tip_cents >= 0),
  delivery_fee_cents integer not null default 0 check (delivery_fee_cents >= 0),
  service_fee_cents integer not null default 0 check (service_fee_cents >= 0),
  gift_card_applied_cents integer not null default 0 check (gift_card_applied_cents >= 0),
  total_cents integer not null check (total_cents >= 0),
  promo_campaign_id uuid,
  loyalty_points_held integer not null default 0,
  loyalty_points_earned integer not null default 0,
  shadow_points_earned integer not null default 0,
  external_id uuid not null default gen_random_uuid(),  -- UUID v4 sent to Toast as externalId
  idempotency_key text not null,
  toast_order_guid uuid,
  toast_business_date date,
  vehicle_description text,
  parking_spot text,
  arrived_at timestamptz,
  courier_name text,
  courier_sealed_at timestamptz,
  handed_over_at timestamptz,
  special_instructions text,
  placed_at timestamptz not null default now(),
  updated_at timestamptz not null default now(),
  unique (brand_id, id),
  unique (brand_id, idempotency_key),
  unique (brand_id, store_id, order_number),
  foreign key (brand_id, store_id) references stores(brand_id, id),
  foreign key (brand_id, customer_id) references customers(brand_id, id) on delete set null (customer_id),
  foreign key (brand_id, guest_session_id) references guest_sessions(brand_id, id) on delete set null (guest_session_id),
  foreign key (brand_id, promo_campaign_id) references promotional_campaigns(brand_id, id) on delete set null (promo_campaign_id),
  check (customer_id is not null or guest_session_id is not null)
);
create index orders_store_status_idx on orders (brand_id, store_id, status, promised_at);
create index orders_customer_idx on orders (brand_id, customer_id, placed_at desc);

create table order_items (                                        -- 27
  id uuid primary key default gen_random_uuid(),
  brand_id uuid not null references brands(id) on delete cascade,
  order_id uuid not null,
  catalog_item_id uuid not null,
  item_name text not null,
  art_key text not null default 'burger',
  quantity integer not null check (quantity between 1 and 50),
  unit_price_cents integer not null check (unit_price_cents >= 0),
  modifiers_total_cents integer not null default 0,
  line_total_cents integer not null check (line_total_cents >= 0),
  selections_jsonb jsonb not null default '[]'::jsonb,
  selections_summary text not null default '',
  is_reward boolean not null default false,
  is_promo_free_item boolean not null default false,
  prep_complexity_points smallint not null default 1,
  unique (brand_id, id),
  foreign key (brand_id, order_id) references orders(brand_id, id) on delete cascade,
  foreign key (brand_id, catalog_item_id) references catalog_items(brand_id, id)
);

create table order_status_events (                                -- 28
  id uuid primary key default gen_random_uuid(),
  brand_id uuid not null references brands(id) on delete cascade,
  order_id uuid not null,
  from_status text,
  to_status text not null,
  actor_type text not null check (actor_type in ('CUSTOMER', 'OPERATOR', 'SYSTEM', 'POS')),
  actor_id uuid,
  note text,
  created_at timestamptz not null default now(),
  unique (brand_id, id),
  foreign key (brand_id, order_id) references orders(brand_id, id) on delete cascade
);
create index order_status_events_order_idx on order_status_events (brand_id, order_id, created_at);

create table payment_intents (                                    -- 29
  id uuid primary key default gen_random_uuid(),
  brand_id uuid not null references brands(id) on delete cascade,
  order_id uuid not null,
  provider text not null check (provider in ('MOCK', 'STRIPE', 'ADYEN', 'GIFT_CARD')),
  toast_tender_type text not null default 'OTHER',
  method_label text not null,                 -- 'Apple Pay', 'Google Pay', 'Visa 4242', 'Gift card'
  amount_cents integer not null check (amount_cents >= 0),
  status text not null check (status in ('REQUIRES_ACTION', 'AUTHORIZED', 'CAPTURED', 'FAILED', 'VOIDED', 'REFUNDED', 'PARTIALLY_REFUNDED')),
  psp_reference text,
  captured_at timestamptz,                    -- Toast paidDate = captured_at
  refunded_cents integer not null default 0,
  created_at timestamptz not null default now(),
  unique (brand_id, id),
  foreign key (brand_id, order_id) references orders(brand_id, id) on delete cascade
);

create table group_orders (                                       -- 30
  id uuid primary key default gen_random_uuid(),
  brand_id uuid not null references brands(id) on delete cascade,
  store_id uuid not null,
  share_code text not null,
  host_customer_id uuid,
  host_guest_session_id uuid,
  host_name text not null,
  status text not null default 'OPEN' check (status in ('OPEN', 'LOCKED', 'SUBMITTED', 'CANCELLED')),
  split_mode text not null default 'HOST_PAYS' check (split_mode in ('HOST_PAYS', 'ITEMIZED_SPLIT')),
  max_participants integer not null default 40 check (max_participants between 2 and 40),
  submitted_order_id uuid,
  expires_at timestamptz not null default now() + interval '3 hours',
  created_at timestamptz not null default now(),
  unique (brand_id, id),
  unique (brand_id, share_code),
  foreign key (brand_id, store_id) references stores(brand_id, id) on delete cascade,
  foreign key (brand_id, host_customer_id) references customers(brand_id, id) on delete set null (host_customer_id),
  foreign key (brand_id, host_guest_session_id) references guest_sessions(brand_id, id) on delete set null (host_guest_session_id)
);
alter table orders add foreign key (brand_id, group_order_id) references group_orders(brand_id, id) on delete set null (group_order_id);

create table group_order_participants (                           -- 31
  id uuid primary key default gen_random_uuid(),
  brand_id uuid not null references brands(id) on delete cascade,
  group_order_id uuid not null,
  display_name text not null,
  participant_token_hash text not null,
  is_host boolean not null default false,
  items_jsonb jsonb not null default '[]'::jsonb,
  subtotal_cents integer not null default 0,
  is_done boolean not null default false,
  joined_at timestamptz not null default now(),
  unique (brand_id, id),
  unique (brand_id, group_order_id, participant_token_hash),
  foreign key (brand_id, group_order_id) references group_orders(brand_id, id) on delete cascade
);

create table delivery_dispatches (                                -- 32
  id uuid primary key default gen_random_uuid(),
  brand_id uuid not null references brands(id) on delete cascade,
  order_id uuid not null,
  provider text not null check (provider in ('UBER_DIRECT', 'DOORDASH_DRIVE', 'SIMULATED')),
  provider_delivery_id text,
  status text not null default 'REQUESTED' check (status in (
    'REQUESTED', 'COURIER_ASSIGNED', 'PICKED_UP', 'DROPPED_OFF', 'CANCELLED', 'FAILED')),
  fee_cents integer not null default 0,
  estimated_fulfillment_at timestamptz,
  courier_location extensions.geography(point, 4326),
  tracking_url text,
  created_at timestamptz not null default now(),
  updated_at timestamptz not null default now(),
  unique (brand_id, id),
  foreign key (brand_id, order_id) references orders(brand_id, id) on delete cascade
);

create table promo_redemptions (                                  -- 33
  id uuid primary key default gen_random_uuid(),
  brand_id uuid not null references brands(id) on delete cascade,
  promo_campaign_id uuid not null,
  order_id uuid not null,
  customer_id uuid,
  discount_cents integer not null check (discount_cents >= 0),
  created_at timestamptz not null default now(),
  unique (brand_id, id),
  unique (brand_id, promo_campaign_id, order_id),
  foreign key (brand_id, promo_campaign_id) references promotional_campaigns(brand_id, id) on delete cascade,
  foreign key (brand_id, order_id) references orders(brand_id, id) on delete cascade,
  foreign key (brand_id, customer_id) references customers(brand_id, id) on delete set null (customer_id)
);

-- -----------------------------------------------------------------------------
-- DOMAIN 5: LOYALTY (4 tables)
-- -----------------------------------------------------------------------------
create table loyalty_programs (                                   -- 34
  id uuid primary key default gen_random_uuid(),
  brand_id uuid not null references brands(id) on delete cascade,
  name text not null,
  earn_points_per_dollar integer not null default 10 check (earn_points_per_dollar between 0 and 100),
  signup_bonus_points integer not null default 100,
  referral_bonus_points integer not null default 500,
  -- Default NEVER (Alchemer 2026: expiry is the #1 member frustration)
  expiry_policy text not null default 'NEVER' check (expiry_policy in ('NEVER', 'ROLLING_365_INACTIVITY')),
  rules_ast_jsonb jsonb not null default '{}'::jsonb,   -- JSON-AST earn/burn rules
  hold_ttl_seconds integer not null default 600,
  max_make_good_credits_per_30d integer not null default 3,
  is_active boolean not null default true,
  unique (brand_id, id)
);
create unique index loyalty_programs_one_active on loyalty_programs (brand_id) where is_active;

create table loyalty_accounts (                                   -- 35
  id uuid primary key default gen_random_uuid(),
  brand_id uuid not null references brands(id) on delete cascade,
  customer_id uuid not null,
  program_id uuid not null,
  points_balance integer not null default 0 check (points_balance >= 0),
  points_held integer not null default 0 check (points_held >= 0),
  lifetime_points integer not null default 0,
  tier text not null default 'MEMBER' check (tier in ('MEMBER', 'GOLD', 'VIP')),
  toast_loyalty_identifier text,
  version integer not null default 1,
  created_at timestamptz not null default now(),
  updated_at timestamptz not null default now(),
  unique (brand_id, id),
  unique (brand_id, customer_id),
  unique (brand_id, toast_loyalty_identifier),
  foreign key (brand_id, customer_id) references customers(brand_id, id) on delete cascade,
  foreign key (brand_id, program_id) references loyalty_programs(brand_id, id),
  check (points_held <= points_balance)
);

create table loyalty_ledger_entries (                             -- 36 (append-only)
  id uuid primary key default gen_random_uuid(),
  brand_id uuid not null references brands(id) on delete cascade,
  loyalty_account_id uuid not null,
  order_id uuid,
  entry_type text not null check (entry_type in (
    'SIGNUP_BONUS', 'EARN', 'HOLD_RESERVE', 'HOLD_RELEASE', 'REDEEM_COMMIT', 'REVERSE',
    'OPERATOR_ADJUST', 'MAKE_GOOD_CREDIT', 'SHADOW_CLAIM', 'REFERRAL_BONUS',
    'LOYALTY_TRANSFER', 'GIFT_SENT', 'EXPIRE')),
  points_delta integer not null default 0,
  held_delta integer not null default 0,
  balance_after integer not null check (balance_after >= 0),
  held_after integer not null check (held_after >= 0),
  reason text,
  actor_operator_id uuid,
  idempotency_key text not null,
  created_at timestamptz not null default now(),
  unique (brand_id, id),
  unique (brand_id, idempotency_key),
  foreign key (brand_id, loyalty_account_id) references loyalty_accounts(brand_id, id),
  foreign key (brand_id, order_id) references orders(brand_id, id),
  foreign key (brand_id, actor_operator_id) references operator_users(brand_id, id)
);
create index loyalty_ledger_account_idx on loyalty_ledger_entries (brand_id, loyalty_account_id, created_at desc);

create table loyalty_rewards (                                    -- 37
  id uuid primary key default gen_random_uuid(),
  brand_id uuid not null references brands(id) on delete cascade,
  program_id uuid not null,
  name text not null,
  -- Free menu items (1.5% of spend at 30% food cost) instead of cash-off (5%)
  reward_item_id uuid not null,
  points_cost integer not null check (points_cost > 0),
  required_tier text not null default 'MEMBER',
  is_active boolean not null default true,
  sort_order integer not null default 0,
  unique (brand_id, id),
  foreign key (brand_id, program_id) references loyalty_programs(brand_id, id) on delete cascade,
  foreign key (brand_id, reward_item_id) references catalog_items(brand_id, id) on delete cascade
);

-- -----------------------------------------------------------------------------
-- DOMAIN 6: POS INTEGRATION, EVENTS & OUTBOX (4 tables)
-- -----------------------------------------------------------------------------
create table pos_integrations (                                   -- 38
  id uuid primary key default gen_random_uuid(),
  brand_id uuid not null references brands(id) on delete cascade,
  store_id uuid not null,
  provider text not null default 'TOAST' check (provider in ('TOAST', 'SQUARE', 'CLOVER', 'CUSTOM_API', 'NONE')),
  environment text not null default 'SANDBOX' check (environment in ('SANDBOX', 'PRODUCTION', 'SIMULATED')),
  connection_status text not null default 'CONNECTED' check (connection_status in ('NOT_CONNECTED', 'CONNECTED', 'OFFLINE', 'ERROR')),
  autofire_heartbeat_at timestamptz,
  auto_send_orders boolean not null default true,
  auto_accept_orders boolean not null default false,
  pull_menu boolean not null default true,
  hide_sold_out boolean not null default true,
  alert_on_failure boolean not null default true,
  menu_sync_interval_minutes integer not null default 5,
  last_menu_sync_at timestamptz,
  webhook_secret_ref text,                  -- secret manager reference, never the secret itself
  fallback_printer_jsonb jsonb not null default '{"type":"STAR_BLUETOOTH","name":"Kitchen printer"}'::jsonb,
  updated_at timestamptz not null default now(),
  unique (brand_id, id),
  unique (brand_id, store_id),
  foreign key (brand_id, store_id) references stores(brand_id, id) on delete cascade
);

create table pos_menu_sync_runs (                                 -- 39
  id uuid primary key default gen_random_uuid(),
  brand_id uuid not null references brands(id) on delete cascade,
  store_id uuid not null,
  status text not null check (status in ('RUNNING', 'SUCCEEDED', 'SUCCEEDED_WITH_WARNINGS', 'FAILED')),
  items_synced integer not null default 0,
  unmapped_items integer not null default 0,
  cycle_warnings_jsonb jsonb not null default '[]'::jsonb,   -- visitedGroupRefIds DFS results
  started_at timestamptz not null default now(),
  finished_at timestamptz,
  unique (brand_id, id),
  foreign key (brand_id, store_id) references stores(brand_id, id) on delete cascade
);

create table toast_webhook_events (                               -- 40
  id uuid primary key default gen_random_uuid(),
  brand_id uuid not null references brands(id) on delete cascade,
  store_id uuid,
  event_guid text not null,
  event_category text not null,              -- order_updated, menus_updated, stock_updated...
  payload_jsonb jsonb not null,
  payload_bytes integer not null check (payload_bytes <= 2097152),   -- 2 MB cap
  signature_valid boolean not null,
  toast_timestamp timestamptz not null,
  processing_status text not null default 'PENDING' check (processing_status in ('PENDING', 'PROCESSED', 'FAILED', 'IGNORED')),
  error_message text,
  received_at timestamptz not null default now(),
  processed_at timestamptz,
  unique (brand_id, id),
  unique (brand_id, event_guid),
  foreign key (brand_id, store_id) references stores(brand_id, id) on delete set null (store_id)
);

create table outbox_events (                                      -- 41
  id uuid primary key default gen_random_uuid(),
  brand_id uuid not null references brands(id) on delete cascade,
  aggregate_type text not null,              -- ORDER, LOYALTY, CONSENT ...
  aggregate_id uuid not null,
  topic text not null,                       -- Kafka topic e.g. order.lifecycle.events
  event_type text not null,
  payload_jsonb jsonb not null,
  status text not null default 'PENDING' check (status in ('PENDING', 'PUBLISHED', 'FAILED')),
  attempts integer not null default 0,
  created_at timestamptz not null default now(),
  published_at timestamptz,
  unique (brand_id, id)
);
create index outbox_pending_idx on outbox_events (status, created_at) where status = 'PENDING';

-- updated_at triggers
create trigger stores_touch before update on stores for each row execute function app.touch_updated_at();
create trigger customers_touch before update on customers for each row execute function app.touch_updated_at();
create trigger catalog_items_touch before update on catalog_items for each row execute function app.touch_updated_at();
create trigger overlays_touch before update on catalog_item_overlays for each row execute function app.touch_updated_at();
create trigger carts_touch before update on carts for each row execute function app.touch_updated_at();
create trigger orders_touch before update on orders for each row execute function app.touch_updated_at();
create trigger loyalty_accounts_touch before update on loyalty_accounts for each row execute function app.touch_updated_at();
create trigger dispatches_touch before update on delivery_dispatches for each row execute function app.touch_updated_at();
create trigger pos_integrations_touch before update on pos_integrations for each row execute function app.touch_updated_at();

-- Toast Stock rule: quantity <= 0 is coerced to OUT_OF_STOCK and the quantity omitted.
create or replace function app.coerce_stock() returns trigger
language plpgsql as $$
begin
  if new.stock_status = 'QUANTITY' and (new.quantity is null or new.quantity <= 0) then
    new.stock_status := 'OUT_OF_STOCK';
  end if;
  if new.stock_status = 'OUT_OF_STOCK' then
    new.quantity := null;
  elsif new.stock_status = 'IN_STOCK' then
    new.quantity := null;
  end if;
  return new;
end $$;
create trigger overlays_coerce_stock before insert or update on catalog_item_overlays
  for each row execute function app.coerce_stock();
