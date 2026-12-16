-- 0250 · Referral Program — campus students matched by verified mobile too, and linked to their account (user_id).
-- STAGING FIRST; production only with the owner's OK.
--
-- Why (owner, 16 Dec 2026): campus students were matched ONLY by their verified login e-mail. Many Vedam One students
-- sign in with a mobile OTP and have no login e-mail, so they could not refer without an extra e-mail step. That step
-- adds friction to the funnel. Mobile OTP is as strong a proof as e-mail, and the friend side already accepts it (0238).
--
-- Design (one table, no second list):
--   referral_campus_students gains
--     mobile     10 digits, Indian (6–9 first), unique when present
--     user_id    the student's Vedam One account (FK auth.users, ON DELETE SET NULL), unique when present
--     linked_at  when the link was made
--   email becomes optional; every row must have an e-mail or a mobile.
--
-- Matching (referral__campus_row, one place for the rule; each step is one index lookup, O(log n)):
--   1. a row already linked to this account                                  (user_id)
--   2. an UNLINKED row whose e-mail is the account's VERIFIED login e-mail    (email unique index)
--   3. an UNLINKED row whose mobile is the account's VERIFIED login mobile    (mobile unique index)
--   A linked row matches only its own account, so nobody can take it over later with the same e-mail or mobile.
--   Typed values (profile e-mail, form phone) are never used — only auth.users with email/phone_confirmed_at.
--
-- Linking: referral_campus_claim() (logged-in student, called when the referral page opens) pins the matched row to
--   the account once. Eligibility is STABLE and cannot write, so linking is its own small VOLATILE function.
--   An account links to at most one row (unique index); a race between two tabs links once.
--
-- Changed functions (CREATE OR REPLACE keeps their grants):
--   referral__eligibility        (0231) campus step uses referral__campus_row; the rest is unchanged
--   referral__display_name       (0235) campus-name fallback uses referral__campus_row (was an e-mail join)
--   referral_admin_campus_import (0231) accepts mobile; finds a row by e-mail or mobile; refuses a row whose e-mail and
--                                       mobile belong to two different students; never touches user_id
--   referral_admin_campus_list   (0231) returns mobile + linked; search also matches the mobile
-- New: referral__campus_row (private), referral_campus_claim (authenticated).
-- NOT changed: referral_admin_campus_remove (deleting a row also removes its link), every other referral function,
--   RLS (on, no policies), the audit trigger, any existing row.
--
-- Rollback: supabase/rollback/0250_referral_campus_mobile_down.sql

-- ─────────────────────────────────────────────────────────────────────────────
-- 1. Table
-- ─────────────────────────────────────────────────────────────────────────────
alter table public.referral_campus_students
  alter column email drop not null,
  add column if not exists mobile    text,
  add column if not exists user_id   uuid references auth.users(id) on delete set null,
  add column if not exists linked_at timestamptz;

alter table public.referral_campus_students
  add constraint referral_campus_students_mobile_chk  check (mobile is null or mobile ~ '^[6-9][0-9]{9}$'),
  add constraint referral_campus_students_contact_chk check (email is not null or mobile is not null);

create unique index if not exists referral_campus_students_mobile_uidx
  on public.referral_campus_students (mobile) where mobile is not null;
create unique index if not exists referral_campus_students_user_uidx
  on public.referral_campus_students (user_id) where user_id is not null;

-- ─────────────────────────────────────────────────────────────────────────────
-- 2. The matching rule (private)
-- ─────────────────────────────────────────────────────────────────────────────
create or replace function public.referral__campus_row(p_uid uuid)
returns uuid language plpgsql stable security definer set search_path to '' as $fn$
declare v_id uuid; v_email text; v_mobile text;
begin
  if p_uid is null then return null; end if;
  select c.id into v_id from public.referral_campus_students c where c.user_id = p_uid;
  if v_id is not null then return v_id; end if;

  -- only what the account has VERIFIED counts
  select case when u.email_confirmed_at is not null then nullif(lower(btrim(u.email)), '') end,
         case when u.phone_confirmed_at is not null then right(public.comm__phone91(u.phone), 10) end
    into v_email, v_mobile
    from auth.users u where u.id = p_uid;

  if v_email is not null then
    select c.id into v_id from public.referral_campus_students c where c.email = v_email and c.user_id is null;
    if v_id is not null then return v_id; end if;
  end if;
  if v_mobile is not null then
    select c.id into v_id from public.referral_campus_students c where c.mobile = v_mobile and c.user_id is null;
  end if;
  return v_id;
