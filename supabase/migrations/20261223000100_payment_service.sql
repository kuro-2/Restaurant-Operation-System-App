-- =============================================================================
-- PAYMENT SERVICE  (schema `pay`)
--
-- Takes a payment for any app, says whether it was paid, gives refunds. It knows nothing about
-- orders, food, tables or Toast, and nothing here refers to a brand, a store or an order.
--
--   apps        who may ask for payments (each with its own access key and signed updates)
--   merchants   restaurants / franchises that get the money (one provider account each)
--   payments    waiting → paid | failed | expired, paid → refunded
--   refunds     always tied to a payment, never more than was paid
--
-- One main Stripe account runs it (keys: Edge Function secrets, never in the database). Each
-- merchant is a connected account and is paid into its own bank.
--
-- The schema is not exposed to the API. Only the `pay` Edge Function reaches it, through the
-- public.pay_* functions below, which are granted to the service role alone.
-- "live" = real money. Test and live rows never mix: an app, its merchants and its payments are
-- all one or the other.
-- =============================================================================
create schema if not exists pay;
revoke all on schema pay from public, anon, authenticated;
grant usage on schema pay to service_role;

-- ---------------------------------------------------------------------------
-- tables
-- ---------------------------------------------------------------------------
create table if not exists pay.apps (
  id uuid primary key default gen_random_uuid(),
  name text not null check (length(btrim(name)) between 2 and 60),
  live boolean not null default false,
  active boolean not null default true,
  key_hash text not null unique,                 -- sha256 of the access key; the key itself is shown once
  key_hint text not null,
  update_url text check (update_url is null or update_url ~ '^https://[^\s]+$'),
  signing_secret_id uuid,                        -- vault.secrets
  created_at timestamptz not null default now(),
  updated_at timestamptz not null default now(),
  unique (name, live)
);

create table if not exists pay.merchants (
  id uuid primary key default gen_random_uuid(),
  slug text not null check (slug ~ '^[a-z0-9][a-z0-9-]{1,48}[a-z0-9]$'),
  name text not null check (length(btrim(name)) between 2 and 100),
  live boolean not null default false,
  provider text not null default 'STRIPE' check (provider in ('STRIPE')),
  provider_account_id text,
  country text not null default 'US',
  currency text not null default 'usd' check (currency ~ '^[a-z]{3}$'),
  owner_name text,
  owner_email text,
  accepting boolean not null default false,       -- our own on / off switch
  details_submitted boolean not null default false,
  charges_enabled boolean not null default false,
  payouts_enabled boolean not null default false,
  requirements jsonb not null default '[]'::jsonb,
  disabled_reason text,
  fee_percent numeric(5, 2) not null default 0 check (fee_percent >= 0 and fee_percent <= 30),
  fee_fixed_cents integer not null default 0 check (fee_fixed_cents >= 0 and fee_fixed_cents <= 10000),
  owner_link_hash text,                           -- one owner page link at a time
  owner_link_expires_at timestamptz,
  owner_link_tries integer not null default 0,
  checked_at timestamptz,
  created_at timestamptz not null default now(),
  updated_at timestamptz not null default now(),
  unique (slug, live),
  unique (provider, provider_account_id)
);

create table if not exists pay.app_merchants (
  app_id uuid not null references pay.apps(id) on delete cascade,
  merchant_id uuid not null references pay.merchants(id) on delete cascade,
  primary key (app_id, merchant_id)
);

create table if not exists pay.payments (
  id uuid primary key default gen_random_uuid(),
  ref text not null unique default ('pay_' || encode(extensions.gen_random_bytes(16), 'hex')),
  app_id uuid not null references pay.apps(id),
  merchant_id uuid not null references pay.merchants(id),
  live boolean not null,
  reference text not null check (length(reference) between 1 and 120),      -- the app's own id
  amount_cents integer not null check (amount_cents between 50 and 5000000),
  currency text not null,
  fee_cents integer not null default 0 check (fee_cents >= 0),
  description text,
  customer_email text,
  return_url text not null,
  cancel_url text not null,
  metadata jsonb not null default '{}'::jsonb,
  status text not null default 'waiting' check (status in ('waiting', 'paid', 'failed', 'expired', 'refunded')),
  reason text,
  provider text not null default 'STRIPE',
  provider_account_id text not null,               -- the account charged, fixed when the payment is made
  provider_session_id text,
  provider_payment_id text,
  pay_url text,
  card jsonb,
  paid_cents integer,
  refunded_cents integer not null default 0 check (refunded_cents >= 0),
  auto_refund text check (auto_refund in ('LATE', 'MISMATCH')),   -- money that must go straight back
  dispute jsonb,
  expires_at timestamptz not null,
  provider_expires_at timestamptz not null,
  checked_at timestamptz,
  paid_at timestamptz,
  created_at timestamptz not null default now(),
  updated_at timestamptz not null default now(),
  unique (app_id, reference)
);
create unique index if not exists payments_session_key on pay.payments (provider_session_id) where provider_session_id is not null;
create index if not exists payments_intent_idx on pay.payments (provider_payment_id) where provider_payment_id is not null;
create index if not exists payments_waiting_idx on pay.payments (expires_at) where status = 'waiting';
create index if not exists payments_auto_refund_idx on pay.payments (created_at) where auto_refund is not null and status <> 'refunded';
create index if not exists payments_merchant_idx on pay.payments (merchant_id, created_at desc);

