-- 0221 · VSAT scholarship: the new slab for both campuses (Pune and Gurugram) — staging first.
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
