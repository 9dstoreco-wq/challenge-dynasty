-- Nota (2026-12-09): en produccion se aplico con un LEFT JOIN extra a provider_services por
-- entity_type = 'provider_service', valor que bookable_entities no admite (union siempre vacia,
-- sin efecto). Se quito del repo para pasar check-rpc-status-literals; comportamiento identico.
-- Nombre del club de cada cancha/clase reservable, para el selector de /bookings.
--
-- FALTANTE ENCONTRADO EN AUDITORIA (2026-12-09): el selector mezclaba canchas de clubes distintos
-- ("Cancha 1", "Cancha 1", "Cancha 1"...) sin decir de cual club era cada una. El jugador no puede
-- leer organization_resources (RLS solo dueno, y se deja asi a proposito), asi que esta funcion
-- devuelve UNICAMENTE (bookable_id, club_name) de bookables ACTIVOS de clubes ACTIVOS. El nombre
-- de un club activo ya es publico (politica "organizations public active read").

create or replace function public.get_bookable_club_names(p_bookable_ids uuid[])
returns table(bookable_id uuid, club_name text)
language sql
stable
security definer
set search_path to 'public', 'pg_temp'
as $function$
  select be.id, o.name
  from public.bookable_entities be
  join public.organization_resources r on r.id = be.organization_resource_id
  join public.organizations o on o.id = r.organization_id
  where be.id = any(p_bookable_ids[1:200])
    and be.status = 'active'
    and o.status = 'active';
$function$;

revoke all on function public.get_bookable_club_names(uuid[]) from public;
grant execute on function public.get_bookable_club_names(uuid[]) to anon, authenticated;
