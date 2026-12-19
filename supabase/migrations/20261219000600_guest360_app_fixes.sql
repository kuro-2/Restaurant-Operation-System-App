-- Guest 360 (Nexora) fixes, found while building Nexora's /api/catering/guests/app/inbound:
--  * A member with no usual restaurant was sent without a Nexora store, which Nexora refuses.
--    Fall back to the restaurant of their latest order, then their latest booking, then the
--    brand's default Nexora store.
--  * Guests and orders without a Nexora store now wait as "Pick the Nexora store…" (like
--    reservations already did) and go again by themselves once the restaurant is mapped.
--  * A member's version also moves when only their points change (it used customers.updated_at
--    plus a counter that wrapped every 1000 loyalty changes).
-- The restaurant a queued record belongs to (for a member: usual, else latest order, else latest booking).
create or replace function app.g360_store_of(p_kind text, p_entity uuid) returns uuid
language sql stable security definer set search_path = public, app as $$
  select case p_kind
    when 'RESERVATION' then (select store_id from reservations where id = p_entity)
    when 'ORDER' then (select store_id from orders where id = p_entity)
    else coalesce((select preferred_store_id from customers where id = p_entity),
                  (select store_id from orders where customer_id = p_entity and status <> 'PENDING_PAYMENT' order by coalesce(placed_at, updated_at) desc limit 1),
                  (select store_id from reservations where customer_id = p_entity order by start_at desc limit 1)) end;
$$;

