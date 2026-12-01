-- 0194 · Elevate / School Connect leads: four fixes (staging first).
--
-- Found 30 Nov – 1 Dec 2026 on production (read-only checks):
--  1. PHONE MATCH. /api/partner/lead stores the phone as sent (10 digits) but calls partner_materialize with
--     "+91" + 10 digits, and the function compared the full digit string (12 ≠ 10). Only leads with an
--     e-mail matched; 169 of 447 stayed 'pending' with no lead_manager row. partner_claim (claim-on-login)
--     has the same exact compare. Both now compare the last 10 digits.
--  2. STATE / CITY never copied. The route keeps them in partner_leads.extra; nothing copied them on.
--     partner_materialize now fills profiles.state / city and lead_manager.state / city / class_12_stream /
--     passing_year / school_name (the columns the claim-on-login path already fills), only where empty —
--     what a student typed is kept, and lead_manager takes the profile's value first (state, city, stream,
--     year) so the tables agree.
--  3. STREAM. profiles.stream only accepts PCM / PCMB / PCB / Others. Elevate sent "Other" (9) and
--     "Commerce" (2): the profile insert failed (signup_failures) and 11 students got an account with no
--     profile. partner__stream maps them (Others + the original in stream_other); the route does the same
--     for new pushes (src/lib/partner/stream.ts). Grad year outside the profile's 2015–2035 is skipped.
--  4. leads (Growth table, filled from profiles by fn_sync_lead_from_profile) also gets school, BDM and
--     session date: + leads.source_bdm, leads.session_date; the trigger is patched in place (3 lines).
--
-- Backfill (once): the 11 missing profiles are created; every pending lead is materialised for the account
-- that already has its phone (all 169 have one); every claimed lead gets the missing location fields.
-- No application_manager rows, no calling_leads inserts → no Elevate status events; no comms (those are sent
-- by app code). 3 of the pending leads are prepaid: they get their write-once vsat_payments row, as designed.
-- Before values: partner_0194_backfill (RLS on, server only). Rollback can't remove vsat_payments rows
-- (write-once by design) — see the rollback file.
--
-- Rollback: supabase/rollback/0194_partner_leads_phone_stream_location_down.sql
-- Tests:    supabase/tests/partner_leads_phone_stream_location.test.sql

alter table public.leads add column if not exists source_bdm text;
alter table public.leads add column if not exists session_date date;

create index if not exists partner_leads_phone10_idx on public.partner_leads (right(phone_norm, 10)) where status = 'pending';

-- ── stream mapping (same rule as src/lib/partner/stream.ts) ──
create or replace function public.partner__stream(p text)
 returns text language sql immutable set search_path to ''
as $function$
  select case
    when nullif(btrim(coalesce(p, '')), '') is null then null
    when upper(btrim(p)) in ('PCM', 'PCMB', 'PCB') then upper(btrim(p))
    else 'Others' end
$function$;
create or replace function public.partner__stream_other(p text)
 returns text language sql immutable set search_path to ''
as $function$
  select case
    when nullif(btrim(coalesce(p, '')), '') is null then null
    when upper(btrim(p)) in ('PCM', 'PCMB', 'PCB') then null
    when upper(btrim(p)) in ('OTHER', 'OTHERS') then 'Other'
    else left(btrim(p), 60) end
$function$;
revoke all on function public.partner__stream(text) from public, anon, authenticated;
revoke all on function public.partner__stream_other(text) from public, anon, authenticated;
grant execute on function public.partner__stream(text) to service_role;
grant execute on function public.partner__stream_other(text) to service_role;

-- ── 1b. claim-on-login: last-10-digit phone match (only this line changes) ──
do $$
declare d text; t_old constant text := 'where status = ''pending'' and phone_norm = v_phone_norm';
begin
  d := pg_get_functiondef('public.partner_claim'::regproc);
  if position('right(phone_norm, 10)' in d) > 0 then return; end if;
  if (length(d) - length(replace(d, t_old, ''))) / length(t_old) <> 1 then
    raise exception '0194: partner_claim is not the expected version';
  end if;
  execute replace(d, t_old, 'where status = ''pending'' and right(phone_norm, 10) = right(v_phone_norm, 10)');
end $$;

