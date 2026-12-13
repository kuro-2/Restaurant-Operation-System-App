---
name: build-qsr-sprint
description: Plan and execute one QSR platform sprint item end to end (schema → RPC → tests → Flutter UI → docs) while keeping tenant isolation, cents-only money, immutable ledgers, Toast rules and WCAG 2.2 AA intact.
---

# Build a QSR sprint item

1. **Frame** — Restate the item as a user story for one persona (guest, member, kitchen staff,
   shift lead, store manager, brand HQ). List the tables and RPCs it touches.
2. **Read rules** — `.agents/rules/database-rls.md`, `toast-pos-protocol.md`, `flutter-design-tokens.md`.
3. **Schema** — New migration file `supabase/migrations/<UTC timestamp>_<slug>.sql`.
   Tenant tables: `brand_id`, `UNIQUE (brand_id, id)`, composite FKs, `call app.enable_brand_rls(...)`.
4. **RPC** — Security-definer function in `public`, identity resolved first, explicit grants.
5. **Gate test** — Extend `supabase/tests/functional_and_rls_test.sql` with a positive check and a
   cross-brand negative check. Run it; it must end with `ALL CHECKS PASSED`.
6. **Contracts** — Add/extend the model + repository method in `packages/api_contracts`.
7. **UI** — Build the screen in `apps/<app>/lib/features/<feature>/` with tokens only, 44/48 targets,
   semantics, reduce-motion, light + dark. Match `design_system/` references.
8. **Verify** — `flutter analyze`, package tests, run on a device or Chrome; walk the happy path and one
   failure path (sold out, POS offline, payment declined, cross-brand).
9. **Review** — Ask the `qsr-reviewer` subagent to review the diff.
10. **Document** — Update `TESTING.md` steps for anything user-visible.
