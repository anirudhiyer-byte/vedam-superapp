-- Tests for migration 0221 (STAGING ONLY): the new scholarship slab (sir's sheet, 10 Dec 2026) is the default for both
-- campuses; scores land in the right category and bucket; the JEE floor and the +10 bonus did not change; a VSAT's own set,
-- the row ids and saved counselling forms are not touched; the rollback puts the old sheets back; both refuse a slab that was
-- changed by hand.
--
-- How to run: paste this whole file into the staging SQL editor, or run it through the Supabase MCP, AFTER 0221 is applied.
-- The last statement returns one row per test: test | pass | detail. Everything is rolled back at the end (private error
-- code). The texts of 0221 and its rollback below are copied from the files when this file was made (copy them again when
-- one changes). No student data is written.

create or replace function pg_temp.slab(p_campus text)
returns text language sql stable as $$
  select string_agg(format('%s:%s-%s/%s/%s-%s', b.category, trim_scale(b.min_score), trim_scale(b.max_score), b.steps,
                           trim_scale(b.min_award), trim_scale(b.max_award)), ' ' order by b.category)
    from public.vsat_scholarship_bands b where b.exam_date_id is null and b.campus = p_campus
$$;

-- category and bucket % of a score under the default set (same lookup as vsat_calc_scholarship)
create or replace function pg_temp.cat_pct(p_campus text, p_score numeric)
returns text language sql stable as $$
  select b.category || '/' || public.vsat_calc_auto_step(p_score, b.min_score, b.max_score, b.steps, b.min_award, b.max_award)
    from public.vsat_scholarship_bands b
   where b.exam_date_id is null and b.campus = p_campus
     and p_score >= b.min_score and (p_score < b.max_score or (b.category = 1 and p_score <= b.max_score))
   order by b.category limit 1
$$;

create or replace function pg_temp.run_vsat_0221_tests()
returns table (test text, pass boolean, detail text) language plpgsql as $tst$
declare
  t_name text[] := '{}'; t_pass boolean[] := '{}'; t_det text[] := '{}';
  v_new  constant text := '1:95-100/3/50-60 2:90-95/3/40-50 3:85-90/3/35-45 4:80-85/2/30-35 5:75-80/2/25-30 6:70-75/2/20-25 7:65-70/3/10-20 8:0-65/2/5-10';
  v_pune constant text := '1:95-100/3/90-100 2:90-95/3/75-85 3:85-90/3/60-70 4:80-85/2/50-55 5:75-80/2/35-45 6:70-75/2/30-35 7:65-70/3/15-25 8:0-65/2/5-10';
  v_ggn  constant text := '1:95-100/2/95-100 2:90-95/2/85-90 3:85-90/2/75-80 4:80-85/2/65-70 5:75-80/2/55-60 6:70-75/2/45-50 7:65-70/3/30-40 8:0-65/5/5-25';
  mig constant text := $MIG0221$-- 0221 · VSAT scholarship: the new slab for both campuses (Pune and Gurugram) — staging first.
--
-- Sir's master sheet ("VSAT-14 Mastersheet 26", tab "Buckets Pune", columns J–O, shared 10 Dec 2026) holds the new slab,
-- and the owner said it is now the slab for both campuses:
--
--   category   score (overall %)   buckets   award
--   1          95–100              3         50–60 %
--   2          90–95               3         40–50 %
--   3          85–90               3         35–45 %
--   4          80–85               2         30–35 %
--   5          75–80               2         25–30 %
--   6          70–75               2         20–25 %
--   7          65–70               3         10–20 %
--   8          0–65                2          5–10 %
--
-- The score ranges stay as they were. The award ranges change for both campuses, and Gurugram's bucket counts change (now
-- the same as Pune's). Every category keeps the Buckets page rule (0188): 5 points per bucket.
--
-- Owner's decisions (10 Dec 2026): everyone not counselled yet gets the new slab (the default set changes now); counselling
-- forms already saved and offers already sent keep the % they were saved with; the JEE floor and the +10 achievements bonus
-- do not change; a VSAT with its own set is not touched.
--
-- Data only: the default set (exam_date_id is null) of each campus, row by row (row ids kept). A campus is changed only
-- while its default set is exactly the old sheet ("Buckets Pune" A–F with 0187's category 3, or "Buckets GGN"). One that
-- already has the new slab is skipped, so running this again changes nothing. Anything else stops the migration: someone
-- changed the slab by hand, so look first.
--
-- No settings-audit row: that log needs a signed-in admin (user_id not null); this file is the record (as 0187).
--
-- Rollback: supabase/rollback/0221_vsat_scholarship_slab_dec2026_down.sql
-- Tests:    supabase/tests/vsat_scholarship_slab_dec2026.test.sql

do $m$
declare
  v_new  constant text := '1:95-100/3/50-60 2:90-95/3/40-50 3:85-90/3/35-45 4:80-85/2/30-35 5:75-80/2/25-30 6:70-75/2/20-25 7:65-70/3/10-20 8:0-65/2/5-10';
  v_pune constant text := '1:95-100/3/90-100 2:90-95/3/75-85 3:85-90/3/60-70 4:80-85/2/50-55 5:75-80/2/35-45 6:70-75/2/30-35 7:65-70/3/15-25 8:0-65/2/5-10';
  v_ggn  constant text := '1:95-100/2/95-100 2:90-95/2/85-90 3:85-90/2/75-80 4:80-85/2/65-70 5:75-80/2/55-60 6:70-75/2/45-50 7:65-70/3/30-40 8:0-65/5/5-25';
  c text; v_have text; n int;
begin
  foreach c in array array['pune', 'gurugram'] loop
    select string_agg(format('%s:%s-%s/%s/%s-%s', b.category, trim_scale(b.min_score), trim_scale(b.max_score), b.steps,
                             trim_scale(b.min_award), trim_scale(b.max_award)), ' ' order by b.category)
      into v_have
      from public.vsat_scholarship_bands b where b.exam_date_id is null and b.campus = c;

    if v_have = v_new then
      raise notice '0221: % already has the new slab — skipped', c;
      continue;
    end if;
    if v_have is distinct from (case c when 'pune' then v_pune else v_ggn end) then
      raise exception '0221: the default % slab is not the old sheet (changed by hand?) — check it first. Now: %', c, coalesce(v_have, '(none)')
        using errcode = 'P0001';
    end if;

    update public.vsat_scholarship_bands b
       set steps = s.steps, min_award = s.min_award, max_award = s.max_award
      from (values (1, 95, 100, 3, 50, 60), (2, 90, 95, 3, 40, 50), (3, 85, 90, 3, 35, 45), (4, 80, 85, 2, 30, 35),
                   (5, 75, 80, 2, 25, 30), (6, 70, 75, 2, 20, 25), (7, 65, 70, 3, 10, 20), (8, 0, 65, 2, 5, 10))
           s(category, min_score, max_score, steps, min_award, max_award)
     where b.exam_date_id is null and b.campus = c and b.category = s.category
       and b.min_score = s.min_score and b.max_score = s.max_score;
    get diagnostics n = row_count;
    if n <> 8 then raise exception '0221: % — % of 8 categories changed', c, n using errcode = 'P0001'; end if;
  end loop;
end $m$;
$MIG0221$;
  rb  constant text := $RB0221$-- Rollback of 0221 · VSAT scholarship: puts the old default slab back for both campuses (staging first).
--
-- Pune gets sir's old "Buckets Pune" sheet (A–F, with 0187's category 3 = 60–70 %), Gurugram the old "Buckets GGN" sheet.
-- A campus is changed only while its default set is exactly 0221's new slab; one that already has the old sheet is
-- skipped (running this again changes nothing); anything else stops (changed by hand — look first). A VSAT's own set is
-- not touched. Counselling forms saved and offers sent while 0221 was in keep the % they were saved with.

do $r$
declare
  v_new  constant text := '1:95-100/3/50-60 2:90-95/3/40-50 3:85-90/3/35-45 4:80-85/2/30-35 5:75-80/2/25-30 6:70-75/2/20-25 7:65-70/3/10-20 8:0-65/2/5-10';
  v_pune constant text := '1:95-100/3/90-100 2:90-95/3/75-85 3:85-90/3/60-70 4:80-85/2/50-55 5:75-80/2/35-45 6:70-75/2/30-35 7:65-70/3/15-25 8:0-65/2/5-10';
  v_ggn  constant text := '1:95-100/2/95-100 2:90-95/2/85-90 3:85-90/2/75-80 4:80-85/2/65-70 5:75-80/2/55-60 6:70-75/2/45-50 7:65-70/3/30-40 8:0-65/5/5-25';
  c text; v_have text; n int;
begin
  foreach c in array array['pune', 'gurugram'] loop
    select string_agg(format('%s:%s-%s/%s/%s-%s', b.category, trim_scale(b.min_score), trim_scale(b.max_score), b.steps,
                             trim_scale(b.min_award), trim_scale(b.max_award)), ' ' order by b.category)
      into v_have
      from public.vsat_scholarship_bands b where b.exam_date_id is null and b.campus = c;

    if v_have = (case c when 'pune' then v_pune else v_ggn end) then
      raise notice '0221 rollback: % already has the old slab — skipped', c;
      continue;
    end if;
    if v_have is distinct from v_new then
      raise exception '0221 rollback: the default % slab is not 0221''s new slab (changed by hand?) — check it first. Now: %', c, coalesce(v_have, '(none)')
        using errcode = 'P0001';
    end if;

    update public.vsat_scholarship_bands b
       set steps = s.steps, min_award = s.min_award, max_award = s.max_award
      from (values ('pune', 1, 95, 100, 3, 90, 100), ('pune', 2, 90, 95, 3, 75, 85), ('pune', 3, 85, 90, 3, 60, 70),
                   ('pune', 4, 80, 85, 2, 50, 55), ('pune', 5, 75, 80, 2, 35, 45), ('pune', 6, 70, 75, 2, 30, 35),
                   ('pune', 7, 65, 70, 3, 15, 25), ('pune', 8, 0, 65, 2, 5, 10),
                   ('gurugram', 1, 95, 100, 2, 95, 100), ('gurugram', 2, 90, 95, 2, 85, 90), ('gurugram', 3, 85, 90, 2, 75, 80),
                   ('gurugram', 4, 80, 85, 2, 65, 70), ('gurugram', 5, 75, 80, 2, 55, 60), ('gurugram', 6, 70, 75, 2, 45, 50),
                   ('gurugram', 7, 65, 70, 3, 30, 40), ('gurugram', 8, 0, 65, 5, 5, 25))
           s(campus, category, min_score, max_score, steps, min_award, max_award)
     where b.exam_date_id is null and b.campus = c and s.campus = c and b.category = s.category
       and b.min_score = s.min_score and b.max_score = s.max_score;
    get diagnostics n = row_count;
    if n <> 8 then raise exception '0221 rollback: % — % of 8 categories changed', c, n using errcode = 'P0001'; end if;
  end loop;
end $r$;
$RB0221$;
  c text; s text; e text; r jsonb; h_own text; h_ids text; h_ca text;
begin
  begin -- rolled back at the end (ZDONE)
    -- ════ A. the default slab ════
    foreach c in array array['pune', 'gurugram'] loop
      t_name := t_name || ('A default ' || c || ' slab = sir''s new slab (8 categories)')::text;
      t_det := t_det || coalesce(pg_temp.slab(c), '(none)'); t_pass := t_pass || (pg_temp.slab(c) = v_new);
    end loop;
    t_name := t_name || text 'A both pass the Buckets page rule (5 points per bucket)';
    begin
      perform public.vsat__bands_check((select jsonb_agg(to_jsonb(b) - 'id' - 'exam_date_id' - 'campus' order by b.category)
                                          from public.vsat_scholarship_bands b where b.exam_date_id is null and b.campus = u.cm), true)
         from unnest(array['pune', 'gurugram']) u(cm);
      e := 'ok';
    exception when others then e := sqlstate || ' ' || sqlerrm; end;
    t_det := t_det || e; t_pass := t_pass || (e = 'ok');

    -- ════ B. every bucket edge, both campuses: category / bucket % (worked out by hand from the sheet) ════
    t_name := t_name || text 'B every bucket edge lands in the right category and bucket %, both campuses';
    with want(score, cp) as (values (100, '1/60'), (98.34, '1/60'), (96.7, '1/55'), (96.66, '1/50'), (95, '1/50'), (94.99, '2/50'),
                                    (91.67, '2/45'), (90, '2/40'), (88.34, '3/45'), (86.746, '3/40'), (85, '3/35'),
                                    (84.99, '4/35'), (82.5, '4/35'), (82.49, '4/30'), (80, '4/30'), (78.75, '5/30'), (77.49, '5/25'),
                                    (75, '5/25'), (72.5, '6/25'), (70, '6/20'), (69.99, '7/20'), (67.86, '7/15'), (66.66, '7/10'),
                                    (65, '7/10'), (64.99, '8/10'), (32.5, '8/10'), (32.49, '8/5'), (0, '8/5'))
    select string_agg(format('%s %s: want %s got %s', u.cm, w.score, w.cp, pg_temp.cat_pct(u.cm, w.score)), '; ') into s
      from want w cross join unnest(array['pune', 'gurugram']) u(cm)
     where pg_temp.cat_pct(u.cm, w.score) is distinct from w.cp;
    t_det := t_det || coalesce('differs: ' || s, '56 of 56 match'); t_pass := t_pass || (s is null);

    -- ════ C. the whole calculator (vsat_calc_scholarship + vsat_calc_final_scholarship) on sir's sample students ════
    t_name := t_name || text 'C sir''s sample students: score and category as before, bucket % and final % from the new slab';
    with smp(campus, inp, score, cat, steps, step, fin, ach) as (values
      ('pune', '{"vsat_pct":100,"class10_pct":100,"interview_score":5,"cs_passion":5,"class10_maths_pct":100}'::jsonb, 100, 1, '[50, 55, 60]'::jsonb, 60, 60, null::int),
      ('gurugram', '{"vsat_pct":100,"class10_pct":100,"interview_score":5,"cs_passion":5,"class10_maths_pct":100}', 100, 1, '[50, 55, 60]', 60, 60, null),
      ('pune', '{"vsat_pct":82,"class10_pct":91,"class12_pct":81,"interview_score":2.15,"cs_passion":2,"jee_pct":89,"jee_maths_pct":64,"class10_maths_pct":80,"class12_maths_pct":67}', 71.5, 6, '[20, 25]', 20, 30, 5),
      ('pune', '{"vsat_pct":92.5,"class10_pct":74,"class12_pct":61.4,"interview_score":2.95,"cs_passion":2,"jee_pct":44,"jee_maths_pct":78,"class10_maths_pct":69,"class12_maths_pct":46}', 63.115, 8, '[5, 10]', 10, 10, 4),
      ('pune', '{"vsat_pct":70,"class10_pct":96,"class12_pct":98,"interview_score":3.6,"cs_passion":2,"jee_pct":96.18,"jee_maths_pct":97.4,"class10_maths_pct":100,"class12_maths_pct":100}', 86.746, 3, '[35, 40, 45]', 40, 50, 3),
      ('gurugram', '{"vsat_pct":75,"class10_pct":90.2,"class12_pct":73,"interview_score":3.55,"cs_passion":3,"jee_pct":61,"jee_maths_pct":49,"class10_maths_pct":88,"class12_maths_pct":72}', 67.86, 7, '[10, 15, 20]', 15, 15, 3),
      ('gurugram', '{"vsat_pct":95,"class10_pct":90,"class12_pct":80,"interview_score":2.45,"cs_passion":2,"jee_pct":null,"jee_maths_pct":null,"class10_maths_pct":95,"class12_maths_pct":88}', 78.75, 5, '[25, 30]', 30, 30, 1)),
    x as (select smp.*, public.vsat_calc_scholarship(smp.inp, smp.campus, null) ce from smp),
    y as (select x.*, (public.vsat_calc_final_scholarship((ce->>'auto_step')::numeric, (ce->>'jee_floor')::numeric, ach, campus)->>'pct')::numeric f from x)
    select string_agg(format('%s %s: cat %s/%s steps %s/%s step %s/%s final %s/%s', campus, score, cat, ce->>'category', steps, ce->'award_steps',
                             step, ce->>'auto_step', fin, f), '; ') into s
      from y
     where round((ce->>'score')::numeric, 4) <> score or (ce->>'category')::int <> cat or ce->'award_steps' <> steps
        or (ce->>'auto_step')::numeric <> step or f <> fin;
    t_det := t_det || coalesce('differs: ' || s, '7 of 7 match'); t_pass := t_pass || (s is null);

    -- ════ D. JEE floor and the +10 bonus did not change ════
    t_name := t_name || text 'D JEE floor 98.5→70, 97→60, 95→50, 93→40, 90→30 still wins over the slab; +10 bonus still at 30 % or less';
    r := jsonb_build_object(
      'f98', public.vsat_calc_scholarship('{"jee_pct":98.5}', 'pune', null)->'jee_floor',
      'f97', public.vsat_calc_scholarship('{"jee_pct":97}', 'gurugram', null)->'jee_floor',
      'f95', public.vsat_calc_scholarship('{"jee_pct":95}', 'pune', null)->'jee_floor',
      'f93', public.vsat_calc_scholarship('{"jee_pct":93}', 'gurugram', null)->'jee_floor',
      'f90', public.vsat_calc_scholarship('{"jee_pct":90}', 'pune', null)->'jee_floor',
      'top_with_floor', public.vsat_calc_final_scholarship(60, 70, null, 'pune')->'pct',
      'bonus', public.vsat_calc_final_scholarship(30, null, 5, 'gurugram')->'pct',
      'no_bonus', public.vsat_calc_final_scholarship(35, null, 5, 'gurugram')->'pct');
    t_det := t_det || r::text;
    t_pass := t_pass || (r = '{"f98":70,"f97":60,"f95":50,"f93":40,"f90":30,"top_with_floor":70,"bonus":40,"no_bonus":35}'::jsonb);

    -- ════ E. rollback, re-run, and what is never touched ════
    h_own := (select md5(coalesce(string_agg(b::text, ',' order by b.id), '')) from public.vsat_scholarship_bands b where b.exam_date_id is not null);
    h_ids := (select md5(string_agg(b.id::text || b.campus || b.category, ',' order by b.campus, b.category)) from public.vsat_scholarship_bands b where b.exam_date_id is null);
    h_ca  := (select md5(coalesce(string_agg(ca::text, ',' order by ca.id), '')) from public.counselling_assignments ca);
    execute rb;
    t_name := t_name || text 'E1 the rollback puts the old sheets back (Pune "Buckets Pune" with 0187''s 60–70, Gurugram "Buckets GGN")';
    t_det := t_det || (pg_temp.slab('pune') || ' | ' || pg_temp.slab('gurugram'));
    t_pass := t_pass || (pg_temp.slab('pune') = v_pune and pg_temp.slab('gurugram') = v_ggn);
    execute rb;
    t_name := t_name || text 'E2 running the rollback again changes nothing';
    t_det := t_det || text ''; t_pass := t_pass || (pg_temp.slab('pune') = v_pune and pg_temp.slab('gurugram') = v_ggn);
    execute mig;
    t_name := t_name || text 'E3 0221 again: both campuses back on the new slab';
    t_det := t_det || text ''; t_pass := t_pass || (pg_temp.slab('pune') = v_new and pg_temp.slab('gurugram') = v_new);
    execute mig;
    t_name := t_name || text 'E4 running 0221 again changes nothing';
    t_det := t_det || text ''; t_pass := t_pass || (pg_temp.slab('pune') = v_new and pg_temp.slab('gurugram') = v_new);
    t_name := t_name || text 'E5 untouched all along: VSATs'' own sets, the default rows'' ids, saved counselling forms';
    t_det := t_det || text '';
    t_pass := t_pass || (h_own = (select md5(coalesce(string_agg(b::text, ',' order by b.id), '')) from public.vsat_scholarship_bands b where b.exam_date_id is not null)
                         and h_ids = (select md5(string_agg(b.id::text || b.campus || b.category, ',' order by b.campus, b.category)) from public.vsat_scholarship_bands b where b.exam_date_id is null)
                         and h_ca = (select md5(coalesce(string_agg(ca::text, ',' order by ca.id), '')) from public.counselling_assignments ca));

    -- ════ F. a slab changed by hand stops both (nothing changed) ════
    update public.vsat_scholarship_bands b set min_award = 31, max_award = 36 where b.exam_date_id is null and b.campus = 'pune' and b.category = 4;
    s := pg_temp.slab('pune');
    begin execute mig; e := 'RAN'; exception when others then e := sqlstate || ' ' || sqlerrm; end;
    t_name := t_name || text 'F1 0221 stops on a Pune slab changed by hand, and changes nothing';
    t_det := t_det || left(e, 160); t_pass := t_pass || (e like 'P0001%changed by hand%' and pg_temp.slab('pune') = s and pg_temp.slab('gurugram') = v_new);
    begin execute rb; e := 'RAN'; exception when others then e := sqlstate || ' ' || sqlerrm; end;
    t_name := t_name || text 'F2 the rollback stops on it too, and changes nothing';
    t_det := t_det || left(e, 160); t_pass := t_pass || (e like 'P0001%changed by hand%' and pg_temp.slab('pune') = s);

    raise exception using errcode = 'ZDONE';
  exception when sqlstate 'ZDONE' then null;
  end;
  return query select x.n, x.p, x.d from unnest(t_name, t_pass, t_det) as x(n, p, d);
end $tst$;

select test, coalesce(pass, false) as pass, left(detail, 220) as detail from pg_temp.run_vsat_0221_tests();
