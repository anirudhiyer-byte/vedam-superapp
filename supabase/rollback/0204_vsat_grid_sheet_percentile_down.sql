-- Rollback of 0204_vsat_grid_sheet_percentile: takes the two rounded lines out of vsat__grid again, back to exactly the
-- body 0204 patched:
--   3ee3977925d244ca6a30ef3a2b519b1a (production after 0204) → d5a1b109d04a26cba155a418eff3ef01
--   761ac6ec6aebd16645d92a63a664f57f (staging's 1 Dec body)   → e6cb878b1064bf67aab62e736769a415
-- Any other body was not made by 0204 (it left staging's later body alone, or a later release restated vsat__grid), so
-- this changes nothing there. Each text must occur exactly once and the result must have the md5 above — otherwise
-- nothing changes. Grants unchanged (create or replace keeps them).

create or replace function pg_temp.vsat_0204_unpatch(p_fn regprocedure, p_pairs text[][], p_from text[], p_to text[])
returns text language plpgsql as $$
declare d text; m text; i int; n int; v_result text;
begin
  d := pg_get_functiondef(p_fn);
  m := md5(d);
  for i in 1 .. array_length(p_pairs, 1) loop
    if p_pairs[i][1] = m then v_result := p_pairs[i][2]; end if;
  end loop;
  if v_result is null then return format('%s: md5 %s is not a body 0204 made — nothing undone', p_fn, m); end if;
  for i in 1 .. array_length(p_from, 1) loop
    n := (length(d) - length(replace(d, p_from[i], ''))) / length(p_from[i]);
    if n <> 1 then raise exception '0204 down: % — text % found % times (must be once)', p_fn, i, n; end if;
    d := replace(d, p_from[i], p_to[i]);
  end loop;
  execute d;
  if md5(pg_get_functiondef(p_fn)) <> v_result then
    raise exception '0204 down: % came out with md5 %, expected %', p_fn, md5(pg_get_functiondef(p_fn)), v_result;
  end if;
  return format('%s: back to md5 %s', p_fn, v_result);
end $$;

select pg_temp.vsat_0204_unpatch('public.vsat__grid(jsonb, integer, boolean, boolean)',
  array[array['3ee3977925d244ca6a30ef3a2b519b1a', 'd5a1b109d04a26cba155a418eff3ef01'],
        array['761ac6ec6aebd16645d92a63a664f57f', 'e6cb878b1064bf67aab62e736769a415']],
  array['        fexpr := case when fcol = ''exam_percentile'' then ''public.vsat__sheet_pctl(am.exam_percentile)'' else format(''am.%I'', fcol) end;  -- 0196: the sheet''s whole-number percentile',
        'pj.am_j || jsonb_build_object(''exam_percentile'', public.vsat__sheet_pctl((pj.am_j->>''exam_percentile'')::numeric)) || jsonb_build_object('],
  array['        fexpr := format(''am.%I'', fcol);',
        'pj.am_j || jsonb_build_object(']);

drop function pg_temp.vsat_0204_unpatch(regprocedure, text[][], text[], text[]);
