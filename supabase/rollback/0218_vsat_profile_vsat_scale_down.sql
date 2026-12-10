-- Rollback of 0218 (VSAT profile analyser: the VSAT score and section marks with their real maximums)
--
-- Puts the two old field lines back ("VSAT Obtained Score (correct answers out of 50)" and the raw section JSON) in
-- whichever function holds the new ones (vsat__profile_fields on staging, vsat_profile_start on production), then drops
-- the private helper vsat__profile_sections. Each new line must occur exactly once, otherwise nothing is changed. Grants
-- stay as they are (create or replace). Nothing stored changes. Running this file twice changes nothing the second time.

create or replace function pg_temp.vsat_0218_unpatch(p_fn text, p_pairs text[][])
returns text language plpgsql as $$
declare fn regprocedure := to_regprocedure(p_fn); d text; m text; i int; n int; hits int := 0;
begin
  if fn is null then return format('%s: not here, skipped', p_fn); end if;
  d := pg_get_functiondef(fn);
  m := md5(d);
  for i in 1 .. array_length(p_pairs, 1) loop
    if position(p_pairs[i][2] in d) > 0 then hits := hits + 1; end if;
  end loop;
  if hits = 0 then return format('%s: has no 0218 lines (md5 %s), left alone', p_fn, m); end if;
  for i in 1 .. array_length(p_pairs, 1) loop
    n := (length(d) - length(replace(d, p_pairs[i][2], ''))) / length(p_pairs[i][2]);
    if n <> 1 then raise exception '0218 rollback: % (md5 %) — line % found % times (must be once)', p_fn, m, i, n; end if;
    d := replace(d, p_pairs[i][2], p_pairs[i][1]);
  end loop;
  execute d;
  return format('%s: put back (md5 %s → %s)', p_fn, m, md5(pg_get_functiondef(fn)));
end $$;

do $fields$
declare
  pairs text[][] := array[
    array[$o$(21, 'VSAT Obtained Score (correct answers out of 50)', am.exam_obtained_marks::text),$o$,
          $n$(21, 'VSAT Score (marks obtained, out of the maximum marks)', case when am.exam_obtained_marks is null then null when am.exam_max_marks > 0 then trim_scale(am.exam_obtained_marks)::text || ' out of ' || trim_scale(am.exam_max_marks)::text else am.exam_obtained_marks::text end),$n$],
    array[$o$(23, 'VSAT section scores and time taken', case when am.exam_sections is not null and am.exam_sections::text not in ('null', '{}', '[]') then am.exam_sections::text end),$o$,
          $n$(23, 'VSAT section marks (each out of its section maximum)', public.vsat__profile_sections(am.application_id)),$n$]];
begin
  raise notice '%', pg_temp.vsat_0218_unpatch('public.vsat__profile_fields(text)', pairs);
  raise notice '%', pg_temp.vsat_0218_unpatch('public.vsat_profile_start(text)', pairs);
end $fields$;

drop function pg_temp.vsat_0218_unpatch(text, text[][]);

drop function if exists public.vsat__profile_sections(text);
