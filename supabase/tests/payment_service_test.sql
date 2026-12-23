-- =============================================================================
-- Payment service (schema pay): who may call it, amounts, one-time settling, refunds, app separation.
-- Runs inside a transaction and ROLLS BACK. Every check raises; a clean run ends with "PAYMENT SERVICE: ALL CHECKS PASSED".
-- The whole flow with Stripe and Toast stand-ins: supabase/tests/payments_e2e.ts
-- =============================================================================
\set ON_ERROR_STOP 1
\set QUIET 1
begin;
create function pg_temp.ok(cond boolean, msg text) returns void language plpgsql as $$
begin
  if cond is not true then raise exception 'CHECK FAILED: %', msg; end if;
end $$;
create function pg_temp.err(p_sql text) returns text language plpgsql as $$
begin
  execute p_sql;
  return null;
exception when others then return sqlerrm;
end $$;

do $$
declare f regprocedure; t regclass; n integer := 0; a jsonb; b jsonb; m pay.merchants; m2 pay.merchants; p jsonb; x pay.payments; r jsonb; i integer; body jsonb;
begin
  -- 1. nobody but the service role
  for f in select pr.oid::regprocedure from pg_proc pr join pg_namespace ns on ns.oid = pr.pronamespace
            where (ns.nspname = 'public' and (pr.proname ~ '^pay_' or pr.proname = 'demo_shop_config')) or ns.nspname = 'pay' loop
    perform pg_temp.ok(not has_function_privilege('anon', f, 'execute') and not has_function_privilege('authenticated', f, 'execute'), f || ' is closed to the apps');
    n := n + 1;
  end loop;
  perform pg_temp.ok(n > 30, 'the functions were found');
  for t in select c.oid::regclass from pg_class c where c.relnamespace = 'pay'::regnamespace and c.relkind = 'r' loop
    perform pg_temp.ok((select relrowsecurity from pg_class where oid = t) and not has_table_privilege('anon', t, 'select') and not has_table_privilege('authenticated', t, 'select'), t || ' is closed');
  end loop;
  perform pg_temp.ok(not has_schema_privilege('authenticated', 'pay', 'usage'), 'schema pay is closed');
  perform pg_temp.ok(pg_temp.err($q$select pay.add_staff('nobody@nowhere.test')$q$) ilike '%No confirmed login%', 'staff need a confirmed login first');

  -- 2. restaurants and apps
  a := public.pay_admin_merchant_add('t', false, '{"name":"Test Grill","owner_email":"O@grill.test"}');
  b := public.pay_admin_merchant_add('t', false, '{"name":"Test Grill","owner_email":"o@grill.test"}');
  perform pg_temp.ok(a ->> 'slug' = 'test-grill' and b ->> 'slug' = 'test-grill-2' and a ->> 'owner_email' = 'o@grill.test', 'names stay apart');
  perform pg_temp.ok(not (public.pay_admin_merchant_add('t', true, '{"name":"Real Grill","owner_email":"o@grill.test"}') ->> 'accepting')::boolean, 'a real restaurant starts switched off');
  perform public.pay_merchant_account((a ->> 'id')::uuid, 'acct_a');
  perform pg_temp.ok(pg_temp.err(format('select public.pay_merchant_account(%L, %L)', a ->> 'id', 'acct_other')) is not null, 'an account can''t be swapped');
  a := public.pay_merchant_sync('acct_a', '{"details_submitted":true,"charges_enabled":true,"payouts_enabled":true,"requirements":[]}');
  perform pg_temp.ok(a ->> 'state' = 'READY', 'ready');
  r := public.pay_admin_app_save('t', false, jsonb_build_object('name', 'App One', 'merchants', jsonb_build_array(a ->> 'id')));
  perform pg_temp.ok((select key_hash <> r ->> 'access_key' and key_hint = '…' || right(r ->> 'access_key', 4) from pay.apps where id = (r ->> 'id')::uuid), 'the access key is not stored');
  perform pg_temp.ok(public.pay_app_by_key(r ->> 'access_key') ->> 'name' = 'App One' and public.pay_app_by_key('nope') is null, 'the key finds its app');

  -- 3. a payment
  body := '{"restaurant":"test-grill","amount":1000,"reference":"o-1","return_url":"https://a.test"}';
  p := public.pay_start((r ->> 'id')::uuid, body);
  perform pg_temp.ok(p ->> 'status' = 'waiting' and (public.pay_start((r ->> 'id')::uuid, body) ->> 'payment_id') = p ->> 'payment_id', 'same reference, same payment');
  perform pg_temp.ok(pg_temp.err(format('select public.pay_start(%L, %L)', r ->> 'id', body || '{"amount":1001}')) ilike 'reference_used:%', 'same reference, other amount');
  foreach body in array array['{"amount":49}', '{"amount":"1000"}', '{"amount":10.5}', '{"amount":-5}', '{"currency":"eur"}', '{"expires_at":"2020-01-01"}']::jsonb[] loop
    perform pg_temp.ok(pg_temp.err(format('select public.pay_start(%L, %L)', r ->> 'id', '{"restaurant":"test-grill","amount":1000,"reference":"bad","return_url":"https://a.test"}'::jsonb || body)) ilike 'bad_request:%', 'refused: ' || body::text);
  end loop;
  perform pg_temp.ok(pg_temp.err(format('select public.pay_start(%L, %L)', r ->> 'id', '{"restaurant":"test-grill-2","amount":1000,"reference":"z","return_url":"https://a.test"}')) ilike 'unknown_restaurant:%', 'only its own restaurants');

  -- 4. settled once; an expiry after "paid" changes nothing
  p := public.pay_settle(p ->> 'payment_id', '{"state":"paid","amount":1000,"currency":"usd","payment_id":"pi_1"}');
  perform public.pay_settle(p ->> 'payment_id', '{"state":"expired"}');
  perform public.pay_settle(p ->> 'payment_id', '{"state":"paid","amount":5,"currency":"usd","payment_id":"pi_2"}');
  select * into x from pay.payments where ref = p ->> 'payment_id';
  perform pg_temp.ok(x.status = 'paid' and x.paid_cents = 1000 and x.provider_payment_id = 'pi_1' and x.auto_refund is null, 'paid stays paid');

  -- 5. refunds never pass the amount paid
  b := public.pay_refund_start(null, x.ref, 600, 'r1', null, 'APP', null);
  perform pg_temp.ok(pg_temp.err(format('select public.pay_refund_start(null, %L, 401, %L, null, %L, null)', x.ref, 'r2', 'APP')) ilike 'too_much:%', 'a pending refund counts');
  perform public.pay_refund_result((b #>> '{refund,id}')::uuid, 'succeeded', 're_1', null);
  b := public.pay_refund_start(null, x.ref, null, 'r3', null, 'APP', null);
  perform pg_temp.ok((b #>> '{refund,amount_cents}')::int = 400, 'the rest');
  perform public.pay_refund_result((b #>> '{refund,id}')::uuid, 'succeeded', 're_2', null);
  perform pg_temp.ok((select status = 'refunded' and refunded_cents = 1000 from pay.payments where id = x.id), 'fully refunded');
  perform public.pay_refund_sync(x.ref, '[{"id":"re_2","amount":400,"status":"failed","error":"lost_or_stolen_card"}]');
  perform pg_temp.ok((select status = 'paid' and refunded_cents = 600 from pay.payments where id = x.id), 'a refund the bank returns is taken off again');

  -- 6. the owner link: email needed, five tries
  perform public.pay_admin_owner_link('t', (a ->> 'id')::uuid, pay.sha256('tok'));
  for i in 1..5 loop perform public.pay_owner_open('tok', 'wrong@x.test'); end loop;
  perform pg_temp.ok(not (public.pay_owner_open('tok', 'o@grill.test') ->> 'ok')::boolean, 'five wrong tries end the link');
end $$;
rollback;
\echo 'PAYMENT SERVICE: ALL CHECKS PASSED'
