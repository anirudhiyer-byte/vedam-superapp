-- Rollback 0264 · remove the Vedantu viewer. Nothing else changes (0264 changed no existing function or table).
-- NOTE: Postgres cannot drop an enum value, so app_role 'vedantu_viewer' is left in place
-- (harmless: nothing reads it once the rows and the functions below are gone).
-- The 'vedantu_viewer' rows are deleted, so the Vedantu person loses access. The view log is dropped.
-- After running it, delete 0264's row from supabase_migrations.schema_migrations.

do $do$
begin
  if exists (select 1 from pg_extension where extname = 'pg_cron') and exists (select 1 from cron.job where jobname = 'growth-vd-view-log-cleanup') then
    perform cron.unschedule('growth-vd-view-log-cleanup');
  end if;
end $do$;

drop function if exists public.growth_vd_viewer_list(jsonb);
drop function if exists public.growth__vd_view_log_cleanup();
drop table if exists public.growth_vd_view_log;
delete from public.user_roles where role::text = 'vedantu_viewer';
drop function if exists public.is_vedantu_viewer();
