# AGENTS.md — QSR Platform (Pip's pilot brand)

Single source of truth for every coding agent (Claude Code, Codex, Gemini, Cursor). Keep under 200 lines.
`CLAUDE.md` imports this file. Path-scoped detail lives in `.agents/rules/*.md`.

## What this repo is
White-label quick-service-restaurant ordering platform:
- `apps/customer_mobile` — guest + member ordering app (Flutter, iOS/Android/Web)
- `apps/operator_mobile` — restaurant app: kitchen board, rush controls, menu/86, offers, refunds, POS health, branding
- `packages/design_tokens_kit` — DTCG 2025.10 tokens → `ThemeExtension`, WCAG contrast auditor, mascot + food art
- `packages/toast_modifier_engine` — pure-Dart modifier pricing/validation (mirrors `app.eval_selections`)
- `packages/payment_port` — `PaymentGatewayPort` + `MockPaymentAdapter` (OTHER tender)
- `packages/api_contracts` — typed models + Supabase repositories shared by both apps
- `supabase/` — schema (51 tables), RLS, RPC "BFF", seed, Edge Functions, SQL gate tests
- `services/core_api` — Toast gateway reference logic (TypeScript, node:test)
- `services/realtime_edge` — optional self-hosted webhook ingress (Go)
- `white_label/brands/<brand>` — per-brand config, store listing, deep-link files
- `design_system/` — the approved Pip's design system (tokens, components, screen references). Read-only.

## Architecture decisions (do not relitigate)
- Supabase is the backend. The NestJS BFF in the plan is implemented as `SECURITY DEFINER` Postgres
  functions in `public` (callable via PostgREST `/rest/v1/rpc/*`); internals live in schema `app`.
- Supabase Realtime replaces the Go WebSocket fan-out. Tables published: orders, order_status_events,
  stores, catalog_item_overlays, customer_support_tickets.
- Toast POS is simulated in `app.pos_handoff` until partner credentials exist. Real Toast calls must go
  through an Edge Function that uses `services/core_api` token-cache rules.
- Payments go through the payment service (`supabase/functions/pay`, schema `pay`), which knows nothing about
  orders or Toast; apps plug in with `_shared/pay_client.ts` (`docs/PAYMENTS.md`). `pcd-pay` is PCD's plug.
  The Toast checkout (`toast-checkout`) is parked, not removed: don't delete it.

## Non-negotiable invariants
1. **Tenant isolation**: every tenant table has `brand_id`, `UNIQUE (brand_id, id)`, composite FKs
   `(brand_id, x_id)`, `ENABLE` + `FORCE ROW LEVEL SECURITY`. Service roles are `NOBYPASSRLS` and use
   `SET LOCAL app.current_brand_id`. Never add a table without `call app.enable_brand_rls('<table>')`.
2. **Money is integer cents** (`*_cents integer`). Never floats. Points are integers.
3. **Immutable ledgers**: `loyalty_ledger_entries`, `gift_card_ledger_entries`, `customer_consent_ledger`,
   `privacy_erasure_and_audit_logs` are append-only (grants revoked + `app.forbid_mutation` trigger).
   Corrections are new compensating rows (`REVERSE`, `OPERATOR_ADJUST`, …) with an `idempotency_key`.
4. **Idempotency**: `place_order` requires `idempotency_key`; replays return the original order.
5. **Toast rules**: OAuth token cached 24 h, refreshed in its final 60 s; webhook = Base64 HMAC-SHA256,
   ±5 min drift, 2 MB cap; stock `quantity <= 0` ⇒ `OUT_OF_STOCK`; `max_future_schedule_days <= 7`;
   `openedDate = promisedDate`; immediate capture; 7 loyalty transaction types; unknown account ⇒
   HTTP 404 `ERROR_ACCOUNT_INVALID`; business day cuts off at 4 AM store-local; refunds are dual
   (PSP refund + Toast void/refund, same business date ⇒ void).
6. **Accessibility (WCAG 2.2 AA)**: text contrast ≥ 4.5:1, UI/graphics ≥ 3:1, targets ≥ 44 pt / 48 dp,
   respect `MediaQuery.disableAnimations` (reduce motion), semantic labels on icon-only buttons.
7. **Design tokens only**: UI code reads colors/spacing/radii from `context.qsr` (`QsrTokens`).
   No raw `Color(0x…)` in `apps/*/lib/features/**`.
8. **Flutter imports**: use `package:material_ui/material_ui.dart` / `package:cupertino_ui/cupertino_ui.dart`.
   `package:flutter/material.dart` is deprecated in Flutter 3.50 — the PreToolUse hook blocks it.
9. **Secrets**: never commit `.env*`, service-role keys, signing material, or DB passwords.
   Only the Supabase *publishable* key may appear in client config.

## Commands
```bash
# Flutter (workspace root)
flutter pub get
flutter analyze
flutter test packages/toast_modifier_engine packages/design_tokens_kit
flutter run -d chrome --target apps/customer_mobile/lib/main.dart   # or cd apps/customer_mobile && flutter run

# Database (needs DATABASE_URL for the Supabase project)
supabase db push --db-url "$DATABASE_URL"
psql "$DATABASE_URL" -f supabase/seed.sql
psql "$DATABASE_URL" -v ON_ERROR_STOP=1 -f supabase/tests/functional_and_rls_test.sql   # must print ALL CHECKS PASSED

# Edge functions / services
deno test supabase/functions/_shared/toast_signature_test.ts
(cd services/core_api && npm test)
(cd services/realtime_edge && go test ./...)
```

## Workflow for a change
1. Read the matching rule in `.agents/rules/` (database, Toast protocol, Flutter tokens).
2. Schema change ⇒ new timestamped file in `supabase/migrations/` (never edit an applied migration),
   update `supabase/tests/functional_and_rls_test.sql`, run it against the project.
3. New RPC ⇒ `security definer set search_path = public, app`, resolve the caller with
   `app.require_operator` / `app.current_customer_id`, then `revoke … from public, anon` and grant explicitly.
4. UI change ⇒ tokens only, 44/48 targets, semantics, reduce-motion, light + dark.
5. Run the commands above; the `qsr-reviewer` subagent reviews diffs touching money, RLS, or Toast.

## Definition of done
- `flutter analyze` clean; package tests green; SQL gate prints `ALL CHECKS PASSED`.
- No new raw colors, no float money, no ledger UPDATE/DELETE, no cross-brand reads.
- `TESTING.md` updated if a user-visible flow changed.
