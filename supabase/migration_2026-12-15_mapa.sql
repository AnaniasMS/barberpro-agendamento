-- BarberPro — mapa "como chegar" na página do cliente, 2026-12-15.
-- shops.address (rua, número, bairro) editável em Configurações;
-- get_booking_page passa a devolver address. Idempotente, em transação,
-- não apaga dados. Rodar uma vez no SQL Editor (depois do link alternativo).
begin;

alter table public.shops add column if not exists address text not null default '';
update public.shops set address = '' where address is null;

create or replace function public.get_booking_page(p_slug text)
returns jsonb language plpgsql security definer
set search_path = public
as $$
declare
  v_shop shops%rowtype; v_services jsonb; v_barbers jsonb; v_taken jsonb;
  v_today date := (now() at time zone 'America/Sao_Paulo')::date;
begin
  select * into v_shop from shops
  where (lower(booking_slug) = lower(btrim(coalesce(p_slug,''))) or lower(coalesce(booking_alias,'')) = lower(btrim(coalesce(p_slug,''))))
    and booking_enabled = true;
  if not found or v_shop.status in ('suspended','cancelled') then
    return jsonb_build_object('found', false,
      'suspended', found and v_shop.status in ('suspended','cancelled'));
  end if;
  if v_shop.status = 'trial' and v_shop.trial_ends_at < now() then
    return jsonb_build_object('found', false, 'trialExpired', true);
  end if;
  select coalesce(jsonb_agg(jsonb_build_object(
      'id', id, 'name', name, 'category', category,
      'priceCents', price_cents, 'durationMin', duration_min) order by id),
    '[]'::jsonb) into v_services
  from services where shop_id = v_shop.id and active = true;
  select coalesce(jsonb_agg(jsonb_build_object(
      'id', id, 'name', name, 'specialty', specialty) order by id),
    '[]'::jsonb) into v_barbers
  from barbers where shop_id = v_shop.id and active = true;
  select coalesce(jsonb_agg(jsonb_build_object(
      'barberId', a.barber_id, 'barberName', a.barber_name,
      'date', a.date::text, 'time', a.time,
      'durationMin', coalesce(a.duration_min, 30)) order by a.date, a.time),
    '[]'::jsonb) into v_taken
  from appointments a
  where a.shop_id = v_shop.id and a.status = 'agendado'
    and a.date >= v_today and a.date <= v_today + 60;
  return jsonb_build_object('found', true,
    'shop', jsonb_build_object('name', v_shop.name, 'city', v_shop.city,
      'slug', v_shop.booking_slug, 'address', coalesce(v_shop.address,''),
      'openTime', v_shop.open_time, 'closeTime', v_shop.close_time),
    'services', v_services, 'barbers', v_barbers, 'taken', v_taken);
end $$;

revoke execute on function public.get_booking_page(text) from public;
grant execute on function public.get_booking_page(text) to anon, authenticated;

commit;
