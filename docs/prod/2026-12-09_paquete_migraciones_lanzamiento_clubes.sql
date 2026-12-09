-- PAQUETE PARA PRODUCCION (ggkthvewxmsmtupjzfnk) -- NO APLICADO. Lo aplica Luis cuando lo apruebe.
-- Generado 2026-12-09 desde la rama fix/club-launch-readiness.
-- Contiene las 10 migraciones que produccion no tiene (verificado en solo lectura: list_migrations
-- + consultas a pg_proc/pg_class/cron.job). Produccion tiene 0 clubes, no hay datos reales en riesgo.
-- Todo va en UNA transaccion: si algo falla, no se aplica nada.
-- Antes: hacer respaldo manual (plan free sin backups automaticos).
begin;

-- ================================================================
-- 20261008000000_error_logging.sql
-- ================================================================
-- Challenge Dynasty -- registro de errores del servidor (no habia ninguno: ni Sentry ni
-- equivalente, solo console.error que se pierde en los logs de Vercel).
-- ESTADO: ESCRITA, NO APLICADA. El sistema de permisos bloqueo aplicarla desde Claude porque es
-- un deploy a produccion sin revision humana; la corre Luis en el editor SQL de Supabase.
--
-- QUE HACE ESTE ARCHIVO:
-- 1. Tabla error_logs: una fila por error de servidor (ruta, metodo, mensaje, stack, contexto).
--    RLS activado y SIN policies -- nadie puede leer ni escribir esta tabla directo desde el
--    cliente (ni con la llave publica ni logueado); solo se escribe a traves de la funcion de
--    abajo, y solo se lee desde el editor SQL de Supabase (Luis) o un dashboard interno futuro.
-- 2. Funcion log_error_event(): SECURITY DEFINER, para que la app pueda anotar un error aunque
--    quien hace la solicitud no tenga sesion (un error puede pasar antes de que alguien inicie
--    sesion). Nunca lanza su propio error -- si algo falla al escribir, se descarta en silencio
--    para no generar un segundo error por intentar registrar el primero. Se le puede llamar desde
--    el cliente (anon) porque instrumentation.ts corre en el servidor de la app, no en el
--    navegador del usuario, pero la llamada en si usa la llave publica igual que cualquier otra
--    consulta de esta app.
--
-- COMO VERLO: en el editor SQL de Supabase, "select * from error_logs order by created_at desc
-- limit 50;". La pagina /health de la app solo revisa que la base de datos responda -- no muestra
-- el contenido de esta tabla (evita exponer detalles tecnicos en una pagina publica).

create table if not exists public.error_logs (
  id uuid primary key default gen_random_uuid(),
  created_at timestamptz not null default now(),
  route text,
  method text,
  message text not null,
  stack text,
  context jsonb not null default '{}'::jsonb
);

alter table public.error_logs enable row level security;
-- Sin policies a proposito: ni lectura ni escritura directa. Solo la funcion SECURITY DEFINER
-- de abajo puede insertar.

create or replace function public.log_error_event(
  p_route text,
  p_method text,
  p_message text,
  p_stack text,
  p_context jsonb
)
returns void
language plpgsql
security definer
set search_path = public
as $$
begin
  insert into public.error_logs(route, method, message, stack, context)
  values (p_route, p_method, left(coalesce(p_message, ''), 4000), left(coalesce(p_stack, ''), 4000), coalesce(p_context, '{}'::jsonb));
exception when others then
  -- Registrar un error nunca debe producir un segundo error.
  null;
end;
$$;

grant execute on function public.log_error_event(text, text, text, text, jsonb) to anon, authenticated;

-- Limpieza automatica: borra registros de mas de 90 dias cada semana, para que la tabla no crezca
-- sin limite (sigue el mismo patron que los demas cron jobs de este proyecto).
select cron.unschedule(jobid) from cron.job where jobname = 'prune_old_error_logs';
select cron.schedule(
  'prune_old_error_logs',
  '0 4 * * 0',
  $cron$delete from public.error_logs where created_at < now() - interval '90 days'$cron$
);

