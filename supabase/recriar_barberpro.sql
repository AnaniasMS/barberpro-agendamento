-- BarberPro — recriação completa do banco (projeto Supabase novo, do zero)
-- Consolidado em 2026-12-15 a partir de schema.sql + migrations
-- 2026-12-09/10 (c1_c2, pagamento, seguranca, plan_limits, configuracoes,
-- avaliacoes, pix_celular), conferido contra frontend/app.js.
-- Idempotente o quanto possível: pode rodar de novo sem duplicar seed.
-- NÃO cria usuário Auth: owner_id fica NULL até ligar a loja ao login
-- (update no fim deste arquivo, comentado).
-- Depois de rodar: atualizar frontend/config.js com URL + publishable key
-- do projeto novo e republicar; criar o login do dono em Authentication.

create extension if not exists "pgcrypto";

-- ---------------------------------------------------------------- tables ---
create table if not exists public.shops (
  id bigint generated always as identity primary key,
  name text not null,
  city text not null default '',
  booking_slug text not null unique,
  booking_enabled boolean not null default true,
  plan text not null default 'starter' check (plan in ('starter','pro','premium')),
  status text not null default 'trial' check (status in ('trial','active','suspended','cancelled')),
  trial_ends_at timestamptz not null default (now() + interval '7 days'),
  monthly_price_cents integer not null default 4900,
  owner_name text not null default '',
  owner_id uuid references auth.users (id) on delete set null,
  phone text not null default '',
  email text not null default '',
  pix_key text not null default '',
  pix_key_phone text not null default '',
  card_payment_url text not null default '',
  open_time text not null default '09:00' check (open_time ~ '^[0-9]{2}:[0-9]{2}$'),
  close_time text not null default '18:00' check (close_time ~ '^[0-9]{2}:[0-9]{2}$'),
  created_at timestamptz not null default now()
);

create table if not exists public.services (
  id bigint generated always as identity primary key,
  shop_id bigint not null references public.shops (id) on delete cascade,
  name text not null,
  category text not null default 'Corte',
  price_cents integer not null default 0 check (price_cents >= 0),
  duration_min integer not null default 30 check (duration_min between 5 and 480),
  active boolean not null default true,
  created_at timestamptz not null default now()
);

create table if not exists public.barbers (
  id bigint generated always as identity primary key,
  shop_id bigint not null references public.shops (id) on delete cascade,
  name text not null,
  specialty text not null default '',
  phone text not null default '',
  commission_pct numeric not null default 40 check (commission_pct between 0 and 100),
  active boolean not null default true,
  created_at timestamptz not null default now()
);

create table if not exists public.clients (
  id bigint generated always as identity primary key,
  shop_id bigint not null references public.shops (id) on delete cascade,
  name text not null,
  phone text not null default '',
  email text not null default '',
  notes text not null default '',
  created_at timestamptz not null default now(),
  unique (shop_id, phone)
);

create table if not exists public.appointments (
  id bigint generated always as identity primary key,
  shop_id bigint not null references public.shops (id) on delete cascade,
  client_id bigint references public.clients (id) on delete set null,
  client_name text not null,
  service_name text not null,
  barber_name text not null default '',
  date date not null,
  time text not null check (time ~ '^[0-9]{2}:[0-9]{2}$'),
  price_cents integer not null default 0,
  source text not null default 'panel' check (source in ('panel','online')),
  status text not null default 'agendado' check (status in ('agendado','concluido','cancelado')),
  payment_method text not null default 'pix' check (payment_method in ('pix','cartao')),
  payment_status text not null default 'pendente' check (payment_status in ('pendente','pago')),
  created_at timestamptz not null default now(),
  -- One booking per shop / barber / date / time. This is the duplicate guard
  -- at the database level; book_appointment() also checks it before inserting.
  unique (shop_id, barber_name, date, time)
);

create table if not exists public.transactions (
  id bigint generated always as identity primary key,
  shop_id bigint not null references public.shops (id) on delete cascade,
  kind text not null check (kind in ('receita','despesa')),
  description text not null default '',
  amount_cents integer not null,
  date date not null default current_date,
  created_at timestamptz not null default now()
);

-- Reviews (2026-12-10): clients rate a service 1-5 stars and leave a
-- comment from the public page (?avaliacoes=<slug>). No phone is stored,
-- so nothing private is shown publicly. Writes go through submit_review().
create table if not exists public.reviews (
  id bigint generated always as identity primary key,
  shop_id bigint not null references public.shops (id) on delete cascade,
  service_name text not null,
  client_name text not null,
  rating integer not null check (rating between 1 and 5),
  comment text not null default '',
  created_at timestamptz not null default now()
);

