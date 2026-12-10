-- Prueba: el club ve las reservas de sus canchas y clases con lo cobrado real (payment_records),
-- y nadie mas puede leerlas.
-- Antes del arreglo el panel "Ingresos del club" leia booking_payment_records, que ningun flujo
-- llena: con pagos Wompi aprobados el club seguia viendo 0 COP.
-- SEGURA: BEGIN ... ROLLBACK. Solo base LOCAL.
begin;
do $$
declare
  v_owner uuid := gen_random_uuid(); v_player uuid := gen_random_uuid(); v_attacker uuid := gen_random_uuid();
  v_org uuid; v_res uuid; v_be uuid; v_bk_paid uuid; v_bk_pending uuid;
  v_rows int; v_paid numeric; v_name text; v_err text;
begin
  insert into auth.users(id, email, aud, role) values
    (v_owner, 'inc-owner@test.local', 'authenticated', 'authenticated'),
    (v_player, 'inc-player@test.local', 'authenticated', 'authenticated'),
    (v_attacker, 'inc-att@test.local', 'authenticated', 'authenticated');
  insert into public.profiles(id, username, display_name) values
    (v_owner, 'incowner' || substr(v_owner::text,1,6), 'Owner'),
    (v_player, 'incplayer' || substr(v_player::text,1,6), 'Ana Jugadora'),
    (v_attacker, 'incatt' || substr(v_attacker::text,1,6), 'Att');
  insert into public.organizations(owner_id, organization_type, name, status) values (v_owner, 'club', 'Inc Club', 'active') returning id into v_org;
  insert into public.organization_resources(organization_id, name, resource_type, capacity, status) values (v_org, 'Cancha A', 'cancha', 4, 'active') returning id into v_res;
  insert into public.bookable_entities(owner_id, entity_type, entity_id, organization_resource_id, title, capacity, duration_minutes, price, currency_code, status)
    values (v_owner, 'resource', v_res, v_res, 'Cancha A', 1, 60, 80000, 'COP', 'active') returning id into v_be;
  insert into public.bookings(bookable_id, booked_by, starts_at, ends_at, quantity, status, payment_status, amount, currency_code)
    values (v_be, v_player, now() + interval '1 day', now() + interval '1 day 1 hour', 1, 'confirmed', 'paid', 80000, 'COP') returning id into v_bk_paid;
  insert into public.bookings(bookable_id, booked_by, starts_at, ends_at, quantity, status, payment_status, amount, currency_code)
    values (v_be, v_player, now() + interval '2 days', now() + interval '2 days 1 hour', 1, 'pending', 'pending', 80000, 'COP') returning id into v_bk_pending;
  insert into public.payment_records(booking_id, provider, provider_payment_id, provider_event_id, amount, currency_code, status, payer_profile_id, paid_at)
    values (v_bk_paid, 'wompi', 'tx-inc-1', 'ev-inc-1', 80000, 'COP', 'paid', v_player, now());

  -- Dueno: ve las 2 reservas, la pagada con 80000 cobrados y el nombre del jugador.
  perform set_config('request.jwt.claims', json_build_object('sub', v_owner, 'role', 'authenticated')::text, true);
  set local role authenticated;
  select count(*), sum(amount_paid), max(player_name) into v_rows, v_paid, v_name from public.get_club_bookings(v_org);
  reset role;
  if v_rows <> 2 then raise exception 'FAIL: el dueno ve % reservas (esperaba 2)', v_rows; end if;
  if v_paid <> 80000 then raise exception 'FAIL: cobrado = % (esperaba 80000)', v_paid; end if;
  if v_name <> 'Ana Jugadora' then raise exception 'FAIL: nombre de jugador = %', v_name; end if;

  -- Otro usuario: no puede leer la agenda del club.
  perform set_config('request.jwt.claims', json_build_object('sub', v_attacker, 'role', 'authenticated')::text, true);
  set local role authenticated;
  begin
    select count(*) into v_rows from public.get_club_bookings(v_org);
    v_err := 'rows=' || v_rows;
  exception when others then v_err := 'denied';
  end;
  reset role;
  if v_err <> 'denied' and v_err <> 'rows=0' then raise exception 'FAIL: usuario ajeno leyo la agenda del club (%)', v_err; end if;

  raise notice 'PASS club_bookings_income';
end $$;
rollback;
