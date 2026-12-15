-- BarberPro — link alternativo (alias) da loja, 2026-12-15.
-- A loja de slug 'barberpro' (BrenoBarberPremium) ganha também o link
-- /brenobarberpremium, sem quebrar o /barberpro atual. Genérico: qualquer
-- loja pode ter UM booking_alias; as RPCs públicas resolvem slug OU alias.
-- Idempotente, em transação, não apaga nem reseta dados. Rodar uma vez no
-- SQL Editor do projeto barberpro (depois da migration de auditoria).
-- Pode rodar de novo.
begin;

-- ------------------------------------------------------------- coluna ----
alter table public.shops add column if not exists booking_alias text;

-- Normaliza alias já existente (minúsculo, sem espaços); vazio vira null.
update public.shops
set booking_alias = nullif(lower(btrim(booking_alias)), '')
where booking_alias is not null
  and booking_alias is distinct from nullif(lower(btrim(booking_alias)), '');

-- Um alias por loja, único entre lojas (case-insensitive).
create unique index if not exists uq_shops_alias_lower
  on public.shops (lower(booking_alias)) where booking_alias is not null;

-- Formato do alias igual ao do slug (letras/números/hífens, até 40).
do $$ begin
  alter table public.shops add constraint shops_booking_alias_format
    check (booking_alias is null or (
      length(booking_alias) between 2 and 40
      and booking_alias ~ '^[a-z0-9]+(-[a-z0-9]+)*$'));
exception when duplicate_object then null; end $$;

-- ------------------------------------------- validação cruzada slug/alias -
-- Alias não pode ser o slug (nem o alias) de OUTRA loja, nem palavra
-- reservada do site; slug novo também não pode colidir com alias alheio.
-- Assim /<link> sempre resolve para uma única loja.
create or replace function public.validate_shop_link()
returns trigger language plpgsql security definer
set search_path = public
as $$
begin
  if new.booking_alias is not null then
    new.booking_alias := lower(btrim(new.booking_alias));
    if new.booking_alias = '' then new.booking_alias := null; end if;
  end if;
  if new.booking_alias is not null then
    if new.booking_alias in ('planos','cadastrar','configuracoes','avaliacoes',
        'agendar','frontend','index','404','painel','login') then
      raise exception 'Esse link alternativo é reservado do site.';
    end if;
    if new.booking_alias = lower(new.booking_slug) then
      raise exception 'O link alternativo precisa ser diferente do link principal.';
    end if;
    if exists (select 1 from shops s where s.id is distinct from new.id
        and (lower(s.booking_slug) = new.booking_alias
             or lower(coalesce(s.booking_alias,'')) = new.booking_alias)) then
      raise exception 'Esse link alternativo já está em uso por outra barbearia.';
    end if;
  end if;
  if exists (select 1 from shops s where s.id is distinct from new.id
      and lower(coalesce(s.booking_alias,'')) = lower(new.booking_slug)) then
    raise exception 'Esse link já é o link alternativo de outra barbearia.';
  end if;
  return new;
end $$;
drop trigger if exists trg_validate_shop_link on public.shops;
create trigger trg_validate_shop_link
  before insert or update of booking_slug, booking_alias on public.shops
  for each row execute function public.validate_shop_link();

-- Dono logado também não muda o alias por API (mesma trava do slug):
create or replace function public.protect_shop_billing()
returns trigger language plpgsql security definer
set search_path = public
as $$
begin
  if auth.uid() is null
     or coalesce(current_setting('app.barberpro_admin', true),'') = '1' then
    return new;
  end if;
  if new.plan is distinct from old.plan
     or new.status is distinct from old.status
     or new.trial_ends_at is distinct from old.trial_ends_at
     or new.monthly_price_cents is distinct from old.monthly_price_cents
     or new.owner_id is distinct from old.owner_id
     or new.booking_slug is distinct from old.booking_slug
     or new.booking_alias is distinct from old.booking_alias then
    raise exception 'Plano, status, teste e link da loja só mudam pela plataforma BarberPro.';
  end if;
  return new;
end $$;

-- create_shop: slug novo não colide com alias existente de outra loja.
create or replace function public.create_shop(
  p_name text, p_city text, p_owner_name text, p_phone text, p_plan text)
returns jsonb language plpgsql security definer
set search_path = public
as $$
declare
  v_uid uuid := auth.uid();
  v_existing shops%rowtype;
  v_base text; v_slug text; v_n integer := 1;
  v_plan text := case when p_plan in ('starter','pro','premium') then p_plan else 'starter' end;
  v_shop shops%rowtype;
