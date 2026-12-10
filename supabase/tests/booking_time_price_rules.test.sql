-- Prueba: create_atomic_booking rechaza reservas en el pasado y cobra segun la duracion.
-- Antes del arreglo: se podia reservar ayer, y reservar de 6am a 10pm (16 horas) costaba lo
-- mismo que un turno de 90 minutos (price * quantity, sin mirar la duracion).
-- SEGURA: BEGIN ... ROLLBACK. Solo base LOCAL.
begin;
do $$
declare
  v_owner uuid := gen_random_uuid(); v_player uuid := gen_random_uuid();
  v_be uuid; v_g uuid; v_amount numeric; v_err text;
  v_day timestamptz := date_trunc('day', now()) + interval '5 days' + interval '15 hours';
begin
  insert into auth.users(id, email, aud, role) values
    (v_owner, 'tp-owner@test.local', 'authenticated', 'authenticated'),
    (v_player, 'tp-player@test.local', 'authenticated', 'authenticated');
  insert into public.profiles(id, username, display_name) values
    (v_owner, 'tpowner' || substr(v_owner::text,1,6), 'O'), (v_player, 'tpplayer' || substr(v_player::text,1,6), 'P');
  insert into public.bookable_entities(owner_id, entity_type, title, capacity, duration_minutes, price, currency_code, status)
    values (v_owner, 'resource', 'TP court', 1, 90, 120000, 'COP', 'active') returning id into v_be;

  perform set_config('request.jwt.claims', json_build_object('sub', v_player, 'role', 'authenticated')::text, true);
  set local role authenticated;

  -- 1) En el pasado: rechazada.
  begin
    perform public.create_atomic_booking(v_player, now() - interval '2 days', now() - interval '2 days' + interval '90 minutes', jsonb_build_array(jsonb_build_object('bookable_id', v_be)));
    v_err := 'none';
  exception when others then v_err := sqlerrm; end;
  if v_err = 'none' then reset role; raise exception 'FAIL: se acepto una reserva en el pasado'; end if;

  -- 2) 16 horas no es multiplo de 90 min: rechazada.
  begin
    perform public.create_atomic_booking(v_player, v_day, v_day + interval '16 hours', jsonb_build_array(jsonb_build_object('bookable_id', v_be)));
    v_err := 'none';
  exception when others then v_err := sqlerrm; end;
  if v_err = 'none' then reset role; raise exception 'FAIL: se acepto una reserva de 16 horas en turnos de 90 min'; end if;

  -- 3) Un turno exacto: 120000.
  v_g := public.create_atomic_booking(v_player, v_day, v_day + interval '90 minutes', jsonb_build_array(jsonb_build_object('bookable_id', v_be)));
  select amount into v_amount from public.bookings where booking_group_id = v_g;
  if v_amount <> 120000 then reset role; raise exception 'FAIL: un turno cobro %', v_amount; end if;

  -- 4) Dos turnos seguidos (3 horas): 240000.
  v_g := public.create_atomic_booking(v_player, v_day + interval '2 hours', v_day + interval '5 hours', jsonb_build_array(jsonb_build_object('bookable_id', v_be)));
  select amount into v_amount from public.bookings where booking_group_id = v_g;
  if v_amount <> 240000 then reset role; raise exception 'FAIL: dos turnos cobraron %', v_amount; end if;

  reset role;
  raise notice 'PASS booking_time_price_rules';
end $$;
rollback;
