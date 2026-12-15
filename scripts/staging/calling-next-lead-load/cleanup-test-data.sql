-- STAGING ONLY · remove the Next Lead concurrency test data and switch both flags back OFF.
-- Safe to run more than once. Touches only phones 7000013001 … 7000013300 and cnl-load-* users.

do $$
begin
  if coalesce((select value from public.app_flags where key = 'environment'), '') <> 'staging' then
    raise exception 'Refusing to run: this is not the staging database (app_flags.environment <> staging).';
  end if;
  update public.app_flags set value = 'off', updated_at = now(), updated_by = 'calling-next-lead-load'
   where key in ('calling_autofill', 'calling_next_lead');
  -- queue rows, lead events and caller state go with them (on delete cascade)
  delete from public.calling_call_events where lead_id in
    (select id from public.calling_leads where phone10 between '7000013001' and '7000013300');
  delete from public.calling_leads where phone10 between '7000013001' and '7000013300';
  delete from public.user_roles where user_id in (select id from auth.users where email like 'cnl-load-%@example.invalid');
  delete from public.profiles where id in (select id from auth.users where email like 'cnl-load-%@example.invalid');
  delete from auth.users where email like 'cnl-load-%@example.invalid';
end $$;

select (select string_agg(key || '=' || value, ', ' order by key) from public.app_flags
         where key in ('calling_autofill', 'calling_next_lead')) as flags,
       (select count(*) from public.calling_leads where phone10 between '7000013001' and '7000013300') as test_leads_left,
       (select count(*) from auth.users where email like 'cnl-load-%@example.invalid') as test_users_left;
