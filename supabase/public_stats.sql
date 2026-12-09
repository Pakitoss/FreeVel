-- FreeVel · dashboard pubblica in sola lettura (dashboard.html)
-- Supabase → SQL Editor → incolla tutto → Run. Si può rieseguire senza perdere dati.
-- Richiede le tabelle già create (transfer_requests, user_sheets, feedback, protection_interest, page_visits).
--
-- Chiunque abbia il link della dashboard può chiamare /rest/v1/rpc/public_stats con la chiave pubblica del sito.
-- La funzione restituisce SOLO NUMERI AGGREGATI (conteggi per settimana/giorno, totali, medie):
-- nessun nome, email, telefono, contatto, indirizzo, tratta, nota, profilo carrozzina o id.
-- Non modifica nulla e non apre la lettura delle tabelle: le regole di sicurezza (RLS) restano quelle di prima.

create or replace function public.public_stats(weeks int default 12)
returns jsonb
language plpgsql stable security definer set search_path = ''
as $$
declare
  w     int := greatest(1, least(coalesce(weeks, 12), 52));
  wk0   timestamptz := (date_trunc('week', now() at time zone 'Europe/Rome') - make_interval(weeks => w - 1)) at time zone 'Europe/Rome';
  d     int := w * 7;
  since timestamptz := (date_trunc('day', now() at time zone 'Europe/Rome') - make_interval(days => d - 1)) at time zone 'Europe/Rome';
  today timestamptz := date_trunc('day', now() at time zone 'Europe/Rome') at time zone 'Europe/Rome';
  res   jsonb := '{}'::jsonb;
  part  jsonb;
begin
  -- Settimane (lunedì, ora italiana) usate da tutti i grafici
  res := res || jsonb_build_object('weeks', w, 'generated_at', now());

  -- Account (solo conteggi, auth.users non esce mai)
  select jsonb_build_object(
    'users_total',     count(*),
    'users_before',    count(*) filter (where u.created_at < wk0),
    'users_active_7d', count(*) filter (where u.last_sign_in_at > now() - interval '7 days'),
    'users_weekly',    coalesce((select jsonb_object_agg(k, n) from (
                         select date_trunc('week', x.created_at at time zone 'Europe/Rome')::date::text k, count(*) n
                         from auth.users x where x.created_at >= wk0 group by 1) s), '{}'))
  into part from auth.users u;
  res := res || part;

  -- Profili carrozzina: solo quanti e quando aggiornati (mai il contenuto)
  select jsonb_build_object(
    'sheets_total',  count(*),
    'sheets_weekly', coalesce((select jsonb_object_agg(k, n) from (
                       select date_trunc('week', x.updated_at at time zone 'Europe/Rome')::date::text k, count(*) n
                       from public.user_sheets x where x.updated_at >= wk0 group by 1) s), '{}'))
  into part from public.user_sheets;
  res := res || part;

  -- Richieste transfer: totali, per stato e per settimana (nessun dettaglio della richiesta)
  select jsonb_build_object(
    'requests_total',  count(*),
    'requests_booked', count(*) filter (where status = 'booked'),
    'requests_status', coalesce((select jsonb_object_agg(status, n) from (
                         select x.status, count(*) n from public.transfer_requests x group by 1) s), '{}'),
    'requests_weekly', coalesce((select jsonb_object_agg(k, n) from (
                         select date_trunc('week', x.created_at at time zone 'Europe/Rome')::date::text k, count(*) n
                         from public.transfer_requests x where x.created_at >= wk0 group by 1) s), '{}'))
  into part from public.transfer_requests;
  res := res || part;

  -- Feedback: quanti, voto medio, distribuzione dei voti (niente commenti né contatti)
  select jsonb_build_object(
    'feedback_total',   count(*),
    'feedback_avg',     round(avg(rating)::numeric, 2),
    'feedback_ratings', coalesce((select jsonb_object_agg(rating, n) from (
                          select x.rating, count(*) n from public.feedback x where x.rating is not null group by 1) s), '{}'),
    'feedback_weekly',  coalesce((select jsonb_object_agg(k, n) from (
                          select date_trunc('week', x.created_at at time zone 'Europe/Rome')::date::text k, count(*) n
                          from public.feedback x where x.created_at >= wk0 group by 1) s), '{}'))
  into part from public.feedback;
  res := res || part;

  -- Test Garanzia Ausilio: dispositivi unici per settimana (niente email né id)
  if to_regclass('public.protection_interest') is not null then
    select jsonb_build_object('protection_weekly', coalesce(jsonb_object_agg(k, jsonb_build_object('shown', shown, 'yes', yes)), '{}'))
    into part from (
      select date_trunc('week', p.created_at at time zone 'Europe/Rome')::date::text k,
             count(distinct p.device_id) filter (where p.action = 'shown') shown,
             count(distinct p.device_id) filter (where p.action = 'yes') yes
      from public.protection_interest p where p.created_at >= wk0 group by 1) s;
    res := res || part;
  end if;

  -- Contatore visite anonimo (stessa logica del pannello admin, ma senza cancellare nulla)
  if to_regclass('public.page_visits') is not null then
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
                           else 'altro sito' end) as source
      from public.page_visits p
      where p.created_at >= since
    )
    select jsonb_build_object('visits', jsonb_build_object(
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
      'campaigns', coalesce((select jsonb_agg(jsonb_build_object('source', utm_source, 'medium', utm_medium, 'campaign', utm_campaign, 'visits', n) order by n desc)
          from (select utm_source, utm_medium, utm_campaign, count(*) n from v
                where landing and utm_campaign is not null group by 1, 2, 3 order by n desc limit 20) s), '[]'),
      'devices', coalesce((select jsonb_agg(jsonb_build_object('device', device, 'visits', n) order by n desc)
          from (select coalesce(device, 'sconosciuto') device, count(*) n from v where landing group by 1) s), '[]')))
    into part;
    res := res || part;
  end if;

  return res;
end $$;

revoke all on function public.public_stats(int) from public;
grant execute on function public.public_stats(int) to anon, authenticated;

-- Controllo veloce:  select public.public_stats(12);
-- Per spegnere la dashboard pubblica in qualsiasi momento:
--   revoke execute on function public.public_stats(int) from anon, authenticated;
