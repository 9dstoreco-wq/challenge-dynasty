-- Prueba: el club puede registrar un pago en efectivo y cancelar reservas de SUS canchas;
-- nadie mas puede, y no se puede cobrar dos veces.
-- SEGURA: BEGIN ... ROLLBACK. Solo base LOCAL.
begin;
do $$
declare
  v_owner uuid := gen_random_uuid(); v_player uuid := gen_random_uuid(); v_attacker uuid := gen_random_uuid();
  v_org uuid; v_res uuid; v_be uuid; v_bk1 uuid; v_bk2 uuid;
  v_status text; v_pay text; v_paid numeric; v_n int; v_err text; v_meta jsonb;
begin
  insert into auth.users(id, email, aud, role) values
    (v_owner, 'ag-owner@test.local', 'authenticated', 'authenticated'),
    (v_player, 'ag-player@test.local', 'authenticated', 'authenticated'),
    (v_attacker, 'ag-att@test.local', 'authenticated', 'authenticated');
  insert into public.profiles(id, username, display_name) values
    (v_owner, 'agowner' || substr(v_owner::text,1,6), 'O'), (v_player, 'agplayer' || substr(v_player::text,1,6), 'P'), (v_attacker, 'agatt' || substr(v_attacker::text,1,6), 'A');
  insert into public.organizations(owner_id, organization_type, name, status) values (v_owner, 'club', 'Agenda Club', 'active') returning id into v_org;
  insert into public.organization_resources(organization_id, name, resource_type, capacity, status) values (v_org, 'Cancha A', 'cancha', 4, 'active') returning id into v_res;
  insert into public.bookable_entities(owner_id, entity_type, entity_id, organization_resource_id, title, capacity, duration_minutes, price, currency_code, status)
    values (v_owner, 'resource', v_res, v_res, 'Cancha A', 1, 60, 70000, 'COP', 'active') returning id into v_be;
  insert into public.bookings(bookable_id, booked_by, starts_at, ends_at, quantity, status, payment_status, amount, currency_code)
    values (v_be, v_player, now() + interval '1 day', now() + interval '1 day 1 hour', 1, 'pending', 'pending', 70000, 'COP') returning id into v_bk1;
  insert into public.bookings(bookable_id, booked_by, starts_at, ends_at, quantity, status, payment_status, amount, currency_code)
    values (v_be, v_player, now() + interval '2 days', now() + interval '2 days 1 hour', 1, 'pending', 'pending', 70000, 'COP') returning id into v_bk2;

  -- Usuario ajeno: no puede cobrar ni cancelar.
  perform set_config('request.jwt.claims', json_build_object('sub', v_attacker, 'role', 'authenticated')::text, true);
  set local role authenticated;
  begin perform public.club_record_cash_payment(v_bk1); v_err := 'none'; exception when others then v_err := sqlerrm; end;
  if v_err = 'none' then reset role; raise exception 'FAIL: usuario ajeno registro un pago'; end if;
  begin perform public.club_cancel_booking(v_bk2, 'x'); v_err := 'none'; exception when others then v_err := sqlerrm; end;
  if v_err = 'none' then reset role; raise exception 'FAIL: usuario ajeno cancelo una reserva del club'; end if;
  reset role;

  -- Dueno: cobra en efectivo la primera.
  perform set_config('request.jwt.claims', json_build_object('sub', v_owner, 'role', 'authenticated')::text, true);
  set local role authenticated;
  perform public.club_record_cash_payment(v_bk1);
  begin perform public.club_record_cash_payment(v_bk1); v_err := 'none'; exception when others then v_err := sqlerrm; end;
  if v_err = 'none' then reset role; raise exception 'FAIL: se pudo cobrar dos veces la misma reserva'; end if;
  -- y cancela la segunda.
  perform public.club_cancel_booking(v_bk2, 'Lluvia');
  reset role;

  select status, payment_status into v_status, v_pay from public.bookings where id = v_bk1;
  if v_status <> 'confirmed' or v_pay <> 'paid' then raise exception 'FAIL: tras cobro en efectivo quedo %/%', v_status, v_pay; end if;
  select count(*), sum(amount) into v_n, v_paid from public.payment_records where booking_id = v_bk1 and provider = 'cash' and status = 'paid';
  if v_n <> 1 or v_paid <> 70000 then raise exception 'FAIL: payment_records efectivo n=% monto=%', v_n, v_paid; end if;
  select status, metadata into v_status, v_meta from public.bookings where id = v_bk2;
  if v_status <> 'cancelled' or v_meta->>'cancelled_by' <> 'club' then raise exception 'FAIL: cancelacion del club quedo % %', v_status, v_meta; end if;

  raise notice 'PASS club_agenda_actions';
end $$;
rollback;
