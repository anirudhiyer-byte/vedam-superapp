-- Rollback of 0205: stop the job, delete only the Listing rows the job made (hand-made rows are not touched),
-- then drop the function and its table. Safe to run twice.
--
-- Note: an auto row that an admin edited afterwards is still an auto row and is deleted too. Rows the admin already
-- trashed / purged are simply no longer there. The audit trigger on growth_sc_rows records the deletes.

do $$
begin
  if exists (select 1 from pg_extension where extname = 'pg_cron')
     and exists (select 1 from cron.job where jobname = 'growth-sc-auto-sync') then
    perform cron.unschedule('growth-sc-auto-sync');
  end if;
end $$;

do $$
begin
  if to_regclass('public.growth_sc_auto_seen') is not null then
    delete from public.growth_sc_rows r using public.growth_sc_auto_seen s where r.id = s.row_id;
  end if;
end $$;

drop function if exists public.growth__auto_sc_sync();
drop table if exists public.growth_sc_auto_seen;