create index if not exists idx_services_shop on public.services (shop_id);
create index if not exists idx_barbers_shop on public.barbers (shop_id);
create index if not exists idx_clients_shop on public.clients (shop_id);
create index if not exists idx_appointments_shop_date on public.appointments (shop_id, date);
create index if not exists idx_transactions_shop on public.transactions (shop_id);
create index if not exists idx_reviews_shop on public.reviews (shop_id);

-- ------------------------------------------------------------------- RLS ---
alter table public.shops enable row level security;
alter table public.services enable row level security;
alter table public.barbers enable row level security;
alter table public.clients enable row level security;
alter table public.appointments enable row level security;
alter table public.transactions enable row level security;
alter table public.reviews enable row level security;

-- Public (anon) reads: only the shop's public identity, and only when the
-- booking link is enabled. No owner email/phone is exposed here beyond the
-- shop phone shown on the booking page (same as the original panel).
-- Anon has NO direct read on shops or barbers: a direct read used to leak
-- the owner's email/phone, the Pix key, barber phones and commissions.
-- The public booking page gets only safe fields through get_booking_page().
drop policy if exists "anon reads services of enabled shops" on public.services;
create policy "anon reads services of enabled shops"
  on public.services for select to anon
  using (active = true and exists (
    select 1 from public.shops s
    where s.id = services.shop_id and s.booking_enabled = true
      and s.status in ('trial','active')));

-- Anon gets NO direct access to clients, appointments or transactions.
-- Occupied slots and booking go through the RPCs below.

-- Authenticated owner: full access to their own shops and everything in them.
drop policy if exists "owner manages own shops" on public.shops;
create policy "owner manages own shops"
  on public.shops for all to authenticated
  using (owner_id = auth.uid()) with check (owner_id = auth.uid());

drop policy if exists "owner manages own services" on public.services;
create policy "owner manages own services"
  on public.services for all to authenticated
  using (exists (select 1 from public.shops s where s.id = services.shop_id and s.owner_id = auth.uid()))
  with check (exists (select 1 from public.shops s where s.id = services.shop_id and s.owner_id = auth.uid()));

drop policy if exists "owner manages own barbers" on public.barbers;
create policy "owner manages own barbers"
  on public.barbers for all to authenticated
  using (exists (select 1 from public.shops s where s.id = barbers.shop_id and s.owner_id = auth.uid()))
  with check (exists (select 1 from public.shops s where s.id = barbers.shop_id and s.owner_id = auth.uid()));

drop policy if exists "owner manages own clients" on public.clients;
create policy "owner manages own clients"
  on public.clients for all to authenticated
  using (exists (select 1 from public.shops s where s.id = clients.shop_id and s.owner_id = auth.uid()))
  with check (exists (select 1 from public.shops s where s.id = clients.shop_id and s.owner_id = auth.uid()));

drop policy if exists "owner manages own appointments" on public.appointments;
create policy "owner manages own appointments"
  on public.appointments for all to authenticated
  using (exists (select 1 from public.shops s where s.id = appointments.shop_id and s.owner_id = auth.uid()))
  with check (exists (select 1 from public.shops s where s.id = appointments.shop_id and s.owner_id = auth.uid()));

drop policy if exists "owner manages own transactions" on public.transactions;
create policy "owner manages own transactions"
  on public.transactions for all to authenticated
  using (exists (select 1 from public.shops s where s.id = transactions.shop_id and s.owner_id = auth.uid()))
  with check (exists (select 1 from public.shops s where s.id = transactions.shop_id and s.owner_id = auth.uid()));

-- Anon gets NO direct access to reviews: the public page reads them through
-- get_reviews() and writes through submit_review(). The owner reads/deletes
-- their own shop's reviews in the panel.
drop policy if exists "owner manages own reviews" on public.reviews;
create policy "owner manages own reviews"
  on public.reviews for all to authenticated
  using (exists (select 1 from public.shops s where s.id = reviews.shop_id and s.owner_id = auth.uid()))
  with check (exists (select 1 from public.shops s where s.id = reviews.shop_id and s.owner_id = auth.uid()));

-- ------------------------------------------- public booking RPCs (SECURITY DEFINER)
-- C3 (2026-12-10): barber limits per plan (Starter 1, Pro 3, Premium unlimited).
-- Enforced by trigger so it holds for any client. Existing barbers are
-- grandfathered: only new inserts/reactivations past the limit are blocked.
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
  if tg_op = 'UPDATE' and (old.active = true or new.active = false) then
    return new;
  end if;
  select plan into v_plan from public.shops where id = new.shop_id;
  v_limit := case v_plan when 'starter' then 1 when 'pro' then 3 else null end;
  if v_limit is null then
    return new;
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