begin
  if v_uid is null then
    return jsonb_build_object('ok', false, 'error', 'Entre na sua conta para criar a barbearia.');
  end if;
  if length(btrim(coalesce(p_name,''))) < 2 or length(btrim(coalesce(p_name,''))) > 80 then
    return jsonb_build_object('ok', false, 'error', 'Informe o nome da barbearia (até 80 caracteres).');
  end if;
  if length(btrim(coalesce(p_owner_name,''))) < 2 or length(btrim(coalesce(p_owner_name,''))) > 80 then
    return jsonb_build_object('ok', false, 'error', 'Informe o seu nome.');
  end if;
  select * into v_existing from shops where owner_id = v_uid order by id limit 1;
  if found then
    return jsonb_build_object('ok', true, 'alreadyExisted', true,
      'slug', v_existing.booking_slug, 'plan', v_existing.plan,
      'trialEndsAt', v_existing.trial_ends_at);
  end if;
  v_base := left(public.slugify_shop(p_name), 40);
  if v_base in ('planos','cadastrar','configuracoes','avaliacoes','agendar',
                'frontend','index','404','painel','login') then
    v_base := v_base || '-barbearia';
  end if;
  v_slug := v_base;
  while exists (select 1 from shops where lower(booking_slug) = v_slug
                  or lower(coalesce(booking_alias,'')) = v_slug) loop
    v_n := v_n + 1;
    v_slug := v_base || '-' || v_n;
  end loop;
  insert into shops (name, city, booking_slug, booking_enabled, plan, status,
    trial_ends_at, monthly_price_cents, owner_name, owner_id, phone, email)
  values (btrim(p_name), left(btrim(coalesce(p_city,'')),80), v_slug, true,
    v_plan, 'trial', now() + interval '7 days',
    public.plan_price_cents(v_plan), btrim(p_owner_name), v_uid,
    left(btrim(coalesce(p_phone,'')),20),
    coalesce(auth.jwt() ->> 'email',''))
  returning * into v_shop;
  return jsonb_build_object('ok', true, 'alreadyExisted', false,
    'slug', v_shop.booking_slug, 'plan', v_shop.plan,
    'trialEndsAt', v_shop.trial_ends_at);
exception when unique_violation then
  return jsonb_build_object('ok', false, 'error', 'Esse nome de barbearia acabou de ser cadastrado. Tente de novo.');
end $$;

-- ------------------------------------------------- alias da loja atual ---
-- BrenoBarberPremium: /barberpro (atual) + /brenobarberpremium (novo).
update public.shops set booking_alias = 'brenobarberpremium'
where lower(booking_slug) = 'barberpro'
  and booking_alias is distinct from 'brenobarberpremium';

-- ------------------------------------------- RPCs: slug OU alias ---------
-- Mesmas definições da migration de auditoria, resolvendo o link pelo
-- slug principal ou pelo alias (case-insensitive). A resposta continua
-- devolvendo shop.slug = slug principal (canônico).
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
      'slug', v_shop.booking_slug,
      'openTime', v_shop.open_time, 'closeTime', v_shop.close_time),
    'services', v_services, 'barbers', v_barbers, 'taken', v_taken);
end $$;

create or replace function public.book_appointment_v2(
  p_slug text, p_client_name text, p_client_phone text,
  p_service_id bigint, p_barber_id bigint, p_date date, p_time text,
  p_payment_method text default 'pix')
returns jsonb language plpgsql security definer
set search_path = public
as $$
declare
  v_shop shops%rowtype; v_service services%rowtype; v_barber barbers%rowtype;
  v_client_id bigint; v_appt appointments%rowtype;
  v_open_min integer; v_close_min integer; v_min integer;
  v_now_sp timestamp := now() at time zone 'America/Sao_Paulo';
  v_phone text := regexp_replace(coalesce(p_client_phone,''), '\D', '', 'g');