end; $fn$;

-- ─────────────────────────────────────────────────────────────────────────────
-- 3. Eligibility (0231) — only the campus step changes
-- ─────────────────────────────────────────────────────────────────────────────
create or replace function public.referral__eligibility(p_uid uuid)
returns text language plpgsql stable security definer set search_path to '' as $fn$
declare v_live text := public.referral__setting('referral_live', 'off'); v_rule text;
begin
  if p_uid is null or v_live not in ('campus', 'on') then return null; end if;
  if public.referral__campus_row(p_uid) is not null then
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

-- ─────────────────────────────────────────────────────────────────────────────
-- 4. Referrer's display name (0235) — campus fallback uses the same rule
-- ─────────────────────────────────────────────────────────────────────────────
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
      where c.id = public.referral__campus_row(p_uid)));
  v := btrim(regexp_replace(coalesce(v, ''), '\s+', ' ', 'g'));
  if v = '' or char_length(v) > 60 or v ~ c_bad_name or v ~ '\.[^[:space:]]' or v ~ ('[_' || chr(8203) || '-' || chr(8207) || chr(8234) || '-' || chr(8238) || chr(8288) || '-' || chr(8297) || chr(65279) || ']') then
    return null;
  end if;
  return v;
end; $fn$;

-- ─────────────────────────────────────────────────────────────────────────────
-- 5. Student: link my account to my campus row (once). Logged in only.
--    Returns { ok, linked } — linked = this account is now (or already was) on a campus row.
-- ─────────────────────────────────────────────────────────────────────────────
create or replace function public.referral_campus_claim()
returns jsonb language plpgsql volatile security definer set search_path to '' as $fn$
declare v_uid uuid := auth.uid(); v_id uuid;
begin
  if v_uid is null then return jsonb_build_object('ok', false, 'code', 'NOT_LOGGED_IN'); end if;
  if exists (select 1 from public.referral_campus_students c where c.user_id = v_uid) then
    return jsonb_build_object('ok', true, 'linked', true);
  end if;
  v_id := public.referral__campus_row(v_uid);
  if v_id is null then return jsonb_build_object('ok', true, 'linked', false); end if;
  begin
    update public.referral_campus_students
       set user_id = v_uid, linked_at = now()
     where id = v_id and user_id is null;
  exception when unique_violation then
    -- another tab linked this account a moment ago
    null;
  end;
  return jsonb_build_object('ok', true,
    'linked', exists (select 1 from public.referral_campus_students c where c.user_id = v_uid));
end; $fn$;

-- ─────────────────────────────────────────────────────────────────────────────
-- 6. Admin: import (0231 + mobile)
--    { rows: [ { email?, full_name?, campus?, mobile? } ] } — each row needs a valid e-mail or a valid mobile.
--    A row is matched to an existing student by e-mail, else by mobile. If its e-mail belongs to one student and its
--    mobile to another, it is refused ('conflict'), never merged. Name / campus / e-mail / mobile are only ever filled
--    in or replaced by a new value; user_id (the link) is never changed here.
-- ─────────────────────────────────────────────────────────────────────────────
create or replace function public.referral_admin_campus_import(p jsonb)
returns jsonb language plpgsql volatile security definer set search_path to '' as $fn$
declare
  r jsonb; v_email text; v_mobile text; v_raw text; v_name text; v_campus text;
  v_id_e uuid; v_id_m uuid; v_id uuid; n_ins int := 0; n_upd int := 0; idx int := 0;
  bad jsonb := '[]'::jsonb;
  c_email constant text := '^[a-z0-9._%+-]+@[a-z0-9-]+(\.[a-z0-9-]+)*\.[a-z]{2,}$';
