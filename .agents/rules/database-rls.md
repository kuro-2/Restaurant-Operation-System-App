---
trigger: model_decision
description: Apply when creating or changing anything under supabase/ (migrations, RLS policies, RPC functions, seed, SQL tests) or any query that reads tenant data.
globs: ["supabase/**/*.sql"]
---

# Database & RLS rules

## Every tenant table
```sql
create table public.example (
  id uuid primary key default gen_random_uuid(),
  brand_id uuid not null references brands(id),
  store_id uuid,
  amount_cents integer not null check (amount_cents >= 0),
  created_at timestamptz not null default now(),
  unique (brand_id, id),
  foreign key (brand_id, store_id) references stores (brand_id, id)
);
call app.enable_brand_rls('example');   -- ENABLE + FORCE RLS, worker-role policy, grants
```
- Composite FKs always include `brand_id` so a row can never point at another brand's parent.
- Client-facing policies go in a new migration; reuse `app.is_operator(brand, store, min_role)`,
  `app.current_customer_id(brand)`, `app.current_brand_id()`.
- Anonymous catalog reads are scoped by the `x-brand-id` request header via `app.current_brand_id()`.

## Roles
- `qsr_app_user`, `qsr_webhook_ingestor`, `qsr_outbox_worker`: `NOBYPASSRLS`, must run
  `select app.set_brand('<uuid>')` (SET LOCAL app.current_brand_id) at the start of every transaction.
- `anon` / `authenticated` get `SELECT` only where a policy exists; all writes go through RPCs.

## RPC functions (the BFF)
- `language plpgsql security definer set search_path = public, app` (add `extensions` if you hash).
- First statement resolves identity: `app.require_operator(brand, store, 'SHIFT_LEAD')` or
  `app.current_customer_id(brand)` / `app.guest_from_token(brand, token)`.
- End the migration with `revoke execute … from public, anon;` then explicit `grant execute … to …`.
- Raise human-readable messages: they are shown to users verbatim.

## Ledgers (append-only)
Never `UPDATE`/`DELETE`: `loyalty_ledger_entries`, `gift_card_ledger_entries`, `customer_consent_ledger`,
`privacy_erasure_and_audit_logs`. Post compensating entries through `app.loyalty_post(...)` with a unique
`idempotency_key` (`hold:`, `commit:`, `release:`, `signup:`, `earn:` prefixes are taken).

## Tests
Add a check to `supabase/tests/functional_and_rls_test.sql` for every new RPC and every new policy,
including a negative cross-brand check. The script runs in a transaction and rolls back.
