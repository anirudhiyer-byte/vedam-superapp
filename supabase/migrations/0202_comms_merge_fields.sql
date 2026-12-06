-- 0202 · Personal fields in Send Communication ({{name}}, {{vps}}, …) — STAGING FIRST
--
-- Asked by the admissions team (5 Dec 2026): "I need to add variables in the content, e.g. {name}". Bulk Send
-- Communication sends the same text to everyone; this lets a saved email template carry {{field}} placeholders that
-- the SERVER fills in per student at send time.
--
-- What changes:
--   comms_merge_fields(p jsonb) — admin only. Given up to 40 recipients ({email, application_id?}), returns each one's
--   values for the fields below. Values come from the database only; nothing typed in the browser is trusted:
--     * with application_id (VSAT Applications sends it): the application must belong to that email (its registered
--       email or its login email), otherwise it is "mismatch" and nothing is filled;
--     * without (Leads, Product Users, the Communication hub): the email must match exactly one application, else
--       "ambiguous" / "none". With no application, name / first_name come from the one profile with that email.
--   Fields: name, first_name, application_id, vsat_name, exam_date, vps, campus, interview_time, interview_link.
--     name / first_name — the registered name, spaces tidied, Each Word Capitalised.
--     vsat_name / exam_date — the VSAT the student is on (label, and its start time in IST).
--     vps — the VPS the admin grid shows: a staff override if set, else the calculated one; 2 decimals.
--     campus — the campus the student chose.
--     interview_time / interview_link — the student's current, not-cancelled interview (latest attempt).
--   A value that is not there is null; the app never sends an email with a missing value (it skips that student and
--   says so). Read-only: it changes nothing.
--
-- Works on a production database without the interview-scheduling columns (cancelled_at is read through to_jsonb).
-- Grants: authenticated only (and is_admin() inside); revoked from public / anon.
-- Rollback: supabase/rollback/0202_comms_merge_fields_down.sql
-- Tests:    supabase/tests/comms_merge_fields.test.sql

create or replace function public.comms_merge_fields(p jsonb)
returns jsonb language plpgsql stable security definer set search_path to '' as $$
declare
  rec jsonb; v_email text; v_app text; v_n int; v_match text; v_name text; v_first text;
  am public.application_manager; d public.vsat_exam_dates; v_vps numeric; v_attempt int;
  v_slot timestamptz; v_link text; v_out jsonb := '[]'::jsonb;
begin
  if auth.uid() is null then raise exception 'NOT_SIGNED_IN' using errcode = '42501'; end if;
  if not coalesce(public.is_admin(), false) then raise exception 'FORBIDDEN' using errcode = '42501'; end if;
  perform public.vsat__check_keys(p, array['recipients']);
  if jsonb_typeof(p -> 'recipients') is distinct from 'array'
     or jsonb_array_length(p -> 'recipients') = 0 or jsonb_array_length(p -> 'recipients') > 40 then
    raise exception 'BAD_VALUE: recipients' using errcode = '22023';
  end if;

  for rec in select e from jsonb_array_elements(p -> 'recipients') as t(e) loop
    perform public.vsat__check_keys(rec, array['email', 'application_id']);
    v_email := lower(btrim(coalesce(rec ->> 'email', '')));
    if v_email = '' or length(v_email) > 320 or position('@' in v_email) = 0 then
      raise exception 'BAD_VALUE: email' using errcode = '22023';
    end if;
    v_app := nullif(btrim(coalesce(rec ->> 'application_id', '')), '');
    am := null; d := null; v_name := null; v_vps := null; v_slot := null; v_link := null; v_attempt := null;

    if v_app is not null then
      select x.* into am from public.application_manager x
       where x.application_id = v_app
         and (lower(btrim(x.registered_email)) = v_email
              or x.lead_id in (select u.id from auth.users u where lower(u.email) = v_email));
      v_match := case when am.application_id is null then 'mismatch' else 'application' end;
    else
      select count(distinct x.application_id), min(x.application_id) into v_n, v_app
        from public.application_manager x
       where lower(btrim(x.registered_email)) = v_email
          or x.lead_id in (select u.id from auth.users u where lower(u.email) = v_email);
      if v_n = 1 then
        select x.* into am from public.application_manager x where x.application_id = v_app;
        v_match := 'application';
      elsif v_n > 1 then v_match := 'ambiguous';
      else v_match := 'none';
      end if;
    end if;

    if v_match = 'application' then
      v_name := am.registered_name;
      select x.* into d from public.vsat_exam_dates x where x.id = am.exam_date_id;
      v_vps := coalesce((public.vsat__override_of(am.application_id, 'vps') #>> '{}')::numeric,
                        public.vsat__vps_calculated(am.vps_score, am.exam_percentile, am.exam_date_id));
      select vp.attempt_no into v_attempt from public.vsat_pipeline vp
       where vp.application_id = am.application_id order by vp.attempt_no desc limit 1;
      select a.slot_datetime, nullif(btrim(a.meet_link), '') into v_slot, v_link
        from public.interview_assignments a
       where a.application_id = am.application_id and a.attempt_no = coalesce(v_attempt, a.attempt_no)
         and a.slot_datetime is not null and (to_jsonb(a) ->> 'cancelled_at') is null
       order by a.slot_datetime desc limit 1;
    elsif v_match = 'none' then
      -- no application: the name from the one profile with this email (Product Users, the Communication hub)
      select case when count(*) = 1 then min(pr.full_name) end into v_name
        from public.profiles pr where lower(btrim(pr.email)) = v_email;
    end if;

    v_name := nullif(initcap(regexp_replace(btrim(coalesce(v_name, '')), '\s+', ' ', 'g')), '');
    v_first := nullif(split_part(coalesce(v_name, ''), ' ', 1), '');

    v_out := v_out || jsonb_build_array(jsonb_build_object(
      'email', v_email,
      'match', v_match,
      'application_id', am.application_id,
      'values', jsonb_build_object(
        'name', v_name,
        'first_name', v_first,
        'application_id', am.application_id,
        'vsat_name', nullif(btrim(d.label), ''),
        'exam_date', case when d.start_at is not null
                          then to_char(d.start_at at time zone 'Asia/Kolkata', 'Dy, FMDD Mon YYYY, FMHH12:MI am') end,
        'vps', case when v_vps is not null then to_char(round(v_vps, 2), 'FM990.00') end,
        'campus', nullif(btrim(am.campus_applied), ''),
        'interview_time', case when v_slot is not null
                               then to_char(v_slot at time zone 'Asia/Kolkata', 'Dy, FMDD Mon YYYY, FMHH12:MI am') end,
        'interview_link', v_link)));
  end loop;
  return v_out;
end $$;

revoke all on function public.comms_merge_fields(jsonb) from public, anon;
grant execute on function public.comms_merge_fields(jsonb) to authenticated;
comment on function public.comms_merge_fields(jsonb) is
  'Admin only. Per-recipient values for {{field}} placeholders in Send Communication (0202). Read-only.';
