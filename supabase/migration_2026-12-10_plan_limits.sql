-- C3 (2026-12-10): enforce barber limits per plan.
-- Starter: 1 barber · Pro: up to 3 barbers · Premium: unlimited.
-- The limit is enforced in the database (trigger), so it holds no matter
-- which client inserts the barber. Existing barbers are grandfathered:
-- the check only blocks NEW inserts (or reactivations) that would exceed
-- the plan limit, so a shop already over its limit keeps its barbers but
-- cannot add another one until it upgrades (or removes one).
create or replace function public.enforce_barber_plan_limit()
returns trigger
language plpgsql
security definer
set search_path = public
as $$
declare
  v_plan text;
  v_count integer;
  v_limit integer;
begin
  -- Only guard inserts and reactivations (active false -> true).
  if tg_op = 'UPDATE' and (old.active = true or new.active = false) then
    return new;
  end if;
  select plan into v_plan from public.shops where id = new.shop_id;
  v_limit := case v_plan when 'starter' then 1 when 'pro' then 3 else null end;
  if v_limit is null then
    return new; -- premium (or unknown plan): unlimited
  end if;
  select count(*) into v_count from public.barbers
    where shop_id = new.shop_id and active = true;
  if v_count >= v_limit then
    raise exception 'Limite do plano % atingido: no maximo % barbeiro(s). Troque de plano para adicionar outro barbeiro.', v_plan, v_limit;
  end if;
  return new;
end;
$$;

drop trigger if exists trg_barber_plan_limit on public.barbers;
create trigger trg_barber_plan_limit
  before insert or update of active on public.barbers
  for each row execute function public.enforce_barber_plan_limit();