-- ── 4. profiles → leads trigger also carries school, BDM and session date (only these lines change) ──
do $$
declare d text; n int;
  t_cols constant text := 'city, state, class_12_stream, passing_year,';
  t_vals constant text := 'NEW.city, NEW.state, NEW.stream, NEW.grad_year,';
  t_set  constant text := 'passing_year        = coalesce(excluded.passing_year, leads.passing_year),';
begin
  d := pg_get_functiondef('public.fn_sync_lead_from_profile'::regproc);
  if position('source_bdm' in d) > 0 then return; end if;
  foreach n in array array[
      (length(d) - length(replace(d, t_cols, ''))) / length(t_cols),
      (length(d) - length(replace(d, t_vals, ''))) / length(t_vals),
      (length(d) - length(replace(d, t_set,  ''))) / length(t_set)] loop
    if n <> 1 then raise exception '0194: fn_sync_lead_from_profile is not the expected version'; end if;
  end loop;
  d := replace(d, t_cols, t_cols || ' school_name, source_bdm, session_date,');
  d := replace(d, t_vals, t_vals || ' NEW.source_school, NEW.source_bdm, NEW.session_date,');
  d := replace(d, t_set,  t_set  || ' school_name = coalesce(leads.school_name, excluded.school_name),'
                                 || ' source_bdm = coalesce(excluded.source_bdm, leads.source_bdm),'
                                 || ' session_date = coalesce(excluded.session_date, leads.session_date),');
  execute d;
end $$;

-- ── 1a + 2 + 3. materialize at push time ──
create or replace function public.partner_materialize(p_lead_id uuid, p_phone text, p_email text)
 returns jsonb
 language plpgsql
 security definer
 set search_path to ''
as $function$
declare
  v_phone_norm text := nullif(regexp_replace(coalesce(p_phone, ''), '[^0-9]', '', 'g'), '');
  v_email      text := nullif(lower(btrim(coalesce(p_email, ''))), '');
  pl           public.partner_leads;
  v_amount     numeric;
  v_already    boolean;
  v_school     text;
  v_bdm        text;
  v_session    date;
  v_state      text;
  v_city       text;
  v_stream_raw text;
  v_grad       int;
  v_stream_lm  text;
  pr           public.profiles;
