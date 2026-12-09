-- 0212 VSAT student drawer: section-wise marks and the time taken in the VSAT exam (STAGING FIRST)
--
-- Owner's request (9 Dec 2026): when a counsellor (or anyone who can open the student) opens the profile, the "VSAT exam"
-- section must also show the section-wise marks and the time taken to complete the exam.
--
--   vsat_student_exam_detail(p_application_id)  read-only, same access as the drawer (vsat__can_view: VSAT managers and
--   the student's assigned interviewer / counsellor). Returns
--     { "time_taken": "HH:MM:SS" | null,
--       "sections":   [ { "name": <section>, "marks": <obtained>, "max": <section maximum or null> }, ... ] }
--   - time_taken: end − start of the latest real (not mock) Wheebox result that has both times (OVERALL.test_start_time /
--     test_end_time, "YYYY-MM-DD HH:MM:SS"), the same rule as the VSAT Exam table's "Time taken" column (0172).
--   - sections: the marks saved on the application (exam_sections, what the grid shows), in the exam's order, with each
--     section's maximum from the latest real result's SECTIONWISE (maximumMarkInSection). A section found only in
--     SECTIONWISE uses its markObtainInSection. Only plain numbers / text are returned as marks.
--   - Wheebox may send OVERALL and SECTIONWISE in separate hits, and a pulled result is wrapped as {result: [{...}]};
--     both are handled.
--   vsat_student is NOT changed (its body differs between staging and production; the drawer calls this next to it, like
--   vsat_student_comms), so a failure here never blocks the drawer.
--
-- Index vsat_exam_results_app_idx: the same index 0172 creates on staging (create if not exists = no change there); on
-- production it makes the per-student lookup an index read. The rollback leaves it (0172 owns it on staging).
--
-- Security: SECURITY DEFINER, search_path '', STABLE (no writes), access checked inside, revoked from public / anon,
-- granted to authenticated. Nothing new is exposed: the drawer already returns exam_sections to the same people.
-- Rollback: supabase/rollback/0212_vsat_student_exam_detail_down.sql
-- Tests:    supabase/tests/vsat_student_exam_detail.test.sql

create index if not exists vsat_exam_results_app_idx on public.vsat_exam_results (application_id, is_mock, received_at desc);

create or replace function public.vsat_student_exam_detail(p_application_id text)
returns jsonb language plpgsql stable security definer set search_path to '' as $$
declare
  v_sections jsonb; v_sw jsonb; v_time text; v_list jsonb;
  c_ts constant text := '^\d{4}-\d{2}-\d{2} \d{2}:\d{2}:\d{2}$';
begin
  if auth.uid() is null then raise exception 'NOT_SIGNED_IN' using errcode = '42501'; end if;
  if p_application_id is null or char_length(p_application_id) not between 1 and 64 then
    raise exception 'BAD_VALUE: application_id' using errcode = '22023';
  end if;
  if not public.vsat__can_view(p_application_id) then raise exception 'FORBIDDEN' using errcode = '42501'; end if;

  select am.exam_sections into v_sections from public.application_manager am where am.application_id = p_application_id;

  -- the latest real result that has a start and end time (a time that is not a real date, e.g. month 13, gives null)
  begin
    select case when t.e >= t.s then to_char(t.e - t.s, 'HH24:MI:SS') end into v_time
      from (select btrim(ov.o->>'test_start_time')::timestamp s, btrim(ov.o->>'test_end_time')::timestamp e
              from public.vsat_exam_results x
             cross join lateral (select case when jsonb_typeof(x.raw->'result') = 'array' then x.raw->'result'->0 else x.raw end r) rt
             cross join lateral (select rt.r->'OVERALL' o) ov
             where x.application_id = p_application_id and not x.is_mock and jsonb_typeof(ov.o) = 'object'
               and btrim(coalesce(ov.o->>'test_start_time', '')) ~ c_ts and btrim(coalesce(ov.o->>'test_end_time', '')) ~ c_ts
             order by x.received_at desc nulls last
             limit 1) t;
  exception when datetime_field_overflow or invalid_datetime_format then
    v_time := null;
  end;

  -- the latest real result that has the section list
  select sw.a into v_sw
    from public.vsat_exam_results x
   cross join lateral (select case when jsonb_typeof(x.raw->'result') = 'array' then x.raw->'result'->0 else x.raw end r) rt
   cross join lateral (select rt.r->'SECTIONWISE' a) sw
   where x.application_id = p_application_id and not x.is_mock and jsonb_typeof(sw.a) = 'array'
   order by x.received_at desc nulls last
   limit 1;

  select coalesce(jsonb_agg(jsonb_build_object('name', q.name, 'marks', q.marks, 'max', q.mx) order by q.ord, q.name), '[]'::jsonb)
    into v_list
    from (select coalesce(s.name, es.key) name,
                 case when jsonb_typeof(es.value) in ('number', 'string') then es.value
                      when es.key is null and jsonb_typeof(s.mark) in ('number', 'string') then s.mark end marks,
                 case when jsonb_typeof(s.mx) in ('number', 'string') then s.mx end mx,
                 coalesce(s.ord, 1000000) ord
            from (select btrim(w.e->>'sectionName') name, w.e->'markObtainInSection' mark, w.e->'maximumMarkInSection' mx, w.o ord
                    from jsonb_array_elements(coalesce(v_sw, '[]'::jsonb)) with ordinality w(e, o)
                   where jsonb_typeof(w.e) = 'object' and btrim(coalesce(w.e->>'sectionName', '')) <> '') s
            full join (select * from jsonb_each(case when jsonb_typeof(v_sections) = 'object' then v_sections else '{}'::jsonb end)) es
              on es.key = s.name) q;

  return jsonb_build_object('time_taken', v_time, 'sections', v_list);
end;
$$;
revoke all on function public.vsat_student_exam_detail(text) from public, anon;
grant execute on function public.vsat_student_exam_detail(text) to authenticated, service_role;
