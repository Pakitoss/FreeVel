-- FreeVel · sezione "Analitiche" del pannello admin (admin.html)
-- Supabase → SQL Editor → incolla tutto → Run. Si può rieseguire senza perdere dati.
-- Richiede supabase/admin_panel.sql (private.is_admin()).
-- Dà agli admin il riepilogo SETTIMANALE del test "Garanzia Ausilio" (tabella protection_interest),
-- contando i dispositivi unici. Nessuna riga singola e nessuna email escono da qui.

create or replace function private.admin_protection_weekly(weeks int default 12)
returns table (week date, shown bigint, yes bigint, no bigint, emails bigint)
language plpgsql stable security definer set search_path = ''
as $$
begin
  if not private.is_admin() then
    raise exception 'not allowed' using errcode = '42501';
  end if;
  return query
    select date_trunc('week', p.created_at at time zone 'Europe/Rome')::date as week,
           count(distinct p.device_id) filter (where p.action = 'shown'),
           count(distinct p.device_id) filter (where p.action = 'yes'),
           count(distinct p.device_id) filter (where p.action = 'no'),
           count(distinct p.device_id) filter (where p.action = 'email')
    from public.protection_interest p
    where p.created_at >= (date_trunc('week', now() at time zone 'Europe/Rome')
                           - make_interval(weeks => greatest(1, least(weeks, 104)) - 1)) at time zone 'Europe/Rome'
    group by 1 order by 1;
end $$;
revoke all on function private.admin_protection_weekly(int) from public, anon;
grant execute on function private.admin_protection_weekly(int) to authenticated;

-- Wrapper richiamabile dal pannello (/rest/v1/rpc/admin_protection_weekly). Security invoker: non dà permessi in più.
create or replace function public.admin_protection_weekly(weeks int default 12)
returns table (week date, shown bigint, yes bigint, no bigint, emails bigint)
language sql stable security invoker set search_path = ''
as $$ select * from private.admin_protection_weekly(weeks) $$;
revoke all on function public.admin_protection_weekly(int) from public, anon;
grant execute on function public.admin_protection_weekly(int) to authenticated;
