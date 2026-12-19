# Testing Pip's on your iPhone and Android phone

There are two apps and one shared backend:

| App | Who uses it | Android | iPhone (no Mac needed) |
|---|---|---|---|
| **Prime Concepts Detroit** (`apps/customer_mobile`) | Customers: reserve, order, The Cut, wallet, concierge (demo data on the device) | APK | **https://kuro-2.github.io/Restaurant-Operation-System-App/** in Safari, or TestFlight |
| **PCD Kitchen** (restaurant) (`apps/operator_mobile`) | Crew/manager/HQ: kitchen board, rush controls, menu, refunds, POS, branding | APK | **https://kuro-2.github.io/Restaurant-Operation-System-App/restaurant/** in Safari, or TestFlight |

Both talk to the live Supabase project `mjuxzellwtompiojnhph`. It already has the full schema, security rules and demo data.
Orders, points, refunds and so on are real rows in that database. Payments and the Toast POS are **simulated**; see section 6.

---

## 0. One-time setup in the Supabase dashboard (2 minutes)

1. **Turn off email confirmation for testing.** Go to Dashboard → Authentication → Sign In / Providers → **Email**, turn off **Confirm email** and save.
   Supabase's built-in mailer only delivers to members of your Supabase team, so new test sign-ups would otherwise wait for an email that never comes.
   The app supports both cases. If confirmation stays on, the app opens a "6-digit code" screen. For that to work, add `{{ .Token }}` to the *Confirm signup* email template, and either set up custom SMTP or sign up with a team member's email.
