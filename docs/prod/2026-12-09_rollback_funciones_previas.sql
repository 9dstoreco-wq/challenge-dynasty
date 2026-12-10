-- VUELTA ATRAS del paquete 2026-12-09_paquete_migraciones_lanzamiento_clubes.sql
-- Definiciones de PRODUCCION tomadas justo antes de aplicarlo (2026-12-09, solo lectura).
-- El paquete no modifica datos existentes (0 clubes); solo agrega objetos y reemplaza estas 3 funciones.
-- Para revertir lo critico: correr este archivo y desprogramar el cron nuevo:
--   select cron.unschedule('expire_pending_bookings');
begin;

CREATE OR REPLACE FUNCTION public.cancel_booking(p_booking_id uuid)
 RETURNS bookings
 LANGUAGE plpgsql
 SET search_path TO 'public', 'pg_temp'
AS $function$ declare v_booking public.bookings; v_deadline integer; begin select * into v_booking from public.bookings where id=p_booking_id for update; if not found then raise exception 'Booking not found'; end if; if v_booking.booked_by<>auth.uid() then raise exception 'Not authorized to cancel this booking'; end if; if v_booking.status not in ('pending','confirmed') then raise exception 'Booking cannot be cancelled in its current state'; end if; select cancellation_deadline_minutes into v_deadline from public.booking_policies where bookable_id=v_booking.bookable_id; if v_deadline is not null and now() > v_booking.starts_at - make_interval(mins=>v_deadline) then raise exception 'Cancellation deadline has passed'; end if; update public.bookings set status='cancelled',updated_at=now() where id=p_booking_id returning * into v_booking; return v_booking; end; $function$;
alter function public.cancel_booking(uuid) security invoker;
-- ACL previo: postgres, authenticated, service_role

CREATE OR REPLACE FUNCTION public.create_atomic_booking(p_requested_by uuid, p_starts_at timestamp with time zone, p_ends_at timestamp with time zone, p_items jsonb)
 RETURNS uuid
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO 'public'
AS $function$
declare
  v_group_id uuid;
  v_item jsonb;
  v_bookable_id uuid;
  v_quantity integer;
  v_price numeric;
  v_currency text;
  v_group_currency text;
  v_total numeric := 0;
begin
  if auth.uid() is null then raise exception 'AUTH_REQUIRED'; end if;
  if p_requested_by is distinct from auth.uid() then raise exception 'BOOKING_ACTOR_MISMATCH'; end if;
  if p_starts_at is null or p_ends_at is null or p_ends_at <= p_starts_at then raise exception 'INVALID_BOOKING_RANGE'; end if;
  if jsonb_typeof(p_items) <> 'array' or jsonb_array_length(p_items)=0 or jsonb_array_length(p_items)>20 then raise exception 'BOOKING_ITEMS_INVALID'; end if;

  insert into public.booking_groups(requested_by,starts_at,ends_at,status,payment_status)
  values(p_requested_by,p_starts_at,p_ends_at,'pending','not_required')
  returning id into v_group_id;

  for v_item in select * from jsonb_array_elements(p_items) loop
    if coalesce(v_item->>'bookable_id','') = '' then raise exception 'BOOKABLE_ID_REQUIRED'; end if;
    v_bookable_id := (v_item->>'bookable_id')::uuid;
    v_quantity := coalesce((v_item->>'quantity')::integer,1);
    if v_quantity < 1 or v_quantity > 50 then raise exception 'INVALID_BOOKING_QUANTITY'; end if;

    select price,currency_code into v_price,v_currency
    from public.bookable_entities
    where id=v_bookable_id and status='active'
    for update;
    if not found then raise exception 'BOOKABLE_NOT_AVAILABLE'; end if;
    if v_price is null or v_price < 0 then raise exception 'INVALID_BOOKABLE_PRICE'; end if;
    if v_currency is null or length(trim(v_currency))=0 then raise exception 'BOOKABLE_CURRENCY_REQUIRED'; end if;

    if v_group_currency is null then v_group_currency := v_currency;
    elsif v_group_currency <> v_currency then raise exception 'MIXED_CURRENCY_BOOKING_NOT_ALLOWED'; end if;

    insert into public.bookings(bookable_id,booked_by,starts_at,ends_at,quantity,status,payment_status,amount,currency_code,booking_group_id)
    values(v_bookable_id,p_requested_by,p_starts_at,p_ends_at,v_quantity,'pending',case when v_price*v_quantity > 0 then 'pending' else 'not_required' end,v_price*v_quantity,v_currency,v_group_id);
    v_total := v_total + (v_price*v_quantity);
  end loop;

  update public.booking_groups
  set total_amount=v_total,
      currency_code=coalesce(v_group_currency,'COP'),
      payment_status=case when v_total > 0 then 'pending' else 'not_required' end,
      status='confirmed',
      updated_at=now()
  where id=v_group_id;

  return v_group_id;
exception when others then
  raise;
end;
$function$;
-- ACL previo: postgres, service_role, authenticated

CREATE OR REPLACE FUNCTION public.expire_pending_booking_offers()
 RETURNS integer
 LANGUAGE plpgsql
 SET search_path TO 'public', 'pg_temp'
AS $function$ declare v_count integer:=0; begin with expired as (update public.bookings set status='expired',updated_at=now(),metadata=coalesce(metadata,'{}'::jsonb)||jsonb_build_object('expired_reason','payment_timeout','expired_at',now()) where status='pending' and payment_status='pending' and created_at + make_interval(mins=>coalesce((select bp.payment_hold_minutes from public.booking_policies bp where bp.bookable_id=bookings.bookable_id),15))<=now() returning id,metadata), wl as (update public.booking_waitlist w set status='expired' from expired e where w.id=(e.metadata->>'waitlist_entry_id')::uuid and w.status='offered' returning w.id) select count(*) into v_count from expired; return v_count; end; $function$;
-- ACL previo: postgres, anon, authenticated, service_role

commit;