create or replace function app.g360_payload(o guest360_outbox, p_settings jsonb) returns jsonb
language plpgsql stable security definer set search_path = public, app as $$
declare c customers; la loyalty_accounts; lp loyalty_programs; r reservations; s stores; ord orders; loc text;
begin
  if o.kind = 'GUEST' then
    select * into c from customers where id = o.entity_id;
    if not found or c.is_anonymized then return null; end if;
    select * into la from loyalty_accounts where customer_id = c.id;
    select * into lp from loyalty_programs where id = la.program_id;
    return app.g360_guest_json(c) || jsonb_strip_nulls(jsonb_build_object(
      'version', (extract(epoch from greatest(c.updated_at, c.created_at, coalesce(la.updated_at, c.created_at))) * 1000)::bigint,
      'memberSince', c.created_at, 'homeLocationId', app.g360_location(p_settings, app.g360_store_of('GUEST', c.id)),
      'loyalty', case when la.id is null then null else jsonb_build_object('memberId', la.toast_loyalty_identifier, 'program', lp.name,
        'tier', la.tier, 'tierName', app.tier_info(lp, la.tier) ->> 'name', 'points', la.points_balance - la.points_held,
        'lifetimePoints', la.lifetime_points, 'pointsLabel', lp.points_label,
        'pointsValueCents', case when lp.redeem_points_per_dollar > 0 then floor((la.points_balance - la.points_held) * 100.0 / lp.redeem_points_per_dollar)::int else 0 end,
        'lastActivityAt', la.last_activity_at) end));
  elsif o.kind = 'RESERVATION' then
    select * into r from reservations where id = o.entity_id;
    if not found or r.status in ('PENDING_PAYMENT') then return null; end if;
    select * into s from stores where id = r.store_id;
    loc := app.g360_location(p_settings, s.id);
    if r.customer_id is not null then select * into c from customers where id = r.customer_id; end if;
    return jsonb_strip_nulls(jsonb_build_object('id', r.id, 'version', r.version + r.ot_version * 0, 'deleted', r.status = 'FAILED',
      'venue', jsonb_build_object('id', s.id, 'name', s.name, 'locationId', loc, 'timezone', s.timezone),
      'status', case when r.status = 'FAILED' then 'CANCELLED' else r.status end,
      'channel', case r.source when 'APP' then 'APP' when 'OPENTABLE' then 'ONLINE' when 'PHONE' then 'PHONE' when 'WALK_IN' then 'WALK_IN' else r.source end,
      'partySize', r.party_size,
      'startLocal', to_char(r.start_at at time zone s.timezone, 'YYYY-MM-DD HH24:MI:SS'),
      'endLocal', to_char((r.start_at + make_interval(mins => r.duration_minutes)) at time zone s.timezone, 'YYYY-MM-DD HH24:MI:SS'),
      'startUtc', to_char(r.start_at at time zone 'UTC', 'YYYY-MM-DD"T"HH24:MI:SS"Z"'),
      'externalSource', case when r.ot_reservation_id is not null then 'opentable' else 'pcd-app' end,
      'externalId', coalesce(r.ot_reservation_id, r.id::text), 'tableLabel', r.table_label, 'occasion', r.occasion,
      'seatingPreference', r.seating_preference, 'dietary', r.dietary, 'notes', r.special_request, 'cancelReason', r.cancel_reason,
      'bookedAtLocal', to_char(r.created_at at time zone s.timezone, 'YYYY-MM-DD HH24:MI:SS'),
      'guest', case when c.id is not null then app.g360_guest_json(c)
                    else jsonb_strip_nulls(jsonb_build_object('firstName', r.first_name, 'lastName', r.last_name, 'email', lower(r.email), 'phone', r.phone_10d,
                           'sourceSystem', 'pcd-app')) end));
  else
    select * into ord from orders where id = o.entity_id;
    if not found or ord.status = 'PENDING_PAYMENT' then return null; end if;
    select * into s from stores where id = ord.store_id;
    if ord.customer_id is not null then select * into c from customers where id = ord.customer_id; end if;
    return jsonb_strip_nulls(jsonb_build_object('id', ord.id, 'version', extract(epoch from ord.updated_at)::bigint,
      'locationId', app.g360_location(p_settings, s.id), 'storeName', s.name, 'orderNumber', ord.order_number, 'status', ord.status,
      'orderedAtLocal', to_char(coalesce(ord.placed_at, ord.updated_at) at time zone s.timezone, 'YYYY-MM-DD HH24:MI:SS'),
      'orderedAtUtc', to_char(coalesce(ord.placed_at, ord.updated_at) at time zone 'UTC', 'YYYY-MM-DD"T"HH24:MI:SS"Z"'),
      'fulfillment', ord.fulfillment_mode, 'channel', 'APP',
      'guest', case when c.id is not null then app.g360_guest_json(c)
                    else jsonb_strip_nulls(jsonb_build_object('firstName', ord.guest_name, 'email', lower(ord.guest_email), 'phone', ord.guest_phone_10d, 'sourceSystem', 'pcd-app')) end,
      'items', (select coalesce(jsonb_agg(jsonb_build_object('name', item_name, 'quantity', quantity, 'lineTotalCents', line_total_cents,
                  'options', nullif(selections_summary, ''))), '[]'::jsonb) from order_items where order_id = ord.id),
      'subtotalCents', ord.subtotal_cents, 'discountCents', ord.discount_cents, 'taxCents', ord.tax_cents, 'tipCents', ord.tip_cents,
      'deliveryFeeCents', ord.delivery_fee_cents, 'totalCents', ord.total_cents,
      'payment', (select string_agg(method_label, ' + ') from payment_intents where order_id = ord.id and status = 'CAPTURED'),
      'pointsEarned', ord.loyalty_points_earned, 'pointsRedeemed', ord.points_redeemed + ord.loyalty_points_held,
      'toastOrderGuid', ord.toast_order_guid));
  end if;
end $$;

create or replace function app.g360_push() returns jsonb
language plpgsql volatile security definer set search_path = public, app as $$
declare c integration_connections; base text; tok text; src text; o guest360_outbox; p jsonb; res jsonb; app_guests jsonb; app_orders jsonb;
  ids_res bigint[]; ids_app bigint[]; req bigint; n_sent integer := 0;