begin
  if length(btrim(coalesce(p_client_name,''))) < 2
     or length(btrim(coalesce(p_client_name,''))) > 80 then
    return jsonb_build_object('ok', false, 'error', 'Informe o seu nome (até 80 caracteres).');
  end if;
  if length(v_phone) < 8 or length(v_phone) > 15 then
    return jsonb_build_object('ok', false, 'error', 'Informe um WhatsApp válido com DDD.');
  end if;
  if coalesce(p_time,'') !~ '^([01][0-9]|2[0-3]):[0-5][0-9]$' or p_date is null then
    return jsonb_build_object('ok', false, 'error', 'Horário inválido.');
  end if;
  if coalesce(p_payment_method,'pix') not in ('pix','cartao') then
    return jsonb_build_object('ok', false, 'error', 'Forma de pagamento inválida.');
  end if;
  if p_date < v_now_sp::date or p_date > v_now_sp::date + 60 then
    return jsonb_build_object('ok', false, 'error', 'Escolha uma data entre hoje e os próximos 60 dias.');
  end if;
  v_min := split_part(p_time,':',1)::int * 60 + split_part(p_time,':',2)::int;
  if p_date = v_now_sp::date
     and v_min <= extract(hour from v_now_sp)::int * 60 + extract(minute from v_now_sp)::int then
    return jsonb_build_object('ok', false, 'error', 'Esse horário de hoje já passou. Escolha outro.');
  end if;
  select * into v_shop from shops
  where (lower(booking_slug) = lower(btrim(coalesce(p_slug,''))) or lower(coalesce(booking_alias,'')) = lower(btrim(coalesce(p_slug,''))))
    and booking_enabled = true and status in ('trial','active');
  if not found then
    return jsonb_build_object('ok', false, 'error', 'Loja não encontrada ou link desativado.');
  end if;
  if v_shop.status = 'trial' and v_shop.trial_ends_at < now() then
    return jsonb_build_object('ok', false, 'error', 'O teste grátis desta loja acabou. Fale com a barbearia para reativar.');
  end if;
  select * into v_service from services
  where id = p_service_id and shop_id = v_shop.id and active = true;
  if not found then
    return jsonb_build_object('ok', false, 'error', 'Serviço não encontrado.');
  end if;
  select * into v_barber from barbers
  where id = p_barber_id and shop_id = v_shop.id and active = true;
  if not found then
    return jsonb_build_object('ok', false, 'error', 'Barbeiro não encontrado.');
  end if;
  -- Grade: a cada 30 min contados da abertura (09:15 -> 09:15, 09:45...),
  -- igual ao front. Serviço precisa terminar até o fechamento.
  v_open_min := split_part(v_shop.open_time,':',1)::int * 60 + split_part(v_shop.open_time,':',2)::int;
  v_close_min := split_part(v_shop.close_time,':',1)::int * 60 + split_part(v_shop.close_time,':',2)::int;
  if v_min < v_open_min or (v_min - v_open_min) % 30 <> 0
     or v_min + v_service.duration_min > v_close_min then
    return jsonb_build_object('ok', false, 'error', 'Horário inválido para esta barbearia.');
  end if;
  -- Anti-abuso: no máximo 3 reservas futuras ativas e 5 criadas hoje
  -- por telefone nesta loja; teto diário da loja de 100 pelo link.
  if (select count(*) from appointments a join clients c on c.id = a.client_id
      where a.shop_id = v_shop.id and a.status = 'agendado'
        and a.date >= v_now_sp::date
        and regexp_replace(c.phone,'\D','','g') = v_phone) >= 3 then
    return jsonb_build_object('ok', false, 'error', 'Você já tem 3 horários reservados nesta barbearia. Fale com a loja para remarcar.');
  end if;
  if (select count(*) from appointments a join clients c on c.id = a.client_id
      where a.shop_id = v_shop.id
        and (a.created_at at time zone 'America/Sao_Paulo')::date = v_now_sp::date
        and regexp_replace(c.phone,'\D','','g') = v_phone) >= 5 then
    return jsonb_build_object('ok', false, 'error', 'Limite de reservas de hoje atingido para este telefone.');
  end if;
  if (select count(*) from appointments
      where shop_id = v_shop.id and source = 'online'
        and (created_at at time zone 'America/Sao_Paulo')::date = v_now_sp::date) >= 100 then
    return jsonb_build_object('ok', false, 'error', 'Agendamento online temporariamente cheio. Fale com a barbearia.');
  end if;
  -- Trava por loja/barbeiro/data: duas reservas simultâneas não se cruzam.
  perform pg_advisory_xact_lock(hashtext(
    v_shop.id || ':' || v_barber.id || ':' || p_date::text));
  if exists (
    select 1 from appointments a
    where a.shop_id = v_shop.id and a.barber_id = v_barber.id
      and a.date = p_date and a.status = 'agendado'
      and (split_part(a.time,':',1)::int * 60 + split_part(a.time,':',2)::int)
          < v_min + v_service.duration_min
      and (split_part(a.time,':',1)::int * 60 + split_part(a.time,':',2)::int)
          + coalesce(a.duration_min,30) > v_min
  ) then
    return jsonb_build_object('ok', false, 'error', 'Esse horário já está ocupado. Escolha outro.');
  end if;
  insert into clients (shop_id, name, phone, notes)
  values (v_shop.id, btrim(p_client_name), v_phone,
          'Cadastrado pelo link de agendamento online')
  on conflict (shop_id, phone) do update set name = excluded.name
  returning id into v_client_id;
  insert into appointments (shop_id, client_id, client_name, service_name,
    service_id, barber_name, barber_id, duration_min, date, time,
    price_cents, source, status, payment_method)
  values (v_shop.id, v_client_id, btrim(p_client_name), v_service.name,
    v_service.id, v_barber.name, v_barber.id, v_service.duration_min,
    p_date, p_time, v_service.price_cents, 'online', 'agendado',
    coalesce(p_payment_method,'pix'))
  returning * into v_appt;
  return jsonb_build_object('ok', true, 'id', v_appt.id,
    'shopName', v_shop.name, 'serviceName', v_appt.service_name,
    'barberName', v_appt.barber_name, 'date', v_appt.date::text,
    'time', v_appt.time, 'priceCents', v_appt.price_cents,
    'paymentMethod', v_appt.payment_method,
    'pixKey', v_shop.pix_key, 'pixKeyPhone', v_shop.pix_key_phone,
    'cardPaymentUrl', case when v_shop.card_payment_url ~ '^https://'
      then v_shop.card_payment_url else '' end,
    'shopPhone', v_shop.phone);
