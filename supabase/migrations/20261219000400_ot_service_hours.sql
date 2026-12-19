-- OpenTable availability (simulated mode) follows the connection's service_hours, as the PCD seed
-- intends; it fell back to the store's ordering hours, which are 24h in the demo, so the simulator
-- offered and booked 3 AM tables. store_hours stays the fallback when no service hours are set.
create or replace function app.ot_sim_availability(p_store uuid, p_date date, p_party integer, p_settings jsonb) returns jsonb
language plpgsql stable security definer set search_path = public, app as $$
declare s stores; h store_hours; t time; slot integer := coalesce((p_settings ->> 'slot_minutes')::int, 15);
  lead integer := coalesce((p_settings ->> 'lead_minutes')::int, 60); last_seat integer := coalesce((p_settings ->> 'last_seating_before_close')::int, 60);
  st timestamptz; dur integer := app.turn_minutes(p_settings, p_party); out jsonb := '[]'::jsonb; last_t time;
  sh jsonb := p_settings -> 'service_hours' -> (extract(dow from p_date)::int)::text; opens time; closes time;
begin
  select * into s from stores where id = p_store;
  if jsonb_typeof(sh) = 'array' and jsonb_array_length(sh) = 2 then
    opens := (sh ->> 0)::time; closes := (sh ->> 1)::time;
  elsif p_settings ? 'service_hours' then
    return out;   -- service hours are set and this day has none: closed for reservations
  else
    select * into h from store_hours where store_id = p_store and day_of_week = extract(dow from p_date)::int;
    if not found then return out; end if;
    opens := h.opens_at; closes := h.closes_at;
  end if;
  last_t := closes - make_interval(mins => last_seat);
  t := opens;
  while t <= last_t loop
    st := (p_date + t) at time zone s.timezone;
    out := out || jsonb_build_object('time', to_char(t, 'HH24:MI'), 'label', to_char(t, 'FMHH12:MI AM'), 'start_at', st,
      'available', st > now() + make_interval(mins => lead) and app.ot_sim_free_table(p_store, st, st + make_interval(mins => dur), p_party) is not null);
    exit when t + make_interval(mins => slot) <= t;   -- midnight wrap
    t := t + make_interval(mins => slot);
  end loop;
  return out;
end $$;
