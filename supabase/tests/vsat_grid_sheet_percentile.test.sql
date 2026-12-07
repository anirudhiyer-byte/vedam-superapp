-- VSAT Exam table: the "Percentile" column = the sheet's whole-number percentile — tests for migration 0204
-- (first run on staging on 1 Dec 2026 as "0196_vsat_grid_sheet_percentile"; saved in the repo on 7 Dec as 0204).
--
-- How to run: paste this whole file into the staging SQL editor, or run it through the Supabase MCP.
-- The last statement returns one row per test: test | pass | detail.
-- Nothing is left behind: all test data is created inside a block rolled back at the end. Fake data only.

create or replace function pg_temp.mk_user(p_email text)
returns uuid language plpgsql as $$
declare v uuid := gen_random_uuid();
begin
  insert into auth.users (id, email, aud, role, email_confirmed_at, raw_user_meta_data)
  values (v, p_email, 'authenticated', 'authenticated', now(), '{}'::jsonb);
  insert into public.profiles (id, email, full_name) values (v, p_email, 'ZZTEST ' || split_part(p_email, '@', 1))
  on conflict (id) do update set email = excluded.email, full_name = excluded.full_name;
  return v;
end $$;

create or replace function pg_temp.mk_taker(p_id text, p_date uuid, p_pct numeric)
returns text language plpgsql as $$
declare u uuid := pg_temp.mk_user(lower(p_id) || '@example.invalid');
begin
  insert into public.lead_manager (lead_id, registered_name, registered_email, lead_stage) values (u, 'ZZTEST ' || p_id, lower(p_id) || '@example.invalid', 'applicant_paid')
  on conflict (lead_id) do nothing;
  insert into public.application_manager (application_id, lead_id, application_no, registered_name, registered_email, campus_applied, exam_date_id,
    gender, class10_year, class10_percentage, class12_year, class12_percentage, marks_physics_12, marks_chemistry_12, marks_maths_12,
    exam_percentile, exam_obtained_marks, exam_max_marks, vps_score)
  values (p_id, u, p_id, 'ZZTEST ' || p_id, lower(p_id) || '@example.invalid', 'Ajeenkya DY Patil University — Pune', p_date,
    'Male', 2024, 90, 2026, 80, 70, 70, 70, p_pct, p_pct * 2, 200, null);
  perform public.vsat__move(p_id, 'exam_taken', 'active', 'zz test', 'system', null, null);
  return p_id;
end $$;

create or replace function pg_temp.call_as(p_uid uuid, p_sql text)
returns jsonb language plpgsql as $$
declare r jsonb;
begin
  perform set_config('request.jwt.claims', json_build_object('sub', p_uid, 'role', 'authenticated')::text, true);
  set local role authenticated;
  execute p_sql into r;
  reset role;
  perform set_config('request.jwt.claims', '', true);
  return coalesce(r, 'null'::jsonb);
exception when others then
  reset role;
  perform set_config('request.jwt.claims', '', true);
  return jsonb_build_object('sqlstate', sqlstate, 'message', sqlerrm);
end $$;

create or replace function pg_temp.run_vsat_grid_sheet_percentile_tests()
returns table (test text, pass boolean, detail text) language plpgsql as $$
declare
  t_name text[] := '{}'; t_pass boolean[] := '{}'; t_det text[] := '{}';
  curve jsonb := '[{"percentile":0,"vps":0},{"percentile":65,"vps":7.4},{"percentile":100,"vps":9.8}]';
  adm uuid; d uuid; r jsonb; s text;
  q text := 'select public.vsat_grid_list(%L::jsonb)';
