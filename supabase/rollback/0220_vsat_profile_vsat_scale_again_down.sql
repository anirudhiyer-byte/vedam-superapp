-- Rollback of 0220 (Release A: the AI profile's VSAT score with its real maximum, again after 0173 / 0191)
--
-- Takes out only the two lines 0220 put in (they carry the "0220" mark), back to the old lines of the restated function.
-- A function 0220 left alone (0218's lines on staging, or production before Release A) has no 0220 lines, so nothing
-- changes there. vsat__profile_sections stays: 0218 created it and production uses it. Each 0220 line must occur exactly
-- once, otherwise nothing changes. Grants unchanged. Running it twice changes nothing.

create or replace function pg_temp.vsat_0220_unpatch(p_fn text, p_old text[], p_new text[])
returns text language plpgsql as $$
declare fn regprocedure := to_regprocedure(p_fn); d text; m text; i int; n int;
begin
  if fn is null then return format('%s: not here, skipped', p_fn); end if;
  d := pg_get_functiondef(fn);
  m := md5(d);
  if position(p_new[1] in d) = 0 and position(p_new[2] in d) = 0 then return format('%s: has no 0220 lines (md5 %s), left alone', p_fn, m); end if;
  for i in 1 .. 2 loop
    n := (length(d) - length(replace(d, p_new[i], ''))) / length(p_new[i]);
    if n <> 1 then raise exception '0220 down: % (md5 %) — 0220 line % found % times (must be once)', p_fn, m, i, n; end if;
    d := replace(d, p_new[i], p_old[i]);
  end loop;
  execute d;
  return format('%s: put back (md5 %s → %s)', p_fn, m, md5(pg_get_functiondef(fn)));
end $$;

do $fields$
declare
  old_l text[] := array[$o$(21, 'VSAT Obtained Score (correct answers out of 50)', am.exam_obtained_marks::text),$o$, $o$(23, 'VSAT section scores and time taken', case when am.exam_sections is not null and am.exam_sections::text not in ('null', '{}', '[]') then am.exam_sections::text end),$o$];
  new_l text[] := array[$n$(21, 'VSAT Score (marks obtained, out of the maximum marks)', /* 0220 */ case when am.exam_obtained_marks is null then null when am.exam_max_marks > 0 then trim_scale(am.exam_obtained_marks)::text || ' out of ' || trim_scale(am.exam_max_marks)::text else am.exam_obtained_marks::text end),$n$, $n$(23, 'VSAT section marks (each out of its section maximum)', /* 0220 */ public.vsat__profile_sections(am.application_id)),$n$];
begin
  raise notice '%', pg_temp.vsat_0220_unpatch('public.vsat__profile_fields(text)', old_l, new_l);
  raise notice '%', pg_temp.vsat_0220_unpatch('public.vsat_profile_start(text)', old_l, new_l);
end $fields$;

drop function pg_temp.vsat_0220_unpatch(text, text[], text[]);
