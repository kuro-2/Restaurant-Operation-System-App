# Payments (Stripe)

One payment service for every app. An app says "take $25 for this restaurant", gets a payment page
back, and is told when it is paid. The service knows nothing about orders, food or Toast. PCD is one
app that uses it; the demo shop is another.

```
app's server ──take a payment──► pay (Edge Function) ──► Stripe page in the restaurant's own account
     ▲                              │      ▲
     └────── signed update ─────────┘      └── signed event from Stripe ("look again")
```

**The payment service has its own home now.** Since 23 December 2026 PCD uses the separate payment portal:

| | |
|---|---|
| Code | https://github.com/kuro-2/Stripe-Payment-Portal-App |
| Team page | https://kuro-2.github.io/Stripe-Payment-Portal-App/ |
| Address PCD calls | `https://ycjotgbmwgmjipyqulae.supabase.co/functions/v1/pay` (kept in the `PAYMENTS` connection as `settings.pay_url`) |

In this repository only `pcd-pay` and the **PCD** section below are in use. The `pay` and `demo-shop` functions, the
`pay` schema and `apps/payments_web` here are the older copy. It stays until the move is proven, so that PCD can go
back; change the payment service in its own repository, not here. Setup steps: that repository's `docs/SETUP.md`.

**Status: tested in Stripe's sandbox. Toast is still simulated, and no real money has moved.**

- **One main Stripe account (Connect).** Each restaurant is a connected account; the money, Stripe's
  fee, refunds and disputes are the restaurant's own, and payouts go to its own bank.
- **Our team does the work** on the payments page. The owner only fills in Stripe's form once.
- **Card details never touch us.** Guests pay on Stripe's page (card, Apple Pay, Google Pay).
- **Test and live never mix.** Each app has a test key and a live key; the key decides.

## Set up once (the older copy in this project)