-- ------------------------------------------- public booking RPCs (SECURITY DEFINER)
-- get_booking_page: everything the public page needs, no client PII.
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
      'pixKey', v_shop.pix_key, 'cardPaymentUrl', v_shop.card_payment_url,
      'pixKeyPhone', v_shop.pix_key_phone,
      'openTime', v_shop.open_time, 'closeTime', v_shop.close_time),
    'services', v_services,
    'barbers', v_barbers,
    'taken', v_taken
  );
end;
$$;
grant execute on function public.get_booking_page(text) to anon, authenticated;

-- book_appointment: validates, auto-registers the client, refuses duplicates.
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
  v_open_min integer;
  v_close_min integer;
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

  -- Time must be on the shop's open..close grid, every 30 min, and the
  -- service must end by closing time.
  v_open_min := split_part(v_shop.open_time, ':', 1)::int * 60 + split_part(v_shop.open_time, ':', 2)::int;
  v_close_min := split_part(v_shop.close_time, ':', 1)::int * 60 + split_part(v_shop.close_time, ':', 2)::int;
  if (split_part(p_time, ':', 1)::int * 60 + split_part(p_time, ':', 2)::int) < v_open_min
     or (split_part(p_time, ':', 1)::int * 60 + split_part(p_time, ':', 2)::int) % 30 <> 0
     or (split_part(p_time, ':', 1)::int * 60 + split_part(p_time, ':', 2)::int) + v_service.duration_min > v_close_min then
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
    'pixKey', v_shop.pix_key, 'pixKeyPhone', v_shop.pix_key_phone,
    'cardPaymentUrl', v_shop.card_payment_url,
    'shopPhone', v_shop.phone
  );
exception when unique_violation then
  return jsonb_build_object('ok', false, 'error', 'Esse horário já está ocupado. Escolha outro.');
end;
$$;
grant execute on function public.book_appointment(text, text, text, text, text, date, text, text)
  to anon, authenticated;

-- ------------------------------------------- public reviews RPCs (SECURITY DEFINER)
-- get_reviews: public page data — shop, services, averages and the review
-- list (names, service, stars, comment, date only; no phones anywhere).
create or replace function public.get_reviews(p_slug text)
returns jsonb
language plpgsql
security definer
set search_path = public
as $$
declare
  v_shop shops%rowtype;
  v_services jsonb;
  v_reviews jsonb;
  v_avg jsonb;
begin
  select * into v_shop from shops
  where booking_slug = p_slug and booking_enabled = true
    and status in ('trial','active');
  if not found then
    return jsonb_build_object('found', false);
  end if;

  select coalesce(jsonb_agg(jsonb_build_object(
      'name', name, 'priceCents', price_cents, 'durationMin', duration_min
    ) order by id), '[]'::jsonb) into v_services
  from services where shop_id = v_shop.id and active = true;

  select coalesce(jsonb_agg(jsonb_build_object(
      'serviceName', service_name, 'clientName', client_name,
      'rating', rating, 'comment', comment,
      'date', created_at::date::text
    ) order by created_at desc, id desc), '[]'::jsonb) into v_reviews
  from reviews where shop_id = v_shop.id;

  select coalesce(jsonb_agg(jsonb_build_object(
      'serviceName', service_name,
      'avg', avg_rating,
      'count', review_count
    ) order by service_name), '[]'::jsonb) into v_avg
  from (
    select service_name,
      round(avg(rating)::numeric, 1) as avg_rating,
      count(*) as review_count
    from reviews where shop_id = v_shop.id group by service_name
  ) a;

  return jsonb_build_object(
    'found', true,
    'shop', jsonb_build_object('name', v_shop.name, 'city', v_shop.city, 'slug', v_shop.booking_slug),
    'services', v_services,
    'reviews', v_reviews,
    'averages', v_avg
  );
end;
$$;
grant execute on function public.get_reviews(text) to anon, authenticated;

-- submit_review: validates and stores one client review.
create or replace function public.submit_review(
  p_slug text, p_service_name text, p_client_name text,
  p_rating integer, p_comment text default ''
)
returns jsonb
language plpgsql
security definer
set search_path = public
as $$
declare
  v_shop shops%rowtype;
begin
  if length(btrim(coalesce(p_client_name,''))) < 2 then
    return jsonb_build_object('ok', false, 'error', 'Informe o seu nome.');
  end if;
  if p_rating is null or p_rating < 1 or p_rating > 5 then
    return jsonb_build_object('ok', false, 'error', 'Escolha de 1 a 5 estrelas.');
  end if;
  if length(coalesce(p_comment,'')) > 500 then
    return jsonb_build_object('ok', false, 'error', 'O comentário pode ter no máximo 500 caracteres.');
  end if;

  select * into v_shop from shops
  where booking_slug = p_slug and booking_enabled = true
    and status in ('trial','active');
  if not found then
    return jsonb_build_object('ok', false, 'error', 'Loja não encontrada.');
  end if;

  if not exists (
    select 1 from services
    where shop_id = v_shop.id and name = p_service_name and active = true) then
    return jsonb_build_object('ok', false, 'error', 'Serviço não encontrado.');
  end if;

  insert into reviews (shop_id, service_name, client_name, rating, comment)
  values (v_shop.id, p_service_name, btrim(p_client_name), p_rating, btrim(coalesce(p_comment,'')));

  return jsonb_build_object('ok', true);