-- ================================================================
-- 20261128043500_add_booking_availability_and_blackout_enforcement.sql
-- ================================================================
-- Enforce club opening hours (booking_availability_rules) and blackout dates
-- (booking_blackouts) when a booking is created or rescheduled.
--
-- Contexto: estas dos tablas ya existian en el esquema pero no estaban
-- conectadas a nada -- un cliente podia reservar una cancha a cualquier hora,
-- incluso fuera del horario que el club configurara, y en fechas que el club
-- hubiera bloqueado (mantenimiento, torneo privado, etc.).
--
-- La proteccion contra doble-reserva/sobrecupo (capacity) YA EXISTE desde
-- antes via los triggers booking_conflict_guard / trg_enforce_booking_capacity
-- (funciones check_booking_conflict / enforce_booking_capacity) -- esta
-- migracion NO la toca, solo agrega las dos piezas que faltaban.
--
-- Verificado con BEGIN...ROLLBACK contra un snapshot de produccion:
--   1) reserva valida dentro de horario -> succeeds
--   2) reserva fuera de horario (mismo dia)            -> OUTSIDE_AVAILABILITY_HOURS
--   3) reserva que cruza parcialmente el cierre         -> OUTSIDE_AVAILABILITY_HOURS
--   4) reserva que se solapa con un blackout            -> BOOKABLE_BLACKED_OUT
--   5) doble-reserva sobre cupo ya tomado                -> BOOKING_CAPACITY_EXCEEDED (trigger existente)
--   6) bookable_entity SIN reglas configuradas           -> sigue funcionando igual que hoy (retro-compatible)

create or replace function public.check_booking_availability_hours()
returns trigger
language plpgsql
-- SECURITY DEFINER: booking_blackouts solo es legible por el dueño del club (RLS). Sin esto,
-- una reserva hecha con permisos del jugador veria 0 bloqueos y se saltaria la validacion.
-- La funcion solo LEE esas tablas; search_path fijo.
security definer
set search_path to 'public', 'pg_temp'
as $function$
declare
  v_rule_count integer;
  v_matched boolean := false;
  r record;
  v_tz text;
  v_local_start timestamp;
  v_local_end timestamp;
  v_local_date date;
  v_window_start timestamp;
  v_window_end timestamp;
begin
  -- Solo validar reservas que realmente ocupan el recurso.
  if new.status not in ('pending','confirmed') then
    return new;
  end if;

  -- Pasar de pending -> confirmed (p.ej. el webhook de Wompi al aprobar el pago) sin mover
  -- horario ni recurso NO se vuelve a validar: si el club agrega un bloqueo o cambia el
  -- horario despues de que el jugador reservo, un pago ya hecho no puede fallar al guardarse.
  if tg_op = 'UPDATE'
     and old.status in ('pending','confirmed')
     and new.bookable_id = old.bookable_id
     and new.starts_at = old.starts_at
     and new.ends_at = old.ends_at then
    return new;
  end if;

  select count(*) into v_rule_count
  from public.booking_availability_rules
  where bookable_id = new.bookable_id;

  -- Si el club no configuro ningun horario para este recurso, no restringimos
  -- nada (retro-compatible con todos los clubes/canchas existentes hoy).
  if v_rule_count = 0 then
    return new;
  end if;

  for r in
    select rule.start_time, rule.end_time, rule.timezone, rule.day_of_week, rule.valid_from, rule.valid_until
    from public.booking_availability_rules rule
    where rule.bookable_id = new.bookable_id
      and rule.is_available = true
  loop
    v_tz := coalesce(r.timezone, 'America/Bogota');
    v_local_start := new.starts_at at time zone v_tz;
    v_local_end := new.ends_at at time zone v_tz;
    v_local_date := v_local_start::date;

    if r.day_of_week is not null and r.day_of_week <> extract(dow from v_local_start) then
      continue;
    end if;
    if r.valid_from is not null and v_local_date < r.valid_from then
      continue;
    end if;
    if r.valid_until is not null and v_local_date > r.valid_until then
      continue;
    end if;

    if r.start_time is null and r.end_time is null then
      v_matched := true;
      exit;
    end if;

    v_window_start := v_local_date + coalesce(r.start_time, time '00:00');

    -- La tabla exige end_time > start_time cuando ambos existen, asi que hoy
    -- no hay horarios "que cruzan medianoche" configurables -- pero una
    -- RESERVA si puede cruzar medianoche (ej: 23:00 a 00:00). Por eso
    -- comparamos con marcas de tiempo completas (fecha+hora), no solo horas,
    -- para no fallar ese caso por error.
    if r.end_time is not null and r.start_time is not null and r.end_time <= r.start_time then
      v_window_end := (v_local_date + 1) + r.end_time;
    elsif r.end_time is not null then
      v_window_end := v_local_date + r.end_time;
    else
      v_window_end := v_local_date + 1;
    end if;

    if v_local_start >= v_window_start and v_local_end <= v_window_end then
      v_matched := true;
      exit;
    end if;
  end loop;

  if not v_matched then
    raise exception 'OUTSIDE_AVAILABILITY_HOURS';
  end if;

  return new;
