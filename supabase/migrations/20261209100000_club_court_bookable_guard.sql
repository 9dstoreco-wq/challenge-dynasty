-- Canchas de club: una reserva por turno y siempre con duracion.
--
-- BUG ENCONTRADO EN AUDITORIA FUNCIONAL (2026-12-09, prueba real con Playwright):
-- 1) El panel del club publicaba cada cancha con capacity = 4 (el campo "capacidad" se
--    pensaba como "jugadores"), pero enforce_booking_capacity lo usa como "reservas
--    simultaneas": 4 personas distintas podian reservar la MISMA cancha a la MISMA hora.
-- 2) El panel no pedia duracion del turno (duration_minutes = null). La pantalla de reservas
--    calcula la hora de fin con esa duracion, asi que ninguna cancha creada desde el panel
--    se podia reservar ("El horario de la reserva no es valido").
--
-- Este trigger es la defensa en la base de datos (el panel ya se corrigio por su lado):
-- cualquier bookable atado a una cancha de club (organization_resource_id) queda con
-- capacity = 1 y, si no trae duracion, 60 minutos.
-- Las clases de academia (entity_type 'provider_service', sin organization_resource_id)
-- no se tocan: ahi capacity si significa cupos de alumnos.

create or replace function public.enforce_club_court_bookable_shape()
returns trigger
language plpgsql
set search_path to 'public', 'pg_temp'
as $function$
begin
  if new.organization_resource_id is not null and new.entity_type = 'resource' then
    new.capacity := 1;
    if new.duration_minutes is null or new.duration_minutes <= 0 then
      new.duration_minutes := 60;
    end if;
  end if;
  return new;
end;
$function$;

revoke all on function public.enforce_club_court_bookable_shape() from public, anon, authenticated;

drop trigger if exists bookable_club_court_shape on public.bookable_entities;
create trigger bookable_club_court_shape
  before insert or update of capacity, duration_minutes, organization_resource_id, entity_type
  on public.bookable_entities
  for each row execute function public.enforce_club_court_bookable_shape();

-- Arreglar las canchas que ya se publicaron mal (en produccion hoy no hay ninguna).
update public.bookable_entities
set capacity = 1,
    duration_minutes = coalesce(nullif(duration_minutes, 0), 60),
    updated_at = now()
where organization_resource_id is not null
  and entity_type = 'resource'
  and (capacity <> 1 or duration_minutes is null or duration_minutes <= 0);
