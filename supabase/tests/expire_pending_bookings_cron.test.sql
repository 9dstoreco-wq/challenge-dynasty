-- Prueba: existe una tarea programada que vence las reservas sin pagar, y al correr libera el
-- turno. Antes no habia ningun cron.schedule para expire_pending_booking_offers (verificado en
-- produccion 2026-12-09): una reserva pendiente sin pagar bloqueaba la cancha para siempre.
-- SEGURA: BEGIN ... ROLLBACK. Solo base LOCAL.
begin;
do $$
declare
  v_owner uuid := gen_random_uuid(); v_player uuid := gen_random_uuid();
  v_be uuid; v_bk uuid; v_bk_failed uuid; v_status text; v_cmd text;
begin
  select command into v_cmd from cron.job where jobname = 'expire_pending_bookings';
  if v_cmd is null then raise exception 'FAIL: no hay tarea programada expire_pending_bookings'; end if;

  insert into auth.users(id, email, aud, role) values
    (v_owner, 'ex-owner@test.local', 'authenticated', 'authenticated'),
    (v_player, 'ex-player@test.local', 'authenticated', 'authenticated');
  insert into public.profiles(id, username, display_name) values
    (v_owner, 'exowner' || substr(v_owner::text,1,6), 'O'), (v_player, 'explayer' || substr(v_player::text,1,6), 'P');
  insert into public.bookable_entities(owner_id, entity_type, title, capacity, duration_minutes, price, currency_code, status)
    values (v_owner, 'resource', 'EX court', 1, 60, 50000, 'COP', 'active') returning id into v_be;
  insert into public.bookings(bookable_id, booked_by, starts_at, ends_at, quantity, status, payment_status, amount, currency_code, created_at)
    values (v_be, v_player, now() + interval '2 days', now() + interval '2 days 1 hour', 1, 'pending', 'pending', 50000, 'COP', now() - interval '30 minutes')
    returning id into v_bk;
  -- Pago rechazado por Wompi (payment_status failed): tambien debe vencer, si no la cancha queda bloqueada.
  insert into public.bookings(bookable_id, booked_by, starts_at, ends_at, quantity, status, payment_status, amount, currency_code, created_at)
    values (v_be, v_player, now() + interval '3 days', now() + interval '3 days 1 hour', 1, 'pending', 'failed', 50000, 'COP', now() - interval '30 minutes')
    returning id into v_bk_failed;

  execute v_cmd;
  select status into v_status from public.bookings where id = v_bk;
  if v_status <> 'expired' then raise exception 'FAIL: la reserva sin pagar quedo en % tras correr la tarea', v_status; end if;
  select status into v_status from public.bookings where id = v_bk_failed;
  if v_status <> 'expired' then raise exception 'FAIL: la reserva con pago rechazado quedo en % (cancha bloqueada)', v_status; end if;

  raise notice 'PASS expire_pending_bookings_cron';
end $$;
rollback;
