-- VSAT VPS = the owner's sheet, on the functions production has before Phase 2 — tests for migration 0203
--
-- How to run: paste this whole file into the staging SQL editor, or run it through the Supabase MCP. It passes on staging
-- (0172 + 0195) and on a database that has 0203 without Phase 2 (production after 0203), because both must give the same
-- numbers. The last statement returns one row per test: test | pass | detail.
--
-- Same cases as vsat_sheet_vps.test.sql (0195), without what only Phase 2 has (vsat_exam_below_cutoff, the highest /
-- lowest percentile of the analysis box):
-- A. vsat__sheet_pctl: Wheebox's whole-number percentile (x.5 → even), as the sheet's "Percentile" column.
-- B. vsat__cut_curve: the cut-off percentile gets the curve's pass VPS (the sheet's "VPS (65)" column).
-- C. VPS from what Wheebox sends: the 27 formula rows of "VSAT-14 Mastersheet'26 · Test Result" as
--    [percentage (unrounded, as Wheebox sends it), sheet percentile, sheet VPS rounded to 2 places] — NUMBERS ONLY, no
--    names or IDs. 12 of them are x.5 (e.g. 92.5 → 92 → 9.25; without the rounding it would be 9.29).
-- D. Select for PI with unrounded percentages: who is selected, the saved cut-off (7.4), the VSAT's new curve, the audit.
-- E. vsat_exam_analysis: slabs / > 70 / cut-off table on the rounded percentile; the average on the unrounded one.
-- G. grants. H. the bodies are exactly the sheet's (0195's, or 0203's on the 0135 analysis body).
--
-- Nothing is left behind: all test data is created inside a block that is rolled back with a private error code at
-- the end (the Exam Center default curve is set inside that block only). Fake data only (@example.invalid, ZZTEST).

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

-- a student of one VSAT at "Exam taken" with the unrounded percentage Wheebox sends (stored as exam_percentile)
create or replace function pg_temp.mk_taker(p_id text, p_date uuid, p_pct numeric, p_gender text, p_campus text)
returns text language plpgsql as $$
declare u uuid := pg_temp.mk_user(lower(p_id) || '@example.invalid');
begin
  insert into public.lead_manager (lead_id, registered_name, registered_email, lead_stage) values (u, 'ZZTEST ' || p_id, lower(p_id) || '@example.invalid', 'applicant_paid')
  on conflict (lead_id) do nothing;
  insert into public.application_manager (application_id, lead_id, application_no, registered_name, registered_email, campus_applied, exam_date_id,
    gender, class10_year, class10_percentage, class12_year, class12_percentage, marks_physics_12, marks_chemistry_12, marks_maths_12,
    exam_percentile, exam_obtained_marks, exam_max_marks, vps_score)
  values (p_id, u, p_id, 'ZZTEST ' || p_id, lower(p_id) || '@example.invalid',
    case p_campus when 'pune' then 'Ajeenkya DY Patil University — Pune' else 'Sushant University — Gurugram' end, p_date,
    p_gender, 2024, 90, 2026, 80, 70, 70, 70, p_pct, p_pct * 2, 200, null);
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

create or replace function pg_temp.rpc(p_fn text, p jsonb)
returns text language sql as $$ select format('select public.%I(%L::jsonb)', p_fn, p::text) $$;

create or replace function pg_temp.stage(p_app text)
returns text language sql as $$ select vp.stage || ':' || vp.status from public.vsat_pipeline vp where vp.application_id = p_app $$;