end;
$function$;

create or replace function public.check_booking_blackout()
returns trigger
language plpgsql
-- SECURITY DEFINER: booking_blackouts solo es legible por el dueño del club (RLS). Sin esto,
-- una reserva hecha con permisos del jugador veria 0 bloqueos y se saltaria la validacion.
-- La funcion solo LEE esas tablas; search_path fijo.
security definer
set search_path to 'public', 'pg_temp'
as $function$
declare
  v_blackout_count integer;
begin
  if new.status not in ('pending','confirmed') then
    return new;
  end if;

  -- Mismo criterio que check_booking_availability_hours (pending -> confirmed no revalida).
  if tg_op = 'UPDATE'
     and old.status in ('pending','confirmed')
     and new.bookable_id = old.bookable_id
     and new.starts_at = old.starts_at
     and new.ends_at = old.ends_at then
    return new;
  end if;

  select count(*) into v_blackout_count
  from public.booking_blackouts b
  where b.bookable_id = new.bookable_id
    and tstzrange(b.starts_at, b.ends_at, '[)') && tstzrange(new.starts_at, new.ends_at, '[)');

  if v_blackout_count > 0 then
    raise exception 'BOOKABLE_BLACKED_OUT';
  end if;

  return new;
end;
$function$;

drop trigger if exists booking_availability_hours_guard on public.bookings;
create trigger booking_availability_hours_guard
  before insert or update of bookable_id, starts_at, ends_at, status on public.bookings
  for each row execute function public.check_booking_availability_hours();

drop trigger if exists booking_blackout_guard on public.bookings;
create trigger booking_blackout_guard
  before insert or update of bookable_id, starts_at, ends_at, status on public.bookings
  for each row execute function public.check_booking_blackout();

revoke all on function public.check_booking_availability_hours() from public, anon, authenticated;
revoke all on function public.check_booking_blackout() from public, anon, authenticated;

-- ================================================================
-- 20261128070000_club_free_trial_until_march_2027.sql
-- ================================================================
-- Prueba gratis de lanzamiento para clubes (Challenge Dynasty).
--
-- Decision de Luis (2026-11-23): todos los clubes tienen gratis enero, febrero y marzo de 2027;
-- la app empieza a cobrar la Membresia de Club desde finales de marzo de 2027.
--
-- Antes de esta migracion NO existia ninguna prueba: un club recien registrado caia en el
-- paywall (MembershipPaywall) y create_organization_resource fallaba con
-- CLUB_MEMBERSHIP_REQUIRED, asi que no podia ni agregar su primera cancha sin pagar.
--
-- Que hace:
--   1) organization_has_active_club_membership() acepta status 'trialing' ademas de 'active'.
--   2) Al crear una organizacion tipo 'club' ANTES del 1-abr-2027 (hora Bogota) se le crea una
--      suscripcion 'trialing' al plan club_membership_monthly que vence el
--      31-mar-2027 23:59:59 America/Bogota. Desde el 1-abr-2027 ya no se crean pruebas.
--   3) Backfill: clubes existentes sin ninguna suscripcion de club reciben la misma prueba.
--
-- Como revertir a mano:
--   drop trigger if exists organizations_club_launch_trial on public.organizations;
--   drop function if exists public.grant_club_launch_trial();
--   y restaurar organization_has_active_club_membership() con solo status = 'active'
--   (ver 20261028160000_add_subscription_billing_enforcement.sql).

