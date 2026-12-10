-- 0218 · VSAT profile analyser: the VSAT score and section marks with their real maximums — STAGING FIRST
--
-- Problem (10 Dec 2026, Joyjeet's counselling profile): the AI wrote "the score is recorded as 101 out of 50, which is
-- impossible". The student data said "VSAT Obtained Score (correct answers out of 50)" — the old 50-question VSAT — but
-- the current VSAT is in marks out of 200 (101 / 200 = 50.5 %, sections 35 + 35 + 31). The data was right; the label was not.
--
-- Change (the AI's student data only; nothing stored changes):
--   field 21  "VSAT Score (marks obtained, out of the maximum marks)"  →  "101 out of 200" (exam_obtained_marks out of
--             exam_max_marks; just the marks when the maximum is unknown)
--   field 23  "VSAT section marks (each out of its section maximum)"   →  "Maths: 35 out of 80; Logical Reasoning: …"
--             the marks saved on the application (exam_sections), each with its maximum from the student's latest real
--             (not mock) Wheebox result (SECTIONWISE maximumMarkInSection, as the drawer shows since 0212), in the exam's
--             order; a section without a known maximum shows its marks only. Before: the raw exam_sections JSON.
--   vsat__profile_sections(app)  NEW · private helper for field 23 (closed to browsers).
-- The field list lives in vsat__profile_fields (staging, 0191) or inline in vsat_profile_start (production, 0085). Each of
-- the two that holds the old lines is patched in place: both lines must occur exactly once in it, otherwise nothing is
-- applied. At the end no function may still hold the old "out of 50" label. Running this file again changes nothing.
-- The AI instructions get the matching rule in src/lib/vsat/profile-prompt.ts (same release).
--
-- Release A note: 0173 / 0191 restate these functions with the old lines, so 0218 runs after them (it is numbered after).
-- Security: the helper is SECURITY DEFINER, search_path '', STABLE (no writes), revoked from public / anon / authenticated.
-- The patched functions keep their grants (create or replace).
-- Rollback: supabase/rollback/0218_vsat_profile_vsat_scale_down.sql
-- Tests:    supabase/tests/vsat_profile_vsat_scale.test.sql

-- ═════════════ 1. section marks with their maximums (private) ═════════════

create or replace function public.vsat__profile_sections(p_app text)
returns text language sql stable security definer set search_path to '' as $$
  with es as (
    -- the section marks saved on the application (what the tables and the drawer show)
    select e.key, btrim(e.value #>> '{}') val
      from public.application_manager am
     cross join lateral jsonb_each(case when jsonb_typeof(am.exam_sections) = 'object' then am.exam_sections else '{}'::jsonb end) e
     where am.application_id = p_app and jsonb_typeof(e.value) in ('number', 'string') and btrim(e.value #>> '{}') <> ''
  ), sw as (
    -- the latest real result that has the section list (a pulled result is wrapped as {result: [{...}]})
    select s.a
      from public.vsat_exam_results x
     cross join lateral (select case when jsonb_typeof(x.raw->'result') = 'array' then x.raw->'result'->0 else x.raw end r) rt
     cross join lateral (select rt.r->'SECTIONWISE' a) s
     where x.application_id = p_app and not x.is_mock and jsonb_typeof(s.a) = 'array'
     order by x.received_at desc nulls last
     limit 1
  ), mx as (
    select distinct on (btrim(w.e->>'sectionName')) btrim(w.e->>'sectionName') name, btrim(w.e->>'maximumMarkInSection') mx, w.o ord
      from sw cross join lateral jsonb_array_elements(sw.a) with ordinality w(e, o)
     where jsonb_typeof(w.e) = 'object' and btrim(coalesce(w.e->>'sectionName', '')) <> ''
     order by btrim(w.e->>'sectionName'), w.o
  )
  select string_agg(es.key || ': ' || regexp_replace(es.val, '\.0+$', '')
                    || case when mx.mx ~ '^\d+(\.\d+)?$' then ' out of ' || regexp_replace(mx.mx, '\.0+$', '') else '' end,
                    '; ' order by coalesce(mx.ord, 1000000), es.key)
    from es left join mx on mx.name = es.key
$$;
revoke all on function public.vsat__profile_sections(text) from public, anon, authenticated;

-- ═════════════ 2. the two field lines (patched in place) ═════════════

create or replace function pg_temp.vsat_0218_patch(p_fn text, p_pairs text[][])
returns text language plpgsql as $$
declare fn regprocedure := to_regprocedure(p_fn); d text; m text; i int; n int; hits int := 0;
begin
  if fn is null then return format('%s: not here, skipped', p_fn); end if;
  d := pg_get_functiondef(fn);
  m := md5(d);
  for i in 1 .. array_length(p_pairs, 1) loop
    if position(p_pairs[i][1] in d) > 0 then hits := hits + 1; end if;
  end loop;
  if hits = 0 then
    if position(p_pairs[1][2] in d) > 0 and position(p_pairs[2][2] in d) > 0 then
      return format('%s: already shows the real maximums (md5 %s), left alone', p_fn, m);
    end if;
    return format('%s: has no VSAT score fields, left alone', p_fn);
  end if;
  for i in 1 .. array_length(p_pairs, 1) loop
    n := (length(d) - length(replace(d, p_pairs[i][1], ''))) / length(p_pairs[i][1]);
    if n <> 1 then raise exception '0218: % (md5 %) — line % found % times (must be once)', p_fn, m, i, n; end if;
    d := replace(d, p_pairs[i][1], p_pairs[i][2]);
  end loop;
  execute d;
  return format('%s: patched (md5 %s → %s)', p_fn, m, md5(pg_get_functiondef(fn)));
end $$;

do $fields$
declare
  pairs text[][] := array[
    array[$o$(21, 'VSAT Obtained Score (correct answers out of 50)', am.exam_obtained_marks::text),$o$,
          $n$(21, 'VSAT Score (marks obtained, out of the maximum marks)', case when am.exam_obtained_marks is null then null when am.exam_max_marks > 0 then trim_scale(am.exam_obtained_marks)::text || ' out of ' || trim_scale(am.exam_max_marks)::text else am.exam_obtained_marks::text end),$n$],
    array[$o$(23, 'VSAT section scores and time taken', case when am.exam_sections is not null and am.exam_sections::text not in ('null', '{}', '[]') then am.exam_sections::text end),$o$,
          $n$(23, 'VSAT section marks (each out of its section maximum)', public.vsat__profile_sections(am.application_id)),$n$]];
  left_old int;
begin
  raise notice '%', pg_temp.vsat_0218_patch('public.vsat__profile_fields(text)', pairs);
  raise notice '%', pg_temp.vsat_0218_patch('public.vsat_profile_start(text)', pairs);
  select count(*) into left_old from pg_proc p
   where p.pronamespace = 'public'::regnamespace and p.prokind = 'f'
     and pg_get_functiondef(p.oid) like '%VSAT Obtained Score (correct answers out of 50)%';
  if left_old > 0 then raise exception '0218: % function(s) still send the old "out of 50" label', left_old; end if;
  if not exists (select 1 from pg_proc p where p.pronamespace = 'public'::regnamespace and p.prokind = 'f'
                    and pg_get_functiondef(p.oid) like '%VSAT Score (marks obtained, out of the maximum marks)%') then
    raise exception '0218: no profile field function found to patch';
  end if;
end $fields$;

drop function pg_temp.vsat_0218_patch(text, text[][]);
