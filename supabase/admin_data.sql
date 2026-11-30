-- FreeVel · pagina "Dati" del pannello admin (admin.html)
-- Supabase → SQL Editor → incolla tutto → Run. Si può rieseguire senza perdere dati.
-- Richiede che supabase/admin_panel.sql sia già stato eseguito (schema private, private.is_admin()).
-- Dà agli admin SOLO la lettura di feedback, profili salvati e account. Nessuno può modificarli dal pannello.

-- 1) Feedback: gli admin leggono tutto
drop policy if exists "admins read feedback" on public.feedback;
create policy "admins read feedback" on public.feedback
  for select to authenticated using ((select private.is_admin()));

-- 2) Profili salvati (carrozzina, contatti di emergenza): gli admin leggono tutto
drop policy if exists "admins read sheets" on public.user_sheets;
create policy "admins read sheets" on public.user_sheets
  for select to authenticated using ((select private.is_admin()));

-- 3) Account registrati: auth.users non è leggibile dal sito, quindi passa da una funzione
--    che controlla di essere chiamata da un admin e restituisce solo i campi utili.
create or replace function private.admin_users()
returns table (id uuid, email text, created_at timestamptz, last_sign_in_at timestamptz,
               email_confirmed_at timestamptz, privacy_consent_at text, health_data_consent text)
language plpgsql stable security definer set search_path = ''
as $$
begin
  if not private.is_admin() then
    raise exception 'not allowed' using errcode = '42501';
  end if;
  return query
    select u.id, u.email::text, u.created_at, u.last_sign_in_at, u.email_confirmed_at,
           u.raw_user_meta_data->>'privacy_consent_at', u.raw_user_meta_data->>'health_data_consent'
    from auth.users u order by u.created_at desc;
end $$;
revoke all on function private.admin_users() from public, anon;
grant execute on function private.admin_users() to authenticated;

-- Wrapper richiamabile dal pannello (/rest/v1/rpc/admin_users). Security invoker: non dà permessi in più.
create or replace function public.admin_users()
returns table (id uuid, email text, created_at timestamptz, last_sign_in_at timestamptz,
               email_confirmed_at timestamptz, privacy_consent_at text, health_data_consent text)
language sql stable security invoker set search_path = ''
as $$ select * from private.admin_users() $$;
revoke all on function public.admin_users() from public, anon;
grant execute on function public.admin_users() to authenticated;