create or replace function public.organization_has_active_club_membership(p_organization_id uuid)
returns boolean
language sql
stable
security definer
set search_path to 'public', 'pg_temp'
as $function$
  select exists (
    select 1 from public.billing_subscriptions bs
    join public.billing_plans bp on bp.id = bs.plan_id
    where bp.plan_family = 'club_membership'
      and bs.organization_id = p_organization_id
      and bs.status in ('active', 'trialing')
      and bs.current_period_end >= now()
  );
$function$;

create or replace function public.grant_club_launch_trial()
returns trigger
language plpgsql
security definer
set search_path to 'public', 'pg_temp'
as $function$
declare
  v_trial_end constant timestamptz := timestamptz '2027-03-31 23:59:59 America/Bogota';
  v_plan_id uuid;
begin
  if new.organization_type is distinct from 'club' or now() > v_trial_end then
    return new;
  end if;

  select id into v_plan_id from public.billing_plans
  where code = 'club_membership_monthly' and is_active
  limit 1;
  if v_plan_id is null then
    return new;  -- sin plan configurado no bloqueamos el registro del club
  end if;

  if not exists (
    select 1 from public.billing_subscriptions bs
    join public.billing_plans bp on bp.id = bs.plan_id
    where bp.plan_family = 'club_membership' and bs.organization_id = new.id
  ) then
    insert into public.billing_subscriptions
      (plan_id, organization_id, status, current_period_start, current_period_end,
       cancel_at_period_end, provider_name, metadata)
    values
      (v_plan_id, new.id, 'trialing', now(), v_trial_end,
       true, 'launch_trial', jsonb_build_object('trial', 'lanzamiento_2027'));
  end if;

  return new;
end;
$function$;

revoke all on function public.grant_club_launch_trial() from public, anon, authenticated;

drop trigger if exists organizations_club_launch_trial on public.organizations; -- repetible (2026-12-09)
create trigger organizations_club_launch_trial
  after insert on public.organizations
  for each row execute function public.grant_club_launch_trial();

-- Backfill (hoy hay 0 organizaciones, pero queda correcto si se aplica despues).
insert into public.billing_subscriptions
  (plan_id, organization_id, status, current_period_start, current_period_end,
   cancel_at_period_end, provider_name, metadata)
select bp.id, o.id, 'trialing', now(), timestamptz '2027-03-31 23:59:59 America/Bogota',
       true, 'launch_trial', jsonb_build_object('trial', 'lanzamiento_2027')
from public.organizations o
cross join lateral (select id from public.billing_plans where code = 'club_membership_monthly' and is_active limit 1) bp
where o.organization_type = 'club'
  and now() <= timestamptz '2027-03-31 23:59:59 America/Bogota'
  and not exists (
    select 1 from public.billing_subscriptions bs
    join public.billing_plans p2 on p2.id = bs.plan_id
    where p2.plan_family = 'club_membership' and bs.organization_id = o.id
  );

-- 4) Si un club en prueba paga ANTES de que termine la prueba, el periodo pagado empieza
--    cuando termina la prueba (no se pierden los dias gratis). Unico cambio frente a la
--    version anterior: v_sub.status in ('active','trialing') en vez de = 'active'.
CREATE OR REPLACE FUNCTION public.activate_subscription_from_paid_invoice()
 RETURNS trigger
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO 'public', 'pg_temp'
AS $function$
declare
  v_plan_id uuid;
  v_plan_family text;
  v_billing_interval text;
  v_period interval;
  v_sub public.billing_subscriptions%rowtype;
  v_found boolean := false;
  v_new_start timestamptz;
  v_new_end timestamptz;
  v_sub_id uuid;
  v_tournament_id uuid;
  v_package_code text;
  v_promo_duration interval;
  v_reg_closes timestamptz;
  v_promo_ends_at timestamptz;
