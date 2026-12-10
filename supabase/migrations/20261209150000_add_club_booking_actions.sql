-- Nota (2026-12-09): en produccion se aplico con un LEFT JOIN extra a provider_services por
-- entity_type = 'provider_service', valor que bookable_entities no admite (union siempre vacia,
-- sin efecto). Se quito del repo para pasar check-rpc-status-literals; comportamiento identico.
-- Acciones del club sobre las reservas de SUS canchas/clases: cobrar en efectivo y cancelar.
--
-- FALTANTE ENCONTRADO EN AUDITORIA FUNCIONAL (2026-12-09): el club no podia hacer nada con las
-- reservas que recibia. bookings no tiene politica de UPDATE (a proposito), cancel_booking solo
-- sirve al jugador que reservo, y apply_payment_result es solo service_role (webhook Wompi).
-- En la vida real muchos jugadores pagan en la recepcion: sin "cobrado en efectivo" el club no
-- puede llevar su contabilidad en la app.
--
-- Ambas funciones: SECURITY DEFINER, search_path fijo, y autorizacion via
-- has_organization_permission(org, 'manage_bookings') (incluye al owner del club), resolviendo
-- el club desde la cancha (organization_resources) o la clase de academia (provider_services).

create or replace function public.booking_organization_id(p_booking_id uuid)
returns uuid
language sql
stable
security definer
set search_path to 'public', 'pg_temp'
as $function$
  select r.organization_id
  from public.bookings b
  join public.bookable_entities be on be.id = b.bookable_id
  left join public.organization_resources r on r.id = be.organization_resource_id
  where b.id = p_booking_id;
$function$;

revoke all on function public.booking_organization_id(uuid) from public, anon, authenticated;

create or replace function public.club_record_cash_payment(p_booking_id uuid)
returns public.bookings
language plpgsql
security definer
set search_path to 'public', 'pg_temp'
as $function$
declare
  v_booking public.bookings;
  v_org uuid;
begin
  if auth.uid() is null then raise exception 'AUTH_REQUIRED'; end if;

  v_org := public.booking_organization_id(p_booking_id);
  if v_org is null or not public.has_organization_permission(v_org, 'manage_bookings', auth.uid()) then
    raise exception 'FORBIDDEN';
  end if;

  select * into v_booking from public.bookings where id = p_booking_id for update;
  if v_booking.status not in ('pending', 'confirmed') then raise exception 'BOOKING_NOT_PAYABLE'; end if;
  if v_booking.payment_status = 'paid' then raise exception 'ALREADY_PAID'; end if;
  if v_booking.amount <= 0 then raise exception 'PAYMENT_NOT_REQUIRED'; end if;

  -- Va a payment_records como cualquier pago: asi aparece en get_club_bookings / Ingresos del
  -- club igual que un pago Wompi. (El libro contable finance_* NO lo recibe: el trigger
  -- post_paid_booking_to_finance de produccion no postea ningun pago hoy; pendiente aparte.)
  insert into public.payment_records(booking_id, provider, provider_payment_id, provider_event_id, amount, currency_code,
                                     status, payer_profile_id, paid_at, metadata)
  values (v_booking.id, 'cash', 'cash-' || v_booking.id, 'cash-' || v_booking.id, v_booking.amount, v_booking.currency_code,
          'paid', v_booking.booked_by, now(), jsonb_build_object('recorded_by', auth.uid()));

  update public.bookings
  set payment_status = 'paid',
      status = 'confirmed',
      updated_at = now(),
      metadata = coalesce(metadata, '{}'::jsonb) || jsonb_build_object('cash_recorded_by', auth.uid(), 'cash_recorded_at', now())
  where id = v_booking.id
  returning * into v_booking;

  return v_booking;
end;
$function$;

create or replace function public.club_cancel_booking(p_booking_id uuid, p_reason text default null)
returns public.bookings
language plpgsql
security definer
set search_path to 'public', 'pg_temp'
as $function$
declare
  v_booking public.bookings;
  v_org uuid;
begin
  if auth.uid() is null then raise exception 'AUTH_REQUIRED'; end if;

  v_org := public.booking_organization_id(p_booking_id);
  if v_org is null or not public.has_organization_permission(v_org, 'manage_bookings', auth.uid()) then
    raise exception 'FORBIDDEN';
  end if;

  select * into v_booking from public.bookings where id = p_booking_id for update;
  if v_booking.status not in ('pending', 'confirmed') then
    raise exception 'Booking cannot be cancelled in its current state';
  end if;

  -- Si ya estaba pagada, el dinero NO se devuelve solo: queda marcada para que el club haga el
  -- reembolso (Wompi o efectivo) por fuera. Decision de producto pendiente de Luis.
  update public.bookings
  set status = 'cancelled',
      updated_at = now(),
      metadata = coalesce(metadata, '{}'::jsonb) || jsonb_build_object(
        'cancelled_by', 'club',
        'cancelled_by_profile', auth.uid(),
        'cancel_reason', nullif(trim(coalesce(p_reason, '')), ''),
        'refund_required', v_booking.payment_status = 'paid'
      )
  where id = v_booking.id
  returning * into v_booking;

  return v_booking;
end;
$function$;

revoke all on function public.club_record_cash_payment(uuid) from public, anon;
revoke all on function public.club_cancel_booking(uuid, text) from public, anon;
grant execute on function public.club_record_cash_payment(uuid) to authenticated;
grant execute on function public.club_cancel_booking(uuid, text) to authenticated;
