-- BarberPro — seed data (run AFTER schema.sql, in Supabase SQL Editor)
-- Preserves the shop and test data from the Muse version.
-- Idempotent: safe to run twice (ON CONFLICT DO NOTHING / DO UPDATE).
-- The shop owner_id stays NULL until the owner creates a Supabase Auth
-- account and links it — see README §3. Do NOT invent an auth user id here.

insert into public.shops
  (name, city, booking_slug, booking_enabled, plan, status,
   monthly_price_cents, owner_name, phone, email)
values
  ('BarberPro', 'Floresta do Sul', 'barberpro-1', true, 'starter', 'trial',
   4900, 'Matias', '18 998148364', 'ananias-matias@hotmail.com')
on conflict (booking_slug) do update set
  name = excluded.name, city = excluded.city,
  booking_enabled = excluded.booking_enabled, plan = excluded.plan,
  status = excluded.status, monthly_price_cents = excluded.monthly_price_cents,
  owner_name = excluded.owner_name, phone = excluded.phone, email = excluded.email;

insert into public.services (shop_id, name, category, price_cents, duration_min, active)
select id, 'Corte Social', 'Corte', 3500, 30, true
from public.shops where booking_slug = 'barberpro-1'
on conflict do nothing;

-- Avoid a duplicate service if seed is re-run with a different id: the
-- (shop_id, name) pair has no unique index, so guard by name explicitly.
delete from public.services
where id in (
  select id from (
    select id, row_number() over (partition by shop_id, name order by id) rn
    from public.services
  ) d where rn > 1
);

insert into public.barbers (shop_id, name, specialty, phone, commission_pct, active)
select id, 'Barbeiro Teste', 'Corte', '', 40, true
from public.shops where booking_slug = 'barberpro-1'
on conflict do nothing;

delete from public.barbers
where id in (
  select id from (
    select id, row_number() over (partition by shop_id, name order by id) rn
    from public.barbers
  ) d where rn > 1
);

-- Test client + test booking: 2026-12-10 (Thursday) 10:00, source 'online'.
insert into public.clients (shop_id, name, phone, email, notes)
select id, 'Cliente Teste', '18999999999', '',
       'Cadastrado pelo link de agendamento online'
from public.shops where booking_slug = 'barberpro-1'
on conflict (shop_id, phone) do update set name = excluded.name;

insert into public.appointments
  (shop_id, client_id, client_name, service_name, barber_name,
   date, time, price_cents, source, status)
select s.id, c.id, 'Cliente Teste', 'Corte Social', 'Barbeiro Teste',
       date '2026-12-10', '10:00', 3500, 'online', 'agendado'
from public.shops s
join public.clients c on c.shop_id = s.id and c.phone = '18999999999'
where s.booking_slug = 'barberpro-1'
on conflict (shop_id, barber_name, date, time) do nothing;

-- Verification queries (run these after seed; expect 1 shop, 1 service,
-- 1 barber, 1 client (Cliente Teste) and 1 appointment):
-- select * from public.shops;
-- select * from public.services;
-- select * from public.barbers;
-- select * from public.clients;
-- select * from public.appointments;
-- select * from public.get_booking_page('barberpro-1');
