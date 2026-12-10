-- Programar el vencimiento de reservas sin pagar.
--
-- BUG ENCONTRADO EN AUDITORIA (2026-12-09, verificado en produccion con SELECT sobre cron.job):
-- expire_pending_booking_offers() existe (vence las reservas 'pending' sin pagar despues de
-- booking_policies.payment_hold_minutes, 15 por defecto, y libera el turno), pero NADIE la
-- llamaba: no habia ningun cron.schedule. Una reserva que el jugador nunca pagaba dejaba la
-- cancha ocupada para siempre.
-- Si el pago llega despues de vencida, apply_payment_result ya reconfirma la reserva cuando el
-- turno sigue libre (o la marca para reembolso manual si ya lo tomo otro) -- ver
-- 20261013200000_fix_late_payment_capacity_revalidation.sql.

create extension if not exists pg_cron;

-- Revision de codigo (2026-12-09): un pago RECHAZADO por Wompi deja payment_status='failed' y la
-- version anterior solo vencia payment_status='pending' -> la reserva nunca vencia y la cancha
-- quedaba bloqueada para siempre. Misma logica, ahora incluye 'failed'.
create or replace function public.expire_pending_booking_offers()
returns integer
language plpgsql
set search_path to 'public', 'pg_temp'
as $function$
declare v_count integer := 0;
begin
  with expired as (
    update public.bookings
    set status = 'expired',
        updated_at = now(),
        metadata = coalesce(metadata, '{}'::jsonb) || jsonb_build_object('expired_reason', 'payment_timeout', 'expired_at', now())
    where status = 'pending'
      and payment_status in ('pending', 'failed')
      and created_at + make_interval(mins => coalesce((select bp.payment_hold_minutes from public.booking_policies bp where bp.bookable_id = bookings.bookable_id), 15)) <= now()
    returning id, metadata
  ), wl as (
    update public.booking_waitlist w
    set status = 'expired'
    from expired e
    where w.id = (e.metadata->>'waitlist_entry_id')::uuid and w.status = 'offered'
    returning w.id
  )
  select count(*) into v_count from expired;
  return v_count;
end;
$function$;

do $$
begin
  if exists (select 1 from cron.job where jobname = 'expire_pending_bookings') then
    perform cron.unschedule('expire_pending_bookings');
  end if;
  perform cron.schedule('expire_pending_bookings', '*/5 * * * *', 'select public.expire_pending_booking_offers()');
end $$;

-- La funcion es de mantenimiento: solo la corre el cron (rol postgres), no los usuarios.
revoke all on function public.expire_pending_booking_offers() from public, anon, authenticated;