begin
  if not public.is_admin() then raise exception 'forbidden' using errcode = '42501'; end if;
  if p is null or jsonb_typeof(p->'rows') <> 'array' then return jsonb_build_object('ok', false, 'error', 'missing_rows'); end if;
  if jsonb_array_length(p->'rows') > 5000 then return jsonb_build_object('ok', false, 'error', 'too_many_rows'); end if;
  -- one import at a time, so "find by e-mail / mobile, then insert" cannot race with itself
  perform pg_advisory_xact_lock(hashtextextended('referral:campus_import', 0));

  for r in select value from jsonb_array_elements(p->'rows') loop
    idx := idx + 1;
    if jsonb_typeof(r) <> 'object' then
      bad := bad || jsonb_build_object('row', idx, 'reason', 'not_an_object'); continue;
    end if;

    v_email := nullif(lower(btrim(coalesce(r->>'email', ''))), '');
    if v_email is not null and (char_length(v_email) > 254 or v_email !~ c_email) then
      bad := bad || jsonb_build_object('row', idx, 'email', left(v_email, 80), 'reason', 'bad_email'); continue;
    end if;
    v_raw := nullif(btrim(coalesce(r->>'mobile', '')), '');
    v_mobile := null;
    if v_raw is not null then
      v_mobile := right(public.comm__phone91(v_raw), 10);
      if v_mobile is null then
        bad := bad || jsonb_build_object('row', idx, 'mobile', left(v_raw, 20), 'reason', 'bad_mobile'); continue;
      end if;
    end if;
    if v_email is null and v_mobile is null then
      bad := bad || jsonb_build_object('row', idx, 'reason', 'contact_required'); continue;
    end if;
    v_name := left(nullif(btrim(coalesce(r->>'full_name', '')), ''), 120);
    v_campus := left(nullif(btrim(coalesce(r->>'campus', '')), ''), 60);

    v_id_e := null; v_id_m := null;
    if v_email is not null then select c.id into v_id_e from public.referral_campus_students c where c.email = v_email; end if;
    if v_mobile is not null then select c.id into v_id_m from public.referral_campus_students c where c.mobile = v_mobile; end if;
    if v_id_e is not null and v_id_m is not null and v_id_e <> v_id_m then
      bad := bad || jsonb_build_object('row', idx, 'email', left(coalesce(v_email, ''), 80), 'reason', 'conflict'); continue;
    end if;
    v_id := coalesce(v_id_e, v_id_m);

    if v_id is null then
      insert into public.referral_campus_students (email, mobile, full_name, campus, added_by)
      values (v_email, v_mobile, v_name, v_campus, auth.uid());
      n_ins := n_ins + 1;
    else
      update public.referral_campus_students
         set email     = coalesce(v_email, email),
             mobile    = coalesce(v_mobile, mobile),
             full_name = coalesce(v_name, full_name),
             campus    = coalesce(v_campus, campus)
       where id = v_id;
      n_upd := n_upd + 1;
    end if;
  end loop;
  return jsonb_build_object('ok', true, 'inserted', n_ins, 'updated', n_upd, 'invalid', bad);
end; $fn$;

-- ─────────────────────────────────────────────────────────────────────────────
-- 7. Admin: list (0231 + mobile, linked)
-- ─────────────────────────────────────────────────────────────────────────────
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
     where v_s is null or position(v_s in coalesce(c.email, '')) > 0 or position(v_s in lower(coalesce(c.full_name, ''))) > 0
        or position(v_s in coalesce(c.mobile, '')) > 0
  )
  select jsonb_build_object(
    'ok', true,
    'total', (select count(*) from f),
    'rows', coalesce((select jsonb_agg(jsonb_build_object('id', x.id, 'email', x.email, 'mobile', x.mobile,
                                                          'full_name', x.full_name, 'campus', x.campus,
                                                          'linked', x.user_id is not null, 'linked_at', x.linked_at,
                                                          'added_at', x.added_at)
                                       order by x.email nulls last, x.mobile)
                        from (select * from f order by email nulls last, mobile limit v_lim offset v_off) x), '[]'::jsonb))
  into v;
  return v;
end; $fn$;

-- ─────────────────────────────────────────────────────────────────────────────
-- 8. Privileges (new functions only; replaced functions keep theirs)
-- ─────────────────────────────────────────────────────────────────────────────
revoke all on function public.referral__campus_row(uuid) from public, anon, authenticated;
revoke all on function public.referral_campus_claim() from public, anon;
grant execute on function public.referral_campus_claim() to authenticated;
