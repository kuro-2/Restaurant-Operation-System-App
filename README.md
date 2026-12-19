# Pip's: white-label QSR ordering platform

A quick-service restaurant platform built from the *QSR Platform Master Implementation Plan*, using the approved Pip's design system.

- **Prime Concepts Detroit** (`apps/customer_mobile`) is the customer app for iOS, Android and Web, built from the PCD design. Features:
  - Home reel of the restaurants, Reserve and My Reservations (add to calendar, cancel, "I've arrived").
  - Carry out and delivery with live status, gift cards, and nutrition on menus.
  - The Cut, the members-only club: sign-in, member card, points gauge, benefits and table card.
  - Wallet: dining check, flip card with member code, Scan Receipt to Pay, credits and gift cards.
  - Member Profile with family, dietary needs and preferences; guest versions of The Cut, Wallet and Profile.
  - Prima the concierge, The Edit (stories, specials, careers), The Cut. Socials RSVP and Private Events inquiries.
  - All PCD data is demo data kept on the device. Sign in on The Cut with the prefilled email for the Diamond member, or any other email for a guest.
  - The previous Pip's ordering app (Supabase-backed) is kept in `lib/pips_main.dart`: `flutter run -t lib/pips_main.dart`.
- **PCD Kitchen** (restaurant app, PCD design) (`apps/operator_mobile`) is the crew/manager/HQ app. Features:
  - Realtime kitchen board (New → Cooking → Ready) and a POS rescue queue.
  - Rush controls: pause, busy +15/30/60, and slot capacity.
  - Menu setup, one method per brand: **from the POS through a menu API**, or **built by hand** with photos, descriptions, allergens and options. See [docs/MENU_SETUP.md](docs/MENU_SETUP.md).
  - Stock and 86, store prices, and POS mapping.
  - Offers with HQ approval and loyalty rules.
  - Refunds with role limits (card and Toast refunds run together), guest issues and member points.
  - Sales & settlement reports (totals, breakdowns, best sellers, period close-out with royalty and ad fund).
  - Team invites with one-time codes, opening hours, and light/dark mode.
  - POS health, a brand theme studio with a WCAG 2.2 AA gate, and a training store.
- **Backend: Supabase.** It has 53 tables, all with forced row-level security and per-brand isolation. Business logic is written as Postgres RPCs; the plan's API layer is implemented as `SECURITY DEFINER` functions. Realtime is enabled. There are Edge Functions for the Toast webhook and loyalty.

**→ To try it on your phones, read [TESTING.md](TESTING.md).**

**On the web (works on iPhone in Safari):** customer app https://kuro-2.github.io/Restaurant-Operation-System-App/ · restaurant app https://kuro-2.github.io/Restaurant-Operation-System-App/restaurant/ (republish both with `tools/deploy_pages.ps1`).

## Layout
```
apps/customer_mobile      Flutter customer app        apps/operator_mobile   Flutter restaurant app
packages/design_tokens_kit tokens → theme, contrast auditor, Pip mascot + food art, shared widgets
packages/toast_modifier_engine  modifier validation/pricing (mirrors SQL app.eval_selections)
packages/payment_port     PaymentGatewayPort + MockPaymentAdapter
packages/api_contracts    typed Supabase client used by both apps
supabase/migrations       schema, RLS, engines, customer + operator RPCs     supabase/seed.sql  demo data
supabase/tests            81 SQL functional + security checks (rolled back)
supabase/functions        toast-webhook, toast-loyalty (Deno) + HMAC verifier tests
services/core_api         Toast token cache + modifier-graph rules (TypeScript, node:test)
services/realtime_edge    optional Go webhook ingress
white_label/brands/pilot_brand  brand config, deep-link files, store listing
docs/MENU_SETUP.md        how restaurants add their menu (manual or API)
design_system/            the approved design system (read-only)
tools/dev_server          tiny static server to open the web builds from a phone on Wi-Fi
packages/design_tokens_kit/tool/render_app_icons_test.dart  regenerates both apps' icons + splash from the Pip SVG
```

## Build
You need Flutter 3.50+ (Dart 3.14) for the apps, plus Node 22, Go 1.24+ and Deno for the services and tests.
```powershell
flutter pub get
```
```powershell
cd apps/customer_mobile; flutter run
```
```powershell
cd apps/customer_mobile; flutter build apk --release
```
```powershell
cd apps/customer_mobile; flutter build web --release
```
The apps default to the pilot Supabase project. To point them at a different project, pass `--dart-define=SUPABASE_URL=... --dart-define=SUPABASE_PUBLISHABLE_KEY=... --dart-define=BRAND_ID=...`. Only the publishable key ever goes into an app.

## Database
To apply migrations:
```powershell
supabase db push --db-url "$env:DATABASE_URL"
```
To seed and run the tests, use `psql -f supabase/seed.sql` and then `psql -f supabase/tests/functional_and_rls_test.sql`.

Agent and contributor rules are in [AGENTS.md](AGENTS.md).
- **Go-live checklist:** [docs/GO_LIVE_CHECKLIST.md](docs/GO_LIVE_CHECKLIST.md): accounts, services and work still needed to run PCD for real.
