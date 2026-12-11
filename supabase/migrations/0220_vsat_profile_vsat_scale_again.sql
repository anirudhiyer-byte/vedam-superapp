-- 0220 · Release A: the AI profile's VSAT score with its real maximum, again after 0173 / 0191 — STAGING FIRST
--
-- 0218 (production and staging, 10 Dec 2026) made the profile analyser send "101 out of 200" and each section with its
-- maximum, instead of "correct answers out of 50". Release A's 0173 and 0191 restate the profile functions
-- (vsat_profile_start, then vsat__profile_fields) with the old lines, and 0218 cannot run again (it is in production's
-- history). 0220 makes the same two changes on whichever function holds the old lines:
--   field 21  "VSAT Score (marks obtained, out of the maximum marks)"  →  "101 out of 200"
--   field 23  "VSAT section marks (each out of its section maximum)"   →  "Maths: 35 out of 100; …" (vsat__profile_sections)
-- A function that already has 0218's (or 0220's) lines is left alone — so on staging and on production before Release A
-- this changes nothing. Both old lines must occur exactly once in a function it patches, otherwise nothing is applied.
-- The new lines carry a "0220" mark, so the rollback takes out only what 0220 put in (never 0218's lines).
-- vsat__profile_sections is restated word for word as 0218 wrote it (same md5), so 0220 also works where 0218 never ran.
-- Order in Release A: after 0191. Security: the helper stays closed to browsers; patched functions keep their grants.
-- Rollback: supabase/rollback/0220_vsat_profile_vsat_scale_again_down.sql
-- Tests:    supabase/tests/vsat_profile_vsat_scale_again.test.sql

-- ═════════════ 1. the helper, exactly as 0218 wrote it ═════════════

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

-- ═════════════ 2. the two field lines (patched in place where the old ones are) ═════════════

create or replace function pg_temp.vsat_0220_patch(p_fn text, p_old text[], p_new text[], p_done text[])
returns text language plpgsql as $$
declare fn regprocedure := to_regprocedure(p_fn); d text; m text; i int; n int;
begin
  if fn is null then return format('%s: not here, skipped', p_fn); end if;
  d := pg_get_functiondef(fn);
  m := md5(d);
  if position(p_old[1] in d) = 0 and position(p_old[2] in d) = 0 then
    if (position(p_done[1] in d) > 0 and position(p_done[2] in d) > 0) or (position(p_new[1] in d) > 0 and position(p_new[2] in d) > 0) then
      return format('%s: already shows the real maximums (md5 %s), left alone', p_fn, m);
    end if;
    return format('%s: has no VSAT score fields, left alone', p_fn);
  end if;
  for i in 1 .. 2 loop
    n := (length(d) - length(replace(d, p_old[i], ''))) / length(p_old[i]);
    if n <> 1 then raise exception '0220: % (md5 %) — line % found % times (must be once)', p_fn, m, i, n; end if;
    d := replace(d, p_old[i], p_new[i]);
  end loop;
  execute d;
  return format('%s: patched (md5 %s → %s)', p_fn, m, md5(pg_get_functiondef(fn)));
end $$;

do $fields$
declare
  old_l text[] := array[$o$(21, 'VSAT Obtained Score (correct answers out of 50)', am.exam_obtained_marks::text),$o$, $o$(23, 'VSAT section scores and time taken', case when am.exam_sections is not null and am.exam_sections::text not in ('null', '{}', '[]') then am.exam_sections::text end),$o$];
  new_l text[] := array[$n$(21, 'VSAT Score (marks obtained, out of the maximum marks)', /* 0220 */ case when am.exam_obtained_marks is null then null when am.exam_max_marks > 0 then trim_scale(am.exam_obtained_marks)::text || ' out of ' || trim_scale(am.exam_max_marks)::text else am.exam_obtained_marks::text end),$n$, $n$(23, 'VSAT section marks (each out of its section maximum)', /* 0220 */ public.vsat__profile_sections(am.application_id)),$n$];
  done_l text[] := array[$d$(21, 'VSAT Score (marks obtained, out of the maximum marks)', case when am.exam_obtained_marks is null then null when am.exam_max_marks > 0 then trim_scale(am.exam_obtained_marks)::text || ' out of ' || trim_scale(am.exam_max_marks)::text else am.exam_obtained_marks::text end),$d$, $d$(23, 'VSAT section marks (each out of its section maximum)', public.vsat__profile_sections(am.application_id)),$d$];   -- 0218's lines
  left_old int;
begin
  raise notice '%', pg_temp.vsat_0220_patch('public.vsat__profile_fields(text)', old_l, new_l, done_l);
  raise notice '%', pg_temp.vsat_0220_patch('public.vsat_profile_start(text)', old_l, new_l, done_l);
  select count(*) into left_old from pg_proc p
   where p.pronamespace = 'public'::regnamespace and p.prokind = 'f'
     and pg_get_functiondef(p.oid) like '%VSAT Obtained Score (correct answers out of 50)%';
  if left_old > 0 then raise exception '0220: % function(s) still send the old "out of 50" label', left_old; end if;
  if not exists (select 1 from pg_proc p where p.pronamespace = 'public'::regnamespace and p.prokind = 'f'
                    and pg_get_functiondef(p.oid) like '%VSAT Score (marks obtained, out of the maximum marks)%') then
    raise exception '0220: no profile field function found with the VSAT score';
  end if;
end $fields$;

drop function pg_temp.vsat_0220_patch(text, text[], text[], text[]);
