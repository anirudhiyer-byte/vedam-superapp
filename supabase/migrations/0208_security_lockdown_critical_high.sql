-- 0208 Security lockdown: the Critical and High findings of the 8 Dec 2026 test and security report.
--
--   C1  email_event_log could be called without login -> fake emails (with script) in any student's
--       Communications tab. Now server-only (the page also shows saved emails in a sandboxed frame).
--   H1  comms_opt_out could be called without login -> anyone could unsubscribe any student.
--       Now server-only (the unsubscribe page and the WhatsApp STOP webhook use the service role).
--   H2  36 functions that only the server, webhooks or triggers use were callable by anyone
--       -> server-only (service_role). Triggers and other SECURITY DEFINER functions run them as the owner,
--       so they keep working. M5 (signup_conflict account lookup) and M6 (rate_limit_hit) are in this list.
--       5 functions the admin pages call from the browser get an admin check and lose anon access.
--   H3  pp_is_admin no longer treats every @vedam.org email as an admin: admin = is_admin() (user_roles).
--   M3  dblink (unused, callable by anyone) is removed.
--
-- Rollback: supabase/rollback/0208_security_lockdown_critical_high_down.sql restores the exact earlier
-- definitions and permissions from public.sec_0208_backup (filled below, on whichever database this runs).

-- 0) backup of what this migration changes (RLS on, no policies, no browser access)
create table if not exists public.sec_0208_backup (
  kind text not null check (kind in ('acl', 'def')),
  sig  text not null,
  acl  aclitem[],
  def  text,
  primary key (kind, sig)
);
alter table public.sec_0208_backup enable row level security;
revoke all on public.sec_0208_backup from public, anon, authenticated;

insert into public.sec_0208_backup (kind, sig, acl)
select 'acl', p.oid::regprocedure::text, p.proacl
from pg_proc p
where p.oid = any (array[
    'public.email_click_by_addr(text,text)',
    'public.email_click_by_msgid(text,text)',
    'public.email_delivery_by_addr(text,text,text)',
    'public.email_delivery_update(text,text,text)',
    'public.email_event_click(uuid,text)',
    'public.email_event_log(uuid,text,text,uuid,text,text,uuid,text)',
    'public.email_event_log(uuid,text,text,uuid,text,text,uuid,text,uuid)',
    'public.email_event_open(uuid)',
    'public.email_open_by_addr(text)',
    'public.email_open_by_msgid(text)',
    'public.email_set_msgid(uuid,text)',
    'public.is_opted_out(text,text,text)',
    'public.comms_opt_out(text,text,text,text)',
    'public.wa_delivery_update(text,text,text)',
    'public.rate_limit_hit(text,integer,integer)',
    'public.rate_limits_gc()',
    'public.signup_conflict(text,text)',
    'public.fn_signup_healthcheck(boolean)',
    'public.preflight_signup_test()',
    'public.fn_app_save_step(bigint,integer,jsonb)',
    'public.fn_app_start(uuid,text)',
    'public.fn_app_submit(bigint)',
    'public.fn_next_public_id()',
    'public.automation_matches(uuid)',
    'public.refresh_bootcamp_participation(uuid,uuid)',
    'public.refresh_codesprint_participation(uuid,uuid)',
    'public.vedam_one_process_refresh_queue(integer)',
    'public.vedam_one_recompute_dormancy()',
    'public.vedam_one_recompute_profile(uuid)',
    'public.vedam_one_reconcile_all()',
    'public.vedam_one_refresh_profile(uuid)',
    'public.vedam_one_dormant_days(uuid)',
    'public.reg_allowed(uuid)',
    'public.cs_finalize_module(uuid,uuid)',
    'public.zoom_finalize_event(uuid)',
    'public.has_role(uuid,app_role)',
    'public.sync_event_view(text,jsonb)',
    'public.source_columns(text)',
    'public.campaign_report_filtered(text,text,text,timestamp with time zone,timestamp with time zone)',
    'public.campaign_summary(text,text,text,timestamp with time zone,timestamp with time zone)',
    'public.email_sent_last_24h()'
  ]::regprocedure[]::oid[])
on conflict (kind, sig) do nothing;

insert into public.sec_0208_backup (kind, sig, def)
select 'def', p.oid::regprocedure::text, pg_get_functiondef(p.oid)
from pg_proc p
where p.oid = any (array[
    'public.sync_event_view(text,jsonb)',
    'public.source_columns(text)',
    'public.campaign_report_filtered(text,text,text,timestamp with time zone,timestamp with time zone)',
    'public.email_sent_last_24h()',
    'public.pp_is_admin()'
  ]::regprocedure[]::oid[])
on conflict (kind, sig) do nothing;