create table if not exists pay.refunds (
  id uuid primary key default gen_random_uuid(),
  ref text not null unique default ('ref_' || encode(extensions.gen_random_bytes(12), 'hex')),
  payment_id uuid not null references pay.payments(id),
  reference text not null check (length(reference) between 1 and 120),
  amount_cents integer not null check (amount_cents > 0),
  status text not null default 'pending' check (status in ('pending', 'succeeded', 'failed')),
  source text not null default 'APP' check (source in ('APP', 'ADMIN', 'AUTO', 'PROVIDER')),   -- PROVIDER = made in Stripe itself
  reason text,
  provider_refund_id text unique,
  error text,
  attempts integer not null default 0,
  requested_by text,
  created_at timestamptz not null default now(),
  updated_at timestamptz not null default now(),
  unique (payment_id, reference)
);
create index if not exists refunds_pending_idx on pay.refunds (updated_at) where status = 'pending';

create table if not exists pay.provider_events (
  event_id text primary key,
  type text not null,
  account_id text,
  live boolean not null,
  received_at timestamptz not null default now(),
  processed_at timestamptz,
  error text
);

-- signed updates on their way to the apps, repeated until the app answers 2xx
create table if not exists pay.updates (
  id uuid primary key default gen_random_uuid(),
  app_id uuid not null references pay.apps(id) on delete cascade,
  payment_id uuid not null references pay.payments(id) on delete cascade,
  type text not null,
  attempts integer not null default 0,
  next_attempt_at timestamptz not null default now(),
  delivered_at timestamptz,
  gave_up_at timestamptz,
  last_error text,
  created_at timestamptz not null default now()
);
create index if not exists updates_due_idx on pay.updates (next_attempt_at) where delivered_at is null and gave_up_at is null;

-- our own team (the payments admin page). Rows are added by hand: see docs/PAYMENTS.md
create table if not exists pay.staff (
  auth_user_id uuid primary key,
  email text not null,
  name text,
  active boolean not null default true,
  created_at timestamptz not null default now()
);

create table if not exists pay.audit (
  id bigserial primary key,
  actor text not null,
  action text not null,
  target text,
  detail jsonb not null default '{}'::jsonb,
  created_at timestamptz not null default now()
);

do $$
declare t text;
begin
  foreach t in array array['apps', 'merchants', 'app_merchants', 'payments', 'refunds', 'provider_events', 'updates', 'staff', 'audit'] loop
    execute format('alter table pay.%I enable row level security', t);          -- no policies: nobody reads these directly
    execute format('revoke all on pay.%I from public, anon, authenticated', t);
  end loop;
end $$;

-- ---------------------------------------------------------------------------
-- helpers
-- ---------------------------------------------------------------------------
create or replace function pay.sha256(p text) returns text
language sql immutable set search_path = pay, extensions as $$ select encode(extensions.digest(p, 'sha256'), 'hex') $$;

create or replace function pay.log(p_actor text, p_action text, p_target text, p_detail jsonb default '{}'::jsonb) returns void
language sql security definer set search_path = pay as $$
  insert into pay.audit (actor, action, target, detail) values (coalesce(p_actor, 'system'), p_action, p_target, coalesce(p_detail, '{}'::jsonb));
$$;

-- One word for the admin page.
create or replace function pay.merchant_state(m pay.merchants) returns text
language sql immutable as $$
  select case
    when m.provider_account_id is null then 'NEW'
    when m.charges_enabled and m.payouts_enabled then 'READY'
    when not m.details_submitted then 'WAITING_FOR_OWNER'
    when jsonb_array_length(m.requirements) > 0 then 'MORE_NEEDED'
    else 'CHECKING' end;
$$;

create or replace function pay.can_charge(m pay.merchants) returns boolean
language sql immutable as $$ select m.accepting and m.charges_enabled and m.provider_account_id is not null $$;

create or replace function pay.merchant_json(m pay.merchants) returns jsonb
language sql stable set search_path = pay as $$
  select to_jsonb(m) - 'owner_link_hash' - 'owner_link_tries' || jsonb_build_object('state', pay.merchant_state(m), 'can_charge', pay.can_charge(m),
    'owner_link_open', m.owner_link_hash is not null and m.owner_link_expires_at > now());
$$;

-- What an app is told about a payment. Provider ids stay inside.
create or replace function pay.payment_json(p pay.payments) returns jsonb
language sql stable set search_path = pay as $$
  select jsonb_build_object(
    'payment_id', p.ref, 'status', p.status, 'pay_url', case when p.status = 'waiting' then p.pay_url end,
    'restaurant', (select slug from pay.merchants where id = p.merchant_id), 'amount', p.amount_cents, 'currency', p.currency,
    'reference', p.reference, 'mode', case when p.live then 'live' else 'test' end, 'reason', p.reason,
    'paid_amount', p.paid_cents, 'refunded_amount', p.refunded_cents, 'late', p.auto_refund is not null, 'card', p.card,
    'metadata', p.metadata, 'disputed', p.dispute is not null, 'dispute', p.dispute, 'expires_at', p.expires_at, 'paid_at', p.paid_at, 'created_at', p.created_at,
    'refunds', (select coalesce(jsonb_agg(jsonb_build_object('refund_id', r.ref, 'reference', r.reference, 'amount', r.amount_cents, 'status', r.status,
                  'source', lower(r.source), 'error', r.error) order by r.created_at), '[]'::jsonb) from pay.refunds r where r.payment_id = p.id));
$$;

create or replace function pay.notify(p_payment pay.payments, p_type text) returns void
language sql security definer set search_path = pay as $$
  insert into pay.updates (app_id, payment_id, type)
  select a.id, p_payment.id, p_type from pay.apps a where a.id = p_payment.app_id and a.update_url is not null;
$$;

-- ---------------------------------------------------------------------------
-- apps ask
-- ---------------------------------------------------------------------------
create or replace function public.pay_app_by_key(p_key text) returns jsonb
language sql stable security definer set search_path = pay as $$
  select jsonb_build_object('id', id, 'name', name, 'live', live) from pay.apps where key_hash = pay.sha256(p_key) and active;
$$;

