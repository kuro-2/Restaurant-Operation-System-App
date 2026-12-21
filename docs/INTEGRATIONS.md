# Connections: Toast, Toast hosted checkout, OpenTable, Nexora Guest 360

Everything is switched on and configured in **PCD Kitchen → More → App studio → Connections**
(Brand HQ and store managers). Each connection has a mode:

| Mode | What happens |
|---|---|
| Off | Not used. |
| Test (no real calls) | A built-in simulator answers inside the database. Works today with no credentials, so both apps can be tested end to end. |
| Sandbox | The provider's sandbox, through the Supabase Edge Functions. |
| Live | The provider's production API, through the Edge Functions. |

Toast and OpenTable can be set once for **All locations** and changed per restaurant ("Same as all
locations" keeps the default). Keys (client ID, secret, webhook secret, API token) are typed in the
app and stored in **Supabase Vault**. They are never sent back to any app; the screen only shows the
last four characters. The Edge Functions read them on the server.

**Before Sandbox or Live works, deploy the functions once** (needs the Supabase account that owns the project):

```powershell
supabase login
```

```powershell
D:\qsr-platform\tools\deploy_functions.ps1
```

A database job (`pcd-integrations-tick`, every minute) drives all the background work below.

## Toast POS: read (menu, offers, prices) and write (orders)

- **Read** (`toast-sync`, Toast standard API — works with PCD's read-only access). Every *Read the
  menu every (minutes)*, with **Read menu now**, and when Toast sends a menu or stock webhook:
  1. `GET /menus/v2/metadata` and `GET /stock/v1/inventory`. If Toast's `lastUpdated` and the stock
     list are the same as the last good read, nothing else is fetched.
  2. Otherwise `GET /menus/v2/menus` (+ `/config/v2/discounts`) goes to the database
     (`toast_ingest_menu`) together with the stock rows.
  What reaches the app: only menus, groups, items and options whose Toast **visibility** includes
  online ordering (`TOAST_ONLINE_ORDERING` / `ORDERING_PARTNERS`; add `POS` to the setting
  `online_channels` to show POS-only menus too — for Prime 29 today only the FOOD menu is online).
  Items without a price (open-priced, or time-priced with no price) are left out instead of showing
  as $0.00; size-priced items (Glass / Bottle) keep a $0 base and the guest picks a priced size.
  Stock: `quantity <= 0` is out of stock; until the database takes the stock rows itself, 86'd items
  are left out of the app menu and come back on the next read. Not yet applied: Toast menu
  **time-of-day availability** (brunch, happy hour) — needs a database change.
  With *Bring in Toast discounts as offers* on, Toast discounts become offers waiting for approval.
- **Write** (`toast-orders`, Orders API v2 — **needs Toast partner certification for order write**;
  standard API access is read-only). When a guest's payment is confirmed the order is checked first:
  dining option set for the order type, every item and option linked to Toast (item + menu group,
  option + option group), and a customer with first name, last name, phone **and** email (otherwise
  the check is named after the guest instead). Anything missing is shown on the order as "Needs Toast
  mapping" and nothing is sent. Scheduled orders send `openedDate = promisedDate`. When the hosted
  checkout does not put the payment on the check itself (*checkout attaches payment* off), the check
  gets an **Other** tender for what was paid, tip separate.
  **Never twice:** the order POST is not retried automatically. If Toast does not answer (timeout,
  5xx), Toast is asked whether it has an order with our `externalId` (`/orders/v2/ordersBulk`) before
  anything is reported, and **Retry** in PCD Kitchen looks the order up first too.
- **Settings:** Toast restaurant GUID (per restaurant, on the restaurant — a brand-wide connection
  never sets it for every store), dining option GUIDs, discount GUID for app offers, "other" payment
  GUID, optional `reward_discount_guid` (a 100% item discount in Toast used for free reward items),
  `online_channels`. The **mode picks the Toast host** (sandbox or production); a host left over from
  the other mode is ignored (`api_host_override` forces one).
- **Keys:** client ID, client secret, webhook secret (for the signed `toast-webhook?brand=<slug>`; the
  `?brand=` part is required).
- **Login:** one token per client, kept 24 h and renewed in its last minute; one login at a time; a
  401 drops it and retries once.

## Toast hosted checkout: payments

**Honest status:** Toast does **not** publish a hosted-checkout API for third-party apps. The
`toast-checkout` function is an **adapter**: its paths and field names are settings on the Toast
checkout connection (`create_path`, `status_path`, `refund_path`, `url_field`, `amount_field`,
`tip_field`, … — the full list is at the top of `supabase/functions/_shared/checkout_contract.ts`).
The defaults (`/checkout/v1/sessions…`) are placeholders, not a known Toast API. Before Live, the real
contract has to come from Toast's partner team (or from a payment provider that posts the payment
back to Toast) and be entered there. Test mode works today.

1. At checkout the app asks for a checkout session. The order (or reservation deposit) is created
   **on hold**: it does not reach the kitchen and holds no table.
2. The guest pays on the **hosted page** (opened by `toast-checkout`). The app never sees card
   details. A page is not opened for a session with less than 90 seconds left. If the page address
   was lost, the next try finds the same session by our reference instead of opening a second one.
3. Only when the provider confirms the payment (signed webhook, or a server-side status check) does
   the order go ahead. A "paid" answer must say how much: a tip added on the page is fine, less than
   the order total is flagged for a refund, and no amount at all is not accepted (staff are told to
   set `amount_field`).
4. If the guest closes the page, or it expires (*Payment page expires after*, default 15 minutes), the
   hold is released. **A payment that arrives after that** (late webhook, or the guest's app checking
   back within 48 hours) is still passed to the database with `late: true`, and staff get a
   "paid after it closed" alert in Connections; the database decides whether to honour or refund it.
5. **Refunds:** the database (or staff) can call `toast-checkout` with `{ action: "refund",
   session_ref, amount_cents?, reason? }` (internal token only). It posts once to `refund_path` with
   our refund reference as `Idempotency-Key` and reports the result through `checkout_refund_result`
   (when the database has it) and the run log. An unanswered refund is reported as unknown — check the
   payment before trying again.

Return address: `app_return_url` (an app link, so the guest lands back in the app) with `return_url`
(the web page) as the fallback.

In Test mode the app shows Toast's checkout in test mode, where the tester taps **Pay $…** or **Card declined (test)**.

## OpenTable: reservations

- **Read.** The Reserve screen asks OpenTable for open times for the party size and day. Only times
  inside the restaurant's **reservation hours** are offered (that restaurant's OpenTable card →
  *Reservation hours by weekday*, 0 = Sunday), at least *Book at least (minutes ahead)* from now, and no later than *Last
  seating*.
  Live searches run from opening to last seating (several calls if the day is long), party sizes
  above *max party* are refused, and the public availability call is rate-limited per caller and per
  brand (`OT_AVAILABILITY_PER_IP_PER_MIN`, default 30; `OT_AVAILABILITY_PER_BRAND_PER_MIN`, default
  300) so nobody can use up the restaurant's OpenTable quota.
