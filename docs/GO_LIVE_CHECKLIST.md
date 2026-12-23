# Prime Concepts Detroit: what is needed to go fully live

Two apps, one backend (Supabase):

| App | Who uses it | Today |
|---|---|---|
| **PCD** (customer app, `apps/customer_mobile`) | Guests and The Cut Rewards members | Live: real sign-in, menu, ordering, reservations, rewards and wallet from the database. Look, text, offers, holiday themes and the concierge all come from App studio. |
| **PCD Kitchen** (restaurant app, `apps/operator_mobile`) | Brand HQ, managers, shift leads, kitchen, runners | Live: realtime orders, menu, stock, offers, rewards, refunds, team, reports, reservations, and **App studio**, where everything in both apps is set. |

Toast, Toast hosted checkout, OpenTable and Nexora Guest 360 are built and run today in **Test mode**
(a built-in simulator). None of the live paths has run against a real Toast or OpenTable API yet.
What each one needs beyond keys:

| Connection | Real today (with keys) | Needs before Live |
|---|---|---|
| Toast menu read | Yes: Menus v2, metadata, Stock v1, discounts (standard read-only API). | Nothing extra. Time-of-day menu availability is not applied yet (database change). |
| Toast order write | Code ready (validated payload, no duplicate tickets). | **Toast partner certification for Orders API write** — PCD's standard access is read-only. Dining option and "Other" payment GUIDs per restaurant. |
| Card payments (Stripe) | Code ready, tested against a stand-in for Stripe. See [PAYMENTS.md](PAYMENTS.md). | Try every outcome with Stripe's test cards first. Then the live keys, each restaurant's Stripe form, and Toast's "other" payment GUID per restaurant. |
| Toast hosted checkout (parked) | Adapter only (all paths and fields are settings). | **A real hosted-checkout contract**: Toast publishes none for third parties. Get it from Toast's partner team, or choose a payment provider whose page posts the payment back to Toast, then enter its paths and fields. Refund path too. |
| Toast loyalty endpoint | Off (answers 503). | **Toast Loyalty partner program** certification; confirm how Toast signs these calls, then switch on with `loyalty_enabled`. |
| OpenTable booking + sync | Code ready (slot lock with slot token, no duplicate bookings, full state map). | **OpenTable partner approval** for the Booking and Sync APIs, and the **real paths from OpenTable's partner docs** entered in Connections (in Live the guessed defaults are refused). |

See [INTEGRATIONS.md](INTEGRATIONS.md).

---

## 1. Keys and accounts you need to supply

| What | Where it goes | Notes |
|---|---|---|
| **Supabase CLI sign-in** (account that owns the project) | Run `supabase login`, then `tools\deploy_functions.ps1` | One time. Deploys the 10 server functions (Toast, OpenTable, payments). |
| **Toast partner API access**: client ID, secret, webhook secret; each restaurant's GUID | PCD Kitchen → App studio → Connections → Toast POS | Apply through Toast's partner program; each restaurant grants access. Reading menus works with standard access; **writing orders needs Toast's partner certification**. Webhook address: `…/functions/v1/toast-webhook?brand=<brand slug>` (the `?brand=` part is required). |
| **Stripe keys and webhook secrets** (test, then live) | Supabase → Edge Functions → Secrets | Names and events are in [PAYMENTS.md](PAYMENTS.md). Never in chat, email or the repo. |
| **Hosted checkout contract** (paths, fields, keys, webhook secret, refund path) | Connections → Toast hosted checkout | Toast publishes no hosted-checkout API for third parties: agree one with Toast's partner team or pick a payment provider that posts payments back to Toast. Not needed while card payments go through Stripe. |
| **OpenTable partner API**: client ID and secret; each restaurant's RID; the API paths from OpenTable's partner docs | Connections → OpenTable | Choose the sync interval (2–4 minutes) per restaurant. In Live the paths must be entered (the built-in defaults are a guess). |
| **Function secrets** (optional) | `supabase secrets set` | `TOAST_WEBHOOK_SECRET` only if the webhook secret is not stored on the Toast connection; `OT_AVAILABILITY_PER_IP_PER_MIN` / `OT_AVAILABILITY_PER_BRAND_PER_MIN` to change the availability rate limits (defaults 30 and 300). |
| **Nexora**: `RESERVATIONS_INBOUND_TOKEN` set in Nexora, Snowflake migration run, Nexora store ID per restaurant | Nexora + Connections → Nexora Guest 360 | Nexora branch `feature/guest360-app-inbound` (in `D:\nexora_app`) must be merged and deployed first. |
| **Address lookup (geocoder)** for delivery | Server setting | The delivery-zone check uses a demo lookup today. |
| **Email sender** (Resend, Postmark or SendGrid) | Supabase → Auth → SMTP | Sign-up codes, password resets. Supabase's built-in email is rate-limited. Needs a domain you control. |
| **Push notifications**: Firebase + Apple Push certificate | Later | "Your order is ready"; consent is already recorded. |
| **Apple Developer Program** / **Google Play Console** | Store publishing | In the company's name. |

