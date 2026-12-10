-- Avaliacoes (2026-12-10): clients rate services 1-5 stars and comment.
-- Adds the reviews table (no phone stored), owner RLS policy, and the
-- get_reviews / submit_review RPCs used by the public page (?avaliacoes=<slug>).
-- Anon has no direct access to reviews; reads/writes go through the RPCs.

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

create index if not exists idx_reviews_shop on public.reviews (shop_id);

alter table public.reviews enable row level security;

create policy "owner manages own reviews"
  on public.reviews for all to authenticated
  using (exists (select 1 from public.shops s where s.id = reviews.shop_id and s.owner_id = auth.uid()))
  with check (exists (select 1 from public.shops s where s.id = reviews.shop_id and s.owner_id = auth.uid()));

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
    select service_name, round(avg(rating)::numeric, 1) as avg_rating, count(*) as review_count
    from reviews where shop_id = v_shop.id group by service_name
  ) s;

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
