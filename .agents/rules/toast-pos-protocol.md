---
trigger: model_decision
description: Apply when touching Toast POS integration — order handoff, menu sync, webhooks, loyalty partner endpoint, refunds/voids, business dates.
globs: ["supabase/functions/**", "services/**", "supabase/migrations/*pos*", "supabase/migrations/*operator*"]
---

# Toast POS protocol rules

| Topic | Rule |
|---|---|
| Auth | Client-credentials token valid 24 h. Cache it; refresh only when ≤ 60 s remain; single-flight refresh. On 401, invalidate and retry once. (`services/core_api/src/toast/toast_auth.ts`) |
| Webhooks | `Toast-Signature` = Base64(HMAC-SHA256(secret, raw body)). Reject drift > ±5 min, bodies > 2 MB (413) before parsing. Store idempotently on `(brand_id, event_guid)`. Answer 2xx fast; process async. |
| Orders | `openedDate = promisedDate` for scheduled orders. Scheduling window ≤ 7 days (`stores.max_future_schedule_days`). Capture payment immediately; tender type OTHER for the mock adapter. |
| Stock | Toast `quantity <= 0` ⇒ `OUT_OF_STOCK` (DB trigger `app.coerce_stock`). Re-check stock synchronously in `place_order`. |
| Menus V3 | Guard modifier recursion with `visitedGroupRefIds`; cap nesting at 5; unmapped items (no `pos_reference_code`) must not be sent — orders containing them go to `FAILED_POS_HANDOFF` (rescue queue). |
| Failure | Handoff failure ⇒ `orders.status = FAILED_POS_HANDOFF`, loyalty hold released < 1 s, staff can Retry / Fallback print / Auto-refund. |
| Business date | 4 AM store-local cutoff (`app.business_date`). Same business date ⇒ Toast **void**; later ⇒ Toast **refund** (`PENDING` until staff marks done). |
| Refunds | Always dual: PSP refund + Toast void/refund. > $20 or FULL requires STORE_MANAGER+. |
| Loyalty | 7 types: SEARCH, INQUIRE, VALIDATE, REDEEM, ACCRUE, REVERSE, SIGNUP (+TRANSFER velocity 429). Unknown identifier ⇒ HTTP 404 `{"errorCode":"ERROR_ACCOUNT_INVALID"}`. |
| Rate limits | Back off on 429 with jitter; never retry non-idempotent POSTs without the same `externalId`. |

Simulation: `app.pos_handoff` stands in for Toast while `pos_integrations.environment = 'SIMULATED'`.
Set `connection_status = 'OFFLINE'` (Restaurant app → POS → Simulate offline) to exercise the rescue flow.