exception when unique_violation then
  return jsonb_build_object('ok', false, 'error', 'Esse horário já está ocupado. Escolha outro.');
end $$;

create or replace function public.book_appointment(
  p_slug text, p_client_name text, p_client_phone text,
  p_service_name text, p_barber_name text, p_date date, p_time text,
  p_payment_method text default 'pix')
returns jsonb language plpgsql security definer
set search_path = public
as $$
declare v_service_id bigint; v_barber_id bigint; v_shop_id bigint;
begin
  select id into v_shop_id from shops
  where (lower(booking_slug) = lower(btrim(coalesce(p_slug,''))) or lower(coalesce(booking_alias,'')) = lower(btrim(coalesce(p_slug,''))));
  select id into v_service_id from services
  where shop_id = v_shop_id and name = p_service_name and active = true
  order by id limit 1;
  select id into v_barber_id from barbers
  where shop_id = v_shop_id and name = p_barber_name and active = true
  order by id limit 1;
  if v_service_id is null then
    return jsonb_build_object('ok', false, 'error', 'Serviço não encontrado.');
  end if;
  if v_barber_id is null then
    return jsonb_build_object('ok', false, 'error', 'Barbeiro não encontrado.');
  end if;
  return public.book_appointment_v2(p_slug, p_client_name, p_client_phone,
    v_service_id, v_barber_id, p_date, p_time, p_payment_method);
end $$;

create or replace function public.get_reviews(p_slug text)
returns jsonb language plpgsql security definer
set search_path = public
as $$
declare v_shop shops%rowtype; v_services jsonb; v_reviews jsonb; v_avg jsonb;
begin
  select * into v_shop from shops
  where (lower(booking_slug) = lower(btrim(coalesce(p_slug,''))) or lower(coalesce(booking_alias,'')) = lower(btrim(coalesce(p_slug,''))))
    and booking_enabled = true;
  if not found or v_shop.status in ('suspended','cancelled') then
    return jsonb_build_object('found', false);
  end if;
  if v_shop.status = 'trial' and v_shop.trial_ends_at < now() then
    return jsonb_build_object('found', false, 'trialExpired', true);
  end if;
  select coalesce(jsonb_agg(jsonb_build_object(
      'id', id, 'name', name, 'priceCents', price_cents,
      'durationMin', duration_min) order by id), '[]'::jsonb) into v_services
  from services where shop_id = v_shop.id and active = true;
  select coalesce(jsonb_agg(jsonb_build_object(
      'serviceName', service_name, 'clientName', client_name,
      'rating', rating, 'comment', comment,
      'date', (created_at at time zone 'America/Sao_Paulo')::date::text)
      order by created_at desc, id desc), '[]'::jsonb) into v_reviews
  from (select * from reviews where shop_id = v_shop.id
        order by created_at desc, id desc limit 200) r;
  select coalesce(jsonb_agg(jsonb_build_object(
      'serviceId', service_id, 'serviceName', service_name,
      'avg', avg_rating, 'count', review_count) order by service_name),
    '[]'::jsonb) into v_avg
  from (select service_id, max(service_name) as service_name,
      round(avg(rating)::numeric, 1) as avg_rating, count(*) as review_count
    from reviews where shop_id = v_shop.id
    group by service_id) a;
  return jsonb_build_object('found', true,
    'shop', jsonb_build_object('name', v_shop.name, 'city', v_shop.city,
      'slug', v_shop.booking_slug),
    'services', v_services, 'reviews', v_reviews, 'averages', v_avg);
