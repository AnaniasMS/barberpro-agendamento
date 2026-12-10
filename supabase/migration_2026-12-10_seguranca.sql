-- BarberPro migration 2026-12-10 — segurança (vazamento anon) + recadastrar barbeiros
-- Rodar no SQL Editor do Supabase (projeto barberpro), uma vez.
-- 1) Remove o acesso anônimo direto a shops e barbers (vazava e-mail/telefone
--    do dono, chave Pix, telefone e comissão dos barbeiros). A página pública
--    continua funcionando, pois usa get_booking_page()/book_appointment().
-- 2) Recadastra os barbeiros Barbeiro Teste e Breno, que sumiram da tabela.

drop policy if exists "anon reads enabled shops (public)" on public.shops;
drop policy if exists "anon reads barbers of enabled shops" on public.barbers;

insert into public.barbers (shop_id, name, specialty, phone, commission_pct, active)
select id, 'Barbeiro Teste', 'Corte', '', 40, true from public.shops where booking_slug = 'barberpro-1'
and not exists (select 1 from public.barbers where shop_id = public.shops.id and name = 'Barbeiro Teste');

insert into public.barbers (shop_id, name, specialty, phone, commission_pct, active)
select id, 'Breno', 'Todos os cortes', '18998148364', 40, true from public.shops where booking_slug = 'barberpro-1'
and not exists (select 1 from public.barbers where shop_id = public.shops.id and name = 'Breno');

create or replace function public.get_booking_page(p_slug text)
returns jsonb
language plpgsql
security definer
set search_path = public
as $$
declare
  v_shop shops%rowtype;
  v_services jsonb;
  v_barbers jsonb;
  v_taken jsonb;
begin
  select * into v_shop from shops
  where booking_slug = p_slug and booking_enabled = true
    and status in ('trial','active');
  if not found then
    return jsonb_build_object('found', false);
  end if;
  -- Trial expired: booking is closed until the owner pays and is reactivated.
  if v_shop.status = 'trial' and v_shop.trial_ends_at < now() then
    return jsonb_build_object('found', false, 'trialExpired', true);
  end if;

  select coalesce(jsonb_agg(jsonb_build_object(
      'id', id, 'name', name, 'category', category,
      'priceCents', price_cents, 'durationMin', duration_min
    ) order by id), '[]'::jsonb) into v_services
  from services where shop_id = v_shop.id and active = true;

  select coalesce(jsonb_agg(jsonb_build_object(
      'id', id, 'name', name, 'specialty', specialty
    ) order by id), '[]'::jsonb) into v_barbers
  from barbers where shop_id = v_shop.id and active = true;

  -- Only date/time/barber/duration — never client names or phones.
  -- durationMin is needed so the frontend can block overlapping slots.
  select coalesce(jsonb_agg(jsonb_build_object(
      'barberName', a.barber_name, 'date', a.date::text, 'time', a.time,
      'durationMin', coalesce(s.duration_min, 30)
    ) order by a.date, a.time), '[]'::jsonb) into v_taken
  from appointments a
  left join services s on s.shop_id = a.shop_id and s.name = a.service_name
  where a.shop_id = v_shop.id and a.status = 'agendado';

  return jsonb_build_object(
    'found', true,
    'shop', jsonb_build_object(
      'name', v_shop.name, 'city', v_shop.city,
      'phone', v_shop.phone, 'slug', v_shop.booking_slug,
      'pixKey', v_shop.pix_key, 'cardPaymentUrl', v_shop.card_payment_url),
    'services', v_services,
    'barbers', v_barbers,
    'taken', v_taken
  );
end;
$$;
grant execute on function public.get_booking_page(text) to anon, authenticated;

create or replace function public.book_appointment(
  p_slug text, p_client_name text, p_client_phone text,
  p_service_name text, p_barber_name text, p_date date, p_time text,
  p_payment_method text default 'pix'
)
returns jsonb
language plpgsql
security definer
set search_path = public
as $$
declare
  v_shop shops%rowtype;
  v_service services%rowtype;
  v_client_id bigint;
  v_appt appointments%rowtype;
