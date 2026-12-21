-- Rollback of 0250_referral_campus_mobile.sql (campus students by verified mobile + account link). STAGING FIRST.
-- Deploy order when rolling back: the web app first (it calls referral_campus_claim and sends / shows mobile), then this.
--
-- Puts back the exact earlier versions of the four replaced functions (0231 eligibility, import, list; 0235 display
-- name — their grants are unchanged because CREATE OR REPLACE keeps them), drops the two new functions, then the new
-- indexes, constraints and columns, and makes e-mail required again.
-- Guarded: refuses while any campus row has no e-mail (a mobile-only student), because e-mail cannot become required
-- again without losing that row. Add their e-mails or remove those rows in Referral Settings first.

do $$
begin
  if exists (select 1 from public.referral_campus_students where email is null) then
    raise exception 'referral_campus_students has rows without an e-mail — add their e-mails or remove them before rolling back';
  end if;
end $$;

-- 0231 · eligibility
create or replace function public.referral__eligibility(p_uid uuid)
returns text language plpgsql stable security definer set search_path to '' as $fn$
declare v_live text := public.referral__setting('referral_live', 'off'); v_email text; v_rule text;
begin
  if p_uid is null or v_live not in ('campus', 'on') then return null; end if;
  select lower(btrim(u.email)) into v_email from auth.users u where u.id = p_uid and u.email_confirmed_at is not null;
  if v_email is not null and exists (select 1 from public.referral_campus_students c where c.email = v_email) then
    return 'campus';
  end if;
  if v_live <> 'on' then return null; end if;
  if exists (select 1 from public.vsat_payments vp where vp.lead_id = p_uid) then return 'applicant'; end if;
  v_rule := public.referral__setting('referral_applicant_rule', 'paid');
  if v_rule = 'registered'
     and (exists (select 1 from public.application_manager am where am.lead_id = p_uid)
          or exists (select 1 from public.vsat_registrations r where r.user_id = p_uid and r.registered)) then
    return 'applicant';
  end if;
  return null;
end; $fn$;

-- 0235 · referrer's display name
create or replace function public.referral__display_name(p_uid uuid)
returns text language plpgsql stable security definer set search_path to '' as $fn$
declare
  v text;
  c_bad_name constant text := '[[:cntrl:]<>"`\\/@:0-9{}\[\]|$%^*=+~#&;]';
begin
  v := coalesce(
    (select nullif(btrim(am.registered_name), '') from public.application_manager am
      where am.lead_id = p_uid and nullif(btrim(am.registered_name), '') is not null limit 1),
    (select nullif(btrim(r.full_name), '') from public.vsat_registrations r
      where r.user_id = p_uid and nullif(btrim(r.full_name), '') is not null limit 1),
    (select nullif(btrim(pr.full_name), '') from public.profiles pr where pr.id = p_uid),
    (select nullif(btrim(c.full_name), '') from public.referral_campus_students c
       join auth.users u on lower(btrim(u.email)) = c.email
      where u.id = p_uid limit 1));
  v := btrim(regexp_replace(coalesce(v, ''), '\s+', ' ', 'g'));
  if v = '' or char_length(v) > 60 or v ~ c_bad_name or v ~ '\.[^[:space:]]' or v ~ ('[_' || chr(8203) || '-' || chr(8207) || chr(8234) || '-' || chr(8238) || chr(8288) || '-' || chr(8297) || chr(65279) || ']') then
    return null;
  end if;
  return v;
end; $fn$;

-- 0231 · admin campus import
create or replace function public.referral_admin_campus_import(p jsonb)
returns jsonb language plpgsql volatile security definer set search_path to '' as $fn$
declare
  r jsonb; v_email text; v_name text; v_campus text; v_new boolean; n_ins int := 0; n_upd int := 0; idx int := 0;
  bad jsonb := '[]'::jsonb;
  c_email constant text := '^[a-z0-9._%+-]+@[a-z0-9-]+(\.[a-z0-9-]+)*\.[a-z]{2,}$';
begin
  if not public.is_admin() then raise exception 'forbidden' using errcode = '42501'; end if;
  if p is null or jsonb_typeof(p->'rows') <> 'array' then return jsonb_build_object('ok', false, 'error', 'missing_rows'); end if;
  if jsonb_array_length(p->'rows') > 5000 then return jsonb_build_object('ok', false, 'error', 'too_many_rows'); end if;
  for r in select value from jsonb_array_elements(p->'rows') loop
    idx := idx + 1;
    if jsonb_typeof(r) <> 'object' then
      bad := bad || jsonb_build_object('row', idx, 'reason', 'not_an_object'); continue;
    end if;
    v_email := lower(btrim(coalesce(r->>'email', '')));
    if char_length(v_email) > 254 or v_email !~ c_email then
      bad := bad || jsonb_build_object('row', idx, 'email', left(v_email, 80), 'reason', 'bad_email'); continue;
    end if;
    v_name := left(nullif(btrim(coalesce(r->>'full_name', '')), ''), 120);
    v_campus := left(nullif(btrim(coalesce(r->>'campus', '')), ''), 60);
    insert into public.referral_campus_students (email, full_name, campus, added_by)
    values (v_email, v_name, v_campus, auth.uid())
    on conflict (email) do update
      set full_name = coalesce(excluded.full_name, public.referral_campus_students.full_name),
          campus    = coalesce(excluded.campus, public.referral_campus_students.campus)
    returning (xmax = 0) into v_new;
    if v_new then n_ins := n_ins + 1; else n_upd := n_upd + 1; end if;
  end loop;
  return jsonb_build_object('ok', true, 'inserted', n_ins, 'updated', n_upd, 'invalid', bad);
end; $fn$;

-- 0231 · admin campus list
create or replace function public.referral_admin_campus_list(p jsonb default '{}'::jsonb)
returns jsonb language plpgsql stable security definer set search_path to '' as $fn$
declare
  v_s text := lower(nullif(btrim(coalesce(p->>'search', '')), ''));
  v_lim int := case when p->>'limit' ~ '^[0-9]{1,4}$' then least(greatest((p->>'limit')::int, 1), 1000) else 200 end;
  v_off int := case when p->>'offset' ~ '^[0-9]{1,6}$' then (p->>'offset')::int else 0 end;
  v jsonb;
begin
  if not public.is_admin() then raise exception 'forbidden' using errcode = '42501'; end if;
  with f as (
    select c.* from public.referral_campus_students c
     where v_s is null or position(v_s in c.email) > 0 or position(v_s in lower(coalesce(c.full_name, ''))) > 0
  )
  select jsonb_build_object(
    'ok', true,
    'total', (select count(*) from f),
    'rows', coalesce((select jsonb_agg(jsonb_build_object('id', x.id, 'email', x.email, 'full_name', x.full_name,
                                                          'campus', x.campus, 'added_at', x.added_at) order by x.email)
                        from (select * from f order by email limit v_lim offset v_off) x), '[]'::jsonb))
  into v;
  return v;
end; $fn$;

drop function if exists public.referral_campus_claim();
drop function if exists public.referral__campus_row(uuid);

drop index if exists public.referral_campus_students_user_uidx;
drop index if exists public.referral_campus_students_mobile_uidx;
alter table public.referral_campus_students
  drop constraint if exists referral_campus_students_contact_chk,
  drop constraint if exists referral_campus_students_mobile_chk,
  drop column if exists linked_at,
  drop column if exists user_id,
  drop column if exists mobile,
  alter column email set not null;