-- Start a payment, or return the one already made for this reference. The same reference with a
-- different amount or restaurant is refused: it would be a different payment.
create or replace function public.pay_start(p_app_id uuid, p jsonb) returns jsonb
language plpgsql security definer set search_path = pay as $$
declare a pay.apps; m pay.merchants; x pay.payments; v_amount integer; v_cur text; v_ref text; v_exp timestamptz; v_fee integer; made boolean := false;
begin
  select * into a from pay.apps where id = p_app_id and active;
  if not found then raise exception 'unknown_app: This app has no access.'; end if;
  v_ref := btrim(coalesce(p ->> 'reference', ''));
  if length(v_ref) not between 1 and 120 then raise exception 'bad_request: reference is needed (1 to 120 characters).'; end if;
  if jsonb_typeof(p -> 'amount') is distinct from 'number' or (p ->> 'amount') !~ '^\d{1,8}$' then
    raise exception 'bad_request: amount must be a whole number of cents.';
  end if;
  v_amount := (p ->> 'amount')::int;
  if v_amount < 50 or v_amount > 5000000 then raise exception 'bad_request: amount must be between 50 and 5000000 cents.'; end if;

  select mm.* into m from pay.merchants mm join pay.app_merchants am on am.merchant_id = mm.id and am.app_id = a.id
   where mm.slug = p ->> 'restaurant' and mm.live = a.live;
  if not found then raise exception 'unknown_restaurant: This app has no restaurant called "%".', left(coalesce(p ->> 'restaurant', ''), 60); end if;
  v_cur := lower(coalesce(nullif(p ->> 'currency', ''), m.currency));
  if v_cur <> m.currency then raise exception 'bad_request: % is paid in %.', m.name, upper(m.currency); end if;

  perform pg_advisory_xact_lock(hashtextextended('pay:' || a.id || ':' || v_ref, 0));
  select * into x from pay.payments where app_id = a.id and reference = v_ref;
  if found then
    if x.amount_cents <> v_amount or x.merchant_id <> m.id then
      raise exception 'reference_used: This reference was already used for another payment.';
    end if;
  else
    if not pay.can_charge(m) then raise exception 'restaurant_not_ready: % can''t take card payments yet.', m.name; end if;
    v_exp := coalesce((p ->> 'expires_at')::timestamptz, now() + interval '30 minutes');
    if v_exp < now() + interval '1 minute' or v_exp > now() + interval '23 hours' then
      raise exception 'bad_request: expires_at must be between 1 minute and 23 hours from now.';
    end if;
    v_fee := least(round(v_amount * m.fee_percent / 100)::int + m.fee_fixed_cents, v_amount / 2);
    insert into pay.payments (app_id, merchant_id, live, reference, amount_cents, currency, fee_cents, description, customer_email, return_url, cancel_url,
      metadata, provider, provider_account_id, expires_at, provider_expires_at)
    values (a.id, m.id, a.live, v_ref, v_amount, v_cur, v_fee, left(nullif(btrim(p ->> 'description'), ''), 200), left(nullif(btrim(p ->> 'email'), ''), 200),
      p ->> 'return_url', coalesce(nullif(p ->> 'cancel_url', ''), p ->> 'return_url'),
      case when jsonb_typeof(p -> 'metadata') = 'object' and length((p -> 'metadata')::text) <= 2000 then p -> 'metadata' else '{}'::jsonb end,
      m.provider, m.provider_account_id, v_exp, greatest(v_exp, now() + interval '35 minutes'))      -- Stripe keeps a page open 30 minutes or more
    returning * into x;
    made := true;
  end if;
  return pay.payment_json(x) || jsonb_build_object('_new', made, '_row', to_jsonb(x), '_merchant', jsonb_build_object('name', m.name));
end $$;

create or replace function public.pay_page(p_ref text, p_session_id text, p_url text) returns jsonb
language plpgsql security definer set search_path = pay as $$
declare x pay.payments;
begin
  update pay.payments set provider_session_id = p_session_id, pay_url = p_url, updated_at = now() where ref = p_ref and status = 'waiting' returning * into x;
  if not found then select * into x from pay.payments where ref = p_ref; end if;
  return pay.payment_json(x);
end $$;

-- p_app_id null = the service itself
create or replace function public.pay_find(p_app_id uuid, p_ref text) returns jsonb
language sql stable security definer set search_path = pay as $$
  select pay.payment_json(x) || jsonb_build_object('_row', to_jsonb(x)) from pay.payments x where x.ref = p_ref and (p_app_id is null or x.app_id = p_app_id);
$$;

create or replace function public.pay_find_by_provider(p_account_id text, p_session_id text, p_payment_id text) returns jsonb
language sql stable security definer set search_path = pay as $$
  select pay.payment_json(x) || jsonb_build_object('_row', to_jsonb(x)) from pay.payments x
   where x.provider_account_id = p_account_id and ((p_session_id is not null and x.provider_session_id = p_session_id)
      or (p_payment_id is not null and x.provider_payment_id = p_payment_id))
   limit 1;
$$;

