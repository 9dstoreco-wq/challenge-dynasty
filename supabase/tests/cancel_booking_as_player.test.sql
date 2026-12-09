-- Prueba: un jugador con sesion puede cancelar SU reserva pendiente y no la de otro.
-- Antes del arreglo cancel_booking era SECURITY INVOKER y hacia SELECT ... FOR UPDATE sobre
-- bookings, que no tiene politica de UPDATE: la fila quedaba invisible y respondia
-- "Booking not found" -- ningun jugador podia cancelar.
-- SEGURA: BEGIN ... ROLLBACK. Solo base LOCAL.
begin;
do $$
declare
  v_owner uuid := gen_random_uuid(); v_player uuid := gen_random_uuid(); v_other uuid := gen_random_uuid();
  v_be uuid; v_bk uuid; v_bk_started uuid; v_status text; v_err text;
begin
  insert into auth.users(id, email, aud, role) values
    (v_owner, 'cb-owner@test.local', 'authenticated', 'authenticated'),
    (v_player, 'cb-player@test.local', 'authenticated', 'authenticated'),
    (v_other, 'cb-other@test.local', 'authenticated', 'authenticated');
  insert into public.profiles(id, username, display_name) values
    (v_owner, 'cbowner' || substr(v_owner::text,1,6), 'O'), (v_player, 'cbplayer' || substr(v_player::text,1,6), 'P'), (v_other, 'cbother' || substr(v_other::text,1,6), 'X');
  insert into public.bookable_entities(owner_id, entity_type, title, capacity, duration_minutes, price, currency_code, status)
    values (v_owner, 'resource', 'CB court', 1, 60, 50000, 'COP', 'active') returning id into v_be;
  insert into public.bookings(bookable_id, booked_by, starts_at, ends_at, quantity, status, payment_status, amount, currency_code)
    values (v_be, v_player, now() + interval '3 days', now() + interval '3 days 1 hour', 1, 'pending', 'pending', 50000, 'COP') returning id into v_bk;
  -- Reserva que ya empezo (hace 30 min): el jugador no puede cancelarla aunque el club no tenga politica.
  insert into public.bookings(bookable_id, booked_by, starts_at, ends_at, quantity, status, payment_status, amount, currency_code)
    values (v_be, v_player, now() - interval '30 minutes', now() + interval '30 minutes', 1, 'confirmed', 'paid', 50000, 'COP') returning id into v_bk_started;

  -- Otro usuario no puede cancelarla.
  perform set_config('request.jwt.claims', json_build_object('sub', v_other, 'role', 'authenticated')::text, true);
  set local role authenticated;
  begin
    perform public.cancel_booking(v_bk);
    v_err := 'none';
  exception when others then v_err := sqlerrm;
  end;
  reset role;
  if v_err = 'none' then raise exception 'FAIL: otro usuario pudo cancelar una reserva ajena'; end if;

  -- El dueno de la reserva si.
  perform set_config('request.jwt.claims', json_build_object('sub', v_player, 'role', 'authenticated')::text, true);
  set local role authenticated;
  begin
    perform public.cancel_booking(v_bk);
  exception when others then
    reset role;
    raise exception 'FAIL: el jugador no pudo cancelar su reserva: %', sqlerrm;
  end;
  begin
    perform public.cancel_booking(v_bk_started);
    v_err := 'none';
  exception when others then v_err := sqlerrm;
  end;
  reset role;
  if v_err = 'none' then raise exception 'FAIL: el jugador cancelo una reserva que ya habia empezado'; end if;
  select status into v_status from public.bookings where id = v_bk;
  if v_status <> 'cancelled' then raise exception 'FAIL: estado quedo en %', v_status; end if;

  raise notice 'PASS cancel_booking_as_player';
end $$;
rollback;
