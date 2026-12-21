-- 0264 · Vedantu viewer: a read-only Vedantu dashboard for one person from Vedantu (staging first; production only
-- with the owner's OK). Nobody gets the role from this migration.
--
-- Why (owner + Ma'am, 21 Dec 2026): Vedantu wants to see its own dashboard on one.vedam.org: the Vedantu Listing and
--   Vedantu Performance, with the money columns, view only, and nothing else of Vedam One. Ma'am gives one Vedantu
--   person's email; that person logs in with email OTP and an admin gives the account this role.
--
-- What:
--   * app_role gets a 'vedantu_viewer' value (same pattern as 'caller' 0070 and 'growth' 0237).
--   * is_vedantu_viewer(): the signed-in user has a 'vedantu_viewer' row in user_roles (auth.uid() only, never email).
--   * growth_vd_viewer_list(p): the ONE function a Vedantu viewer can call. Read only. It returns an allow-list of
--     fields of the live (not trashed) Vedantu rows, with the same live attribution as the admin Listing
--     (growth__vd_attr, 0136), and the columns the admins show, minus Notes and custom (added) columns:
--       rows    id, channel, live_link, utm_link, live_date, campaign, expected_views, actual_views, video_spend, cpa,
--               leads, payments, enrollments, leads_all, payments_all, enrollments_all
--       columns key, label, type of the standard, not hidden columns, except notes
--     Never: notes, custom column values (extra), who made a row, trash rows or counts, any student's name / email /
--     phone (the drill growth_vd_perf_drill stays admin / growth only).
--     Admins may call it too (to see what Vedantu sees).
--   * Each call is logged in growth_vd_view_log (who, when; 90 days) and limited to 60 calls a minute per person
--     (pp_rate_hit, 0031: its rows are cleaned by pp_cleanup_logs).
-- Not changed: growth__admin() and every growth_* / admin / VSAT function. A Vedantu viewer is neither admin nor growth,
--   so every other function still answers FORBIDDEN. growth_vd_list, the writes and the drill are untouched.
--
-- Cost: one growth__vd_attr(false) pass (the admin Listing's own query: the UTM key is indexed), a role lookup on the
--   unique (user_id, role) index, one rate-limit upsert and one log insert. Tens to hundreds of rows.
--
-- Security: SECURITY DEFINER, search_path '', unknown request keys refused, revoked from public / anon, granted to
--   authenticated; the check runs in the database, the page only hides. New table: RLS on, no policies, no grants.
--
-- Rollback: supabase/rollback/0264_growth_vedantu_viewer_down.sql (the enum value stays: Postgres cannot drop one)
-- Tests:    supabase/tests/growth_vedantu_viewer.test.sql

alter type public.app_role add value if not exists 'vedantu_viewer';

-- role::text, not the enum literal: the new value cannot be used in the same transaction that adds it
create or replace function public.is_vedantu_viewer()
returns boolean language sql stable security definer set search_path to '' as $fn$
  select exists (select 1 from public.user_roles where user_id = auth.uid() and role::text = 'vedantu_viewer');
$fn$;
revoke all on function public.is_vedantu_viewer() from public, anon;
grant execute on function public.is_vedantu_viewer() to authenticated;

-- who opened the Vedantu dashboard, and when (no request body, no IP: nothing personal beyond the account id)
create table if not exists public.growth_vd_view_log (
  id         bigint generated always as identity primary key,
  user_id    uuid not null,
  created_at timestamptz not null default now()
);
create index if not exists growth_vd_view_log_user on public.growth_vd_view_log (user_id, created_at);
create index if not exists growth_vd_view_log_time on public.growth_vd_view_log (created_at);
alter table public.growth_vd_view_log enable row level security;
revoke all on table public.growth_vd_view_log from public, anon, authenticated;

-- daily: log rows older than 90 days are deleted
create or replace function public.growth__vd_view_log_cleanup()
returns int language plpgsql security definer set search_path to '' as $fn$
declare n int;
begin
  delete from public.growth_vd_view_log where created_at < now() - interval '90 days';
  get diagnostics n = row_count;
  return n;
end $fn$;
revoke all on function public.growth__vd_view_log_cleanup() from public, anon, authenticated;

-- {} → { rows, columns }   the Vedantu dashboard, read only (Vedantu viewer or admin)
create or replace function public.growth_vd_viewer_list(p jsonb default '{}'::jsonb)
returns jsonb language plpgsql security definer set search_path to '' as $fn$
declare v_uid uuid := auth.uid(); v_rows jsonb; v_cols jsonb;
begin
  if v_uid is null then raise exception 'NOT_SIGNED_IN' using errcode = '42501'; end if;
  if not (public.is_vedantu_viewer() or public.is_admin()) then raise exception 'FORBIDDEN' using errcode = '42501'; end if;
  perform public.growth__keys(coalesce(p, '{}'::jsonb), array[]::text[]);
  if not public.pp_rate_hit('vdview:' || v_uid::text, 60, 60) then raise exception 'RATE_LIMITED' using errcode = '54000'; end if;
  insert into public.growth_vd_view_log (user_id) values (v_uid);

  select coalesce(jsonb_agg(jsonb_build_object(
      'id', r.id, 'channel', r.channel, 'live_link', r.live_link, 'utm_link', r.utm_link, 'live_date', r.live_date,
      'campaign', t.campaign, 'expected_views', r.expected_views, 'actual_views', r.actual_views,
      'video_spend', r.video_spend, 'cpa', r.cpa,
      'leads', t.leads, 'payments', t.payments, 'enrollments', t.enrollments,
      'leads_all', t.leads_all, 'payments_all', t.payments_all, 'enrollments_all', t.enrollments_all)
      order by r.live_date desc, r.created_at, r.id), '[]'::jsonb)
    into v_rows
    from public.growth_vd_rows r
    join public.growth__vd_attr(false) t on t.id = r.id
   where r.deleted_at is null;

  select coalesce(jsonb_agg(jsonb_build_object('key', c.col_key, 'label', c.label, 'type', c.col_type)
      order by c.display_order, c.created_at), '[]'::jsonb)
    into v_cols
    from public.growth_vd_columns c
   where c.deleted_at is null and c.is_standard and not c.is_hidden and c.col_key <> 'notes';

  return jsonb_build_object('rows', v_rows, 'columns', v_cols);
end $fn$;
revoke all on function public.growth_vd_viewer_list(jsonb) from public, anon;
grant execute on function public.growth_vd_viewer_list(jsonb) to authenticated;

do $do$
begin
  if exists (select 1 from pg_extension where extname = 'pg_cron') then
    perform cron.schedule('growth-vd-view-log-cleanup', '53 3 * * *', 'select public.growth__vd_view_log_cleanup()');
  else
    raise notice 'pg_cron is not installed: run select public.growth__vd_view_log_cleanup() daily some other way';
  end if;
end $do$;