-- ---------------------------------------------------------------------------
-- the provider answers. p.state: open | paid | expired | failed. Safe to repeat, in any order.
-- ---------------------------------------------------------------------------
create or replace function public.pay_settle(p_ref text, p jsonb) returns jsonb
language plpgsql security definer set search_path = pay as $$
declare x pay.payments; v_state text := p ->> 'state'; v_paid integer; same boolean;
begin
  select * into x from pay.payments where ref = p_ref for update;
  if not found then raise exception 'unknown_payment: Payment not found.'; end if;
  update pay.payments set checked_at = now() where id = x.id;

  if v_state = 'paid' then
    if x.paid_at is not null then return pay.payment_json(x) || jsonb_build_object('_row', to_jsonb(x)); end if;    -- already known
    v_paid := (p ->> 'amount')::int;
    if v_paid is null or coalesce(p ->> 'payment_id', '') = '' then raise exception 'The provider said paid without an amount or a payment id.'; end if;
    same := v_paid = x.amount_cents and lower(coalesce(p ->> 'currency', '')) = x.currency;
    update pay.payments set
      status = case when same and x.status = 'waiting' then 'paid' when not same and x.status = 'waiting' then 'failed' else x.status end,
      reason = case when same and x.status = 'waiting' then null when not same then 'The amount paid did not match, so it is being refunded.' else x.reason end,
      auto_refund = case when not same then 'MISMATCH' when x.status <> 'waiting' then 'LATE' end,
      paid_cents = v_paid, paid_at = now(), provider_payment_id = p ->> 'payment_id', card = p -> 'card', updated_at = now()
     where id = x.id returning * into x;
    perform pay.notify(x, case when x.status = 'paid' then 'payment.paid' else 'payment.late' end);
  elsif v_state in ('expired', 'failed') and x.status = 'waiting' then
    update pay.payments set status = v_state, reason = left(coalesce(p ->> 'reason', case v_state when 'expired' then 'The payment page timed out.' else 'The payment did not go through.' end), 200),
      updated_at = now() where id = x.id returning * into x;
    perform pay.notify(x, 'payment.' || v_state);
  end if;
  return pay.payment_json(x) || jsonb_build_object('_row', to_jsonb(x));
end $$;

-- ---------------------------------------------------------------------------
-- refunds
-- ---------------------------------------------------------------------------
create or replace function pay.apply_refunds(p_payment uuid) returns pay.payments
language plpgsql security definer set search_path = pay as $$
declare x pay.payments; done integer; was integer;
begin
  select * into x from pay.payments where id = p_payment for update;
  was := x.refunded_cents;
  select coalesce(sum(amount_cents), 0) into done from pay.refunds where payment_id = x.id and status = 'succeeded';
  update pay.payments set refunded_cents = done, updated_at = now(),
    status = case when done >= coalesce(paid_cents, amount_cents) and done > 0 then 'refunded'
                  when status = 'refunded' then case when auto_refund = 'LATE' then 'expired' when auto_refund = 'MISMATCH' then 'failed' else 'paid' end   -- a refund bounced back
                  else status end
   where id = x.id returning * into x;
  if done <> was then perform pay.notify(x, 'payment.refunded'); end if;
  return x;
end $$;

-- Reserve a refund before the provider is asked. The same reference returns the same refund.
create or replace function public.pay_refund_start(p_app_id uuid, p_ref text, p_amount integer, p_reference text, p_reason text, p_source text, p_by text) returns jsonb
language plpgsql security definer set search_path = pay as $$
declare x pay.payments; r pay.refunds; v_left integer; v_amount integer;
begin
  select * into x from pay.payments where ref = p_ref and (p_app_id is null or app_id = p_app_id) for update;
  if not found then raise exception 'unknown_payment: Payment not found.'; end if;
  if length(btrim(coalesce(p_reference, ''))) not between 1 and 120 then raise exception 'bad_request: reference is needed (1 to 120 characters).'; end if;
  select * into r from pay.refunds where payment_id = x.id and reference = btrim(p_reference);
  if found then
    if p_amount is not null and p_amount <> r.amount_cents then raise exception 'reference_used: This reference was already used for another refund.'; end if;
  else
    if x.paid_at is null then raise exception 'not_paid: This payment was not paid, so there is nothing to refund.'; end if;
    v_left := x.paid_cents - (select coalesce(sum(amount_cents), 0) from pay.refunds where payment_id = x.id and status <> 'failed');
    v_amount := coalesce(p_amount, v_left);
    if v_left <= 0 then raise exception 'already_refunded: This payment is already refunded.'; end if;
    if v_amount <= 0 then raise exception 'bad_request: amount must be more than 0 cents.'; end if;
    if v_amount > v_left then raise exception 'too_much: Only % cents are left to refund.', v_left; end if;
    insert into pay.refunds (payment_id, reference, amount_cents, reason, source, requested_by)
    values (x.id, btrim(p_reference), v_amount, left(p_reason, 200), coalesce(p_source, 'APP'), p_by) returning * into r;
  end if;
  return jsonb_build_object('refund', to_jsonb(r), 'payment', to_jsonb(x));
end $$;

create or replace function public.pay_refund_result(p_refund_id uuid, p_status text, p_provider_refund_id text, p_error text) returns jsonb
language plpgsql security definer set search_path = pay as $$
declare r pay.refunds; x pay.payments;
begin
  select payment_id into r.payment_id from pay.refunds where id = p_refund_id;
  if not found then raise exception 'unknown_refund: Refund not found.'; end if;
  perform 1 from pay.payments where id = r.payment_id for update;
  update pay.refunds set status = p_status, provider_refund_id = coalesce(p_provider_refund_id, provider_refund_id), error = left(p_error, 300),
    attempts = attempts + 1, updated_at = now()
   where id = p_refund_id returning * into r;
  x := pay.apply_refunds(r.payment_id);
  if p_status = 'failed' then perform pay.notify(x, 'payment.refund_failed'); end if;
  return jsonb_build_object('refund_id', r.ref, 'reference', r.reference, 'amount', r.amount_cents, 'status', r.status, 'error', r.error, 'payment', pay.payment_json(x));
end $$;