begin
  begin
    adm := pg_temp.mk_user('zztest-gp-admin@example.invalid');
    insert into public.user_roles (user_id, role) values (adm, 'admin');
    insert into public.vsat_exam_dates (label, wheebox_test_id, exam_date, start_at, end_at, vps_anchors)
    values ('ZZTEST VSAT-GP', 'zz-gp-1', current_date, now(), now() + interval '2 hours', curve) returning id into d;
    perform pg_temp.mk_taker('ZZT-GP-1', d, 64.75);  -- → 65
    perform pg_temp.mk_taker('ZZT-GP-2', d, 64.5);   -- → 64 (tie to even)
    perform pg_temp.mk_taker('ZZT-GP-3', d, 92.5);   -- → 92 (tie to even)
    perform pg_temp.mk_taker('ZZT-GP-4', d, 80);

    r := pg_temp.call_as(adm, format(q, jsonb_build_object('exam_date_ids', jsonb_build_array(d),
           'columns', '["exam_percentile", "exam_percentage", "vps_calculated"]'::jsonb)));
    select string_agg(format('%s:%s/%s/%s', e->>'application_id', e->>'exam_percentile', e->>'exam_percentage', e->>'vps_calculated'), ' ' order by e->>'application_id') into s
      from jsonb_array_elements(r->'rows') e;
    t_name := t_name || text 'the Percentile cell is the sheet''s whole number (64.75→65, 64.5→64, 92.5→92, 80→80); Exam % stays unrounded; VPS matches';
    t_det := t_det || coalesce(s, left(r::text, 300));
    t_pass := t_pass || (s = 'ZZT-GP-1:65/64.75/7.40 ZZT-GP-2:64/64.50/7.29 ZZT-GP-3:92/92.50/9.25 ZZT-GP-4:80/80.00/8.43');

    r := pg_temp.call_as(adm, format(q, jsonb_build_object('exam_date_ids', jsonb_build_array(d), 'filters', '[{"column":"exam_percentile","op":"gte","v":"65"}]'::jsonb)));
    select string_agg(e->>'application_id', ',' order by e->>'application_id') into s from jsonb_array_elements(r->'rows') e;
    t_name := t_name || text 'filter Percentile ≥ 65 matches what the table shows: 64.75 (65) in, 64.5 (64) out';
    t_det := t_det || coalesce(s, left(r::text, 300)); t_pass := t_pass || ((r->>'total')::int = 3 and s = 'ZZT-GP-1,ZZT-GP-3,ZZT-GP-4');

    r := pg_temp.call_as(adm, format(q, jsonb_build_object('exam_date_ids', jsonb_build_array(d), 'filters', '[{"column":"exam_percentile","op":"eq","v":"64"}]'::jsonb)));
    select string_agg(e->>'application_id', ',') into s from jsonb_array_elements(r->'rows') e;
    t_name := t_name || text 'filter Percentile = 64 → the 64.5 student'; t_det := t_det || coalesce(s, left(r::text, 300));
    t_pass := t_pass || ((r->>'total')::int = 1 and s = 'ZZT-GP-2');

    r := pg_temp.call_as(adm, format(q, jsonb_build_object('exam_date_ids', jsonb_build_array(d), 'filters', '[{"column":"exam_percentile","op":"gte","v":"abc"}]'::jsonb)));
    t_name := t_name || text 'a bad filter value is still refused'; t_det := t_det || r::text; t_pass := t_pass || (r->>'message' = 'BAD_VALUE: filters');

    r := pg_temp.call_as(adm, format(q, jsonb_build_object('exam_date_ids', jsonb_build_array(d), 'filters', '[{"column":"exam_percentage","op":"gte","v":"64.6"}]'::jsonb)));
    t_name := t_name || text 'Exam % filters stay on the unrounded value (≥ 64.6 → 3)'; t_det := t_det || (r->>'total'); t_pass := t_pass || ((r->>'total')::int = 3);

    t_name := t_name || text 'vsat__grid stays private (no browser role) with an empty search_path';
    t_pass := t_pass || (select not has_function_privilege('authenticated', p.oid, 'execute') and not has_function_privilege('anon', p.oid, 'execute')
                                and p.proconfig = array['search_path=""']
                           from pg_proc p where p.oid = 'public.vsat__grid(jsonb,integer,boolean,boolean)'::regprocedure);
    t_det := t_det || text '';

    raise exception using errcode = 'ZDONE';
  exception when sqlstate 'ZDONE' then null;
  end;
  return query select x.n, x.p, x.d from unnest(t_name, t_pass, t_det) as x(n, p, d);
end $$;

select test, coalesce(pass, false) as pass, detail from pg_temp.run_vsat_grid_sheet_percentile_tests();
