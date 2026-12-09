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

do $$
begin
  if exists (select 1 from cron.job where jobname = 'expire_pending_bookings') then
    perform cron.unschedule('expire_pending_bookings');
  end if;
  perform cron.schedule('expire_pending_bookings', '*/5 * * * *', 'select public.expire_pending_booking_offers()');
end $$;

-- La funcion es de mantenimiento: solo la corre el cron (rol postgres), no los usuarios.
revoke all on function public.expire_pending_booking_offers() from public, anon, authenticated;