end;
$$;
grant execute on function public.submit_review(text, text, text, integer, text)
  to anon, authenticated;

-- ---------------------------------------------------------------- grants ---
-- RLS decide as linhas; os GRANTs decidem se o papel pode tocar na tabela.
-- Anon: NENHUMA leitura direta de shops/barbers/clients/appointments/
-- transactions/reviews (vazamento corrigido em 2026-12-10). Só services
-- (policy limita a lojas ativas) e as RPCs SECURITY DEFINER.
revoke all on public.shops, public.barbers, public.clients,
  public.appointments, public.transactions, public.reviews from anon;
grant select on public.services to anon;
grant select, insert, update, delete on public.shops, public.services,
  public.barbers, public.clients, public.appointments,
  public.transactions, public.reviews to authenticated;
revoke execute on function public.get_booking_page(text) from public;
revoke execute on function public.book_appointment(text,text,text,text,text,date,text,text) from public;
revoke execute on function public.get_reviews(text) from public;
revoke execute on function public.submit_review(text,text,text,integer,text) from public;
grant execute on function public.get_booking_page(text) to anon, authenticated;
grant execute on function public.book_appointment(text,text,text,text,text,date,text,text) to anon, authenticated;
grant execute on function public.get_reviews(text) to anon, authenticated;
grant execute on function public.submit_review(text,text,text,integer,text) to anon, authenticated;

create unique index if not exists uq_services_shop_name
  on public.services (shop_id, name);


-- ------------------------------------------------------------------- seed --
-- Loja do Ananias como estava antes do projeto sumir. SEM barbeiro
-- (decisão dele: loja sem barbeiro por enquanto; o link mostra
-- "Ainda não há serviços..." até cadastrar um no painel).
-- trial_ends_at: 7 dias a partir da recriação; rodar de novo NÃO renova.
insert into public.shops
  (name, city, booking_slug, booking_enabled, plan, status, trial_ends_at,
   monthly_price_cents, owner_name, phone, email,
   pix_key, pix_key_phone, card_payment_url, open_time, close_time)
values
  ('BarberPro', 'Emilianópolis sp', 'barberpro-1', true, 'starter', 'trial',
   now() + interval '7 days', 4900, 'Matias', '18 998148364',
   'ananias-matias@hotmail.com', '998148364', '18998148364', '',
   '09:00', '18:00')
on conflict (booking_slug) do update set
  name = excluded.name, city = excluded.city,
  booking_enabled = excluded.booking_enabled, plan = excluded.plan,
  status = excluded.status,
  monthly_price_cents = excluded.monthly_price_cents,
  owner_name = excluded.owner_name, phone = excluded.phone,
  email = excluded.email, pix_key = excluded.pix_key,
  pix_key_phone = excluded.pix_key_phone,
  open_time = excluded.open_time, close_time = excluded.close_time;
-- (trial_ends_at e card_payment_url fora do update de propósito)

insert into public.services (shop_id, name, category, price_cents, duration_min, active)
select s.id, v.name, v.category, v.price_cents, v.duration_min, true
from public.shops s
cross join (values
  ('Corte Social',   'Corte',       3500, 30),
  ('Corte Degradê',  'Corte',       4000, 30),
  ('Barba',          'Barba',       2500, 20),
  ('Corte + Barba',  'Corte',       5500, 50),
  ('Sobrancelha',    'Sobrancelha', 1500, 15),
  ('Pigmentação',    'Pigmentação', 2000, 20)
) as v(name, category, price_cents, duration_min)
where s.booking_slug = 'barberpro-1'
on conflict (shop_id, name) do update set
  category = excluded.category, price_cents = excluded.price_cents,
  duration_min = excluded.duration_min, active = true;

-- Conferência (esperado: 1 loja trial, 6 serviços, 0 barbeiros):
-- select name, city, plan, status, trial_ends_at, pix_key, pix_key_phone,
--        open_time, close_time from public.shops;
-- select name, price_cents, duration_min from public.services order by id;
-- select count(*) as barbeiros from public.barbers;
-- select public.get_booking_page('barberpro-1');

-- Ligar a loja ao login do dono (depois de criar o usuário em
-- Authentication > Users; troque o e-mail se for outro):
-- update public.shops set owner_id = u.id
-- from auth.users u
-- where u.email = 'ananias-matias@hotmail.com'
--   and public.shops.booking_slug = 'barberpro-1';