begin
  for c in select * from integration_connections where provider = 'NEXORA' and store_id is null and mode <> 'OFF' loop
    res := '[]'::jsonb; app_guests := '[]'::jsonb; app_orders := '[]'::jsonb; ids_res := '{}'; ids_app := '{}';
    src := coalesce(nullif(c.settings ->> 'source', ''), 'pcd-app');
    -- records that were waiting for a store mapping go again once the restaurant is mapped
    update guest360_outbox x set status = 'PENDING', next_attempt_at = now(), last_error = null
     where x.brand_id = c.brand_id and x.status = 'FAILED' and x.last_error like 'Pick the Nexora store%'
       and app.g360_location(c.settings, app.g360_store_of(x.kind, x.entity_id)) is not null
       and not exists (select 1 from guest360_outbox y where y.brand_id = x.brand_id and y.kind = x.kind and y.entity_id = x.entity_id and y.status = 'PENDING');
    for o in select * from guest360_outbox where brand_id = c.brand_id and status = 'PENDING' and next_attempt_at <= now()
              order by id limit 200 for update skip locked loop
      p := app.g360_payload(o, c.settings);
      if p is null then
        update guest360_outbox set status = 'SKIPPED', last_error = 'Nothing to send', updated_at = now() where id = o.id;
        continue;
      end if;
      if coalesce(p #>> '{venue,locationId}', p ->> 'locationId', p ->> 'homeLocationId') is null then
        if c.mode = 'SIMULATED' then
          p := case o.kind when 'RESERVATION' then jsonb_set(p, '{venue,locationId}', to_jsonb('not-mapped-yet'::text))
                           when 'GUEST' then p || '{"homeLocationId": "not-mapped-yet"}' else p || '{"locationId": "not-mapped-yet"}' end;
        else
          update guest360_outbox set status = 'FAILED', payload = p, last_error = 'Pick the Nexora store for this restaurant in Integrations → Guest 360.', updated_at = now() where id = o.id;
          continue;
        end if;
      end if;
      update guest360_outbox set payload = p where id = o.id;
      if o.kind = 'RESERVATION' then res := res || p; ids_res := ids_res || o.id;
      elsif o.kind = 'GUEST' then app_guests := app_guests || p; ids_app := ids_app || o.id;
      else app_orders := app_orders || p; ids_app := ids_app || o.id; end if;
    end loop;
    continue when cardinality(ids_res) + cardinality(ids_app) = 0;

    if c.mode = 'SIMULATED' then
      update guest360_outbox set status = 'SIMULATED', sent_at = now(), updated_at = now(), last_error = null where id = any(ids_res || ids_app);
      perform app.log_run(c.brand_id, null, 'NEXORA', 'PUSH', true, c.mode,
        format('Guest 360 (simulated): %s guests, %s orders, %s reservations ready to send.', jsonb_array_length(app_guests), jsonb_array_length(app_orders), jsonb_array_length(res)),
        jsonb_build_object('sample', coalesce(app_guests -> 0, app_orders -> 0, res -> 0)));
      n_sent := n_sent + cardinality(ids_res) + cardinality(ids_app);
      continue;
    end if;

    base := rtrim(coalesce(c.settings ->> 'base_url', ''), '/');
    select d.decrypted_secret into tok from integration_secret_refs r join vault.decrypted_secrets d on d.id = r.vault_secret_id
     where r.brand_id = c.brand_id and r.provider = 'NEXORA' and r.key = 'api_token' and r.store_id is null;
    if base !~ '^https://' or tok is null then
      update guest360_outbox set status = 'PENDING', next_attempt_at = now() + interval '10 minutes', last_error = 'Add the Nexora address and token in Integrations → Guest 360.'
       where id = any(ids_res || ids_app);
      perform public.integration_report(c.brand_id, null, 'NEXORA', 'PUSH', false, 'Nexora address or token missing.');
      continue;
    end if;
    if cardinality(ids_res) > 0 then
      req := net.http_post(url := base || '/api/catering/guests/reservations/inbound',
        body := jsonb_build_object('source', src, 'reservations', res),
        headers := jsonb_build_object('Content-Type', 'application/json', 'Authorization', 'Bearer ' || tok), timeout_milliseconds := 30000);
      update guest360_outbox set status = 'SENDING', request_id = req, attempts = attempts + 1, updated_at = now() where id = any(ids_res);
    end if;
    if cardinality(ids_app) > 0 then
      req := net.http_post(url := base || '/api/catering/guests/app/inbound',
        body := jsonb_build_object('source', src, 'guests', app_guests, 'orders', app_orders),
        headers := jsonb_build_object('Content-Type', 'application/json', 'Authorization', 'Bearer ' || tok), timeout_milliseconds := 30000);
      update guest360_outbox set status = 'SENDING', request_id = req, attempts = attempts + 1, updated_at = now() where id = any(ids_app);
    end if;
    n_sent := n_sent + cardinality(ids_res) + cardinality(ids_app);
  end loop;
  return jsonb_build_object('queued', n_sent);
end $$;
