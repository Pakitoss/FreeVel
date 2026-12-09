-- FreeVel · contatore dei riquadri partner (Stride, team 15), anonimo e SENZA cookie
-- Supabase → SQL Editor → incolla tutto → Run. Si può rieseguire senza perdere dati.
-- Richiede supabase/admin_panel.sql (private.is_admin()).
--
-- Accordo con Stride: FreeVel riceve il 20% di quanto un viaggiatore mandato da noi paga a Stride nei primi 12 mesi.
-- I link verso Stride hanno ref=freevel e utm_source=freevel, utm_medium=referral, utm_campaign=<posizione>.
-- Questa tabella conta solo il nostro lato: quante volte il riquadro è stato visto (shown) e cliccato (click), per posizione.
-- Le registrazioni e i pagamenti li conta Stride e ce li manda ogni mese: confrontali con i clic qui.
--
-- Ogni riga è un evento. Nessun identificativo: niente cookie, niente localStorage, niente IP, niente account.
-- Si salvano solo: partner, posizione (scheda | home | transfer | reclamo), azione, ora, tipo di schermo e lingua.

create table if not exists public.partner_clicks (
  id          bigint generated always as identity primary key,
  created_at  timestamptz not null default now(),
  partner     text not null check (partner ~ '^[a-z0-9_-]{1,30}$'),
  placement   text not null check (placement in ('scheda','home','transfer','reclamo')),
  action      text not null check (action in ('shown','click')),
  device      text check (device is null or device in ('mobile','tablet','desktop')),
  lang        text check (lang is null or lang in ('it','en'))
);
create index if not exists partner_clicks_created_at_idx on public.partner_clicks (created_at);

-- Posizioni ammesse (aggiornato a dicembre 2026 con "reclamo", la pagina del reclamo danni).
-- Si riscrive il vincolo così vale anche per chi aveva già creato la tabella.
alter table public.partner_clicks drop constraint if exists partner_clicks_placement_check;
alter table public.partner_clicks add constraint partner_clicks_placement_check
  check (placement in ('scheda','home','transfer','reclamo'));

alter table public.partner_clicks enable row level security;

-- Il sito può solo INSERIRE righe; nessuno può leggerle o modificarle dal sito.
drop policy if exists "anyone can count a partner click" on public.partner_clicks;
create policy "anyone can count a partner click" on public.partner_clicks
  for insert to anon, authenticated
  with check (created_at > now() - interval '1 minute' and created_at < now() + interval '1 minute');
revoke all on public.partner_clicks from anon, authenticated;
grant insert (partner, placement, action, device, lang) on public.partner_clicks to anon, authenticated;

-- Riepilogo per il pannello admin (solo admin). Restituisce un JSON con:
-- by_placement (visti e clic per partner e posizione, nel periodo), totals (sempre), weekly (clic per settimana, ora italiana).
create or replace function private.admin_partner_clicks(weeks int default 12)
returns jsonb
language plpgsql security definer set search_path = ''
as $$
declare
  w   int := greatest(1, least(coalesce(weeks, 12), 104));
  wk0 timestamptz := (date_trunc('week', now() at time zone 'Europe/Rome') - make_interval(weeks => w - 1)) at time zone 'Europe/Rome';
begin
  if not private.is_admin() then
    raise exception 'not allowed' using errcode = '42501';
  end if;
  delete from public.partner_clicks where created_at < now() - interval '25 months';
  return jsonb_build_object(
    'totals', (select jsonb_build_object(
        'shown',  count(*) filter (where action = 'shown'),
        'clicks', count(*) filter (where action = 'click'),
        'last_click', max(created_at) filter (where action = 'click'))
      from public.partner_clicks),
    'by_placement', coalesce((select jsonb_agg(jsonb_build_object('partner', partner, 'placement', placement, 'shown', shown, 'clicks', clicks) order by clicks desc, shown desc)
      from (select partner, placement,
                   count(*) filter (where action = 'shown') shown,
                   count(*) filter (where action = 'click') clicks
            from public.partner_clicks where created_at >= wk0 group by 1, 2) s), '[]'),
    'weekly', coalesce((select jsonb_object_agg(k, jsonb_build_object('shown', shown, 'clicks', clicks))
      from (select date_trunc('week', created_at at time zone 'Europe/Rome')::date::text k,
                   count(*) filter (where action = 'shown') shown,
                   count(*) filter (where action = 'click') clicks
            from public.partner_clicks where created_at >= wk0 group by 1) s), '{}'));
end $$;
revoke all on function private.admin_partner_clicks(int) from public, anon;
grant execute on function private.admin_partner_clicks(int) to authenticated;

-- Wrapper richiamabile dal pannello (/rest/v1/rpc/admin_partner_clicks). Security invoker: non dà permessi in più.
create or replace function public.admin_partner_clicks(weeks int default 12)
returns jsonb
language sql security invoker set search_path = ''
as $$ select private.admin_partner_clicks(weeks) $$;
revoke all on function public.admin_partner_clicks(int) from public, anon;
grant execute on function public.admin_partner_clicks(int) to authenticated;

-- Controllo veloce da SQL Editor (per il resoconto mensile con Stride):
-- select date_trunc('month', created_at at time zone 'Europe/Rome')::date mese, placement,
--        count(*) filter (where action = 'shown') visti, count(*) filter (where action = 'click') clic
-- from public.partner_clicks group by 1, 2 order by 1 desc, 2;
