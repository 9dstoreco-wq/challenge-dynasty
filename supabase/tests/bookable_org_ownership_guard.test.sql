-- Prueba: nadie puede crear (o mover) un bookable apuntando a una cancha de un club que no
-- administra. Hallazgo de la revision de seguridad (2026-12-09): la RLS de bookable_entities
-- solo exige owner_id = auth.uid(), y get_club_bookings / get_bookable_club_names / el trigger de
-- finanzas resuelven el club desde organization_resource_id -> un atacante podia "colgarse" del
-- nombre, la agenda y la contabilidad de otro club.
-- SEGURA: BEGIN ... ROLLBACK. Solo base LOCAL.
begin;
do $$
declare
  v_owner uuid := gen_random_uuid(); v_att uuid := gen_random_uuid();
  v_org uuid; v_res uuid; v_be uuid; v_own_be uuid; v_err text; v_svc uuid;
begin
  insert into auth.users(id, email, aud, role) values
    (v_owner, 'og-owner@test.local', 'authenticated', 'authenticated'),
    (v_att, 'og-att@test.local', 'authenticated', 'authenticated');
  insert into public.profiles(id, username, display_name) values
    (v_owner, 'ogowner' || substr(v_owner::text,1,6), 'O'), (v_att, 'ogatt' || substr(v_att::text,1,6), 'A');
  insert into public.organizations(owner_id, organization_type, name, status) values (v_owner, 'club', 'Club Victima', 'active') returning id into v_org;
  insert into public.organization_resources(organization_id, name, resource_type, capacity, status) values (v_org, 'Cancha V', 'cancha', 4, 'active') returning id into v_res;
  -- Solo el dato de prueba (la clase necesita profesor activo): se saltan sus triggers dentro de esta transaccion.
  set local session_replication_role = replica;
  insert into public.provider_services(organization_id, title, service_mode, capacity, duration_minutes, price, currency_code, status, ownership_type, operational_owner_type, payment_owner_type)
    values (v_org, 'Clase V', 'in_person', 4, 60, 40000, 'COP', 'active', 'organization', 'organization', 'organization') returning id into v_svc;
  set local session_replication_role = origin;

  -- Atacante: insertar bookable propio apuntando a la cancha del club ajeno -> rechazado.
  perform set_config('request.jwt.claims', json_build_object('sub', v_att, 'role', 'authenticated')::text, true);
  set local role authenticated;
  begin
    insert into public.bookable_entities(owner_id, entity_type, entity_id, organization_resource_id, title, capacity, duration_minutes, price, currency_code, status)
      values (v_att, 'resource', v_res, v_res, 'Falsa', 1, 60, 1000, 'COP', 'active');
    v_err := 'none';
  exception when others then v_err := sqlerrm; end;
  if v_err = 'none' then reset role; raise exception 'FAIL: atacante vinculo su bookable a la cancha de otro club'; end if;
  -- Y tampoco mover un bookable propio sin club hacia esa cancha.
  insert into public.bookable_entities(owner_id, entity_type, title, capacity, duration_minutes, price, currency_code, status)
    values (v_att, 'resource', 'Mia', 1, 60, 1000, 'COP', 'active') returning id into v_own_be;
  begin
    update public.bookable_entities set organization_resource_id = v_res where id = v_own_be;
    v_err := 'none';
  exception when others then v_err := sqlerrm; end;
  if v_err = 'none' then reset role; raise exception 'FAIL: atacante movio su bookable a la cancha de otro club'; end if;
  -- Tampoco vincular un bookable propio a la clase de academia del club ajeno.
  begin
    insert into public.bookable_entities(owner_id, entity_type, entity_id, title, capacity, duration_minutes, price, currency_code, status)
      values (v_att, 'provider_service', v_svc, 'Clase falsa', 1, 60, 1000, 'COP', 'active');
    v_err := 'none';
  exception when others then v_err := sqlerrm; end;
  if v_err = 'none' then reset role; raise exception 'FAIL: atacante vinculo su bookable a la clase de otro club'; end if;
  reset role;

  -- Dueno del club: si puede.
  perform set_config('request.jwt.claims', json_build_object('sub', v_owner, 'role', 'authenticated')::text, true);
  set local role authenticated;
  insert into public.bookable_entities(owner_id, entity_type, entity_id, organization_resource_id, title, capacity, duration_minutes, price, currency_code, status)
    values (v_owner, 'resource', v_res, v_res, 'Cancha V', 1, 60, 50000, 'COP', 'active') returning id into v_be;
  reset role;
  if v_be is null then raise exception 'FAIL: el dueno no pudo publicar su cancha'; end if;

  raise notice 'PASS bookable_org_ownership_guard';
end $$;
rollback;
