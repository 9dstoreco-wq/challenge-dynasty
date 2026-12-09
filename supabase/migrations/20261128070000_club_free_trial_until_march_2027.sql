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
