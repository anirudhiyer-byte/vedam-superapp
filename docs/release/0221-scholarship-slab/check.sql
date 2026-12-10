-- 0221 · new scholarship slab — read-only check, run right before AND right after applying 0221 (staging first; production
-- only with the owner's OK). Nothing is written.
--
-- Before: both "default slab" rows must say "old sheet → 0221 will change it" (or "already new"); STOP means someone changed
--         the slab by hand, so look first. The info rows say which VSATs keep their own slab and how many students get the
--         new % (not counselled yet).
-- After:  both "default slab" rows must say "already new", and "0221 in history" must be ok.

with slab as (
  select c.campus,
         (select string_agg(format('%s:%s-%s/%s/%s-%s', b.category, trim_scale(b.min_score), trim_scale(b.max_score), b.steps,
                                   trim_scale(b.min_award), trim_scale(b.max_award)), ' ' order by b.category)
            from public.vsat_scholarship_bands b where b.exam_date_id is null and b.campus = c.campus) have
    from (values ('pune'), ('gurugram')) c(campus)
),
want as (
  select '1:95-100/3/50-60 2:90-95/3/40-50 3:85-90/3/35-45 4:80-85/2/30-35 5:75-80/2/25-30 6:70-75/2/20-25 7:65-70/3/10-20 8:0-65/2/5-10' new_slab,
         '1:95-100/3/90-100 2:90-95/3/75-85 3:85-90/3/60-70 4:80-85/2/50-55 5:75-80/2/35-45 6:70-75/2/30-35 7:65-70/3/15-25 8:0-65/2/5-10' old_pune,
         '1:95-100/2/95-100 2:90-95/2/85-90 3:85-90/2/75-80 4:80-85/2/65-70 5:75-80/2/55-60 6:70-75/2/45-50 7:65-70/3/30-40 8:0-65/5/5-25' old_ggn
)
select 1 as n, 'default slab: ' || s.campus as check,
       case when s.have = w.new_slab then 'already new'
            when s.have = case s.campus when 'pune' then w.old_pune else w.old_ggn end then 'old sheet → 0221 will change it'
            else 'STOP' end as status,
       coalesce(s.have, '(none)') as detail
  from slab s cross join want w
union all
select 2, 'VSATs with their own slab (0221 does not change them)', 'info',
       coalesce((select string_agg(distinct coalesce(d.label, b.exam_date_id::text) || ' (' || b.campus || ')', ', ')
                   from public.vsat_scholarship_bands b left join public.vsat_exam_dates d on d.id = b.exam_date_id
                  where b.exam_date_id is not null), 'none')
union all
select 3, 'students who get the new % (PI cleared / counselling scheduled, form not saved)', 'info',
       (select format('%s (Pune %s, Gurugram %s)', count(*),
                      count(*) filter (where am.campus_applied ilike '%pune%'), count(*) filter (where am.campus_applied ilike '%gurugram%'))
          from public.vsat_pipeline vp join public.application_manager am using (application_id)
          left join public.counselling_assignments ca using (application_id)
         where vp.stage in ('pi_cleared', 'counselling_scheduled') and ca.submitted_at is null)
union all
select 4, '0187 in history (Pune category 3 = 60–70 before 0221)',
       case when exists (select 1 from supabase_migrations.schema_migrations m where m.name = '0187_vsat_pune_band3_fix') then 'ok' else 'STOP' end, ''
union all
select 5, '0221 in history',
       case when exists (select 1 from supabase_migrations.schema_migrations m where m.name = '0221_vsat_scholarship_slab_dec2026')
            then 'ok (applied)' else 'not yet' end, ''
order by 1, 2;