-- What the provider lists for a payment is the truth: also picks up refunds made in Stripe itself.
create or replace function public.pay_refund_sync(p_ref text, p_refunds jsonb) returns jsonb
language plpgsql security definer set search_path = pay as $$
declare x pay.payments; e jsonb; r pay.refunds; v_status text; bounced boolean := false;
begin
  select * into x from pay.payments where ref = p_ref for update;
  if not found then raise exception 'unknown_payment: Payment not found.'; end if;
  for e in select value from jsonb_array_elements(coalesce(p_refunds, '[]'::jsonb)) loop
    v_status := e ->> 'status';
    r := null;
    select * into r from pay.refunds where payment_id = x.id and (provider_refund_id = e ->> 'id' or ref = e ->> 'refund_ref') order by (provider_refund_id = e ->> 'id') desc nulls last limit 1;
    if r.id is null then
      insert into pay.refunds (payment_id, reference, amount_cents, status, source, provider_refund_id, reason, error)
      values (x.id, 'provider:' || (e ->> 'id'), (e ->> 'amount')::int, v_status, 'PROVIDER', e ->> 'id', 'Refunded in Stripe', e ->> 'error');
    elsif r.status <> v_status or r.provider_refund_id is null then
      bounced := bounced or (v_status = 'failed' and r.status <> 'failed');
      update pay.refunds set status = v_status, provider_refund_id = e ->> 'id', error = e ->> 'error', updated_at = now() where id = r.id;
    end if;
  end loop;
  x := pay.apply_refunds(x.id);
  if bounced then perform pay.notify(x, 'payment.refund_failed'); end if;
  return pay.payment_json(x);
end $$;

create or replace function public.pay_dispute(p_ref text, p_dispute jsonb) returns jsonb
language plpgsql security definer set search_path = pay as $$
declare x pay.payments;
begin
  update pay.payments set dispute = p_dispute, updated_at = now() where ref = p_ref and dispute is distinct from p_dispute returning * into x;
  if found then perform pay.notify(x, 'payment.disputed'); end if;
  return jsonb_build_object('ok', true);
end $$;

-- ---------------------------------------------------------------------------
-- provider events: handled once, but tried again if handling failed
-- ---------------------------------------------------------------------------
create or replace function public.pay_event_start(p_event_id text, p_type text, p_account_id text, p_live boolean) returns boolean
language plpgsql security definer set search_path = pay as $$
begin
  insert into pay.provider_events (event_id, type, account_id, live) values (p_event_id, p_type, p_account_id, p_live) on conflict (event_id) do nothing;
  return exists (select 1 from pay.provider_events where event_id = p_event_id and processed_at is null);
end $$;

create or replace function public.pay_event_done(p_event_id text, p_error text) returns void
language sql security definer set search_path = pay as $$
  update pay.provider_events set processed_at = case when p_error is null then now() end, error = left(p_error, 300) where event_id = p_event_id;
$$;

-- ---------------------------------------------------------------------------
-- signed updates to the apps
-- ---------------------------------------------------------------------------
create or replace function public.pay_updates_claim(p_limit integer default 20) returns jsonb
language plpgsql security definer set search_path = pay as $$
declare out jsonb;
begin
  with due as (
    select id from pay.updates where delivered_at is null and gave_up_at is null and next_attempt_at <= now()
     order by next_attempt_at limit greatest(1, least(p_limit, 50)) for update skip locked
  ), c as (
    update pay.updates u set attempts = u.attempts + 1, next_attempt_at = now() + interval '1 minute' from due where u.id = due.id returning u.*
  )
  select coalesce(jsonb_agg(jsonb_build_object('id', c.id, 'type', c.type, 'attempts', c.attempts, 'created_at', c.created_at, 'url', a.update_url,
      'secret', (select decrypted_secret from vault.decrypted_secrets d where d.id = a.signing_secret_id), 'payment', pay.payment_json(x)) order by c.created_at), '[]'::jsonb)
    into out from c join pay.apps a on a.id = c.app_id join pay.payments x on x.id = c.payment_id;
  return out;
end $$;

-- waits 1, 2, 4 … up to 60 minutes between tries, and gives up after about three days
create or replace function public.pay_update_result(p_id uuid, p_ok boolean, p_error text) returns void
language sql security definer set search_path = pay as $$
  update pay.updates set delivered_at = case when p_ok then now() end, last_error = case when p_ok then null else left(p_error, 300) end,
    next_attempt_at = now() + make_interval(mins => least(60, power(2, least(attempts, 7) - 1)::int)),
    gave_up_at = case when not p_ok and created_at < now() - interval '3 days' then now() end
   where id = p_id and delivered_at is null;
$$;

-- ---------------------------------------------------------------------------
-- the minute job: pages that ran out of time, money that must go back, refunds still waiting
-- ---------------------------------------------------------------------------
create or replace function public.pay_due() returns jsonb
language sql stable security definer set search_path = pay as $$
  select jsonb_build_object(
    'expired', (select coalesce(jsonb_agg(ref), '[]'::jsonb) from (select ref from pay.payments where status = 'waiting' and expires_at <= now()
                  and (checked_at is null or checked_at < now() - interval '50 seconds') order by expires_at limit 25) q),
    'auto_refunds', (select coalesce(jsonb_agg(ref), '[]'::jsonb) from (select x.ref from pay.payments x where x.auto_refund is not null and x.status <> 'refunded'
                  and not exists (select 1 from pay.refunds r where r.payment_id = x.id) and x.paid_at > now() - interval '3 days' limit 25) q),
    'refunds', (select coalesce(jsonb_agg(jsonb_build_object('id', q.id, 'ref', q.ref)), '[]'::jsonb) from (select r.id, x.ref from pay.refunds r join pay.payments x on x.id = r.payment_id
                  where r.status = 'pending' and r.updated_at < now() - (case when r.attempts < 5 then interval '1 minute' else interval '1 hour' end) order by r.updated_at limit 25) q));
$$;

create or replace function pay.tick() returns void
language plpgsql security definer set search_path = pay as $$
declare url text; tok text;
begin
  if not exists (select 1 from pay.payments where status = 'waiting' and expires_at <= now())
     and not exists (select 1 from pay.payments where auto_refund is not null and status <> 'refunded')
     and not exists (select 1 from pay.refunds where status = 'pending')
     and not exists (select 1 from pay.updates where delivered_at is null and gave_up_at is null and next_attempt_at <= now()) then return; end if;
  select decrypted_secret into url from vault.decrypted_secrets where name = 'platform:functions_url';
  select decrypted_secret into tok from vault.decrypted_secrets where name = 'platform:internal_token';
  if url is null or tok is null then return; end if;
  perform net.http_post(url := rtrim(url, '/') || '/pay/tick', body := '{}'::jsonb,
    headers := jsonb_build_object('Content-Type', 'application/json', 'x-internal-token', tok), timeout_milliseconds := 25000);
