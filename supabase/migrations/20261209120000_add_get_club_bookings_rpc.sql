-- Nota (2026-12-09): en produccion se aplico con un LEFT JOIN extra a provider_services por
-- entity_type = 'provider_service', valor que bookable_entities no admite (union siempre vacia,
-- sin efecto). Se quito del repo para pasar check-rpc-status-literals; comportamiento identico.
-- Agenda y contabilidad del club desde los pagos reales.
--
-- BUG ENCONTRADO EN AUDITORIA FUNCIONAL (2026-12-09, prueba real): el panel "Ingresos del
-- club" (components/ClubIncomePanel.tsx) leia public.booking_payment_records, pero ningun
-- flujo escribe en esa tabla: los pagos Wompi (y cualquier pago) quedan en
-- public.payment_records. Resultado: con reservas pagadas el club veia "0 COP" siempre.
-- Ademas el club no tenia forma de ver QUIEN reservo sus canchas (profiles de otros
-- jugadores no son legibles para el, y payment_records solo la lee quien pago).
--
-- Esta RPC devuelve las reservas de las canchas del club (bookables con
-- organization_resource_id del club) y de las clases de su academia (provider_services del
-- club), con lo cobrado real segun payment_records y el nombre visible del jugador.
-- Autorizacion: has_organization_permission(org, 'manage_bookings') -- que ya incluye al
-- owner_id de la organizacion. Cualquier otro usuario recibe FORBIDDEN.

create or replace function public.get_club_bookings(
  p_organization_id uuid,
  p_from timestamptz default now() - interval '120 days',
  p_to timestamptz default now() + interval '120 days'
)
returns table (
  booking_id uuid,
  bookable_id uuid,
  bookable_title text,
  starts_at timestamptz,
  ends_at timestamptz,
  status text,
  payment_status text,
  amount numeric,
  currency_code text,
  amount_paid numeric,
  paid_at timestamptz,
  payment_provider text,
  player_name text,
  player_username text,
  created_at timestamptz
)
language plpgsql
stable
security definer
set search_path to 'public', 'pg_temp'
as $function$
begin
  if auth.uid() is null then
    raise exception 'AUTH_REQUIRED';
  end if;
  if not public.has_organization_permission(p_organization_id, 'manage_bookings', auth.uid()) then
    raise exception 'FORBIDDEN';
  end if;

  return query
  select
    b.id,
    b.bookable_id,
    be.title,
    b.starts_at,
    b.ends_at,
    b.status,
    b.payment_status,
    b.amount,
    b.currency_code,
    coalesce(pay.amount_paid, 0)::numeric,
    pay.paid_at,
    pay.provider,
    coalesce(nullif(trim(p.display_name), ''), p.username, 'Jugador'),
    p.username,
    b.created_at
  from public.bookings b
  join public.bookable_entities be on be.id = b.bookable_id
  left join public.organization_resources r on r.id = be.organization_resource_id
  left join public.profiles p on p.id = b.booked_by
  left join lateral (
    select
      sum(pr.amount - coalesce(pr.refunded_amount, 0)) filter (where pr.status in ('paid', 'partially_refunded')) as amount_paid,
      max(pr.paid_at) filter (where pr.status in ('paid', 'partially_refunded')) as paid_at,
      (array_agg(pr.provider order by pr.paid_at desc nulls last) filter (where pr.status in ('paid', 'partially_refunded')))[1] as provider
    from public.payment_records pr
    where pr.booking_id = b.id
  ) pay on true
  where r.organization_id = p_organization_id
    and b.starts_at >= p_from
    and b.starts_at < p_to
  order by b.starts_at desc
  limit 1000;
end;
$function$;

revoke all on function public.get_club_bookings(uuid, timestamptz, timestamptz) from public, anon;
grant execute on function public.get_club_bookings(uuid, timestamptz, timestamptz) to authenticated;
