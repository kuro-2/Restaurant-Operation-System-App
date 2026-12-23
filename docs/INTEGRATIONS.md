# Connections: Toast, card payments, OpenTable, Nexora Guest 360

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
  menu every (minutes)*, with **Read menu now**, and when Toast sends a menu webhook:
  1. `GET /menus/v2/metadata` and `GET /stock/v1/inventory`. If Toast's `lastUpdated` and the stock
     list are the same as the last good read, nothing else is fetched. If only the stock changed, only
     the stock is updated (`toast_ingest_stock`, whole inventory).
  2. Otherwise `GET /menus/v2/menus` (+ `/config/v2/discounts`) goes to the database **exactly as Toast
     sent it**: `toast_ingest_menu(p_store_id, p_menus, p_discounts, p_stock)`. The Edge Function does
     not filter or re-price anything; `p_stock` is the Stock API rows (`guid`, `multiLocationId`,
     `status`, `quantity`), or `null` when the stock could not be read (an empty list would put every
     Toast sold-out back in stock).
  What reaches the app is decided in the database (migration `20261222000300`): menus picked per
  restaurant (`menu_include` / `menu_exclude`), Toast **visibility** for online channels
  (`menu_channels`, default `TOAST_ONLINE_ORDERING` + `ORDERING_PARTNERS`; per restaurant in
  `menu_filters`), menu **serving times** (brunch, happy hour; an item outside its hours is refused at
  order time), open-priced / $0 / price-less items left out and listed, and **size-priced** items
  (Glass / Bottle, `SIZE_PRICE`) shown "from" the smallest size (`price_is_from`) with the size choice
  required. Stock: `OUT_OF_STOCK` or `quantity <= 0` is sold out; a sold-out set by staff in the app is
  not undone by Toast saying "in stock".
  **Stock only** (`toast-sync` with `{ action: "menu_stock" }`, and every Toast **stock webhook**):
  `toast_ingest_stock(p_store_id, p_inventory, p_full)`. With the rows a webhook carries, only those
  change (`p_full = false`); without rows the whole inventory is read (`p_full = true`).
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
  **One send at a time per order:** before the POST, `toast-orders` re-reads the order and claims it
  with a compare-and-set on `orders.updated_at`, leaving `pos_failure_reason = "Sending to Toast…
  started <time>"`. A second call for the same order while that claim is under 2 minutes old (a double
  *Retry* tap, two queued `pg_net` calls sent together, another Edge instance) does nothing and
  reports nothing (`{ ok: true, skipped: "in_flight" }`); the running send reports the result, which
  clears or replaces the note. A claim older than 2 minutes means the earlier send died: the next
  attempt looks the order up in Toast by `externalId` before posting, so Toast's own `externalId`
  match is the last line of defence, never the first.
- **Settings:** Toast restaurant GUID (per restaurant, on the restaurant — a brand-wide connection
  never sets it for every store), dining option GUIDs, discount GUID for app offers, "other" payment
  GUID, optional `reward_discount_guid` (a 100% item discount in Toast used for free reward items),
  `menu_channels`, `menu_include` / `menu_exclude`, `menu_filters`. The **mode picks the Toast host** (sandbox or production); a host left over from
  the other mode is ignored (`api_host_override` forces one).
- **Keys:** client ID, client secret, webhook secret (for the signed `toast-webhook?brand=<slug>`; the
  `?brand=` part is required).
- **Login:** one token per client, kept 24 h and renewed in its last minute; one login at a time; a
  401 drops it and retries once.

## Card payments (Stripe)

Switch **Card payments** to Sandbox or Live and guests pay through our payment service; see
[PAYMENTS.md](PAYMENTS.md). Where it is off, the Toast checkout below is used.

## Toast hosted checkout: payments (parked)

Kept as it is until Toast opens its checkout to us. The rules in 1–5 (holds, tips, late payments,
refunds) are the same for card payments.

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
   **Tip (one meaning everywhere):** `checkout_confirm` gets `p_verification.amount_cents` = what was
   charged **excluding** the tip (compared as-is with the session amount; the database does not take
   the tip off again), `tip_cents` = the tip separately (0 when none), `total_cents` = the amount as
   the provider reported it and `charged_cents` = everything the card was charged (amount + tip + any
   surcharge; `overpaid_cents` says how much above the session amount). The database records amount +
   tip on the payment, and a refund of a paid order includes the tip (a refund may be up to
   `charged_cents`).
4. If the guest closes the page, or it expires (*Payment page expires after*, default 15 minutes), the
   hold is released. **A payment that arrives after that** (late webhook, or the guest's app checking
   back within 48 hours) is still passed to the database with `late: true`, and staff get a
   "paid after it closed" alert in Connections; the database decides whether to honour or refund it.
