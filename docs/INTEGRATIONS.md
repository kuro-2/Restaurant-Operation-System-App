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

- **Read.** Every *Read the menu every (minutes)* (default 15), or with **Read menu now**, the
  restaurant's Toast menu is read: groups, items, prices, modifiers and stock. With *Bring in Toast
  discounts as offers* on, Toast discounts become offers in the app. Items and offers made in the app
  keep working next to them.
- **Write.** When a guest's payment is confirmed, the order is sent to that restaurant's Toast
  (`toast-orders` function). The dining option (pickup, delivery, dine-in), the app's discount and
  points used as dollars, and the payment go with it. Toast's order GUID is stored on the order; a
  failure is retried and shows on the order in PCD Kitchen.
- **Settings:** Toast restaurant GUID (per restaurant), API address, dining option GUIDs, discount
  GUID for app offers, "other" payment GUID.
- **Keys:** client ID, client secret, webhook secret (for the signed `toast-webhook`).

## Toast hosted checkout: payments

Toast is building the hosted checkout. The app is ready for it:

1. At checkout the app asks for a checkout session. The order (or reservation deposit) is created
   **on hold**: it does not reach the kitchen and holds no table.
2. The guest pays on **Toast's own page** (opened by the `toast-checkout` function). The app never
   sees card details.
3. Only when Toast confirms the payment (signed webhook, or a server-side status check with Toast)
   does the order go ahead: it is sent to Toast, appears in PCD Kitchen and earns points. A deposit
   confirms the reservation.
4. If the guest closes the page, or it expires (*Payment page expires after*, default 15 minutes), the
   hold is released and nothing is charged or booked.

In Test mode the app shows Toast's checkout in test mode, where the tester taps **Pay $…** or **Card declined (test)**.

## OpenTable: reservations

- **Read.** The Reserve screen asks OpenTable for open times for the party size and day. Only times
  inside the restaurant's **reservation hours** are offered (that restaurant's OpenTable card →
  *Reservation hours by weekday*, 0 = Sunday), at least *Book at least (minutes ahead)* from now, and no later than *Last
  seating*.
- **Write.** Booking, changing and cancelling in the app is done on OpenTable first; the app keeps the
  booking only once OpenTable accepts it.
- **Sync.** Every **2, 3 or 4 minutes** (chosen per restaurant), changes made on OpenTable (new
  bookings, cancellations, seated, no-shows, table changes) are pulled into the app, and staff see them
  on **PCD Kitchen → More → Reservations**. **Sync now** runs it at once.
- **Settings:** OpenTable restaurant ID (RID), time slot length. **Keys:** client ID and secret.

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
