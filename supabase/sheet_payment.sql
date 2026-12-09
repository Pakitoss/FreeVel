-- FreeVel · test "Paga la scheda" (fake door sul prezzo una tantum della scheda)
-- Supabase → SQL Editor → incolla tutto → Run. Si può rieseguire senza perdere dati.
--
-- Quando qualcuno crea la scheda vede il prezzo (es. 2,99 €) con il pulsante "Paga".
-- Il pagamento NON è attivo: il clic viene solo contato, non si addebita nulla e la scheda arriva comunque.
-- Ogni riga è un'azione di un dispositivo anonimo: shown (ha visto il prezzo) | click (ha premuto Paga) | skip (ha premuto "Non ora").
-- Nessun nome, nessuna email, nessun dato sulla carrozzina. device_id è un id casuale salvato sul dispositivo,
-- non collegato all'account, così chi apre la pagina più volte conta una volta sola.

create table if not exists public.sheet_payment_test (
  id          bigint generated always as identity primary key,
  created_at  timestamptz not null default now(),
  device_id   text not null check (char_length(device_id) between 4 and 40),
  action      text not null check (action in ('shown','click','skip')),
  price       numeric(6,2) not null check (price > 0 and price < 1000),
  lang        text check (lang is null or lang in ('it','en'))
);

alter table public.sheet_payment_test enable row level security;

-- Il sito può solo INSERIRE righe; nessuno può leggerle dal sito.
drop policy if exists "anyone can log sheet payment test" on public.sheet_payment_test;
create policy "anyone can log sheet payment test" on public.sheet_payment_test
  for insert to anon, authenticated
  with check (true);

-- Contatore AGGREGATO per il pannello admin e per la dashboard pubblica (dashboard.html).
-- Restituisce solo numeri: dispositivi unici che hanno visto il prezzo, cliccato "Paga" o "Non ora",
-- per prezzo e per settimana (ora italiana). Nessun id, nessuna riga singola.
create or replace function public.sheet_payment_stats(weeks int default 12)
returns jsonb
language plpgsql stable security definer set search_path = ''
as $$
declare
  w   int := greatest(1, least(coalesce(weeks, 12), 104));
  wk0 timestamptz := (date_trunc('week', now() at time zone 'Europe/Rome') - make_interval(weeks => w - 1)) at time zone 'Europe/Rome';
begin
  return jsonb_build_object(
    'totals', (select jsonb_build_object(
        'shown',  count(distinct device_id) filter (where action = 'shown'),
        'clicks', count(distinct device_id) filter (where action = 'click'),
        'skips',  count(distinct device_id) filter (where action = 'skip'))
      from public.sheet_payment_test),
    'by_price', coalesce((select jsonb_agg(jsonb_build_object('price', price, 'shown', shown, 'clicks', clicks, 'skips', skips) order by price)
      from (select price,
                   count(distinct device_id) filter (where action = 'shown') shown,
                   count(distinct device_id) filter (where action = 'click') clicks,
                   count(distinct device_id) filter (where action = 'skip')  skips
            from public.sheet_payment_test group by price) s), '[]'),
    'weekly', coalesce((select jsonb_object_agg(k, jsonb_build_object('shown', shown, 'clicks', clicks))
      from (select date_trunc('week', created_at at time zone 'Europe/Rome')::date::text k,
                   count(distinct device_id) filter (where action = 'shown') shown,
                   count(distinct device_id) filter (where action = 'click') clicks
            from public.sheet_payment_test where created_at >= wk0 group by 1) s), '{}'));
end $$;

revoke all on function public.sheet_payment_stats(int) from public;
grant execute on function public.sheet_payment_stats(int) to anon, authenticated;

-- Controllo veloce:  select public.sheet_payment_stats(12);
-- Per togliere il contatore dalla dashboard pubblica (resta nel pannello admin solo se lo riattivi):
--   revoke execute on function public.sheet_payment_stats(int) from anon;
