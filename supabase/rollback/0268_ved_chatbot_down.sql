-- Rollback of 0268_ved_chatbot.sql (Ved chatbot, database part). STAGING FIRST.
-- Deploy order when rolling back: first remove the Ved script line from vedam.org and the web app routes that call
-- ved_* (or set app_flags.ved_chat = 'off'), then run this.
--
-- Data note: this DROPS the four ved_* tables with every chat window, message, unanswered question and usage row.
-- Export the unanswered list first (admin page → Export CSV) if any of it is still needed.
-- pp_rate_limits keys 'ved:*' stay; pp_cleanup_logs removes them within 2 days.
-- After running it, delete 0268's row from supabase_migrations.schema_migrations.

do $do$
begin
  if exists (select 1 from pg_extension where extname = 'pg_cron') and exists (select 1 from cron.job where jobname = 'ved-cleanup') then
    perform cron.unschedule('ved-cleanup');
  end if;
end $do$;

drop function if exists public.ved__cleanup();
drop function if exists public.ved_admin_unanswered_set(jsonb);
drop function if exists public.ved_admin_unanswered_list(jsonb);
drop function if exists public.ved_chat_finish(jsonb);
drop function if exists public.ved_chat_begin(jsonb);

drop table if exists public.ved_unanswered;
drop table if exists public.ved_ai_usage;
alter table if exists public.ved_sessions drop constraint if exists ved_sessions_pending_fk;
drop table if exists public.ved_messages;
drop table if exists public.ved_sessions;

delete from public.app_flags where key in ('ved_chat', 'ved_daily_ai_calls');