begin
  if NEW.status <> 'paid' or OLD.status = 'paid' then
    return NEW;
  end if;
  if NEW.metadata is null or not (NEW.metadata ? 'plan_family') then
    return NEW;
  end if;

  if (NEW.metadata->>'plan_family') = 'tournament_promotion' then
    v_tournament_id := (NEW.metadata->>'tournament_id')::uuid;
    v_package_code := NEW.metadata->>'package_code';
    v_promo_duration := case v_package_code when 'tournament_promo_boost' then interval '5 days' else interval '15 days' end;

    select registration_closes_at into v_reg_closes from public.tournaments where id = v_tournament_id;
    v_promo_ends_at := now() + v_promo_duration;
    if v_reg_closes is not null and v_reg_closes > now() and v_reg_closes < v_promo_ends_at then
      v_promo_ends_at := v_reg_closes;
    end if;

    insert into public.tournament_promotions(tournament_id, package_code, invoice_id, starts_at, ends_at, status)
    values (v_tournament_id, v_package_code, NEW.id, now(), v_promo_ends_at, 'active');

    return NEW;
  end if;

  if not (NEW.metadata ? 'plan_id') then
    return NEW;
  end if;

  v_plan_id := (NEW.metadata->>'plan_id')::uuid;
  v_plan_family := NEW.metadata->>'plan_family';
  v_billing_interval := NEW.metadata->>'billing_interval';
  v_period := case v_billing_interval when 'yearly' then interval '1 year' else interval '1 month' end;

  select bs.* into v_sub
  from public.billing_subscriptions bs
  join public.billing_plans bp on bp.id = bs.plan_id
  where bp.plan_family = v_plan_family
    and (
      (NEW.organization_id is not null and bs.organization_id = NEW.organization_id)
      or (NEW.profile_id is not null and bs.profile_id = NEW.profile_id)
    )
  order by bs.created_at desc
  limit 1
  for update;
  v_found := FOUND;

  if v_found and v_sub.status in ('active', 'trialing') and v_sub.current_period_end > now() then
    v_new_start := v_sub.current_period_start;
    v_new_end := v_sub.current_period_end + v_period;
  else
    v_new_start := now();
    v_new_end := now() + v_period;
  end if;

  if v_found then
    update public.billing_subscriptions
      set plan_id = v_plan_id, status = 'active', current_period_start = v_new_start,
          current_period_end = v_new_end, cancel_at_period_end = false, provider_name = 'wompi',
          updated_at = now()
      where id = v_sub.id
      returning id into v_sub_id;
  else
    insert into public.billing_subscriptions(plan_id, profile_id, organization_id, status, current_period_start, current_period_end, provider_name)
    values (v_plan_id, NEW.profile_id, NEW.organization_id, 'active', v_new_start, v_new_end, 'wompi')
    returning id into v_sub_id;
  end if;

  update public.billing_invoices set subscription_id = v_sub_id where id = NEW.id;

  return NEW;
end;
$function$;

-- ================================================================
-- 20261209100000_club_court_bookable_guard.sql
-- ================================================================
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

-- ================================================================
-- 20261209110000_fix_cancel_booking_security_definer.sql
-- ================================================================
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

-- ================================================================
-- 20261209120000_add_get_club_bookings_rpc.sql
-- ================================================================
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
  left join public.provider_services ps on ps.id = be.entity_id and be.entity_type = 'provider_service'
  left join public.profiles p on p.id = b.booked_by
  left join lateral (
    select
      sum(pr.amount - coalesce(pr.refunded_amount, 0)) filter (where pr.status in ('paid', 'partially_refunded')) as amount_paid,
      max(pr.paid_at) filter (where pr.status in ('paid', 'partially_refunded')) as paid_at,
      (array_agg(pr.provider order by pr.paid_at desc nulls last) filter (where pr.status in ('paid', 'partially_refunded')))[1] as provider
    from public.payment_records pr
    where pr.booking_id = b.id
  ) pay on true
  where (r.organization_id = p_organization_id or ps.organization_id = p_organization_id)
    and b.starts_at >= p_from
    and b.starts_at < p_to
  order by b.starts_at desc
  limit 1000;