end $$;

create or replace function public.submit_review_v2(
  p_slug text, p_service_id bigint, p_client_name text,
  p_rating integer, p_comment text default '')
returns jsonb language plpgsql security definer
set search_path = public
as $$
declare v_shop shops%rowtype; v_service services%rowtype;
  v_today date := (now() at time zone 'America/Sao_Paulo')::date;
begin
  if length(btrim(coalesce(p_client_name,''))) < 2
     or length(btrim(coalesce(p_client_name,''))) > 80 then
    return jsonb_build_object('ok', false, 'error', 'Informe o seu nome (até 80 caracteres).');
  end if;
  if p_rating is null or p_rating < 1 or p_rating > 5 then
    return jsonb_build_object('ok', false, 'error', 'Escolha de 1 a 5 estrelas.');
  end if;
  if length(coalesce(p_comment,'')) > 500 then
    return jsonb_build_object('ok', false, 'error', 'O comentário pode ter no máximo 500 caracteres.');
  end if;
  select * into v_shop from shops
  where (lower(booking_slug) = lower(btrim(coalesce(p_slug,''))) or lower(coalesce(booking_alias,'')) = lower(btrim(coalesce(p_slug,''))))
    and booking_enabled = true and status in ('trial','active');
  if not found then
    return jsonb_build_object('ok', false, 'error', 'Loja não encontrada.');
  end if;
  if v_shop.status = 'trial' and v_shop.trial_ends_at < now() then
    return jsonb_build_object('ok', false, 'error', 'Avaliações fechadas: o teste grátis desta loja acabou.');
  end if;
  select * into v_service from services
  where id = p_service_id and shop_id = v_shop.id and active = true;
  if not found then
    return jsonb_build_object('ok', false, 'error', 'Serviço não encontrado.');
  end if;
  if (select count(*) from reviews where shop_id = v_shop.id
        and lower(btrim(client_name)) = lower(btrim(p_client_name))
        and (created_at at time zone 'America/Sao_Paulo')::date = v_today) >= 3
     or (select count(*) from reviews where shop_id = v_shop.id
        and (created_at at time zone 'America/Sao_Paulo')::date = v_today) >= 50 then
    return jsonb_build_object('ok', false, 'error', 'Limite de avaliações de hoje atingido. Tente amanhã.');
  end if;
  insert into reviews (shop_id, service_name, service_id, client_name, rating, comment)
  values (v_shop.id, v_service.name, v_service.id, btrim(p_client_name),
          p_rating, btrim(coalesce(p_comment,'')));
  return jsonb_build_object('ok', true);
end $$;

create or replace function public.submit_review(
  p_slug text, p_service_name text, p_client_name text,
  p_rating integer, p_comment text default '')
returns jsonb language plpgsql security definer
set search_path = public
as $$
declare v_service_id bigint;
begin
  select s.id into v_service_id from services s
  join shops sh on sh.id = s.shop_id
  where (lower(sh.booking_slug) = lower(btrim(coalesce(p_slug,''))) or lower(coalesce(sh.booking_alias,'')) = lower(btrim(coalesce(p_slug,''))))
    and s.name = p_service_name and s.active = true
  order by s.id limit 1;
  if v_service_id is null then
    return jsonb_build_object('ok', false, 'error', 'Serviço não encontrado.');
  end if;
  return public.submit_review_v2(p_slug, v_service_id, p_client_name,
    p_rating, p_comment);
end $$;

-- ---------------------------------------------------------------- grants --
revoke execute on function public.get_booking_page(text) from public;
revoke execute on function public.book_appointment(text,text,text,text,text,date,text,text) from public;
revoke execute on function public.book_appointment_v2(text,text,text,bigint,bigint,date,text,text) from public;
revoke execute on function public.get_reviews(text) from public;
revoke execute on function public.submit_review(text,text,text,integer,text) from public;
revoke execute on function public.submit_review_v2(text,bigint,text,integer,text) from public;
grant execute on function public.get_booking_page(text) to anon, authenticated;
grant execute on function public.book_appointment(text,text,text,text,text,date,text,text) to anon, authenticated;
grant execute on function public.book_appointment_v2(text,text,text,bigint,bigint,date,text,text) to anon, authenticated;
grant execute on function public.get_reviews(text) to anon, authenticated;
grant execute on function public.submit_review(text,text,text,integer,text) to anon, authenticated;
grant execute on function public.submit_review_v2(text,bigint,text,integer,text) to anon, authenticated;

commit;
