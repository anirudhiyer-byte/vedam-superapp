-- Rollback of 0242: stop the job and drop its functions. Safe to run twice.
--
-- Not undone on purpose: calling leads the job already created stay in calling_leads (source 'inbound'); callers may
-- have worked them. calling_queue / calling_lead_events / calling_sync_seen keep their rows until 0241 is rolled back.
-- Turn the flag off first if the job should stop right away:
--   update public.app_flags set value = 'off', updated_at = now(), updated_by = '<name>' where key = 'calling_autofill';

do $$
begin
  if exists (select 1 from pg_extension where extname = 'pg_cron')
     and exists (select 1 from cron.job where jobname = 'calling-tick') then
    perform cron.unschedule('calling-tick');
  end if;
end $$;

drop function if exists public.calling__tick();
drop function if exists public.calling__sync_candidates();
