-- Prueba: una cancha de club publicada como bookable debe aceptar UNA reserva por turno
-- y siempre tener duracion (sin duracion, la pantalla de reservas no puede calcular la hora de fin).
-- SEGURA: todo corre dentro de BEGIN ... ROLLBACK. Correr solo contra la base LOCAL:
--   psql -v ON_ERROR_STOP=1 -f supabase/tests/club_court_bookable_guard.test.sql
begin;
do $$
declare
  v_owner uuid := gen_random_uuid();
  v_org uuid; v_res uuid; v_be uuid;
  v_cap int; v_dur int;
begin
  insert into auth.users(id, email, aud, role) values (v_owner, 'guard-owner@test.local', 'authenticated', 'authenticated');
  insert into public.profiles(id, username, display_name) values (v_owner, 'guardowner' || substr(v_owner::text, 1, 6), 'Guard Owner');
  insert into public.organizations(owner_id, organization_type, name, status) values (v_owner, 'club', 'Guard Club', 'active') returning id into v_org;
  insert into public.organization_resources(organization_id, name, resource_type, capacity, status)
    values (v_org, 'Cancha 1', 'cancha', 4, 'active') returning id into v_res;

  -- Lo que mandaba el panel antes del arreglo: capacidad 4 y sin duracion.
  insert into public.bookable_entities(owner_id, entity_type, entity_id, organization_resource_id, title, capacity, price, currency_code, status)
    values (v_owner, 'resource', v_res, v_res, 'Cancha 1', 4, 120000, 'COP', 'active') returning id into v_be;

  select capacity, duration_minutes into v_cap, v_dur from public.bookable_entities where id = v_be;
  if v_cap <> 1 then raise exception 'FAIL: cancha de club con capacidad % (debe ser 1 reserva por turno)', v_cap; end if;
  if v_dur is null then raise exception 'FAIL: cancha de club sin duracion de turno'; end if;

  -- Un UPDATE tampoco puede volver a abrir la cancha a reservas simultaneas.
  update public.bookable_entities set capacity = 3, duration_minutes = null where id = v_be;
  select capacity, duration_minutes into v_cap, v_dur from public.bookable_entities where id = v_be;
  if v_cap <> 1 or v_dur is null then raise exception 'FAIL: UPDATE dejo capacidad % / duracion %', v_cap, v_dur; end if;

  raise notice 'PASS club_court_bookable_guard';
end $$;
rollback;