- **Write.** A booking is a **slot lock** (carrying OpenTable's slot token from availability) and then
  the reservation. Only a booking still *requested* is made, so a guest who cancelled meanwhile is not
  booked back in. Neither call is retried blindly: if OpenTable does not answer the reservation, the
  Sync API is checked for a matching booking before the result is reported. Cancelling is written to
  OpenTable; a party-size or time change takes a new slot lock first. **Floor states (arrived, seated,
  finished, no-show) and table moves are not written to OpenTable** — the partner Booking API is
  guest-side; the floor lives in OpenTable GuestCenter and comes back through sync.
- **Deposits / covers.** When a booking has a cover, the guest pays first and OpenTable is booked
  only after payment (the database decides the amount). If OpenTable then fails, the booking result
  is reported as failed and the deposit goes to the refund call above.
- **Sync.** Every **2, 3 or 4 minutes** (chosen per restaurant), changes made on OpenTable (new
  bookings, cancellations, seated, no-shows, table changes) are pulled into the app, and staff see them
  on **PCD Kitchen → More → Reservations**. **Sync now** runs it at once. OpenTable states are mapped
  in full (all cancellation kinds, partially seated, assumed finished, …); a state we do not know is
  not applied and is listed in the run log. Booking and sync use the same OpenTable id, so a booking
  never shows twice.
- **Settings:** OpenTable restaurant ID (RID), time slot length, *max party*, reservation hours.
  **Paths:** `availability_path`, `lock_path`, `book_path`, `reservation_path`, `sync_path`, plus
  `api_host` / `oauth_url`. The defaults (`/booking/v1/{rid}/…`, `/sync/v2/reservations`) are our
  reading of OpenTable's partner APIs and are **not confirmed**: in Live they must be entered from the
  docs OpenTable issues (or `use_default_paths` set on purpose); a 404 on a default path says so.
  **Keys:** client ID and secret.

## Nexora Guest 360

The app sends to Nexora's Guest 360:

- **Guests**: everyone who signs up or changes their profile, with allergies, birthday, tags,
  marketing consent and their **rewards standing** (level, points, what the points are worth).
- **Reservations** made in the app or synced from OpenTable.
- **Orders** placed in the app, with items and points earned/used.

Changes are queued and sent within a minute; anything that fails waits and is retried. **Send now**
sends at once; **Send everything again** re-sends all guests, bookings and orders (safe: Nexora keeps
the newest copy).

**To switch it on:**

1. In Nexora, set `RESERVATIONS_INBOUND_TOKEN` (env or SSM) and run
   `snowflake-migrations/migrate_guest_app_to_prd.sql` (plus `migrate_guest_reservations_to_prd.sql`
   if not run yet). The Nexora side is on branch `feature/guest360-app-inbound` in `D:\nexora_app`.
2. In Connections → Nexora Guest 360: Nexora address (for example `https://app.nexora…`), the API
   token (the same value as `RESERVATIONS_INBOUND_TOKEN`), and the **Nexora store ID for each
   restaurant**. Records for a restaurant with no store ID wait as "Pick the Nexora store…" and go by
   themselves once it is set.
3. Set the mode to Live.

In Nexora the guest card (Catering → Guests → a guest) shows the app section: rewards level,
points and their value, member since, and the app orders. App orders also go to Toast, so Nexora
does not add them to its order totals a second time.

## Rewards: how points work

Set in **App studio → Rewards** (Brand HQ and managers). For PCD:

- **Earning:** 1 point for every $1 spent (on the subtotal after discounts; subtotal or total can be
  chosen instead), times the guest's level multiplier and any bonus rules. Bonus rules can be limited to
  days, hours, dates, restaurants, menu items or categories, pickup/delivery, members, or a first
  order; PCD has "Wine Wednesday 2x". Extra points for signing up (50), a birthday (50) and a
  referral (100).
- **Spending:** guests can use points at checkout: 10 points = $1 off, from 50 points, up to 50% of
  the order. They can also
  redeem rewards (free item, dollars off, percent off, an experience) for a set number of points;
  staff scan or type the voucher in **App studio → Redeem voucher**.
- **Levels:** The Cut Rewards: Member (0 points, 1×), Gold (500, 1.25×), Diamond (1,500, 1.5×). Levels,
  thresholds, multipliers, colours and perks can all be changed, added or removed.
- **Expiry:** points expire after 365 days without activity (can be set to never).

Everything above is a setting; nothing is fixed in the code.