## 2. Real data to load

- [ ] **Menus** per restaurant: either read from Toast once it is live, or typed in PCD Kitchen → Menu
      setup (see [MENU_SETUP.md](MENU_SETUP.md)).
- [ ] **Reservation hours** per restaurant (Connections → OpenTable → each restaurant).
- [ ] **Staff accounts**: invite codes from PCD Kitchen → More → Store settings & team.
- [ ] **The Cut Rewards members** imported from the system that holds them today.
- [ ] **Look and content**: logo, fonts, colours, pictures, texts, offers and concierge answers are set
      in App studio; check them before launch.

## 3. Before publishing to the stores

- [ ] **App IDs**: both apps still use `com.pips.customer_mobile` / `com.pips.operator_mobile`. Change
      them (for example `com.primeconceptsdetroit.app` / `.kitchen`) **before the first store upload**;
      they cannot be changed afterwards.
- [ ] **Release signing**: the APKs are signed with the debug key (fine for testing, refused by Google
      Play). Create an upload keystore and back it up.
- [ ] **App icon**: the phone icon is built into the app; a new logo in App studio changes the logo
      inside the app at once, but the home-screen icon only with a new build.
- [ ] **Privacy policy and terms** pages, plus in-app account deletion (Apple requires it).
- [ ] **Store listings**: screenshots, descriptions, age rating, data-safety form.
- [ ] **Real domain** for the web versions (today on GitHub Pages).
- [ ] **Remove demo data**: the `*.test` accounts, the Pip's and Burger Bros sample brands, and the
      simulator's sample reservations.
- [ ] **Gift cards**: buying a gift card is shown in the app but not yet charged or stored on the
      server; finish it with Toast gift cards once Toast is live, or hide it.

## 4. Already done

- PCD design in both apps.
- **App studio** (PCD Kitchen → More → App studio), each section limited to the right roles:
  - **Branding**: logo, fonts, colours, corner style, light/dark, for both apps, with a live preview.
  - **Holiday themes**: switch on per holiday, with dates, colours and banner.
  - **Home & content**: every text, picture and section.
  - **Features**: turn screens and functions on or off.
  - **Concierge**: answers, venues, dishes, events and words, with a test box.
  - **Rewards**: earning, spending, levels, bonus rules, rewards, expiry.
  - **Offers**: every kind (percent, amount, free delivery, buy-one-get-one, free item over a
    threshold, bundle, points multiplier, bonus points), with conditions.
  - **Connections**: Toast, OpenTable, Guest 360.
  - **Reservations** board.
  - Every change is versioned and can be restored.
- **Concierge** (Prima): a search-based assistant over the restaurants' own guide. It understands
  dates, times, party sizes and follow-up questions, and knows hours, menus, offers and the guest's
  points. No AI key needed.
- Toast read/write, hosted checkout flow, OpenTable read/write/sync, Guest 360 push: built and
  tested in Test mode. The Edge Functions have unit tests with a mocked Toast / OpenTable
  (`deno test supabase/functions/`), including the real Prime 29 menu export when it is available
  locally; no live call has been made yet.
- Restaurant backend: roles and permissions, brand isolation, realtime board, rush controls, refunds,
  issue tickets, audit logs, automated database checks.
- Android APKs for both apps, web versions on GitHub Pages.