-- 1) H2 / C1 / H1 / M5 / M6: server-only functions
do $lock$
declare s text;
begin
  foreach s in array array[
    'public.email_click_by_addr(text,text)',
    'public.email_click_by_msgid(text,text)',
    'public.email_delivery_by_addr(text,text,text)',
    'public.email_delivery_update(text,text,text)',
    'public.email_event_click(uuid,text)',
    'public.email_event_log(uuid,text,text,uuid,text,text,uuid,text)',
    'public.email_event_log(uuid,text,text,uuid,text,text,uuid,text,uuid)',
    'public.email_event_open(uuid)',
    'public.email_open_by_addr(text)',
    'public.email_open_by_msgid(text)',
    'public.email_set_msgid(uuid,text)',
    'public.is_opted_out(text,text,text)',
    'public.comms_opt_out(text,text,text,text)',
    'public.wa_delivery_update(text,text,text)',
    'public.rate_limit_hit(text,integer,integer)',
    'public.rate_limits_gc()',
    'public.signup_conflict(text,text)',
    'public.fn_signup_healthcheck(boolean)',
    'public.preflight_signup_test()',
    'public.fn_app_save_step(bigint,integer,jsonb)',
    'public.fn_app_start(uuid,text)',
    'public.fn_app_submit(bigint)',
    'public.fn_next_public_id()',
    'public.automation_matches(uuid)',
    'public.refresh_bootcamp_participation(uuid,uuid)',
    'public.refresh_codesprint_participation(uuid,uuid)',
    'public.vedam_one_process_refresh_queue(integer)',
    'public.vedam_one_recompute_dormancy()',
    'public.vedam_one_recompute_profile(uuid)',
    'public.vedam_one_reconcile_all()',
    'public.vedam_one_refresh_profile(uuid)',
    'public.vedam_one_dormant_days(uuid)',
    'public.reg_allowed(uuid)',
    'public.cs_finalize_module(uuid,uuid)',
    'public.zoom_finalize_event(uuid)',
    'public.has_role(uuid,app_role)'
  ] loop
    execute format('revoke execute on function %s from public, anon, authenticated', s);
    execute format('grant execute on function %s to service_role', s);
  end loop;
end $lock$;

-- 2) H2: admin-page functions called from the browser: admin check inside, no anon access
create or replace function public.sync_event_view(p_code text, p_fields jsonb)
returns void language plpgsql security definer set search_path to '' as $fn$
declare
  v_view text := 'evview_' || regexp_replace(lower(coalesce(p_code, '')), '[^a-z0-9]+', '_', 'g');
  v_cols text := 'r.id, r.event_code, r.user_id, r.user_email, r.full_name, r.whatsapp, r.passout_year, r.stream, r.status, r.created_at';
  f jsonb;
  v_key text;
begin
  -- 0208: creating database views is for admins only
  if not coalesce(public.is_admin(), false) then
    raise exception 'FORBIDDEN' using errcode = '42501';
  end if;
  if p_code is null or p_code = '' then
    return;
  end if;
  if p_fields is not null and jsonb_typeof(p_fields) = 'array' then
    for f in select * from jsonb_array_elements(p_fields)
    loop
      v_key := coalesce(f->>'key', f->>'name', f->>'id');
      if v_key is not null and v_key ~ '^[A-Za-z0-9_]+$' then
        v_cols := v_cols || format(', r.answers->>%L as %I', v_key, v_key);
      end if;
    end loop;
  end if;
  execute format(
    'create or replace view public.%I with (security_invoker=true) as select %s from public.event_registrations r where r.event_code = %L',
    v_view, v_cols, p_code
  );
  execute format('grant select on public.%I to authenticated', v_view);
end;
$fn$;

create or replace function public.source_columns(p_source text)
returns table(column_name text, data_type text) language sql security definer set search_path to '' as $fn$
  -- 0208: table structure is for admins only (non-admins get no rows)
  select c.column_name::text, c.data_type::text from information_schema.columns c
  where c.table_schema = 'public' and c.table_name = p_source and public.is_admin()
  order by c.ordinal_position;
$fn$;

create or replace function public.campaign_report_filtered(p_product text default null::text, p_channel text default null::text,
  p_kind text default null::text, p_from timestamp with time zone default null::timestamp with time zone,
  p_to timestamp with time zone default null::timestamp with time zone)
returns setof public.campaign_report language sql stable security definer set search_path to '' as $fn$
  -- 0208: campaign numbers are for admins only (non-admins get no rows; campaign_summary reads this)
  select * from public.campaign_report r
  where public.is_admin()
    and (p_product is null or r.product = p_product)
    and (p_channel is null or r.channel = p_channel)
    and (p_kind is null or r.kind = p_kind)
    and (p_from is null or r.created_at >= p_from)
    and (p_to is null or r.created_at <= p_to)
  order by r.created_at desc;
$fn$;

create or replace function public.email_sent_last_24h()
returns integer language sql stable security definer set search_path to '' as $fn$
  -- 0208: admins only (non-admins get 0)
  select case when public.is_admin()
              then (select coalesce(sum(n), 0)::int from public.email_sends where sent_at > now() - interval '24 hours')
              else 0 end;
$fn$;

do $adm$
declare s text;
begin
  foreach s in array array[
    'public.sync_event_view(text,jsonb)',
    'public.source_columns(text)',
    'public.campaign_report_filtered(text,text,text,timestamp with time zone,timestamp with time zone)',
    'public.campaign_summary(text,text,text,timestamp with time zone,timestamp with time zone)',
    'public.email_sent_last_24h()'
  ] loop
    execute format('revoke execute on function %s from public, anon', s);
    execute format('grant execute on function %s to authenticated, service_role', s);
  end loop;
end $adm$;

-- 3) H3: PeerPath admin = admin role only (no more "any @vedam.org email")
create or replace function public.pp_is_admin()
returns boolean language sql stable security definer set search_path to '' as $fn$
  select coalesce(public.is_admin(), false);
$fn$;

-- 4) M3: dblink is unused and its functions belong to supabase_admin (their permissions can't be changed from here),
--    so remove the extension. Safety check first: stop if any function or cron job uses it.
do $dbl$
begin
  if exists (select 1 from pg_proc p join pg_namespace n on n.oid = p.pronamespace
             where n.nspname not in ('pg_catalog', 'information_schema') and p.proname not like 'dblink%' and p.prosrc ilike '%dblink%') then
    raise exception '0208: a function still uses dblink; not removing it';
  end if;
  if to_regclass('cron.job') is not null then
    if exists (select 1 from cron.job j where j.command ilike '%dblink%') then
      raise exception '0208: a cron job still uses dblink; not removing it';
    end if;
  end if;
end $dbl$;
drop extension if exists dblink;
