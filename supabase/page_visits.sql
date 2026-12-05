-- FreeVel · contatore di visite anonimo, SENZA cookie
-- Supabase → SQL Editor → incolla tutto → Run. Si può rieseguire senza perdere dati.
-- Richiede supabase/admin_panel.sql (private.is_admin()).
--
-- Ogni riga è una pagina vista. Non c'è nessun identificativo: niente cookie, niente localStorage,
-- niente IP, niente id del dispositivo o dell'account. Si salvano solo: pagina, ora, dominio di provenienza
-- (es. facebook.com), parametri utm del link e tipo di schermo (telefono/tablet/computer).
-- Per questo conta tutti, anche chi rifiuta i cookie (Linee guida cookie del Garante, 10 giugno 2021).
-- "landing" = prima pagina aperta caricando il sito: ogni landing è una visita.

create table if not exists public.page_visits (
  id            bigint generated always as identity primary key,
  created_at    timestamptz not null default now(),
  page          text not null check (page ~ '^[a-z0-9_-]{1,40}$'),
  landing       boolean not null default false,
  referrer      text check (referrer is null or char_length(referrer) <= 100),
  utm_source    text check (utm_source is null or char_length(utm_source) <= 60),
  utm_medium    text check (utm_medium is null or char_length(utm_medium) <= 60),
  utm_campaign  text check (utm_campaign is null or char_length(utm_campaign) <= 80),
  device        text check (device is null or device in ('mobile','tablet','desktop')),
  lang          text check (lang is null or lang in ('it','en'))
);
create index if not exists page_visits_created_at_idx on public.page_visits (created_at);

alter table public.page_visits enable row level security;

-- Il sito può solo INSERIRE righe; nessuno può leggerle o modificarle dal sito.
drop policy if exists "anyone can count a visit" on public.page_visits;
create policy "anyone can count a visit" on public.page_visits
  for insert to anon, authenticated
  with check (created_at > now() - interval '1 minute' and created_at < now() + interval '1 minute');
revoke all on public.page_visits from anon, authenticated;
grant insert (page, landing, referrer, utm_source, utm_medium, utm_campaign, device, lang)
  on public.page_visits to anon, authenticated;

-- I dati grezzi si tengono 13 mesi: le righe più vecchie si cancellano ogni volta che il pannello legge i numeri.

-- Riepilogo per il pannello admin (solo admin). Restituisce un JSON con:
-- totals (oggi, 7 giorni, periodo, ultimi 30 minuti), daily, pages, sources, campaigns, devices.
create or replace function private.admin_visits(days int default 30)
returns jsonb
language plpgsql security definer set search_path = ''
as $$
declare
  d int := greatest(1, least(days, 400));
  since timestamptz := (date_trunc('day', now() at time zone 'Europe/Rome') - make_interval(days => d - 1)) at time zone 'Europe/Rome';
  today timestamptz := date_trunc('day', now() at time zone 'Europe/Rome') at time zone 'Europe/Rome';
  res jsonb;
begin
  if not private.is_admin() then
    raise exception 'not allowed' using errcode = '42501';
  end if;
  delete from public.page_visits where created_at < now() - interval '13 months';

  with v as (
    select p.*, (p.created_at at time zone 'Europe/Rome')::date as day,
           coalesce(nullif(lower(p.utm_source), ''),
                    case when p.referrer is null or p.referrer = '' then 'diretto'
                         when p.referrer ~ '(^|\.)(facebook\.com|fb\.com|fb\.me)$' then 'facebook'
                         when p.referrer ~ '(^|\.)instagram\.com$' then 'instagram'
                         when p.referrer ~ '(^|\.)(t\.co|twitter\.com|x\.com)$' then 'x'
                         when p.referrer ~ '(^|\.)linkedin\.com$|^lnkd\.in$' then 'linkedin'
                         when p.referrer ~ '(^|\.)(whatsapp\.com|wa\.me)$' then 'whatsapp'
                         when p.referrer ~ '(^|\.)google\.' then 'google'
                         when p.referrer ~ '(^|\.)bing\.com$' then 'bing'
                         else p.referrer end) as source
    from public.page_visits p
    where p.created_at >= since
  )
  select jsonb_build_object(
    'days', d,
    'totals', (select jsonb_build_object(
        'visits',       count(*) filter (where landing),
        'views',        count(*),
        'today_visits', count(*) filter (where landing and created_at >= today),
        'today_views',  count(*) filter (where created_at >= today),
        'week_visits',  count(*) filter (where landing and created_at >= today - interval '6 days'),
        'live_views',   (select count(*) from public.page_visits x where x.created_at > now() - interval '30 minutes'))
      from v),
    'daily', coalesce((select jsonb_agg(jsonb_build_object('day', g.day, 'visits', coalesce(c.visits, 0), 'views', coalesce(c.views, 0)) order by g.day)
        from (select generate_series(since at time zone 'Europe/Rome', today at time zone 'Europe/Rome', interval '1 day')::date as day) g
        left join (select day, count(*) filter (where landing) as visits, count(*) as views from v group by day) c using (day)), '[]'),
    'pages', coalesce((select jsonb_agg(jsonb_build_object('page', page, 'views', n) order by n desc)
        from (select page, count(*) n from v group by page order by n desc limit 15) s), '[]'),
    'sources', coalesce((select jsonb_agg(jsonb_build_object('source', source, 'visits', n) order by n desc)
        from (select source, count(*) n from v where landing group by source order by n desc limit 15) s), '[]'),
    'campaigns', coalesce((select jsonb_agg(jsonb_build_object('source', utm_source, 'medium', utm_medium, 'campaign', utm_campaign, 'visits', n, 'last', last) order by n desc)
        from (select utm_source, utm_medium, utm_campaign, count(*) n, max(created_at) last from v
              where landing and utm_campaign is not null group by 1, 2, 3 order by n desc limit 20) s), '[]'),
    'devices', coalesce((select jsonb_agg(jsonb_build_object('device', device, 'visits', n) order by n desc)
        from (select coalesce(device, 'sconosciuto') device, count(*) n from v where landing group by 1) s), '[]')
  ) into res;
  return res;
end $$;
revoke all on function private.admin_visits(int) from public, anon;
grant execute on function private.admin_visits(int) to authenticated;

-- Wrapper richiamabile dal pannello (/rest/v1/rpc/admin_visits). Security invoker: non dà permessi in più.
create or replace function public.admin_visits(days int default 30)
returns jsonb
language sql security invoker set search_path = ''
as $$ select private.admin_visits(days) $$;
revoke all on function public.admin_visits(int) from public, anon;
grant execute on function public.admin_visits(int) to authenticated;

-- Controllo veloce da SQL Editor:
-- select (created_at at time zone 'Europe/Rome')::date giorno, count(*) filter (where landing) visite, count(*) pagine
-- from public.page_visits group by 1 order by 1 desc;
