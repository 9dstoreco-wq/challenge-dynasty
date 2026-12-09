-- Prueba: un jugador (no dueno) puede saber de que club es cada cancha/clase activa, sin poder
-- leer organization_resources (que sigue siendo solo del dueno). Antes el selector de reservas
-- mezclaba canchas de clubes distintos sin decir de cual era cada una.
-- SEGURA: BEGIN ... ROLLBACK. Solo base LOCAL.
begin;
do $$
declare
  v_owner uuid := gen_random_uuid(); v_player uuid := gen_random_uuid();
  v_org uuid; v_res uuid; v_be uuid; v_be_paused uuid; v_name text; v_n int;
begin
  insert into auth.users(id, email, aud, role) values
    (v_owner, 'cn-owner@test.local', 'authenticated', 'authenticated'),
    (v_player, 'cn-player@test.local', 'authenticated', 'authenticated');
  insert into public.profiles(id, username, display_name) values
    (v_owner, 'cnowner' || substr(v_owner::text,1,6), 'O'), (v_player, 'cnplayer' || substr(v_player::text,1,6), 'P');
  insert into public.organizations(owner_id, organization_type, name, status) values (v_owner, 'club', 'Club Nombres', 'active') returning id into v_org;
  insert into public.organization_resources(organization_id, name, resource_type, capacity, status) values (v_org, 'Cancha N', 'cancha', 4, 'active') returning id into v_res;
  insert into public.bookable_entities(owner_id, entity_type, entity_id, organization_resource_id, title, capacity, duration_minutes, price, currency_code, status)
    values (v_owner, 'resource', v_res, v_res, 'Cancha N', 1, 60, 50000, 'COP', 'active') returning id into v_be;
  insert into public.bookable_entities(owner_id, entity_type, entity_id, organization_resource_id, title, capacity, duration_minutes, price, currency_code, status)
    values (v_owner, 'resource', v_res, v_res, 'Cancha pausada', 1, 60, 50000, 'COP', 'paused') returning id into v_be_paused;

  perform set_config('request.jwt.claims', json_build_object('sub', v_player, 'role', 'authenticated')::text, true);
  set local role authenticated;
  select count(*) into v_n from public.organization_resources where id = v_res;
  select club_name into v_name from public.get_bookable_club_names(array[v_be, v_be_paused]) where bookable_id = v_be;
  if exists (select 1 from public.get_bookable_club_names(array[v_be_paused])) then reset role; raise exception 'FAIL: devolvio una cancha pausada'; end if;
  reset role;

  if v_n <> 0 then raise exception 'FAIL: el jugador puede leer organization_resources (RLS abierta)'; end if;
  if v_name is distinct from 'Club Nombres' then raise exception 'FAIL: nombre del club = %', v_name; end if;
  raise notice 'PASS bookable_club_names';
end $$;
rollback;