end $$;

do $$
begin
  perform cron.unschedule(jobid) from cron.job where jobname in ('pay-tick', 'pay-tidy');
  perform cron.schedule('pay-tick', '* * * * *', 'select pay.tick()');
  perform cron.schedule('pay-tidy', '40 9 * * *', $c$delete from pay.provider_events where received_at < now() - interval '60 days'; delete from pay.updates where delivered_at < now() - interval '60 days'$c$);
end $$;

-- ---------------------------------------------------------------------------
-- our team's admin page
-- ---------------------------------------------------------------------------
create or replace function public.pay_staff(p_user_id uuid) returns jsonb
language sql stable security definer set search_path = pay as $$
  select jsonb_build_object('id', auth_user_id, 'email', email, 'name', name) from pay.staff where auth_user_id = p_user_id and active;
$$;

-- Run by hand in the SQL editor: select pay.add_staff('person@company.com');
create or replace function pay.add_staff(p_email text, p_name text default null) returns text
language plpgsql security definer set search_path = pay as $$
declare u uuid;
begin
  select id into u from auth.users where lower(email) = lower(btrim(p_email)) and email_confirmed_at is not null;
  if u is null then raise exception 'No confirmed login for %. Add it first in Supabase → Authentication → Users → Add user.', p_email; end if;
  insert into pay.staff (auth_user_id, email, name) values (u, lower(btrim(p_email)), p_name)
  on conflict (auth_user_id) do update set active = true, email = excluded.email, name = coalesce(excluded.name, pay.staff.name);
  perform pay.log('sql', 'staff.add', lower(btrim(p_email)));
  return 'Added ' || lower(btrim(p_email));
end $$;
create or replace function pay.remove_staff(p_email text) returns text
language plpgsql security definer set search_path = pay as $$
begin
  update pay.staff set active = false where email = lower(btrim(p_email));
  if not found then raise exception '% is not on the team.', p_email; end if;
  perform pay.log('sql', 'staff.remove', lower(btrim(p_email)));
  return 'Removed ' || lower(btrim(p_email));
end $$;

create or replace function public.pay_admin_home(p_live boolean) returns jsonb
language sql stable security definer set search_path = pay as $$
  select jsonb_build_object(
    'merchants', (select coalesce(jsonb_agg(pay.merchant_json(m) || jsonb_build_object(
        'paid_30d_cents', (select coalesce(sum(paid_cents - refunded_cents), 0) from pay.payments x where x.merchant_id = m.id and x.paid_at > now() - interval '30 days'),
        'apps', (select coalesce(jsonb_agg(a.name order by a.name), '[]'::jsonb) from pay.app_merchants am join pay.apps a on a.id = am.app_id where am.merchant_id = m.id))
        order by m.name), '[]'::jsonb) from pay.merchants m where m.live = p_live),
    'apps', (select coalesce(jsonb_agg(jsonb_build_object('id', a.id, 'name', a.name, 'active', a.active, 'key_hint', a.key_hint, 'update_url', a.update_url,
        'merchants', (select coalesce(jsonb_agg(am.merchant_id), '[]'::jsonb) from pay.app_merchants am where am.app_id = a.id),
        'updates_waiting', (select count(*) from pay.updates u where u.app_id = a.id and u.delivered_at is null and u.attempts > 0),
        'update_error', (select last_error from pay.updates u where u.app_id = a.id and u.delivered_at is null and u.last_error is not null order by u.created_at desc limit 1))
        order by a.name), '[]'::jsonb) from pay.apps a where a.live = p_live),
    'attention', jsonb_build_object(
      'disputes', (select coalesce(jsonb_agg(jsonb_build_object('payment_id', x.ref, 'restaurant', m.name, 'amount', x.amount_cents, 'currency', x.currency, 'dispute', x.dispute, 'account', x.provider_account_id)
                    order by x.dispute ->> 'due_by'), '[]'::jsonb) from pay.payments x join pay.merchants m on m.id = x.merchant_id
                    where x.live = p_live and x.dispute is not null and coalesce(x.dispute ->> 'status', '') not in ('won', 'lost', 'warning_closed', 'prevented')),
      'refund_failures', (select coalesce(jsonb_agg(jsonb_build_object('payment_id', x.ref, 'restaurant', m.name, 'amount', r.amount_cents, 'currency', x.currency, 'error', r.error) order by r.updated_at desc), '[]'::jsonb)
                    from pay.refunds r join pay.payments x on x.id = r.payment_id join pay.merchants m on m.id = x.merchant_id
                    where x.live = p_live and r.status = 'failed' and r.updated_at > now() - interval '30 days' and x.status <> 'refunded')),
    'last_event_at', (select max(received_at) from pay.provider_events where live = p_live));
$$;

create or replace function public.pay_admin_payments(p_live boolean, p_merchant_id uuid default null, p_search text default null, p_before timestamptz default null) returns jsonb
language sql stable security definer set search_path = pay as $$
  select coalesce(jsonb_agg(q.j order by q.created_at desc), '[]'::jsonb) from (
    select pay.payment_json(x) || jsonb_build_object('restaurant_name', m.name, 'app', a.name, 'account', x.provider_account_id, 'provider_payment_id', x.provider_payment_id,
             'description', x.description, 'fee', x.fee_cents) as j, x.created_at
      from pay.payments x join pay.merchants m on m.id = x.merchant_id join pay.apps a on a.id = x.app_id
     where x.live = p_live and (p_merchant_id is null or x.merchant_id = p_merchant_id) and (p_before is null or x.created_at < p_before)
       and (coalesce(p_search, '') = '' or x.ref = p_search or x.reference = p_search or x.provider_payment_id = p_search or x.customer_email ilike p_search
            or x.description ilike '%' || replace(replace(p_search, '%', ''), '_', '\_') || '%')
     order by x.created_at desc limit 50) q;
