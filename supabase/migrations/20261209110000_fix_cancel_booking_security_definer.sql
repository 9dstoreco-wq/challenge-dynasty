-- El jugador no podia cancelar su propia reserva.
--
-- BUG ENCONTRADO EN AUDITORIA FUNCIONAL (2026-12-09, prueba real): cancel_booking era
-- SECURITY INVOKER y empieza con SELECT ... FOR UPDATE sobre public.bookings. Esa tabla no
-- tiene politica RLS de UPDATE (a proposito: nadie edita reservas directo), y un SELECT FOR
-- UPDATE bajo RLS solo ve filas que tambien pasan las politicas de UPDATE -> la reserva
-- quedaba invisible y la funcion respondia 'Booking not found' a TODO jugador. Mismo
-- comportamiento confirmado en produccion (prosecdef = false).
--
-- Arreglo: misma logica, ahora SECURITY DEFINER con search_path fijo. La autorizacion ya la
-- hace la propia funcion (booked_by = auth.uid()), igual que create_atomic_booking.
-- No se agrega ninguna politica de UPDATE amplia sobre bookings.

create or replace function public.cancel_booking(p_booking_id uuid)
returns public.bookings
language plpgsql
security definer
set search_path to 'public', 'pg_temp'
as $function$
declare
  v_booking public.bookings;
  v_deadline integer;
begin
  if auth.uid() is null then
    raise exception 'AUTH_REQUIRED';
  end if;

  select * into v_booking from public.bookings where id = p_booking_id for update;
  if not found then
    raise exception 'Booking not found';
  end if;
  if v_booking.booked_by <> auth.uid() then
    raise exception 'Not authorized to cancel this booking';
  end if;
  if v_booking.status not in ('pending', 'confirmed') then
    raise exception 'Booking cannot be cancelled in its current state';
  end if;

  select cancellation_deadline_minutes into v_deadline
  from public.booking_policies where bookable_id = v_booking.bookable_id;
  -- Revision de codigo (2026-12-09): sin politica del club (v_deadline null) se podia cancelar una
  -- reserva que ya empezo o termino. Nunca despues del inicio.
  if now() >= v_booking.starts_at then
    raise exception 'Cancellation deadline has passed';
  end if;
  if v_deadline is not null and now() > v_booking.starts_at - make_interval(mins => v_deadline) then
    raise exception 'Cancellation deadline has passed';
  end if;

  update public.bookings
  set status = 'cancelled', updated_at = now()
  where id = p_booking_id
  returning * into v_booking;

  return v_booking;
end;
$function$;

revoke all on function public.cancel_booking(uuid) from public, anon;
grant execute on function public.cancel_booking(uuid) to authenticated;