begin
  if length(btrim(coalesce(p_client_name,''))) < 2 then
    return jsonb_build_object('ok', false, 'error', 'Informe o nome do cliente.');
  end if;
  if length(btrim(coalesce(p_client_phone,''))) < 8 then
    return jsonb_build_object('ok', false, 'error', 'Informe um WhatsApp válido.');
  end if;
  if p_time !~ '^[0-9]{2}:[0-9]{2}$' then
    return jsonb_build_object('ok', false, 'error', 'Horário inválido.');
  end if;
  if coalesce(p_payment_method, 'pix') not in ('pix', 'cartao') then
    return jsonb_build_object('ok', false, 'error', 'Forma de pagamento inválida.');
  end if;
  if p_date < current_date then
    return jsonb_build_object('ok', false, 'error', 'Escolha uma data futura.');
  end if;

  select * into v_shop from shops
  where booking_slug = p_slug and booking_enabled = true
    and status in ('trial','active');
  if not found then
    return jsonb_build_object('ok', false, 'error', 'Loja não encontrada ou link desativado.');
  end if;
  if v_shop.status = 'trial' and v_shop.trial_ends_at < now() then
    return jsonb_build_object('ok', false, 'error', 'O teste grátis desta loja acabou. Fale com a barbearia para reativar.');
  end if;

  select * into v_service from services
  where shop_id = v_shop.id and name = p_service_name and active = true;
  if not found then
    return jsonb_build_object('ok', false, 'error', 'Serviço não encontrado.');
  end if;

  -- Barber must exist and be active (when one was chosen).
  if coalesce(p_barber_name,'') <> '' and not exists (
    select 1 from barbers
    where shop_id = v_shop.id and name = p_barber_name and active = true) then
    return jsonb_build_object('ok', false, 'error', 'Barbeiro não encontrado.');
  end if;

  -- Time must be on the 09:00–18:00 grid, every 30 min, and the service must end by 18:00.
  if (split_part(p_time, ':', 1)::int * 60 + split_part(p_time, ':', 2)::int) < 9 * 60
     or (split_part(p_time, ':', 1)::int * 60 + split_part(p_time, ':', 2)::int) % 30 <> 0
     or (split_part(p_time, ':', 1)::int * 60 + split_part(p_time, ':', 2)::int) + v_service.duration_min > 18 * 60 then
    return jsonb_build_object('ok', false, 'error', 'Horário inválido.');
  end if;

  -- Overlap guard: refuse any booking whose interval crosses an existing
  -- appointment of the same barber on the same date (not just the exact time).
  -- A 50-min service at 10:00 blocks 10:00–10:50, so 10:30 is not free.
  if exists (
    select 1 from appointments a
    left join services s on s.shop_id = a.shop_id and s.name = a.service_name
    where a.shop_id = v_shop.id and a.barber_name = coalesce(p_barber_name,'')
      and a.date = p_date and a.status = 'agendado'
      and (split_part(a.time, ':', 1)::int * 60 + split_part(a.time, ':', 2)::int)
          < (split_part(p_time, ':', 1)::int * 60 + split_part(p_time, ':', 2)::int) + v_service.duration_min
      and (split_part(a.time, ':', 1)::int * 60 + split_part(a.time, ':', 2)::int) + coalesce(s.duration_min, 30)
          > (split_part(p_time, ':', 1)::int * 60 + split_part(p_time, ':', 2)::int)
  ) then
    return jsonb_build_object('ok', false, 'error', 'Esse horário já está ocupado. Escolha outro.');
  end if;

  -- Auto-register the client (upsert by shop + phone).
  insert into clients (shop_id, name, phone, notes)
  values (v_shop.id, btrim(p_client_name), btrim(p_client_phone),
          'Cadastrado pelo link de agendamento online')
  on conflict (shop_id, phone) do update
    set name = excluded.name
  returning id into v_client_id;

  insert into appointments (shop_id, client_id, client_name, service_name,
    barber_name, date, time, price_cents, source, status, payment_method)
  values (v_shop.id, v_client_id, btrim(p_client_name), v_service.name,
    coalesce(p_barber_name,''), p_date, p_time, v_service.price_cents,
    'online', 'agendado', coalesce(p_payment_method, 'pix'))
  returning * into v_appt;

  return jsonb_build_object(
    'ok', true, 'id', v_appt.id,
    'shopName', v_shop.name, 'serviceName', v_appt.service_name,
    'barberName', v_appt.barber_name, 'date', v_appt.date::text,
    'time', v_appt.time, 'priceCents', v_appt.price_cents,
    'paymentMethod', v_appt.payment_method,
    'pixKey', v_shop.pix_key, 'cardPaymentUrl', v_shop.card_payment_url,
    'shopPhone', v_shop.phone
  );
exception when unique_violation then
  return jsonb_build_object('ok', false, 'error', 'Esse horário já está ocupado. Escolha outro.');
end;
$$;
grant execute on function public.book_appointment(text, text, text, text, text, date, text, text)
  to anon, authenticated;