$$;

create or replace function public.pay_admin_merchant_add(p_actor text, p_live boolean, p jsonb) returns jsonb
language plpgsql security definer set search_path = pay as $$
declare m pay.merchants; v_slug text; n integer := 1;
begin
  if length(btrim(coalesce(p ->> 'name', ''))) < 2 then raise exception 'bad_request: Enter the restaurant''s name.'; end if;
  if coalesce(p ->> 'owner_email', '') !~ '^[^@\s]+@[^@\s]+\.[^@\s]+$' then raise exception 'bad_request: Enter the owner''s email.'; end if;
  v_slug := btrim(left(regexp_replace(lower(btrim(p ->> 'name')), '[^a-z0-9]+', '-', 'g'), 40), '-');
  if length(v_slug) < 3 then v_slug := 'restaurant-' || v_slug || substr(md5(random()::text), 1, 4); end if;
  perform pg_advisory_xact_lock(hashtext('pay:slug'));
  while exists (select 1 from pay.merchants where slug = v_slug || case when n > 1 then '-' || n else '' end and live = p_live) loop n := n + 1; end loop;
  insert into pay.merchants (slug, name, live, owner_name, owner_email, accepting)
  values (v_slug || case when n > 1 then '-' || n else '' end, btrim(p ->> 'name'), p_live, nullif(btrim(p ->> 'owner_name'), ''), lower(btrim(p ->> 'owner_email')),
    not p_live)                                     -- a real restaurant starts switched off
  returning * into m;
  perform pay.log(p_actor, 'merchant.add', m.slug, jsonb_build_object('live', p_live));
  return pay.merchant_json(m);
end $$;

create or replace function public.pay_merchant(p_id uuid) returns jsonb
language sql stable security definer set search_path = pay as $$ select pay.merchant_json(m) from pay.merchants m where m.id = p_id $$;

create or replace function public.pay_merchant_account(p_id uuid, p_account_id text) returns jsonb
language plpgsql security definer set search_path = pay as $$
declare m pay.merchants;
begin
  update pay.merchants set provider_account_id = p_account_id, updated_at = now() where id = p_id and (provider_account_id is null or provider_account_id = p_account_id) returning * into m;
  if not found then raise exception 'This restaurant already has another account.'; end if;
  return pay.merchant_json(m);
end $$;

-- the provider's word on an account; closes the owner link once the form is done
create or replace function public.pay_merchant_sync(p_account_id text, p jsonb) returns jsonb
language plpgsql security definer set search_path = pay as $$
declare m pay.merchants;
begin
  update pay.merchants set details_submitted = (p ->> 'details_submitted')::boolean, charges_enabled = (p ->> 'charges_enabled')::boolean,
    payouts_enabled = (p ->> 'payouts_enabled')::boolean, requirements = coalesce(p -> 'requirements', '[]'::jsonb), disabled_reason = p ->> 'disabled_reason',
    currency = coalesce(nullif(lower(p ->> 'currency'), ''), currency),
    owner_link_hash = case when (p ->> 'details_submitted')::boolean and jsonb_array_length(coalesce(p -> 'requirements', '[]'::jsonb)) = 0 then null else owner_link_hash end,
    checked_at = now(), updated_at = now()
   where provider_account_id = p_account_id returning * into m;
  if not found then return null; end if;
  return pay.merchant_json(m);
end $$;

create or replace function public.pay_admin_merchant_save(p_actor text, p_id uuid, p jsonb) returns jsonb
language plpgsql security definer set search_path = pay as $$
declare m pay.merchants;
begin
  select * into m from pay.merchants where id = p_id for update;
  if not found then raise exception 'bad_request: Restaurant not found.'; end if;
  if (p ->> 'accepting')::boolean and not m.charges_enabled then raise exception 'bad_request: % isn''t ready yet. The owner has to finish the form first.', m.name; end if;
  update pay.merchants set accepting = coalesce((p ->> 'accepting')::boolean, accepting), name = coalesce(nullif(btrim(p ->> 'name'), ''), name),
    owner_name = coalesce(nullif(btrim(p ->> 'owner_name'), ''), owner_name), owner_email = coalesce(nullif(lower(btrim(p ->> 'owner_email')), ''), owner_email),
    fee_percent = coalesce((p ->> 'fee_percent')::numeric, fee_percent), fee_fixed_cents = coalesce((p ->> 'fee_fixed_cents')::int, fee_fixed_cents), updated_at = now()
   where id = m.id returning * into m;
  perform pay.log(p_actor, 'merchant.save', m.slug, p);
  return pay.merchant_json(m);
end $$;

-- Owner page links: made by staff, work for 7 days, need the owner's email, close after 5 wrong tries.
create or replace function public.pay_admin_owner_link(p_actor text, p_id uuid, p_token_hash text) returns jsonb
language plpgsql security definer set search_path = pay as $$
declare m pay.merchants;
begin
  update pay.merchants set owner_link_hash = p_token_hash, owner_link_expires_at = now() + interval '7 days', owner_link_tries = 0, updated_at = now()
   where id = p_id and provider_account_id is not null returning * into m;
  if not found then raise exception 'bad_request: Create the restaurant''s account first.'; end if;
  perform pay.log(p_actor, 'merchant.owner_link', m.slug);
  return pay.merchant_json(m);
end $$;

