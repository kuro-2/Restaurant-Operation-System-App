-- =============================================================================
-- ENTERPRISE EXTENSION: TABLES 42–51 (verbatim from the Master Implementation Plan §3)
-- =============================================================================

-- =============================================================================
-- 8. DOMAIN 7: GIFT CARDS (ASC 606), DUAL REFUNDS & FRANCHISE SETTLEMENTS
-- =============================================================================
create table gift_cards (                                         -- 42
  id uuid primary key default gen_random_uuid(),
  brand_id uuid not null references brands(id) on delete cascade,
  owner_customer_id uuid,
  card_number_hash text not null,
  card_last4 char(4) not null,
  pin_hash text not null, -- Required for Toast Online Ordering verification codes
  initial_balance_cents integer not null check (initial_balance_cents > 0),
  current_balance_cents integer not null check (current_balance_cents >= 0),
  currency char(3) not null default 'USD',
  issuing_state_code char(2), -- Governs state escheatment vs ASC 606 breakage eligibility
  escheatment_exempt boolean not null default false,
  status text not null default 'ACTIVE'
    check (status in ('ACTIVE', 'DEPLETED', 'SUSPENDED', 'ESCHEATED', 'VOIDED')),
  toast_gift_card_ref text,
  issued_at timestamptz not null default now(),
  last_used_at timestamptz,
  version integer not null default 1,
  unique (brand_id, id),
  unique (brand_id, card_number_hash),
  foreign key (brand_id, owner_customer_id) references customers(brand_id, id)
);

create table gift_card_ledger_entries (                           -- 43 (append-only)
  id uuid primary key default gen_random_uuid(),
  brand_id uuid not null references brands(id) on delete cascade,
  gift_card_id uuid not null,
  order_id uuid,
  entry_type text not null check (entry_type in (
    'ISSUE', 'RELOAD', 'REDEEM', 'REFUND_CREDIT', 'BREAKAGE_RECOGNIZED', 'ESCHEAT_REMIT', 'VOID'
  )),
  amount_delta_cents integer not null,
  balance_after_cents integer not null check (balance_after_cents >= 0),
  idempotency_key text not null,
  created_at timestamptz not null default now(),
  unique (brand_id, idempotency_key),
  foreign key (brand_id, gift_card_id) references gift_cards(brand_id, id),
  foreign key (brand_id, order_id) references orders(brand_id, id)
);

create table order_refunds_and_disputes (                         -- 44
  id uuid primary key default gen_random_uuid(),
  brand_id uuid not null references brands(id) on delete cascade,
  order_id uuid not null,
  store_id uuid not null,
  refund_scope text not null check (refund_scope in ('FULL', 'PARTIAL', 'DELIVERY_FEE_ONLY', 'MAKE_GOOD_CREDIT')),
  reason_code text not null check (reason_code in (
    'POS_HANDOFF_TIMEOUT', 'ITEM_MISSING', 'FOOD_QUALITY', 'LATE_DELIVERY',
    'CUSTOMER_CANCEL', 'STORE_OFFLINE', 'PSP_CHARGEBACK', 'COURIER_DAMAGE'
  )),
  refund_amount_cents integer not null check (refund_amount_cents >= 0),
  -- Dual-refund state machine (required for Stripe/Adyen + Toast OTHER tender)
  psp_refund_status text not null default 'PENDING'
    check (psp_refund_status in ('NOT_APPLICABLE', 'PENDING', 'SUCCEEDED', 'FAILED')),
  psp_refund_ref text,
  toast_void_refund_status text not null default 'PENDING'
    check (toast_void_refund_status in ('NOT_APPLICABLE', 'PENDING', 'VOIDED_API', 'MANUAL_POS_DONE', 'FAILED')),
  toast_business_date date not null, -- Accounts for store 4:00 AM business-day cutoff
  daas_dispute_status text default 'NONE'
    check (daas_dispute_status in ('NONE', 'SUBMITTED', 'APPROVED', 'DENIED')),
  evidence_urls_jsonb jsonb not null default '[]'::jsonb,
  initiated_by_operator_id uuid,
  created_at timestamptz not null default now(),
  resolved_at timestamptz,
  foreign key (brand_id, order_id) references orders(brand_id, id),
  foreign key (brand_id, store_id) references stores(brand_id, id),
  foreign key (brand_id, initiated_by_operator_id) references operator_users(brand_id, id)
);
alter table order_refunds_and_disputes add unique (brand_id, id);