2. **Forgot password** in both apps uses a 6-digit code instead of a link (links in the email open the project's Site URL, which phones cannot reach). For it to work, add `{{ .Token }}` to the *Reset password* email template, and set up custom SMTP (Authentication → Emails → SMTP) so the email reaches people outside your Supabase team.
3. You don't need anything else to test the apps. The Edge Functions (Toast webhook and loyalty endpoints) are only for a real Toast connection; see section 7.

## 1. Test accounts

The live demo accounts' password is in **`D:\qsr-platform\TESTERS.local.md`** on this PC. That file is git-ignored, so the password is not in the public repo, and it is written so you can send it straight to your testers. (The password in `supabase/seed.sql` only applies to a brand-new database you seed yourself; it no longer works on the live project.)

| Email | App | Role / what to try |
|---|---|---|
| `alex@pips.test` | Pip's | Gold member with ~1,700 points. Sees the secret menu and can redeem rewards. |
| `hq@pips.test` | Restaurant | Brand HQ. Has everything, including the theme studio, promo approval and loyalty rules. Can pick from 3 stores. |
| `manager@pips.test` | Restaurant | Store manager at Main St. Can do refunds of any size, capacity, POS settings and create offers. |
| `lead@pips.test` | Restaurant | Shift lead. Can refund up to $20, resolve guest issues and use rush controls. |
| `kitchen@pips.test` | Restaurant | Kitchen. Uses the order board and 86 items. |
| `runner@pips.test` | Restaurant | Curbside runner. Can only hand orders over. |
| `owner@burgerbros.test` | Restaurant | HQ of a *different* brand (Burger Bros), which uses the **manual menu**. Use it to build a menu by hand, and to prove it can't see any Pip's data. |

Other test data:
- Promo codes: `PIP10` (10% off, max $5) and `WELCOME5` ($5 off $15+, once per customer).
- Gift card: `6050000000004242`, PIN `1234`, balance $25.
- Pip's uses the **POS (API) menu**; Burger Bros uses the **manual menu**. See [docs/MENU_SETUP.md](docs/MENU_SETUP.md).
- Garden Salad has **no POS code**, so ordering it always lands in the restaurant's *Rescue* queue.
- Nashville Hot Chicken starts with 12 in stock at Main St and shows "Only N left" at 5 or fewer.
- Store *Training Kitchen* is hidden from customers. Staff can practice there.

Give `hq@pips.test` only to people you trust: it can change brand colours, offers and loyalty rules for everyone.

---

## 2. Android (both apps): install the APKs

The built APKs are on this PC:

- `D:\qsr-platform\apps\customer_mobile\build\app\outputs\flutter-apk\app-release.apk` is the customer app (**Prime Concepts Detroit**). On The Cut, sign in with the prefilled email for the Diamond member, or any other email for a guest. The `alex@pips.test` account belongs to the previous Pip's app (`lib/pips_main.dart`).
- `D:\qsr-platform\apps\operator_mobile\build\app\outputs\flutter-apk\app-release.apk` is the restaurant app (**PCD Kitchen**).

To install:
1. Copy both files to the phone using a USB cable, Google Drive, or by emailing them to yourself.
2. On the phone, tap the file. If Android blocks it, allow **Install unknown apps** for the app you opened it from (Files, Drive or Chrome), then tap the file again.
3. Open **PCD** and **PCD Kitchen**. The phone needs internet.

If the phone is plugged in with USB debugging on, you can install straight from the PC:
```powershell
cd D:\qsr-platform\apps\customer_mobile; D:\dev\flutter\bin\flutter.bat install --release
```
```powershell
cd D:\qsr-platform\apps\operator_mobile; D:\dev\flutter\bin\flutter.bat install --release
```

To rebuild after changes:
```powershell
cd D:\qsr-platform\apps\customer_mobile; D:\dev\flutter\bin\flutter.bat build apk --release
```

---

## 3. iPhone

Apple only lets you install native apps through Xcode on a Mac or through TestFlight. This PC has no Mac, so there are three ways to test.

### Option A: the hosted web apps (easiest, works anywhere)

Both apps are published on GitHub Pages:
- Pip's (customer): **https://kuro-2.github.io/Restaurant-Operation-System-App/**
- PCD Kitchen (restaurant): **https://kuro-2.github.io/Restaurant-Operation-System-App/restaurant/**

1. On the iPhone, open a link in **Safari**.
2. Tap Share → **Add to Home Screen**. It then opens full-screen like a normal app. Add both if you want both.

The two apps keep separate sign-ins even though they share one web address, so a staff sign-in never shows up in the customer app.

To republish both after a change, run:
```powershell
D:\qsr-platform\tools\deploy_pages.ps1
```
### Option B: web apps over Wi-Fi (free, both apps)

This is the same Flutter code, compiled for the web.

1. Build the web apps on this PC. They are already built, but rebuild after any change:
   ```powershell
   cd D:\qsr-platform\apps\customer_mobile; D:\dev\flutter\bin\flutter.bat build web --release
   ```
   ```powershell
   cd D:\qsr-platform\apps\operator_mobile; D:\dev\flutter\bin\flutter.bat build web --release
   ```
2. Start the two local servers, each in its own terminal window:
   ```powershell
   cd D:\qsr-platform; node tools/dev_server/serve.mjs apps/customer_mobile/build/web 8080
   ```
   ```powershell
   cd D:\qsr-platform; node tools/dev_server/serve.mjs apps/operator_mobile/build/web 8081
   ```
   Each server prints a `Phone: http://192.168.x.x:8080` line. That is your PC's address on the Wi-Fi.
3. Connect the iPhone to the **same Wi-Fi** and open that address in **Safari**. Use port 8080 for Pip's and 8081 for the restaurant app.
   - If it doesn't load, Windows Firewall is blocking Node. Allow **Node.js** on *Private networks* when Windows asks, or go to Windows Security → Firewall → Allow an app.
4. In Safari, tap Share → **Add to Home Screen**. The app then opens full-screen like a normal app.

Things a web app on iPhone can't do: Apple Wallet passes and push notifications. Those aren't wired to real certificates in this build anyway.

### Option C: real iOS apps through TestFlight (needs an Apple Developer account, $99/yr)

`codemagic.yaml` in the repo builds the iOS apps on Codemagic's cloud Macs.
1. In App Store Connect, create two apps with bundle IDs `com.pips.customerMobile` and `com.pips.operatorMobile`.
2. In App Store Connect, create an API key (Users and Access → Integrations).
3. Sign in to codemagic.io with GitHub and add the repo `kuro-2/Restaurant-Operation-System-App`. Under Team settings → Integrations, add the App Store Connect key with the name `pips_asc`. Turn on automatic code signing.
4. Run the workflows **Customer app → TestFlight** and **Restaurant app → TestFlight**.
5. Install **TestFlight** on the iPhone, accept the invite, and install both apps.

---

## 4. End-to-end test script (use both phones)

Use one phone as the **restaurant** (PCD Kitchen, signed in as `manager@pips.test`). Note: the PCD customer app runs on demo data and does not send orders to the restaurant yet (see docs/GO_LIVE_CHECKLIST.md, item 1). To place real orders for this test, run the older Pip's customer app (`flutter run -t lib/pips_main.dart` in apps/customer_mobile).

**A. Guest order → kitchen → pickup**
1. Customer: open Pip's, tap **Order as a guest**, and enter a name and a 10-digit phone number.
2. Customer: open Seasoned Fries. Size is required, so *Add to bag* stays off until you pick one. Add a Smash Burger, choose **Double**, and add extra cheese.
3. Customer: open the bag. Watch the "$X away from free fries" meter. Add items until the total passes $15 and the free fries appear as **FREE**.
4. Customer: tip 15% and tap **Place order**. The tracking screen shows *Got it*.
5. Restaurant: go to **Orders → New**. The order appears within a few seconds. Tap **Start cooking**, then **Mark ready**. The customer's tracker updates by itself through realtime or a 5-second refresh.
6. Restaurant: tap **Picked up**. As a guest, the customer sees "Claim N points". Tap **Create account** to turn those points into Pip Points.

**B. Member features**
1. Sign out, then sign in as `alex@pips.test`. You'll see "Hi Alex!", the Gold tier, and **Pip's Secret Melt** on the menu (secret items are for Gold and VIP only).
2. Go to Rewards. Tap **Use** on *Free Seasoned Fries*. In the bag the fries show as a reward, and points are held, then taken after the order is placed.
3. Enter promo code `PIP10` in the bag. The discount line appears. Enter an invalid code and you get a friendly error.
4. Pay with **Visa ···· 0002 (test decline)** and you get a *Payment declined* dialog. No order is created.
5. Turn on **Use a gift card** and enter `6050000000004242` with PIN `1234`. The gift card is applied before the card is charged.
6. Tap **Order again** in Orders. The same items, with the same choices, go back in the bag.
7. Go to Me → Allergies and pick *Dairy*. Back on the menu, tap **Show good fit**. Items with dairy are hidden, and the item sheet warns you about them.
8. Tap the heart on a few items, then open the **♥ Faves** category.
9. Create a new account with *Create account*. You get 100 bonus points and a welcome screen. Put Alex's referral code (from Rewards) in the referral field. Alex gets 500 points once the new member's first order is picked up.

**C. Scheduling and curbside**
1. In the bag, tap the time and choose **Tomorrow** and a slot. Slots that are full are disabled.
2. Choose **Curbside**. The app asks for your car. After placing the order, tap **I'm here** on the tracking screen. On the restaurant side the order shows "Here: Blue Civic · spot 4".

**D. Rush controls (restaurant → customer, live)**
1. Restaurant: Home → Kitchen is busy → **+30**. On the customer menu the "Ready in about" time goes up by 30 minutes after a pull-to-refresh.
2. Restaurant: **Pause 20 min**. The customer sees "paused" and can only schedule ahead. Tap **Resume now** to undo.
3. Restaurant: Menu → Items → Nashville Hot Chicken → **86 it**. The customer sees *Sold out*. Set it back to *In stock*.
4. Restaurant: drag the slot capacity down to 1. On the customer side, the second order in the same 15-minute slot shows that slot as *Full*.

**E. POS failure and rescue**
1. Customer: order a **Garden Salad**. It has no POS code.
2. Restaurant: Orders shows a red badge, and the order is in **Rescue**. Try **Retry**: it fails again because the item is still unmapped. Then do one of these:
   - **⋮ → Print ticket & cook manually** moves the order to Cooking.
   - Or **⋮ → Cancel & refund customer**. The customer's tracker shows *Refunded*.
3. Restaurant: More → POS connection → turn on **Simulate POS outage**. Every new order now lands in Rescue. Turn it off again afterwards.

**F. Refunds and roles**
1. Restaurant (`lead@pips.test`): open a finished order → **Refund…**. A $5 partial refund works. $25 or **Full** is refused because it needs a manager.
2. Exception: a shift lead *can* fully refund an order in the **Rescue** queue (⋮ → Cancel & refund), because the store failed to send it.
3. Restaurant (`manager@pips.test`): a full refund works. Guests → Refunds shows it with both the card refund and the Toast void.
4. Sign in as `runner@pips.test`. The runner can only hand orders over and gets no Start cooking or Refund buttons.

**G. Guest issue → automatic make-good**
1. Customer (signed in): open a completed order → **Something wrong?** → *Food was cold*. You get 300 Pip Points right away. The button only appears once the order is ready (or 10 minutes late), and each order can be reported once.
2. Restaurant: Guests → **Issues** shows the ticket. Close any open ones with *Called back* or *Give 300 pts* (members only; a shift lead can give at most 1,000 points, a manager 5,000).

**H. Offers and branding (HQ)**
1. As `manager@pips.test`, go to Menu → Offers → **New offer** and create "Lunch deal", 15% off, code LUNCH15. It shows *Needs HQ*, and customers can't use it yet.
2. As `hq@pips.test`, tap **Approve**. Code `LUNCH15` now works in the customer bag.
3. Try a title like "Guaranteed best in town". The server blocks it by policy.
4. Go to More → **Brand theme studio** and pick *Ocean*. Tap **Check contrast**, which passes, then **Publish**. Fully close and reopen the customer app, and it shows the new colors.
5. Pick *Too light (fails)* and run the contrast check. It lists the failing pairs and **Publish stays disabled**.

**I. Group order (two customer phones or browser tabs)**
1. Phone 1: Me → *Start or join a group order* → **Start a group order**. It gives a code like `PIP-1234`.
2. Phone 2: join with that code, add items from the menu, come back to the group screen and tap **Send my items**. The host also adds their own items and taps **Send my items**.
3. Phone 1: the host sees both people. Tap **Lock group & check out**. Everyone's items end up in one bag and the host pays once.

**I2. Sales & settlement (manager or HQ)**
1. Restaurant (`manager@pips.test`): More → **Sales & settlement**. Pick *Today*, *7 days*, *This month* or your own dates. You see net sales, orders, average ticket, refunds, money breakdown, sales by day, order type, payment method and best sellers. These match the orders you placed.
2. Tap **Close out these dates**. A settlement appears with royalty 5% and ad fund 3% of the net. Doing it again for the same dates updates the same record.
3. Sign in as `lead@pips.test`. The Sales & settlement entry isn't there, because it is manager-only and the server also refuses it.

**J. Isolation, privacy, extras**
1. Sign in to the restaurant app as `owner@burgerbros.test`. It shows only Burger Bros. No Pip's orders, customers or stores are visible.
2. Customer: Me → Privacy & data → **Delete my account**. The account is anonymized and you're signed out. Ledgers are kept without your name.
3. **Ask Pip** (the bag icon on the menu): try "something vegan", "under $7", "no dairy" and "spicy".
4. Tablet or desktop browser: open the customer web app in a wide window or on an iPad. The tabs move to a side rail, the menu shows 2–3 columns, and other screens stay at a comfortable reading width.
5. App icon and splash: Pip appears on the home screen icon and on the launch screen on both phones (pink bag for the customer app, dark background with steam for the restaurant app).
6. Accessibility: turn on VoiceOver or TalkBack and larger text. Buttons are announced and the layouts reflow. With Reduce Motion on, Pip stops bouncing and text appears instantly.


**K. Menu setup: manual or API (HQ)**
1. Sign in to the restaurant app as `owner@burgerbros.test`. Menu shows *Manual menu* and a **New item** button.
2. Tap **New item**. Save it empty: every missing field is highlighted. Fill in a name, a description of at least 10 characters, a category (*+ New* makes one), a price, allergens and a photo (*Choose photo*). The preview at the top shows what customers will see. Tap **Add to menu**.
3. Back on Menu, the item is listed under its category with its photo. Tap it → **Edit item** opens it again with everything filled in. (The customer apps in this repo are built for Pip's; a Burger Bros customer app would show it straight away, and its orders would go straight to the kitchen board because there is no POS.)
4. Menu setup → **Options → New group**: make "Sauce", *Pick one*, *Required*, with 2 options. Edit the item and tick it.
5. Sign in as `hq@pips.test`. Menu shows *Menu from your POS (API)*, with no New item button. Item sheets only allow stock, store price and visibility. Menu setup → **Create API key** and follow the instructions on that screen (or [docs/MENU_SETUP.md](docs/MENU_SETUP.md)). Send a broken menu: you get a list of every problem and nothing changes. Then revoke the key.
6. As `manager@pips.test`, Menu setup shows the method but can't switch it (HQ only).

**L. Team, hours, appearance**
1. As `manager@pips.test`: More → Store settings & team → **Add**. Enter a name, an email you can receive, and a role. You get a code like `AB12-CD34`, valid for 7 days.
2. On another phone, in the restaurant app, tap **New team member? Create account** with that email, sign in, and enter the code. The new person lands in the store with that role. A manager can add shift leads, kitchen and runners; only HQ can add managers.
3. **Opening hours → Edit**: close a day or change its hours. The customer app shows the store as closed outside these hours.
4. More → **Appearance**: Auto, Light or Dark. It changes instantly and is remembered on that device.

---

## 5. Automated checks (on the PC)

```powershell
cd D:\qsr-platform; D:\dev\flutter\bin\dart.bat analyze packages apps
```
```powershell
cd D:\qsr-platform\packages\toast_modifier_engine; D:\dev\flutter\bin\dart.bat test
```
```powershell
cd D:\qsr-platform\services\core_api; npm test
```
```powershell
cd D:\qsr-platform\services\realtime_edge; go test ./...
```
```powershell
cd D:\qsr-platform\supabase\functions\_shared; D:\dev\deno\deno.exe test
```
The 81 database checks run against the live database inside a transaction that is always rolled back:
```powershell
psql "postgresql://postgres:<password>@db.mjuxzellwtompiojnhph.supabase.co:5432/postgres?sslmode=require" -v ON_ERROR_STOP=1 -f D:\qsr-platform\supabase\tests\functional_and_rls_test.sql
```
A passing run ends with `ALL CHECKS PASSED`.

## 6. What is real and what is simulated

| Real (live in Supabase) | Simulated until you have the accounts |
|---|---|
| Accounts, guest sessions, menu, modifiers, pricing, tax, promos, rewards, points ledger, gift cards, orders, scheduling, capacity, refunds (DB side), tickets, consents, audit logs, theme publishing, realtime updates, role security, brand isolation | **Payments**: `MockPaymentAdapter`. No card is charged; card ending 0002 always declines. **Toast POS**: the handoff is simulated in the database with the same rules (POS codes, outages, retries). **Apple/Google Wallet**: the pass record is created but not signed (needs certificates). **Push/SMS**: consent is recorded but nothing is sent. |

## 7. Connecting real services later

- **Edge Functions** (Toast webhook and loyalty): run `supabase login` with the account that owns this project, then:
  ```powershell
  cd D:\qsr-platform; supabase link --project-ref mjuxzellwtompiojnhph; supabase secrets set TOAST_WEBHOOK_SECRET=<from Toast>; supabase functions deploy toast-webhook --no-verify-jwt; supabase functions deploy toast-loyalty --no-verify-jwt
  ```
- **Stripe/Adyen**: implement `PaymentGatewayPort` in `packages/payment_port` and switch the provider in `apps/customer_mobile/lib/state/providers.dart`.
- **Toast partner API**: replace `app.pos_handoff` with an Edge Function that uses `services/core_api` (token cache, modifier graph).