create or replace function public.pay_owner_open(p_token text, p_email text) returns jsonb
language plpgsql security definer set search_path = pay as $$
declare m pay.merchants;
begin
  select * into m from pay.merchants where owner_link_hash = pay.sha256(p_token) for update;
  if not found or m.owner_link_expires_at < now() or m.owner_link_tries >= 5 then
    return jsonb_build_object('ok', false, 'error', 'This link has ended. Ask us for a new one.');
  end if;
  if p_email is null then return jsonb_build_object('ok', true, 'restaurant', m.name, 'need_email', true); end if;
  if lower(btrim(p_email)) is distinct from m.owner_email then
    update pay.merchants set owner_link_tries = owner_link_tries + 1 where id = m.id;
    return jsonb_build_object('ok', false, 'error', 'That isn''t the email we have for this restaurant.');
  end if;
  return jsonb_build_object('ok', true, 'restaurant', m.name, 'merchant_id', m.id, 'account_id', m.provider_account_id, 'live', m.live, 'state', pay.merchant_state(m));
end $$;

create or replace function public.pay_admin_app_save(p_actor text, p_live boolean, p jsonb) returns jsonb
language plpgsql security definer set search_path = pay, extensions as $$
declare a pay.apps; v_key text; v_secret text; sid uuid;
begin
  if nullif(p ->> 'id', '') is null then
    v_key := 'pay_' || case when p_live then 'live' else 'test' end || '_' || encode(extensions.gen_random_bytes(24), 'hex');
    v_secret := 'paysig_' || encode(extensions.gen_random_bytes(24), 'hex');
    sid := vault.create_secret(v_secret, 'pay:app:' || gen_random_uuid(), 'Payment service: signs updates to an app');
    insert into pay.apps (name, live, key_hash, key_hint, update_url, signing_secret_id)
    values (btrim(p ->> 'name'), p_live, pay.sha256(v_key), '…' || right(v_key, 4), nullif(btrim(p ->> 'update_url'), ''), sid) returning * into a;
    perform pay.log(p_actor, 'app.add', a.name, jsonb_build_object('live', p_live));
  else
    select * into a from pay.apps where id = (p ->> 'id')::uuid and live = p_live for update;
    if not found then raise exception 'bad_request: App not found.'; end if;
    if (p ->> 'new_key')::boolean then
      v_key := 'pay_' || case when p_live then 'live' else 'test' end || '_' || encode(extensions.gen_random_bytes(24), 'hex');
      update pay.apps set key_hash = pay.sha256(v_key), key_hint = '…' || right(v_key, 4) where id = a.id;
    end if;
    update pay.apps set update_url = case when p ? 'update_url' then nullif(btrim(p ->> 'update_url'), '') else update_url end,
      active = coalesce((p ->> 'active')::boolean, active), updated_at = now() where id = a.id returning * into a;
    perform pay.log(p_actor, 'app.save', a.name, p - 'id');
  end if;
  if jsonb_typeof(p -> 'merchants') = 'array' then
    delete from pay.app_merchants where app_id = a.id;
    insert into pay.app_merchants (app_id, merchant_id)
    select a.id, m.id from pay.merchants m where m.live = p_live and m.id in (select value::uuid from jsonb_array_elements_text(p -> 'merchants'));
  end if;
  return jsonb_build_object('id', a.id, 'name', a.name, 'access_key', v_key, 'signing_secret', v_secret);      -- shown once
end $$;

-- The demo shop: an app that is not PCD, in test mode only. Its key goes straight to the vault.
create or replace function public.pay_admin_demo_setup(p_actor text) returns jsonb
language plpgsql security definer set search_path = pay as $$
declare a pay.apps; r jsonb; sid uuid; ids jsonb;
begin
  select coalesce(jsonb_agg(id), '[]'::jsonb) into ids from pay.merchants where not live;
  select * into a from pay.apps where name = 'Demo shop' and not live;
  if found then r := public.pay_admin_app_save(p_actor, false, jsonb_build_object('id', a.id, 'new_key', true, 'active', true, 'merchants', ids));
  else r := public.pay_admin_app_save(p_actor, false, jsonb_build_object('name', 'Demo shop', 'merchants', ids)); end if;
  select id into sid from vault.secrets where name = 'demo-shop:access_key';
  if sid is null then perform vault.create_secret(r ->> 'access_key', 'demo-shop:access_key', 'Demo shop: payment service access key');
  else perform vault.update_secret(sid, r ->> 'access_key'); end if;
  return jsonb_build_object('ok', true, 'restaurants', jsonb_array_length(ids));
end $$;

create or replace function public.demo_shop_config() returns jsonb
language sql stable security definer set search_path = pay as $$
  select jsonb_build_object('access_key', (select decrypted_secret from vault.decrypted_secrets where name = 'demo-shop:access_key'),
    'restaurants', (select coalesce(jsonb_agg(jsonb_build_object('id', m.slug, 'name', m.name) order by m.name), '[]'::jsonb)
       from pay.app_merchants am join pay.apps a on a.id = am.app_id join pay.merchants m on m.id = am.merchant_id
      where a.name = 'Demo shop' and not a.live and pay.can_charge(m)));
$$;

create or replace function public.pay_log(p_actor text, p_action text, p_target text, p_detail jsonb default '{}'::jsonb) returns void
language sql security definer set search_path = pay as $$ select pay.log(p_actor, p_action, p_target, p_detail) $$;

-- ---------------------------------------------------------------------------
-- only the service role (the Edge Functions) may call any of this
-- ---------------------------------------------------------------------------
revoke execute on all functions in schema pay from public, anon, authenticated;
do $$
declare f regprocedure;
begin
  for f in select p.oid::regprocedure from pg_proc p join pg_namespace n on n.oid = p.pronamespace
            where n.nspname = 'public' and (p.proname ~ '^pay_' or p.proname = 'demo_shop_config') loop
    execute format('revoke execute on function %s from public, anon, authenticated', f);
    execute format('grant execute on function %s to service_role', f);
  end loop;
end $$;