create or replace function pg_temp.run_vsat_sheet_vps_prod_tests()
returns table (test text, pass boolean, detail text) language plpgsql as $$
declare
  t_name text[] := '{}'; t_pass boolean[] := '{}'; t_det text[] := '{}';
  curve jsonb := '[{"percentile":0,"vps":0},{"percentile":65,"vps":7.4},{"percentile":100,"vps":9.8}]';
  four jsonb := '[{"percentile":0,"vps":0},{"percentile":40,"vps":5},{"percentile":65,"vps":7.4},{"percentile":100,"vps":9.8}]';
  sheet jsonb := '[[65.0,65.0,7.4],[92.5,92.0,9.25],[73.0,73.0,7.95],[77.5,78.0,8.29],[26.5,26.0,2.96],[81.5,82.0,8.57],[92.5,92.0,9.25],[74.0,74.0,8.02],[80.0,80.0,8.43],[88.5,88.0,8.98],[30.0,30.0,3.42],[95.0,95.0,9.46],[80.0,80.0,8.43],[87.5,88.0,8.98],[75.0,75.0,8.09],[82.0,82.0,8.57],[91.0,91.0,9.18],[80.0,80.0,8.43],[82.5,82.0,8.57],[69.5,70.0,7.74],[95.0,95.0,9.46],[95.0,95.0,9.46],[67.5,68.0,7.61],[92.5,92.0,9.25],[33.0,33.0,3.76],[85.0,85.0,8.77],[77.5,78.0,8.29]]';
  adm uuid; d uuid; d_def uuid; d_four uuid; d_an uuid; x jsonb; r jsonb; r2 jsonb; s text; n int; ok boolean; bad text;