create table franchise_settlement_ledgers (                       -- 45
  id uuid primary key default gen_random_uuid(),
  brand_id uuid not null references brands(id) on delete cascade,
  store_id uuid not null,
  period_code text not null, -- Brand custom period calendar e.g. 'FY2026-P12-W02'
  period_starts_at timestamptz not null,
  period_ends_at timestamptz not null,
  gross_digital_sales_cents bigint not null default 0,
  refunds_and_voids_cents bigint not null default 0,
  net_royalty_base_cents bigint not null default 0,
  royalty_rate_bps integer not null default 500, -- 5.00%
  naf_rate_bps integer not null default 300,     -- 3.00%
  royalty_due_cents bigint not null default 0,
  naf_due_cents bigint not null default 0,
  psp_fees_cents bigint not null default 0,
  daas_fees_cents bigint not null default 0,
  tax_withholding_jsonb jsonb not null default '{}'::jsonb, -- Supports US sales tax or India GST/TDS 1027
  erp_sync_status text not null default 'DRAFT'
    check (erp_sync_status in ('DRAFT', 'RECONCILED', 'EXPORTED_ERP', 'DISPUTED')),
  created_at timestamptz not null default now(),
  unique (brand_id, store_id, period_code),
  foreign key (brand_id, store_id) references stores(brand_id, id)
);
alter table franchise_settlement_ledgers add unique (brand_id, id);

-- =============================================================================
-- 9. DOMAIN 8: TCPA CONSENT, WALLET PASSES, REFERRALS, PACING, SUPPORT & AUDIT
-- =============================================================================
create table customer_consent_ledger (                            -- 46 (append-only)
  id uuid primary key default gen_random_uuid(),
  brand_id uuid not null references brands(id) on delete cascade,
  customer_id uuid not null,
  channel text not null check (channel in (
    'SMS_MARKETING', 'SMS_TRANSACTIONAL', 'EMAIL_MARKETING', 'PUSH_MARKETING', 'GEOFENCE_CURBSIDE'
  )),
  consent_action text not null check (consent_action in ('OPT_IN', 'OPT_OUT')),
  consent_source text not null, -- e.g. 'CHECKOUT_CHECKBOX', 'SMS_KEYWORD_STOP', 'PREFERENCE_CENTER'
  consent_disclosure_version text not null,
  exact_disclosure_text text not null,
  recipient_timezone text not null default 'America/New_York',
  recipient_state_code char(2), -- Enforces stricter quiet hours (e.g., TX SB 140)
  a2p_10dlc_campaign_id text,
  revocation_keyword text,
  ip_address_hash text,
  recorded_at timestamptz not null default now(),
  foreign key (brand_id, customer_id) references customers(brand_id, id) on delete cascade
);
alter table customer_consent_ledger add unique (brand_id, id);

create index idx_consent_cust_channel on customer_consent_ledger (brand_id, customer_id, channel, recorded_at desc);

create table customer_wallet_passes (                             -- 47
  id uuid primary key default gen_random_uuid(),
  brand_id uuid not null references brands(id) on delete cascade,
  customer_id uuid not null,
  platform text not null check (platform in ('APPLE_WALLET', 'GOOGLE_WALLET')),
  pass_serial_number text not null,
  pass_type_identifier text not null,
  auth_token_hash text not null,
  push_token text,
  last_synced_points integer not null default 0,
  is_active boolean not null default true,
  created_at timestamptz not null default now(),
  updated_at timestamptz not null default now(),
  unique (brand_id, platform, pass_serial_number),
  foreign key (brand_id, customer_id) references customers(brand_id, id) on delete cascade
);
alter table customer_wallet_passes add unique (brand_id, id);

create table customer_referrals (                                 -- 48
  id uuid primary key default gen_random_uuid(),
  brand_id uuid not null references brands(id) on delete cascade,
  referrer_customer_id uuid not null,
  referee_customer_id uuid,
  referral_code text not null,
  deferred_link_click_id text, -- Self-hosted Universal/App Link attribution ID
  qualifying_order_id uuid,
  reward_status text not null default 'PENDING'
    check (reward_status in ('PENDING', 'QUALIFIED', 'REWARDED', 'BLOCKED_FRAUD', 'EXPIRED')),
  device_fingerprint_hash text,
  created_at timestamptz not null default now(),
  rewarded_at timestamptz,
  unique (brand_id, referral_code, referee_customer_id),
  foreign key (brand_id, referrer_customer_id) references customers(brand_id, id),
  foreign key (brand_id, referee_customer_id) references customers(brand_id, id),
  foreign key (brand_id, qualifying_order_id) references orders(brand_id, id)
);
alter table customer_referrals add unique (brand_id, id);

