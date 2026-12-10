-- Rollback of 0221 · VSAT scholarship: puts the old default slab back for both campuses (staging first).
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