begin
  begin -- rolled back at the end (ZDONE)
    adm := pg_temp.mk_user('zztest-svp-admin@example.invalid');
    insert into public.user_roles (user_id, role) values (adm, 'admin');
    update public.vsat_exam_settings set vps_anchors = curve where id = (select min(id) from public.vsat_exam_settings);
    insert into public.vsat_exam_dates (label, wheebox_test_id, exam_date, start_at, end_at, vps_anchors)
    values ('ZZTEST VSAT-SV', 'zz-svp-1', current_date, now(), now() + interval '2 hours', curve) returning id into d;
    insert into public.vsat_exam_dates (label, wheebox_test_id, exam_date, start_at, end_at)
    values ('ZZTEST VSAT-SV-DEFAULT', 'zz-svp-2', current_date, now(), now() + interval '2 hours') returning id into d_def;
    insert into public.vsat_exam_dates (label, wheebox_test_id, exam_date, start_at, end_at, vps_anchors)
    values ('ZZTEST VSAT-SV-FOUR', 'zz-svp-3', current_date, now(), now() + interval '2 hours', four) returning id into d_four;
    insert into public.vsat_exam_dates (label, wheebox_test_id, exam_date, start_at, end_at, vps_anchors)
    values ('ZZTEST VSAT-SV-AN', 'zz-svp-4', current_date, now(), now() + interval '2 hours', curve) returning id into d_an;

    -- ════ A. the sheet's percentile ════
    t_name := t_name || text 'A whole number, x.5 to the even number: 54.5→54, 75.5→76, 92.5→92, 29.5→30, 64.75→65, 64.4→64, 65→65, 0→0, 100→100, null→null';
    t_det := t_det || format('%s %s %s %s %s %s %s %s %s %s', public.vsat__sheet_pctl(54.5), public.vsat__sheet_pctl(75.5), public.vsat__sheet_pctl(92.5),
                             public.vsat__sheet_pctl(29.5), public.vsat__sheet_pctl(64.75), public.vsat__sheet_pctl(64.4), public.vsat__sheet_pctl(65),
                             public.vsat__sheet_pctl(0), public.vsat__sheet_pctl(100), coalesce(public.vsat__sheet_pctl(null)::text, 'null'));
    t_pass := t_pass || (public.vsat__sheet_pctl(54.5) = 54 and public.vsat__sheet_pctl(75.5) = 76 and public.vsat__sheet_pctl(92.5) = 92
                         and public.vsat__sheet_pctl(29.5) = 30 and public.vsat__sheet_pctl(64.75) = 65 and public.vsat__sheet_pctl(64.4) = 64
                         and public.vsat__sheet_pctl(65) = 65 and public.vsat__sheet_pctl(0) = 0 and public.vsat__sheet_pctl(100) = 100
                         and public.vsat__sheet_pctl(null) is null);

    -- ════ B. the cut-off's curve ════
    r := public.vsat__cut_curve(60, curve);
    t_name := t_name || text 'B sheet curve, cut 60 → 0→0, 60→7.4, 100→9.8; cut-off VPS 7.4'; t_det := t_det || r::text;
    t_pass := t_pass || ((r->>'moved')::boolean and (r->>'vps')::numeric = 7.4
                         and r->'anchors' = '[{"percentile":0,"vps":0},{"percentile":60,"vps":7.4},{"percentile":100,"vps":9.8}]'::jsonb);
    r := public.vsat__cut_curve(65, curve);
    t_name := t_name || text 'B cut 65 on the sheet curve gives the same curve back'; t_det := t_det || r::text;
    t_pass := t_pass || ((r->>'vps')::numeric = 7.4 and r->'anchors' = curve);
    r := public.vsat__cut_curve(50, '[{"vps":10,"percentile":100},{"vps":0,"percentile":0},{"vps":7.5,"percentile":50}]');
    t_name := t_name || text 'B anchors in any order are read sorted (old default, cut 50 → 7.5)'; t_det := t_det || r::text;
    t_pass := t_pass || ((r->>'moved')::boolean and (r->>'vps')::numeric = 7.5);
    r := public.vsat__cut_curve(60, four); r2 := public.vsat__cut_curve(0, curve);
    t_name := t_name || text 'B not a 0 / middle / 100 curve, or a cut of 0 / 100 → old behaviour (curve kept, VPS on it)';
    t_det := t_det || (r::text || ' | ' || r2::text);
    t_pass := t_pass || (not (r->>'moved')::boolean and (r->>'vps')::numeric = public.vsat_calc_vps(60, four) and r->'anchors' = four
                         and not (r2->>'moved')::boolean and (r2->>'vps')::numeric = 0
                         and not (public.vsat__cut_curve(100, curve)->>'moved')::boolean and public.vsat__cut_curve(null, curve) is null);

    -- ════ C. VPS from what Wheebox sends = the sheet ════
    ok := true; bad := '';
    for x in select * from jsonb_array_elements(sheet) loop
      if public.vsat__sheet_pctl((x->>0)::numeric) <> (x->>1)::numeric
         or public.vsat__vps_calculated(null, (x->>0)::numeric, d) <> (x->>2)::numeric then
        ok := false; bad := bad || format('%s→%s/%s ', x->>0, public.vsat__sheet_pctl((x->>0)::numeric), public.vsat__vps_calculated(null, (x->>0)::numeric, d));
      end if;
    end loop;
    t_name := t_name || text 'C all 27 formula rows of the VSAT-14 sheet: unrounded % → the sheet''s percentile and VPS';
    t_det := t_det || coalesce(nullif(bad, ''), '27 / 27'); t_pass := t_pass || ok;
    t_name := t_name || text 'C without the rounding 92.5 would be 9.29; now 9.25 as the sheet';
    t_det := t_det || format('%s vs %s', public.vsat_calc_vps(92.5, curve), public.vsat__vps_calculated(null, 92.5, d));
    t_pass := t_pass || (public.vsat_calc_vps(92.5, curve) = 9.29 and public.vsat__vps_calculated(null, 92.5, d) = 9.25);
    t_name := t_name || text 'C a stored VPS still wins; no result → no VPS';
    t_det := t_det || format('%s %s', public.vsat__vps_calculated(8.11, 92.5, d), coalesce(public.vsat__vps_calculated(null, null, d)::text, 'null'));
    t_pass := t_pass || (public.vsat__vps_calculated(8.11, 92.5, d) = 8.11 and public.vsat__vps_calculated(null, null, d) is null);

    -- ════ D. Select for PI ════
    perform pg_temp.mk_taker('ZZT-SV-01', d, 90, 'Male', 'pune');
    perform pg_temp.mk_taker('ZZT-SV-02', d, 65.5, 'Female', 'pune');      -- → 66
    perform pg_temp.mk_taker('ZZT-SV-03', d, 64.75, 'Male', 'gurugram');   -- → 65
    perform pg_temp.mk_taker('ZZT-SV-04', d, 64.5, 'Male', 'gurugram');    -- → 64 (tie to even)
    perform pg_temp.mk_taker('ZZT-SV-05', d, 60, 'Female', 'gurugram');
    perform pg_temp.mk_taker('ZZT-SV-06', d, 59.5, 'Male', 'pune');        -- → 60 (tie to even)
    perform pg_temp.mk_taker('ZZT-SV-07', d, 40, 'Male', 'pune');
    r := pg_temp.call_as(adm, pg_temp.rpc('vsat_select_for_pi', jsonb_build_object('exam_date_id', d, 'percentile', 65)));
    select string_agg((e->>'application_id') || '@' || (e->>'percentile'), ',' order by o) into s from jsonb_array_elements(r->'candidates') with ordinality t(e, o);
    t_name := t_name || text 'D preview at 65: 90, 65.5 (66) and 64.75 (65) selected; 64.5 (64) below; candidates show the sheet percentile';
    t_det := t_det || format('%s · %s', s, r->'counts');
    t_pass := t_pass || ((r->'selected'->>'total')::int = 3 and (r->'counts'->>'below_cutoff')::int = 4
                         and s = 'ZZT-SV-01@90,ZZT-SV-02@66,ZZT-SV-03@65' and (r->>'vps_cutoff')::numeric = 7.4 and r->'vps_anchors' = curve
                         and not (r->>'applied')::boolean);
    r := pg_temp.call_as(adm, pg_temp.rpc('vsat_select_for_pi', jsonb_build_object('exam_date_id', d, 'percentile', 60, 'apply', true, 'expected_count', 6)));
    t_name := t_name || text 'D apply at 60: 6 moved (59.5 counts as 60), 40 stays; reason says VPS ≥ 7.40';
    select h.reason into s from public.vsat_stage_history h where h.application_id = 'ZZT-SV-06' and h.to_stage = 'vsat_cleared' order by h.id desc limit 1;
    t_det := t_det || format('%s moved · %s · %s', r->>'moved', pg_temp.stage('ZZT-SV-07'), s);
    t_pass := t_pass || ((r->>'moved')::int = 6 and pg_temp.stage('ZZT-SV-06') = 'vsat_cleared:active' and pg_temp.stage('ZZT-SV-07') = 'exam_taken:active'
                         and s = 'Selected for PI · ZZTEST VSAT-SV · percentile ≥ 60 (VPS ≥ 7.40)');
    t_name := t_name || text 'D the VSAT now has cut-off 7.4 and the curve 0→0, 60→7.4, 100→9.8';
    select format('%s · %s', d0.cleared_vps_cutoff, d0.vps_anchors) into s from public.vsat_exam_dates d0 where d0.id = d;
    t_det := t_det || s;
    t_pass := t_pass || ((select d0.cleared_vps_cutoff = 7.4 and d0.vps_anchors = '[{"percentile":0,"vps":0},{"percentile":60,"vps":7.4},{"percentile":100,"vps":9.8}]'::jsonb
                            from public.vsat_exam_dates d0 where d0.id = d));
    t_name := t_name || text 'D VPS follows the new curve: 60 → 7.4, 59.5 → 7.4, 90 → 9.2, 40 → 4.93';
    t_det := t_det || format('%s %s %s %s', public.vsat__vps_calculated(null, 60, d), public.vsat__vps_calculated(null, 59.5, d),
                             public.vsat__vps_calculated(null, 90, d), public.vsat__vps_calculated(null, 40, d));
    t_pass := t_pass || (public.vsat__vps_calculated(null, 60, d) = 7.4 and public.vsat__vps_calculated(null, 59.5, d) = 7.4
                         and public.vsat__vps_calculated(null, 90, d) = 9.2 and public.vsat__vps_calculated(null, 40, d) = 4.93);
    select count(*) into n from public.vsat_settings_audit a
     where a.target = d::text and a.area = 'vsat' and a.user_id = adm and a.after->>'source' = 'select_for_pi'
       and a.after->'vps_anchors' = '[{"percentile":0,"vps":0},{"percentile":60,"vps":7.4},{"percentile":100,"vps":9.8}]'::jsonb
       and a.before->'vps_anchors' = curve and (a.after->>'cleared_vps_cutoff')::numeric = 7.4;
    t_name := t_name || text 'D the change is audited with the curve before and after'; t_det := t_det || n::text; t_pass := t_pass || (n = 1);
    r := pg_temp.call_as(adm, pg_temp.rpc('vsat_select_for_pi', jsonb_build_object('exam_date_id', d, 'percentile', 60, 'apply', true)));
    select count(*) into n from public.vsat_settings_audit a where a.target = d::text and a.area = 'vsat' and a.after->>'source' = 'select_for_pi';
    t_name := t_name || text 'D running it again at 60 changes nothing and writes no second audit row';
    t_det := t_det || format('%s moved · %s audit', r->>'moved', n); t_pass := t_pass || ((r->>'moved')::int = 0 and n = 1);

    perform pg_temp.mk_taker('ZZT-SV-11', d_def, 70, 'Male', 'pune');
    r := pg_temp.call_as(adm, pg_temp.rpc('vsat_select_for_pi', jsonb_build_object('exam_date_id', d_def, 'percentile', 55, 'apply', true)));
    t_name := t_name || text 'D a VSAT with no curve gets one built from the Exam Center default (55 → 7.4)';
    select format('%s · %s', d0.cleared_vps_cutoff, d0.vps_anchors) into s from public.vsat_exam_dates d0 where d0.id = d_def; t_det := t_det || s;
    t_pass := t_pass || ((select d0.cleared_vps_cutoff = 7.4 and d0.vps_anchors = '[{"percentile":0,"vps":0},{"percentile":55,"vps":7.4},{"percentile":100,"vps":9.8}]'::jsonb
                            from public.vsat_exam_dates d0 where d0.id = d_def)
                         and (select s0.vps_anchors from public.vsat_exam_settings s0 order by s0.id limit 1) = curve);
    perform pg_temp.mk_taker('ZZT-SV-21', d_four, 70, 'Male', 'pune');
    r := pg_temp.call_as(adm, pg_temp.rpc('vsat_select_for_pi', jsonb_build_object('exam_date_id', d_four, 'percentile', 60, 'apply', true)));
    t_name := t_name || text 'D a 4-anchor curve is kept; cut-off = its VPS at 60 (old behaviour)';
    select format('%s · %s', d0.cleared_vps_cutoff, d0.vps_anchors) into s from public.vsat_exam_dates d0 where d0.id = d_four; t_det := t_det || s;
    t_pass := t_pass || ((select d0.cleared_vps_cutoff = public.vsat_calc_vps(60, four) and d0.vps_anchors = four from public.vsat_exam_dates d0 where d0.id = d_four));

    -- ════ E. analysis ════
    perform pg_temp.mk_taker('ZZT-SV-31', d_an, 19.5, 'Male', 'pune');      -- → 20: slab 20–40
    perform pg_temp.mk_taker('ZZT-SV-32', d_an, 39.5, 'Female', 'pune');    -- → 40: slab 40–60
    perform pg_temp.mk_taker('ZZT-SV-33', d_an, 70.5, 'Male', 'gurugram');  -- → 70: not > 70
    perform pg_temp.mk_taker('ZZT-SV-34', d_an, 70.75, 'Male', 'gurugram'); -- → 71: > 70
    perform pg_temp.mk_taker('ZZT-SV-35', d_an, 79.5, 'Female', 'gurugram');-- → 80: slab 80+
    perform pg_temp.mk_taker('ZZT-SV-36', d_an, 34.5, 'Male', 'pune');      -- → 34: below 35
    r := pg_temp.call_as(adm, pg_temp.rpc('vsat_exam_analysis', jsonb_build_object('exam_date_ids', jsonb_build_array(d_an), 'percentile', 35)));
    t_name := t_name || text 'E slabs on the rounded percentile: 0 / 2 / 1 / 2 / 1 (19.5 → 20, 39.5 → 40, 79.5 → 80); > 70 = 2 (70.5 → 70 is not); average on the unrounded % (52.38)';
    t_det := t_det || format('%s · >70 %s · avg %s', r->'slabs', r->>'above_70', r->>'avg_percentage');
    t_pass := t_pass || ((select array_agg((e->>'n')::int order by o) from jsonb_array_elements(r->'slabs') with ordinality a(e, o)) = array[0, 2, 1, 2, 1]
                         and (r->>'above_70')::int = 2 and (r->>'avg_percentage')::numeric = 52.38);
    t_name := t_name || text 'E at 35: 4 at or above (34.5 → 34 and 19.5 → 20 are not); the cut-off VPS is 7.4';
    t_det := t_det || (r->'cutoff')::text;
    t_pass := t_pass || ((r->'cutoff'->>'total')::int = 4 and (r->'cutoff'->>'vps')::numeric = 7.4);

    -- ════ G. grants ════
    t_name := t_name || text 'G helpers: no browser role can run them; empty search_path; immutable';
    select string_agg(p.proname, ',') into s from pg_proc p join pg_namespace ns on ns.oid = p.pronamespace
     where ns.nspname = 'public' and p.proname in ('vsat__sheet_pctl', 'vsat__cut_curve')
       and (has_function_privilege('authenticated', p.oid, 'execute') or has_function_privilege('anon', p.oid, 'execute')
            or p.proconfig is distinct from array['search_path=""'] or p.provolatile <> 'i');
    select count(*) into n from pg_proc p join pg_namespace ns on ns.oid = p.pronamespace
     where ns.nspname = 'public' and p.proname in ('vsat__sheet_pctl', 'vsat__cut_curve');
    t_det := t_det || (coalesce(s, 'all ok') || ' n=' || n); t_pass := t_pass || (s is null and n = 2);
    t_name := t_name || text 'G the patched RPCs (below_cutoff where present): authenticated only, security definer, empty search_path; vps_calculated private';
    select string_agg(p.proname, ',') into s from pg_proc p join pg_namespace ns on ns.oid = p.pronamespace
     where ns.nspname = 'public' and (
           (p.proname in ('vsat_exam_analysis', 'vsat_select_for_pi', 'vsat_exam_below_cutoff')
            and not (has_function_privilege('authenticated', p.oid, 'execute') and not has_function_privilege('anon', p.oid, 'execute')
                     and p.prosecdef and p.proconfig = array['search_path=""']))
        or (p.proname = 'vsat__vps_calculated'
            and (has_function_privilege('authenticated', p.oid, 'execute') or has_function_privilege('anon', p.oid, 'execute')
                 or p.proconfig is distinct from array['search_path=""'])));
    t_det := t_det || coalesce(s, 'all ok'); t_pass := t_pass || (s is null);

    -- ════ H. the bodies are the sheet's ════
    t_name := t_name || text 'H bodies: vps_calculated + select_for_pi = 0195''s; analysis = 0203''s (0135 body) or 0195''s (Phase 2); helpers = 0195''s';
    select string_agg(p.proname || '=' || md5(pg_get_functiondef(p.oid)), ' ' order by p.proname) into s
      from pg_proc p join pg_namespace ns on ns.oid = p.pronamespace
     where ns.nspname = 'public' and p.proname in ('vsat__vps_calculated', 'vsat_select_for_pi', 'vsat_exam_analysis', 'vsat__sheet_pctl', 'vsat__cut_curve');
    t_det := t_det || s;
    t_pass := t_pass || (md5(pg_get_functiondef('public.vsat__vps_calculated(numeric, numeric, uuid)'::regprocedure)) = '3d2ebfd53506f4d4fda278ea62a6412e'
                         and md5(pg_get_functiondef('public.vsat_select_for_pi(jsonb)'::regprocedure)) = '23c41963f1a89744c1d671420f9ecd14'
                         and md5(pg_get_functiondef('public.vsat_exam_analysis(jsonb)'::regprocedure)) in ('aaff284f0cc96b851600fadb7f37d291', 'd5d247957ee74ec3896a8e4fc680dab9')
                         and md5(pg_get_functiondef('public.vsat__sheet_pctl(numeric)'::regprocedure)) = '165fdf0f9690118ba9d5c2173f3ad5cb'
                         and md5(pg_get_functiondef('public.vsat__cut_curve(numeric, jsonb)'::regprocedure)) = '1707208d536905ac607aad42fa61ac6a');

    raise exception using errcode = 'ZDONE';
  exception when sqlstate 'ZDONE' then null;
  end;

  return query select x2.n, x2.p, x2.d from unnest(t_name, t_pass, t_det) as x2(n, p, d);
end $$;

select test, coalesce(pass, false) as pass, detail from pg_temp.run_vsat_sheet_vps_prod_tests();
