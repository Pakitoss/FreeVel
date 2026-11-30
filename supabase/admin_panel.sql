-- FreeVel · accesso al pannello admin (admin.html)
-- Supabase → SQL Editor → incolla tutto → Run. Si può rieseguire senza perdere dati.
-- Solo gli account elencati in private.admins vedono e modificano TUTTE le richieste di transfer.
-- Il sito pubblico (chiave anon) continua a poter solo INVIARE richieste.

-- 1) Schema privato: non esposto dall'API, quindi nessuno può leggerlo o modificarlo dal sito
create schema if not exists private;
revoke all on schema private from public;
grant usage on schema private to authenticated;

create table if not exists private.admins (
  user_id  uuid primary key references auth.users(id) on delete cascade,
  added_at timestamptz not null default now()
);
alter table private.admins enable row level security;
revoke all on private.admins from public, anon, authenticated;

-- 2) "Sono admin?" — security definer così può leggere private.admins, ma vive fuori dall'API
create or replace function private.is_admin() returns boolean
language sql stable security definer set search_path = ''
as $$ select exists (select 1 from private.admins where user_id = (select auth.uid())) $$;
revoke all on function private.is_admin() from public, anon;
grant execute on function private.is_admin() to authenticated;

-- Wrapper richiamabile dal pannello (/rest/v1/rpc/am_i_admin). Security invoker: non dà nessun permesso in più.
create or replace function public.am_i_admin() returns boolean
language sql stable security invoker set search_path = ''
as $$ select private.is_admin() $$;
revoke all on function public.am_i_admin() from public, anon;
grant execute on function public.am_i_admin() to authenticated;

-- 3) Gli admin leggono tutte le richieste e ne aggiornano solo stato, opzione e prezzo
drop policy if exists "admins read all" on public.transfer_requests;
create policy "admins read all" on public.transfer_requests
  for select to authenticated using ((select private.is_admin()));

drop policy if exists "admins update" on public.transfer_requests;
create policy "admins update" on public.transfer_requests
  for update to authenticated using ((select private.is_admin())) with check ((select private.is_admin()));

revoke update on public.transfer_requests from anon, authenticated;
grant update (status, offer, price) on public.transfer_requests to authenticated;

-- 4) Note interne in una tabella a parte: la policy "read own" lascia al viaggiatore leggere la propria riga
--    di transfer_requests, quindi le note del team non devono stare lì.
create table if not exists public.transfer_notes (
  request_id bigint primary key references public.transfer_requests(id) on delete cascade,
  notes      text not null default '',
  updated_at timestamptz not null default now(),
  updated_by uuid references auth.users(id) on delete set null default auth.uid()
);
alter table public.transfer_notes enable row level security;
revoke all on public.transfer_notes from anon;

drop policy if exists "admins manage notes" on public.transfer_notes;
create policy "admins manage notes" on public.transfer_notes
  for all to authenticated using ((select private.is_admin())) with check ((select private.is_admin()));

-- 5) Per aggiungere un admin (Supabase → SQL Editor):
--    insert into private.admins (user_id) select id from auth.users where email = 'email@esempio.it';
--    Per toglierlo:  delete from private.admins where user_id = (select id from auth.users where email = 'email@esempio.it');