end;
$function$;

revoke all on function public.get_club_bookings(uuid, timestamptz, timestamptz) from public, anon;
grant execute on function public.get_club_bookings(uuid, timestamptz, timestamptz) to authenticated;

-- ================================================================
-- 20261209130000_booking_time_and_price_rules.sql
-- ================================================================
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

-- ================================================================
-- 20261209140000_schedule_expire_pending_bookings.sql
-- ================================================================
-- Programar el vencimiento de reservas sin pagar.
--
-- BUG ENCONTRADO EN AUDITORIA (2026-12-09, verificado en produccion con SELECT sobre cron.job):
-- expire_pending_booking_offers() existe (vence las reservas 'pending' sin pagar despues de
-- booking_policies.payment_hold_minutes, 15 por defecto, y libera el turno), pero NADIE la
-- llamaba: no habia ningun cron.schedule. Una reserva que el jugador nunca pagaba dejaba la
-- cancha ocupada para siempre.
-- Si el pago llega despues de vencida, apply_payment_result ya reconfirma la reserva cuando el
-- turno sigue libre (o la marca para reembolso manual si ya lo tomo otro) -- ver
-- 20261013200000_fix_late_payment_capacity_revalidation.sql.

create extension if not exists pg_cron;

-- Revision de codigo (2026-12-09): un pago RECHAZADO por Wompi deja payment_status='failed' y la
-- version anterior solo vencia payment_status='pending' -> la reserva nunca vencia y la cancha
-- quedaba bloqueada para siempre. Misma logica, ahora incluye 'failed'.
create or replace function public.expire_pending_booking_offers()
returns integer
language plpgsql
set search_path to 'public', 'pg_temp'
as $function$
declare v_count integer := 0;
begin
  with expired as (
    update public.bookings
    set status = 'expired',
        updated_at = now(),
        metadata = coalesce(metadata, '{}'::jsonb) || jsonb_build_object('expired_reason', 'payment_timeout', 'expired_at', now())
    where status = 'pending'
      and payment_status in ('pending', 'failed')
      and created_at + make_interval(mins => coalesce((select bp.payment_hold_minutes from public.booking_policies bp where bp.bookable_id = bookings.bookable_id), 15)) <= now()
    returning id, metadata
  ), wl as (
    update public.booking_waitlist w
    set status = 'expired'
    from expired e
    where w.id = (e.metadata->>'waitlist_entry_id')::uuid and w.status = 'offered'
    returning w.id
  )
  select count(*) into v_count from expired;
  return v_count;
end;
$function$;

do $$
begin
  if exists (select 1 from cron.job where jobname = 'expire_pending_bookings') then
    perform cron.unschedule('expire_pending_bookings');
  end if;
  perform cron.schedule('expire_pending_bookings', '*/5 * * * *', 'select public.expire_pending_booking_offers()');
end $$;

-- La funcion es de mantenimiento: solo la corre el cron (rol postgres), no los usuarios.
revoke all on function public.expire_pending_booking_offers() from public, anon, authenticated;

-- ================================================================
-- 20261209150000_add_club_booking_actions.sql
-- ================================================================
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
  select coalesce(r.organization_id, ps.organization_id)
  from public.bookings b
  join public.bookable_entities be on be.id = b.bookable_id
  left join public.organization_resources r on r.id = be.organization_resource_id
  left join public.provider_services ps on ps.id = be.entity_id and be.entity_type = 'provider_service'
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

-- ================================================================
-- 20261209160000_add_get_bookable_club_names.sql
-- ================================================================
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
  left join public.organization_resources r on r.id = be.organization_resource_id
  left join public.provider_services ps on ps.id = be.entity_id and be.entity_type = 'provider_service'
  join public.organizations o on o.id = coalesce(r.organization_id, ps.organization_id)
  where be.id = any(p_bookable_ids[1:200])
    and be.status = 'active'
    and o.status = 'active';
$function$;

revoke all on function public.get_bookable_club_names(uuid[]) from public;
grant execute on function public.get_bookable_club_names(uuid[]) to anon, authenticated;

commit;