begin
  if p_lead_id is null then return jsonb_build_object('materialized', false); end if;

  -- 0194: match on the last 10 digits (the route passes +91…, partner_leads keeps what Elevate sent)
  if v_phone_norm is not null and char_length(v_phone_norm) >= 6 then
    select * into pl from public.partner_leads
     where status = 'pending' and right(phone_norm, 10) = right(v_phone_norm, 10) order by created_at desc limit 1;
  end if;
  if pl.id is null and v_email is not null then
    select * into pl from public.partner_leads
     where status = 'pending' and lower(email) = v_email order by created_at desc limit 1;
  end if;
  if pl.id is null then return jsonb_build_object('materialized', false); end if;

  update public.partner_leads
     set status = 'claimed', claimed_by = p_lead_id, claimed_at = now()
   where id = pl.id and status = 'pending';

  v_school     := nullif(pl.extra->>'school_name', '');
  v_bdm        := coalesce(nullif(pl.extra->>'bdm', ''), nullif(pl.utm_campaign, ''));
  v_session    := case when (pl.extra->>'session_date') ~ '^\d{4}-\d{2}-\d{2}$' then (pl.extra->>'session_date')::date else null end;
  v_state      := nullif(btrim(pl.extra->>'state'), '');
  v_city       := nullif(btrim(pl.extra->>'city'), '');
  v_stream_raw := nullif(btrim(pl.extra->>'stream'), '');
  v_grad       := case when coalesce(pl.extra->>'graduation_year', '') ~ '^\d{4}$'
                        and (pl.extra->>'graduation_year')::int between 2015 and 2035
                       then (pl.extra->>'graduation_year')::int else null end;

  update public.profiles set
    full_name     = coalesce(full_name, pl.name),
    stream_other  = case when stream is null and public.partner__stream(v_stream_raw) = 'Others'
                         then coalesce(stream_other, public.partner__stream_other(v_stream_raw)) else stream_other end,
    stream        = coalesce(stream, public.partner__stream(v_stream_raw)),
    grad_year     = coalesce(grad_year, v_grad),
    state         = coalesce(nullif(state, ''), v_state),
    city          = coalesce(nullif(city, ''), v_city),
    utm_source    = coalesce(nullif(utm_source, ''), nullif(pl.utm_source, ''), 'schoolconnect'),
    utm_medium    = coalesce(nullif(utm_medium, ''), nullif(pl.utm_medium, ''), 'offline'),
    utm_campaign  = coalesce(utm_campaign, pl.utm_campaign),
    source_school = coalesce(source_school, v_school),
    source_bdm    = coalesce(source_bdm, v_bdm),
    session_date  = coalesce(session_date, v_session)
  where id = p_lead_id;

  -- lead_manager follows the profile (the student's own value first), then the push
  select * into pr from public.profiles where id = p_lead_id;
  v_state := coalesce(nullif(pr.state, ''), v_state);
  v_city  := coalesce(nullif(pr.city, ''), v_city);
  v_grad  := coalesce(pr.grad_year, v_grad);
  v_stream_lm := coalesce(case when pr.stream = 'Others' then coalesce(nullif(pr.stream_other, ''), 'Others') else nullif(pr.stream, '') end,
                          v_stream_raw);

  insert into public.lead_manager (lead_id, registered_name, registered_email, registered_mobile,
                                   campus_preference, lead_source, utm_source, utm_medium, utm_campaign,
                                   source_school, source_bdm, session_date,
                                   state, city, class_12_stream, passing_year, school_name,
                                   lead_stage, user_registration_date)
  values (p_lead_id, pl.name, pl.email, pl.phone, pl.campus, 'schoolconnect',
          coalesce(nullif(pl.utm_source, ''), 'schoolconnect'), coalesce(nullif(pl.utm_medium, ''), 'offline'),
          pl.utm_campaign, v_school, v_bdm, v_session,
          v_state, v_city, v_stream_lm, v_grad, v_school,
          'lead', now())
  on conflict (lead_id) do update set
    registered_name   = coalesce(lead_manager.registered_name, excluded.registered_name),
    campus_preference = coalesce(lead_manager.campus_preference, excluded.campus_preference),
    lead_source       = 'schoolconnect',
    utm_source        = excluded.utm_source,
    utm_medium        = excluded.utm_medium,
    utm_campaign      = excluded.utm_campaign,
    source_school     = coalesce(excluded.source_school, lead_manager.source_school),
    source_bdm        = coalesce(excluded.source_bdm, lead_manager.source_bdm),
    session_date      = coalesce(excluded.session_date, lead_manager.session_date),
    state             = coalesce(nullif(lead_manager.state, ''), excluded.state),
    city              = coalesce(nullif(lead_manager.city, ''), excluded.city),
    class_12_stream   = coalesce(nullif(lead_manager.class_12_stream, ''), excluded.class_12_stream),
    passing_year      = coalesce(lead_manager.passing_year, excluded.passing_year),
    school_name       = coalesce(nullif(lead_manager.school_name, ''), excluded.school_name);

  if not (coalesce(pl.prepaid, false) and coalesce(pl.prepaid_amount, 0) > 0) then
    return jsonb_build_object('materialized', true, 'prepaid', false, 'partner_lead_id', pl.id);
  end if;

  select exists (select 1 from public.vsat_payments vp where vp.lead_id = p_lead_id) into v_already;
  if v_already then
    return jsonb_build_object('materialized', true, 'prepaid', true, 'already_paid', true, 'partner_lead_id', pl.id);
  end if;

  v_amount := pl.prepaid_amount;
  insert into public.vsat_payments (lead_id, paid_at, payment_ref, provider, provider_event_id, amount, currency)
  values (p_lead_id, now(), 'partner:' || pl.id::text, 'partner', 'partner:' || pl.id::text, v_amount, 'INR')
  on conflict (lead_id) do nothing;

  update public.lead_manager set lead_stage = 'applicant_paid'
   where lead_id = p_lead_id and lead_stage in ('lead', 'applicant_unpaid');

  begin
    insert into public.crm_activity_log (entity_type, application_id, lead_id, action, stage_type, to_value, metadata, actor, path)
    values ('lead', null, p_lead_id, 'stage_change', 'payment', 'payment_approved',
            jsonb_build_object('source', 'partner', 'partner_lead_id', pl.id, 'amount', v_amount), 'system', '/api/partner/lead');
  exception when others then null;
  end;

  return jsonb_build_object('materialized', true, 'prepaid', true, 'amount', v_amount, 'partner_lead_id', pl.id);
end $function$;

-- ═══ backfill (once) ═══
create table if not exists public.partner_0194_backfill (
  kind     text not null,              -- 'partner_lead' | 'profile' | 'lead_manager' | 'leads'
  key      text not null,              -- partner_leads.id or the student's user id
  existed  boolean not null,
  before   jsonb,
  taken_at timestamptz not null default now(),
  primary key (kind, key)
);
alter table public.partner_0194_backfill enable row level security;
revoke all on table public.partner_0194_backfill from public, anon, authenticated;
comment on table public.partner_0194_backfill is
  '0194: before values of the Elevate-lead backfill. Read by the 0194 rollback only; safe to drop once 0194 is final.';

-- the students touched: the account behind every pending lead (same lookup as the route) + every claimed lead
create temporary table t0194_people on commit drop as
  select distinct u.uid
    from (select public.partner_find_user('+91' || right(pl.phone_norm, 10), nullif(pl.email, '')) uid
            from public.partner_leads pl where pl.status = 'pending'
          union
          select pl.claimed_by from public.partner_leads pl where pl.status = 'claimed' and pl.claimed_by is not null) u
   where u.uid is not null;

insert into public.partner_0194_backfill (kind, key, existed, before)
select 'partner_lead', pl.id::text, true, jsonb_build_object('status', pl.status, 'claimed_by', pl.claimed_by, 'claimed_at', pl.claimed_at)
  from public.partner_leads pl where pl.status = 'pending'
on conflict do nothing;
insert into public.partner_0194_backfill (kind, key, existed, before)
select 'profile', p.uid::text, pr.id is not null,
       case when pr.id is null then null else jsonb_build_object(
         'full_name', pr.full_name, 'stream', pr.stream, 'stream_other', pr.stream_other, 'grad_year', pr.grad_year,
         'state', pr.state, 'city', pr.city, 'utm_source', pr.utm_source, 'utm_medium', pr.utm_medium, 'utm_campaign', pr.utm_campaign,
         'source_school', pr.source_school, 'source_bdm', pr.source_bdm, 'session_date', pr.session_date) end
  from t0194_people p left join public.profiles pr on pr.id = p.uid
on conflict do nothing;
insert into public.partner_0194_backfill (kind, key, existed, before)
select 'lead_manager', p.uid::text, lm.lead_id is not null,
       case when lm.lead_id is null then null else jsonb_build_object(
         'registered_name', lm.registered_name, 'campus_preference', lm.campus_preference, 'lead_source', lm.lead_source,
         'utm_source', lm.utm_source, 'utm_medium', lm.utm_medium, 'utm_campaign', lm.utm_campaign,
         'source_school', lm.source_school, 'source_bdm', lm.source_bdm, 'session_date', lm.session_date,
         'state', lm.state, 'city', lm.city, 'class_12_stream', lm.class_12_stream, 'passing_year', lm.passing_year,
         'school_name', lm.school_name, 'lead_stage', lm.lead_stage) end
  from t0194_people p left join public.lead_manager lm on lm.lead_id = p.uid
on conflict do nothing;
insert into public.partner_0194_backfill (kind, key, existed, before)
select 'leads', p.uid::text, ld.lead_id is not null,
       case when ld.lead_id is null then null else jsonb_build_object(
         'city', ld.city, 'state', ld.state, 'school_name', ld.school_name, 'class_12_stream', ld.class_12_stream,
         'passing_year', ld.passing_year, 'registered_name', ld.registered_name, 'registered_mobile', ld.registered_mobile,
         'registered_email', ld.registered_email, 'latest_attribution', ld.latest_attribution) end
  from t0194_people p left join public.leads ld on ld.lead_id = p.uid
on conflict do nothing;

-- a. the accounts whose profile insert failed (bad stream) get their profile, as handle_new_user would have made it
insert into public.profiles (id, email, phone, full_name, grad_year, stream, stream_other,
                             utm_source, utm_medium, utm_campaign, consent_given, consent_at, mobile_verified, email_verified)
select u.id, coalesce(u.email, nullif(u.raw_user_meta_data->>'email', '')), u.phone, nullif(u.raw_user_meta_data->>'full_name', ''),
       case when (u.raw_user_meta_data->>'grad_year') ~ '^\d{4}$' and (u.raw_user_meta_data->>'grad_year')::int between 2015 and 2035
            then (u.raw_user_meta_data->>'grad_year')::int else null end,
       public.partner__stream(u.raw_user_meta_data->>'stream'),
       case when public.partner__stream(u.raw_user_meta_data->>'stream') = 'Others'
            then coalesce(nullif(u.raw_user_meta_data->>'stream_other', ''), public.partner__stream_other(u.raw_user_meta_data->>'stream')) end,
       nullif(u.raw_user_meta_data->>'utm_source', ''), nullif(u.raw_user_meta_data->>'utm_medium', ''), nullif(u.raw_user_meta_data->>'utm_campaign', ''),
       coalesce((u.raw_user_meta_data->>'consent_given') = 'true', false),
       case when (u.raw_user_meta_data->>'consent_given') = 'true' then now() end,
       (u.phone_confirmed_at is not null), (u.email is not null and u.email_confirmed_at is not null)
  from auth.users u join t0194_people p on p.uid = u.id
 where not exists (select 1 from public.profiles pr where pr.id = u.id)
on conflict (id) do nothing;

-- b. every pending lead is materialised for the account that already holds its phone (same call as the route)
do $$
declare r record; v_uid uuid;
begin
  for r in select pl.id, right(pl.phone_norm, 10) p10, nullif(pl.email, '') email
             from public.partner_leads pl where pl.status = 'pending' order by pl.created_at loop
    v_uid := public.partner_find_user('+91' || r.p10, r.email);
    if v_uid is not null then
      perform public.partner_materialize(v_uid, '+91' || r.p10, r.email);
    end if;
  end loop;
end $$;

-- c. claimed earlier (before this fix): fill the empty location / stream / year / school from the latest push
with latest as (
  select distinct on (pl.claimed_by) pl.claimed_by as uid, pl.extra
    from public.partner_leads pl where pl.status = 'claimed' and pl.claimed_by is not null
   order by pl.claimed_by, pl.created_at desc),
v as (
  select uid, nullif(btrim(extra->>'state'), '') st, nullif(btrim(extra->>'city'), '') ct,
         nullif(btrim(extra->>'stream'), '') sm, nullif(extra->>'school_name', '') sc,
         case when coalesce(extra->>'graduation_year', '') ~ '^\d{4}$' and (extra->>'graduation_year')::int between 2015 and 2035
              then (extra->>'graduation_year')::int end gy
    from latest)
update public.profiles pr set
  state        = coalesce(nullif(pr.state, ''), v.st),
  city         = coalesce(nullif(pr.city, ''), v.ct),
  stream_other = case when pr.stream is null and public.partner__stream(v.sm) = 'Others'
                      then coalesce(pr.stream_other, public.partner__stream_other(v.sm)) else pr.stream_other end,
  stream       = coalesce(pr.stream, public.partner__stream(v.sm)),
  grad_year    = coalesce(pr.grad_year, v.gy)
  from v where v.uid = pr.id;

with latest as (
  select distinct on (pl.claimed_by) pl.claimed_by as uid, pl.extra
    from public.partner_leads pl where pl.status = 'claimed' and pl.claimed_by is not null
   order by pl.claimed_by, pl.created_at desc),
v as (
  select uid, nullif(btrim(extra->>'state'), '') st, nullif(btrim(extra->>'city'), '') ct,
         nullif(btrim(extra->>'stream'), '') sm, nullif(extra->>'school_name', '') sc,
         case when coalesce(extra->>'graduation_year', '') ~ '^\d{4}$' and (extra->>'graduation_year')::int between 2015 and 2035
              then (extra->>'graduation_year')::int end gy
    from latest)
update public.lead_manager lm set
  state           = coalesce(nullif(lm.state, ''), nullif(pr.state, ''), v.st),
  city            = coalesce(nullif(lm.city, ''), nullif(pr.city, ''), v.ct),
  class_12_stream = coalesce(nullif(lm.class_12_stream, ''),
                             case when pr.stream = 'Others' then coalesce(nullif(pr.stream_other, ''), 'Others') else nullif(pr.stream, '') end,
                             v.sm),
  passing_year    = coalesce(lm.passing_year, pr.grad_year, v.gy),
  school_name     = coalesce(nullif(lm.school_name, ''), v.sc)
  from v left join public.profiles pr on pr.id = v.uid
 where v.uid = lm.lead_id;
