-- create_atomic_booking: no reservas en el pasado y precio segun la duracion.
--
-- BUGS ENCONTRADOS EN AUDITORIA FUNCIONAL (2026-12-09, pruebas reales):
-- 1) Se aceptaban reservas con fecha pasada (bloqueaban historial/contabilidad y la cancha
--    "ocupada" en un turno que ya paso).
-- 2) El monto era price * quantity sin mirar la duracion: reservar de 6am a 10pm (16 horas)
--    costaba lo mismo que un turno de 90 minutos.
--
-- Reglas nuevas (solo cuando el bookable tiene duration_minutes; las canchas de club siempre
-- la tienen desde 20261209100000_club_court_bookable_guard.sql):
--   - starts_at no puede ser anterior a now() - 5 minutos (margen por relojes)  -> BOOKING_IN_PAST
--   - la duracion pedida debe ser un multiplo exacto del turno                   -> INVALID_BOOKING_DURATION
--   - maximo 6 turnos seguidos en una sola reserva                               -> BOOKING_TOO_LONG
--   - monto = price * quantity * numero_de_turnos
-- Todo lo demas (actor = auth.uid(), monedas, capacidad via triggers) queda igual que la
-- definicion vigente en produccion (schema_master.sql).

create or replace function public.create_atomic_booking(
  p_requested_by uuid,
  p_starts_at timestamp with time zone,
  p_ends_at timestamp with time zone,
  p_items jsonb
)
returns uuid
language plpgsql
security definer
set search_path to 'public'
as $function$
declare
  v_group_id uuid;
  v_item jsonb;
  v_bookable_id uuid;
  v_quantity integer;
  v_price numeric;
  v_currency text;
  v_duration integer;
  v_group_currency text;
  v_total numeric := 0;
  v_minutes numeric;
  v_slots integer;
  v_line numeric;
begin
  if auth.uid() is null then raise exception 'AUTH_REQUIRED'; end if;
  if p_requested_by is distinct from auth.uid() then raise exception 'BOOKING_ACTOR_MISMATCH'; end if;
  if p_starts_at is null or p_ends_at is null or p_ends_at <= p_starts_at then raise exception 'INVALID_BOOKING_RANGE'; end if;
  if p_starts_at < now() - interval '5 minutes' then raise exception 'BOOKING_IN_PAST'; end if;
  if jsonb_typeof(p_items) <> 'array' or jsonb_array_length(p_items)=0 or jsonb_array_length(p_items)>20 then raise exception 'BOOKING_ITEMS_INVALID'; end if;

  v_minutes := extract(epoch from (p_ends_at - p_starts_at)) / 60;

  insert into public.booking_groups(requested_by,starts_at,ends_at,status,payment_status)
  values(p_requested_by,p_starts_at,p_ends_at,'pending','not_required')
  returning id into v_group_id;

  for v_item in select * from jsonb_array_elements(p_items) loop
    if coalesce(v_item->>'bookable_id','') = '' then raise exception 'BOOKABLE_ID_REQUIRED'; end if;
    v_bookable_id := (v_item->>'bookable_id')::uuid;
    v_quantity := coalesce((v_item->>'quantity')::integer,1);
    if v_quantity < 1 or v_quantity > 50 then raise exception 'INVALID_BOOKING_QUANTITY'; end if;

    select price,currency_code,duration_minutes into v_price,v_currency,v_duration
    from public.bookable_entities
    where id=v_bookable_id and status='active'
    for update;
    if not found then raise exception 'BOOKABLE_NOT_AVAILABLE'; end if;
    if v_price is null or v_price < 0 then raise exception 'INVALID_BOOKABLE_PRICE'; end if;
    if v_currency is null or length(trim(v_currency))=0 then raise exception 'BOOKABLE_CURRENCY_REQUIRED'; end if;

    if v_duration is not null and v_duration > 0 then
      if v_minutes <> trunc(v_minutes) or (v_minutes::integer % v_duration) <> 0 then
        raise exception 'INVALID_BOOKING_DURATION';
      end if;
      v_slots := v_minutes::integer / v_duration;
      if v_slots > 6 then raise exception 'BOOKING_TOO_LONG'; end if;
    else
      v_slots := 1;
    end if;

    if v_group_currency is null then v_group_currency := v_currency;
    elsif v_group_currency <> v_currency then raise exception 'MIXED_CURRENCY_BOOKING_NOT_ALLOWED'; end if;

    v_line := v_price * v_quantity * v_slots;
    insert into public.bookings(bookable_id,booked_by,starts_at,ends_at,quantity,status,payment_status,amount,currency_code,booking_group_id)
    values(v_bookable_id,p_requested_by,p_starts_at,p_ends_at,v_quantity,'pending',case when v_line > 0 then 'pending' else 'not_required' end,v_line,v_currency,v_group_id);
    v_total := v_total + v_line;
  end loop;

  update public.booking_groups
  set total_amount=v_total,
      currency_code=coalesce(v_group_currency,'COP'),
      payment_status=case when v_total > 0 then 'pending' else 'not_required' end,
      status='confirmed',
      updated_at=now()
  where id=v_group_id;

  return v_group_id;
end;
$function$;

revoke all on function public.create_atomic_booking(uuid, timestamptz, timestamptz, jsonb) from public, anon;
grant execute on function public.create_atomic_booking(uuid, timestamptz, timestamptz, jsonb) to authenticated;