1. Database: apply `20261223000100_payment_service.sql` and `20261223000200_pcd_payments.sql`.
2. Functions: `tools\deploy_functions.ps1`. Pages: `tools\deploy_pages.ps1` (they go to `/payments/`).
3. Supabase → Edge Functions → Secrets: `STRIPE_TEST_KEY`, `STRIPE_TEST_WEBHOOK_SECRET`, and for real
   money `STRIPE_LIVE_KEY`, `STRIPE_LIVE_WEBHOOK_SECRET`. Never in the repo, chat or an app.
   Restricted key permissions (search for the code when editing the key in Stripe):
   `v2_account_merchant_write` (makes accounts and the owner's form link), `connected_account_read`,
   and, also for connected accounts, `checkout_session_write`, `charge_write`, `payment_intent_read`.
   Accounts are made with `/v2/core/accounts` because Stripe refuses `/v1` for new platforms.
4. Stripe → Webhooks, for events on **connected accounts**, to
   `https://mjuxzellwtompiojnhph.supabase.co/functions/v1/pay/webhook`:
   `checkout.session.completed`, `checkout.session.expired`, `checkout.session.async_payment_succeeded`,
   `checkout.session.async_payment_failed`, `refund.updated`, `refund.failed`, `charge.dispute.created`,
   `account.updated`.
5. Let a person in (they need a confirmed login first), in the Supabase SQL editor:
   `select pay.add_staff('person@company.com');` To take it away: `select pay.remove_staff('person@company.com');`

## Pages (`apps/payments_web`)

| Page | For |
|---|---|
| `/payments/` | Our team: restaurants, payments, refunds, disputes, apps and their keys |
| `/payments/owner.html#…` | The owner's link to Stripe's form |
| `/payments/demo.html` | Demo shop, test money only |
| `/payments/return.html` | Where a phone lands after paying |

## Add a restaurant

Payments page → **Add a restaurant** → send the owner the link → it shows **Ready** when Stripe has
approved it → pick the apps that may use it. Test and live are set up separately.

**The owner's way back.** Stripe returns the owner to `owner.html?back=1#…`. Their link ends once the form is complete, so with `back=1` an ended link shows "All done", not an error.

**The look of the card page.** Each app has its own: Apps → Card page look (colours, corners, font, icon, logo). It is kept in `pay.apps.look` and sent to Stripe as `branding_settings`. An app without one gets the restaurant's own Stripe branding. If Stripe refuses a look, the payment opens without it.

## Plug in another app

On the payments page: **Apps → Add an app**, give it the address for updates, and copy the access key
and signing secret (shown once). Keep both on the app's server. In TypeScript, copy
`supabase/functions/_shared/pay_client.ts` and what it imports; anything else can call the API.

Every call carries `Authorization: Bearer <access key>`. Amounts are whole cents.

| Call | Does |
|---|---|
| `POST /pay` | Takes a payment: `restaurant`, `amount`, `reference`, `return_url`, and if wanted `cancel_url`, `currency`, `description`, `email`, `expires_at`, `metadata`. Send the guest to the `pay_url` that comes back. |
| `GET /pay/{payment_id}` | The payment now |
| `POST /pay/{payment_id}/cancel` | Closes the page if it isn't paid yet |
| `POST /pay/{payment_id}/refund` | `reference`, and `amount` for part of it (left out: all that is left) |

`status` is `waiting`, `paid`, `failed`, `expired` or `refunded`. The same `reference` sent again
gives the same payment, so a repeat can't charge or refund twice.

**Updates.** Every change is posted to the app's address and repeated until it answers 2xx, for up to three days. Check the
`pay-signature` header with `readUpdate(rawBody, header, signingSecret)` and ignore anything that fails.
An update can arrive twice or out of order: act on the `payment` inside it, not on the count.

**Never trust the browser coming back.** `return_url` only means the guest left the page. Go by the
update, or ask `GET /pay/{payment_id}`.

Errors are `{ "error": "for people", "code": "for code" }`:

| Code | Means |
|---|---|
| `unknown_app` | Wrong, old or missing access key |
| `unknown_restaurant` | This app may not use that restaurant, or the name is wrong |
| `restaurant_not_ready` | Stripe's form isn't finished, or payments are turned off |
| `reference_used` | Same reference, different amount or restaurant |
| `bad_request` | A field is missing or wrong; the text says which |
| `unknown_payment` | No such payment for this app |
| `not_paid`, `already_refunded`, `too_much` | The refund can't be made |
| `not_set_up` | The Stripe key for this mode is missing |
| `page_refused` | Stripe refused to open the page; the text says why |
| `stripe`, `try_again` | Stripe or the service had a problem. Send the same request again |

## What it does by itself

- Asks Stripe for the real state every time; an event alone never marks anything paid.
- Checks a payment again when its time is up, so a lost event is only a delay.
- Sends money back in full if it lands after the payment closed or for the wrong amount.
- Notices refunds made in the Stripe dashboard, and tells the app.

## PCD

`pcd-pay` connects PCD to the service. PCD Kitchen → App studio → Connections → **Card payments**:

1. On the payment portal add an app called PCD, with the address for updates shown on that card.
2. On **All locations**: paste the access key and signing secret, type each restaurant's payment name,
   choose **Sandbox** or **Live**, and save. A location's own card can switch it off or to another mode.

Paid → the order goes to the kitchen and to Toast **with the payment on it**. Before charging, the total
is compared with Toast's own price; if they differ nothing is charged. Set the restaurant's *Toast
"other" payment GUID* first, because that is how Toast records money taken outside it.

Refund in PCD Kitchen: the card refund runs by itself, then the order is voided or refunded in Toast by
hand (Payment issues says when). Refunding on the payments page moves only the money.

**The Toast checkout is parked, not removed.** `toast-checkout` and its connection are unchanged. A
location uses it whenever Card payments is off there; today that means its test mode. When Toast opens
its checkout to us: fill in *Toast checkout (parked)*, switch Card payments off, done.

Not included: paying with gift cards on the payment page.

## Tests

```bash
deno test supabase/functions
psql "$DATABASE_URL" -v ON_ERROR_STOP=1 -f supabase/tests/payment_service_test.sql   # a throwaway database
```
`supabase/tests/payments_e2e.ts` runs the real functions against a throwaway local database with stand-ins
for Stripe and Toast (how to run it is at the top of the file). Never point it at the live project.
