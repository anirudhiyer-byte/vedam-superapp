-- 0276 down · vsat__grid stops skipping test accounts (the exact reverse text swap), then the table goes.
-- Order: the grid line first (it reads the table), then the table. Independent of 0266 / 0274 (different text).

do $grid$
declare
  fn regprocedure := 'public.vsat__grid(jsonb, integer, boolean, boolean)'::regprocedure;
  d text; m text; n int;
  a text := $o$and a.attempt_no = vp.attempt_no and a.counsellor_id = uid)))
       and not exists (select 1 from public.vsat_test_accounts t0276 where t0276.lead_id = am.lead_id) /* 0276: test accounts */
       and (v_scope is null or vp.stage = any(v_scope))$o$;
  b text := $n$and a.attempt_no = vp.attempt_no and a.counsellor_id = uid)))
       and (v_scope is null or vp.stage = any(v_scope))$n$;
begin
  d := pg_get_functiondef(fn);
  m := md5(d);
  if position('/* 0276' in d) = 0 then raise notice '0276 down: vsat__grid has no 0276 line (md5 %), left alone', m;
  else
    n := (length(d) - length(replace(d, a, ''))) / length(a);
    if n <> 1 then raise exception '0276 down: vsat__grid (md5 %) — text found % times (must be 1)', m, n; end if;
    d := replace(d, a, b);
    if position('0276' in d) > 0 then raise exception '0276 down: a 0276 piece is still there'; end if;
    execute d;
    raise notice '0276 down: vsat__grid md5 % → %', m, md5(pg_get_functiondef(fn));
  end if;
end $grid$;

drop table if exists public.vsat_test_accounts;