5. **Refunds** (contract C1). Every refund is a row in `order_refunds_and_disputes`, created by the
   database (`app.refund_create`: staff refund, cancelled paid order, late payment, wrong amount,
   OpenTable failed after a paid cover). When the Toast checkout connection has a `refund_path` the
   database calls `toast-checkout` (internal token only):
   ```
   { action: "refund", refund_id: <uuid>, session_ref: <cs_…> }
   ```
   The function reads everything it needs with `checkout_refund_request(p_refund_id)` (amount,
   session, provider session / payment ids, `refund_path`) — the amount never comes from the caller —
   posts **once** to `refund_path` with `Idempotency-Key = rf_<refund id>`, and reports with
   `checkout_refund_result(p_refund_id, p_ok, p_reference, p_error)`:
   - Toast refunded it, or accepted it for processing → `ok`, reference = Toast's refund id (else ours).
   - Declined, unanswered (timeout / 5xx — never retried), or anything else → `ok = false` with the
     reason; the database turns it into a **manual** refund for staff (refund in Toast, then
     *Mark refunded*, `op_mark_toast_refund_done`). "Unanswered" says to check the payment in Toast
     first, so a refund is never made twice.
   A refund already settled (by staff, the simulator, an earlier call) or not of method `TOAST_API`
   is skipped. Without `refund_path` or without Edge Functions the refund is manual from the start.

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
  300) so nobody can use up the restaurant's OpenTable quota. The caller is the **right-most**
  `X-Forwarded-For` hop (the one Supabase's gateway appends), then `cf-connecting-ip`; the left-most hop
  is whatever the caller sent and is never used, so a new made-up address per request gets no new
  bucket. The per-brand bucket still caps the brand as a whole.
- **Write.** A booking is a **slot lock** (carrying OpenTable's slot token from availability — the
  app's `slot.token`, sent back as `slot_token`) and then the reservation. Only a booking still
  *requested* is made (`opentable_booking_result` only moves a REQUESTED booking), so a guest who
  cancelled meanwhile is not booked back in. Every reservation POST carries `partner_reference` = our
  reservation id. Neither call is retried blindly: if OpenTable does not answer the reservation, the
  Sync API is checked for a matching booking (our `partner_reference` first, then time, party and
  guest) before the result is reported.
  **Staff walk-in / phone bookings** with OpenTable live are SEATED or CONFIRMED here at once; the
  database sends them with `{ action: "book", staff_booking: true }`, which `book` accepts for status
  SEATED or CONFIRMED (a guest booking still has to be REQUESTED). The lock is taken for the booking's
  own time even when it is not one of OpenTable's slots (a walk-in sits down at 19:07). The result goes
  to `opentable_booking_result` with `p_raw.staff_booking = true`, so a refusal does not undo the
  seated table here. Cancelling is written to OpenTable; a party-size or time change takes a new slot lock first.
  **Floor states (arrived, seated, finished, no-show) and table moves are not written to OpenTable** —
  the partner Booking API is guest-side; the floor lives in OpenTable GuestCenter and comes back
  through sync.
- **The cover rule.** A booking with a cover (deposit, cover charge, ticketed event) is paid on Toast's
  hosted checkout **before** OpenTable is booked; a booking without one goes straight to OpenTable.
  Staff phone / walk-in bookings (`op_create_reservation`) never charge a cover.

  ```
  guest picks a slot (reservation_availability: slot.token, slot.cover)
        │
  book_reservation { …, slot_token, expected_cover_cents }
        │  cover changed since shown? → refused ("The deposit for this time changed to $X…")
        │
        ├── cover = 0 ───────────────────────────────► ot_commit → opentable {action:"book", slot_token}
        │                                                     │  lock + reservation POST
        │                                                     ▼
        │                                             opentable_booking_result → CONFIRMED | FAILED
        │
        └── cover > 0 → PENDING_PAYMENT + Toast checkout (hold_expires_at)
              │  Sandbox / Live only:
              │  opentable {action:"lock", reservation_id, brand_id, store_id, slot_token}
              │     → opentable_lock_result(p_reservation_id, p_ok, p_token, p_expires_at, p_error)
              │       keeps the lock token in reservations.ot_slot_token (ot_locked_at) and caps the
              │       checkout / hold to the lock's expiry
              ▼
        guest pays on the hosted page → toast-checkout verify / signed webhook → checkout_confirm
              │ not paid / expired → hold released, nothing booked, nothing charged
              ▼ paid
        REQUESTED → ot_commit → opentable {action:"book", reservation_token (live lock), slot_token}
              │  held lock sent as reservation_token; expired / refused lock → Sync API checked,
              │  then one fresh lock + one more POST
              ▼
        opentable_booking_result
              ├── ok   → CONFIRMED (deposit PAID)
              └── fail → FAILED → app.refund_checkout → toast-checkout {action:"refund", refund_id}
                                  → checkout_refund_result (auto refund; manual if Toast refuses)
  ```
- **Sync.** Every **2, 3 or 4 minutes** (chosen per restaurant), changes made on OpenTable (new
  bookings, cancellations, seated, no-shows, table changes) are pulled into the app, and staff see them
  on **PCD Kitchen → More → Reservations**. **Sync now** runs it at once. OpenTable states are mapped
  in full (all cancellation kinds, partially seated, assumed finished, …); a state we do not know is
  not applied and is listed in the run log. Booking and sync use the same OpenTable id, so a booking
  never shows twice. Each synced record also carries `partner_reference` (and `partnerReference`) —
  our reservation id when we made the booking, UUIDs only — which `ot_upsert` matches first: a booking
  we already gave up on (FAILED after a lost answer and refunded, or CANCELLED) that OpenTable did make
  is attached and cancelled on OpenTable, never brought back as a new confirmed table.
- **Settings:** OpenTable restaurant ID (RID), time slot length, *max party*, reservation hours.
  Edge actions (`opentable`, internal token except availability): `availability`, `lock`, `book`
  (`staff_booking` optional), `cancel`, `update`.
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