create table store_capacity_throttling_rules (                    -- 49
  id uuid primary key default gen_random_uuid(),
  brand_id uuid not null references brands(id) on delete cascade,
  store_id uuid not null,
  slot_duration_min smallint not null default 15 check (slot_duration_min in (5, 10, 15, 30)),
  max_orders_per_slot integer not null default 12 check (max_orders_per_slot > 0),
  max_complexity_points_per_slot integer not null default 40,
  auto_eta_step_sec integer not null default 300, -- +5 min auto-extension when load >80%
  catering_min_lead_hours integer not null default 24,
  catering_max_schedule_days integer not null default 60,
  is_active boolean not null default true,
  updated_by_operator_id uuid,
  updated_at timestamptz not null default now(),
  unique (brand_id, store_id),
  foreign key (brand_id, store_id) references stores(brand_id, id) on delete cascade,
  foreign key (brand_id, updated_by_operator_id) references operator_users(brand_id, id)
);
alter table store_capacity_throttling_rules add unique (brand_id, id);
-- Supabase adaptation: capacity controls in RestaurantControls can scope to curbside only.
alter table store_capacity_throttling_rules add column applies_to_curbside_only boolean not null default false;

create table customer_support_tickets (                           -- 50
  id uuid primary key default gen_random_uuid(),
  brand_id uuid not null references brands(id) on delete cascade,
  store_id uuid not null,
  order_id uuid not null,
  customer_id uuid not null,
  issue_category text not null check (issue_category in (
    'MISSING_ITEM', 'WRONG_ITEM', 'FOOD_TEMPERATURE', 'LATE_ORDER',
    'COURIER_ISSUE', 'BILLING', 'OTHER'
  )),
  description text,
  photo_urls_jsonb jsonb not null default '[]'::jsonb,
  resolution_type text check (resolution_type in (
    'AUTO_LOYALTY_CREDIT', 'AUTO_PARTIAL_REFUND', 'MANUAL_REFUND',
    'MANAGER_CALLBACK', 'DECLINED'
  )),
  auto_credit_cents integer default 0,
  status text not null default 'OPEN' check (status in ('OPEN', 'AUTO_RESOLVED', 'ESCALATED', 'CLOSED')),
  assigned_operator_id uuid,
  created_at timestamptz not null default now(),
  resolved_at timestamptz,
  foreign key (brand_id, store_id) references stores(brand_id, id),
  foreign key (brand_id, order_id) references orders(brand_id, id),
  foreign key (brand_id, customer_id) references customers(brand_id, id),
  foreign key (brand_id, assigned_operator_id) references operator_users(brand_id, id)
);
alter table customer_support_tickets add unique (brand_id, id);

create table privacy_erasure_and_audit_logs (                     -- 51 (append-only)
  id uuid primary key default gen_random_uuid(),
  brand_id uuid not null references brands(id) on delete cascade,
  event_domain text not null check (event_domain in (
    'GDPR_CCPA_ERASURE', 'OPERATOR_STOCK_86', 'OPERATOR_REFUND', 'PROMO_APPROVAL',
    'LOYALTY_ADJUST', 'THEME_PUBLISH', 'FRAUD_BLOCK', 'POS_FALLBACK_RETRY'
  )),
  actor_type text not null check (actor_type in ('CUSTOMER', 'OPERATOR', 'SYSTEM')),
  actor_id uuid not null,
  target_entity_type text not null,
  target_entity_id uuid not null,
  regulatory_framework text check (regulatory_framework in ('GDPR', 'CCPA_CPRA', 'PIPEDA', 'DPDP', 'INTERNAL')),
  due_by timestamptz, -- 30 days GDPR/PIPEDA; 45 days CCPA/CPRA
  status text not null default 'RECORDED' check (status in ('RECORDED', 'IN_PROGRESS', 'COMPLETED', 'FAILED')),
  before_after_diff_jsonb jsonb not null default '{}'::jsonb,
  created_at timestamptz not null default now()
);
alter table privacy_erasure_and_audit_logs add unique (brand_id, id);
create index audit_logs_brand_domain_idx on privacy_erasure_and_audit_logs (brand_id, event_domain, created_at desc);

create trigger wallet_passes_touch before update on customer_wallet_passes for each row execute function app.touch_updated_at();
create trigger capacity_rules_touch before update on store_capacity_throttling_rules for each row execute function app.touch_updated_at();
