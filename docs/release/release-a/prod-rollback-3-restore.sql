-- Release A · PRODUCTION ROLLBACK, step 3 of 3: put back production's own pre-release objects.
-- Run AFTER release-a/prod-rollback-1-backup.sql and the 31 supabase/rollback/*_down.sql files (reverse order).
-- Why: the staging rollback files restore STAGING's earlier versions. Production had its own versions (0203, 0204,
-- 0212, 0215, 0218, 0227), captured read-only from production on 11 Dec 2026. Rehearsed: after this step the
-- database matches the pre-release snapshot exactly (all 609 functions, ACLs, tables, constraints, indexes).
begin;
set local check_function_bodies = off;
-- the Likeliness-to-pay column (0227) that 0184's rollback drops, with its saved values
alter table public.counselling_assignments add column if not exists counsellor_feedback text;
alter table public.counselling_assignments drop constraint if exists counselling_assignments_feedback_check;
alter table public.counselling_assignments add constraint counselling_assignments_feedback_check CHECK (((counsellor_feedback IS NULL) OR (counsellor_feedback = ANY (ARRAY['likely'::text, 'may_or_may_not'::text, 'unlikely'::text]))));
update public.counselling_assignments ca set counsellor_feedback = b.counsellor_feedback from public.rel_a_rb_feedback b where b.id = ca.id;
drop table public.rel_a_rb_feedback;
-- index public.vsat_exam_results_app_idx
CREATE INDEX IF NOT EXISTS vsat_exam_results_app_idx ON public.vsat_exam_results USING btree (application_id, is_mock, received_at DESC);
-- function vsat__cut_curve(numeric,jsonb) (production's pre-release body, md5 1707208d5369)
CREATE OR REPLACE FUNCTION public.vsat__cut_curve(p_cut numeric, p_anchors jsonb)
 RETURNS jsonb
 LANGUAGE sql
 IMMUTABLE
 SET search_path TO ''
AS $function$
  with a as (
    select coalesce(jsonb_agg(x order by (x->>'percentile')::numeric), '[]'::jsonb) arr
      from jsonb_array_elements(case when jsonb_typeof(p_anchors) = 'array' then p_anchors else '[]'::jsonb end) x
     where jsonb_typeof(x->'percentile') = 'number' and jsonb_typeof(x->'vps') = 'number'
  ), c as (
    select case when p_cut is not null and p_cut > 0 and p_cut < 100 and jsonb_array_length(a.arr) = 3
                     and (a.arr->0->>'percentile')::numeric = 0 and (a.arr->2->>'percentile')::numeric = 100
                then jsonb_build_array(jsonb_build_object('percentile', 0,     'vps', (a.arr->0->>'vps')::numeric),
                                       jsonb_build_object('percentile', p_cut, 'vps', (a.arr->1->>'vps')::numeric),
                                       jsonb_build_object('percentile', 100,   'vps', (a.arr->2->>'vps')::numeric)) end moved
      from a
  )
  select case when p_cut is null then null
              when c.moved is not null then jsonb_build_object('moved', true, 'vps', public.vsat_calc_vps(p_cut, c.moved), 'anchors', c.moved)
              else jsonb_build_object('moved', false, 'vps', public.vsat_calc_vps(p_cut, p_anchors), 'anchors', p_anchors) end
    from c
$function$;
revoke all on function public.vsat__cut_curve(numeric,jsonb) from public, anon, authenticated, service_role; grant EXECUTE on function public.vsat__cut_curve(numeric,jsonb) to service_role;
-- function vsat__grid(jsonb,integer,boolean,boolean) (production's pre-release body, md5 3ee3977925d2)
CREATE OR REPLACE FUNCTION public.vsat__grid(p jsonb, p_max integer, p_facets boolean, p_manager_only boolean)
 RETURNS jsonb
 LANGUAGE plpgsql
 STABLE SECURITY DEFINER
 SET search_path TO ''
AS $function$
declare
  uid uuid := auth.uid(); f_admin boolean; f_adm boolean; f_adm_all boolean; adm_campuses text[]; f_int boolean; f_cou boolean; mgr boolean;
  v_scope text[]; v_stages text[]; v_statuses text[]; v_dates uuid[]; v_campuses text[]; v_cols text[]; v_ids text[];
  v_form text[]; v_pay text[];
  f_ids text[]; has_filters boolean := false; fl jsonb; fcol text; fop text; ftyp text; fwhere text := ''; frag text; fsym text; farr text[]; fcat record; fsql text;
  fexpr text;
  v_limit int; v_offset int; k text; s text;
  s_col text; s_vals text[]; s_pat text[]; s_dig text[]; s_ids text[]; s_any boolean := false; s_cat record;
  need_eff boolean; total int; rows jsonb; facets jsonb;
begin
  if uid is null then raise exception 'NOT_SIGNED_IN' using errcode = '42501'; end if;
  perform public.vsat__check_keys(coalesce(p, '{}'::jsonb),
    array['scope', 'stages', 'statuses', 'exam_date_ids', 'campuses', 'form_stages', 'payment_stages', 'filters', 'search', 'columns', 'application_ids', 'limit', 'offset']);
  foreach k in array array['scope', 'stages', 'statuses', 'exam_date_ids', 'campuses', 'form_stages', 'payment_stages', 'filters', 'columns', 'application_ids'] loop
    if p ? k and jsonb_typeof(p->k) not in ('array', 'null') then raise exception 'BAD_VALUE: %', k using errcode = '22023'; end if;
  end loop;
  foreach k in array array['limit', 'offset'] loop
    if p ? k and jsonb_typeof(p->k) not in ('number', 'null') then raise exception 'BAD_VALUE: %', k using errcode = '22023'; end if;
  end loop;
  if p ? 'search' and jsonb_typeof(p->'search') not in ('object', 'null') then raise exception 'BAD_VALUE: search' using errcode = '22023'; end if;

  -- roles (same as vsat_pipeline_list)
  f_admin := coalesce(public.is_admin(), false);
  select bool_or(true), bool_or(t.campus is null), array_agg(t.campus) filter (where t.campus is not null)
    into f_adm, f_adm_all, adm_campuses
    from public.vsat_team t where t.user_id = uid and t.role = 'admissions' and t.active;
  f_adm := coalesce(f_adm, false); f_adm_all := coalesce(f_adm_all, false);
  f_int := exists (select 1 from public.vsat_team t where t.user_id = uid and t.role = 'interviewer' and t.active);
  f_cou := exists (select 1 from public.vsat_team t where t.user_id = uid and t.role = 'counsellor' and t.active);
  if not (f_admin or f_adm or f_int or f_cou) then raise exception 'FORBIDDEN' using errcode = '42501'; end if;
  mgr := f_admin or f_adm;
  if p_manager_only and not mgr then raise exception 'FORBIDDEN' using errcode = '42501'; end if;

  -- dropdown filters
  select array_agg(x) into v_scope from jsonb_array_elements_text(coalesce(p->'scope', '[]'::jsonb)) x;
  select array_agg(x) into v_stages from jsonb_array_elements_text(coalesce(p->'stages', '[]'::jsonb)) x;
  select array_agg(x) into v_statuses from jsonb_array_elements_text(coalesce(p->'statuses', '[]'::jsonb)) x;
  select array_agg(x) into v_campuses from jsonb_array_elements_text(coalesce(p->'campuses', '[]'::jsonb)) x;
  if v_scope is not null then foreach s in array v_scope loop
    if public.vsat__stage_order(s) is null then raise exception 'BAD_STAGE' using errcode = '22023'; end if; end loop; end if;
  if v_stages is not null then foreach s in array v_stages loop
    if public.vsat__stage_order(s) is null then raise exception 'BAD_STAGE' using errcode = '22023'; end if; end loop; end if;
  if v_statuses is not null then foreach s in array v_statuses loop
    if s not in ('active', 'not_selected', 'absent', 'on_hold') then raise exception 'BAD_STATUS' using errcode = '22023'; end if; end loop; end if;
  if v_campuses is not null then foreach s in array v_campuses loop
    if s not in ('pune', 'gurugram') then raise exception 'BAD_VALUE: campuses' using errcode = '22023'; end if; end loop; end if;
  begin
    select array_agg(x::uuid) into v_dates from jsonb_array_elements_text(coalesce(p->'exam_date_ids', '[]'::jsonb)) x;
  exception when others then raise exception 'BAD_VALUE: exam_date_ids' using errcode = '22023'; end;
  if coalesce(array_length(v_scope, 1), 0) > 20 or coalesce(array_length(v_stages, 1), 0) > 20 or coalesce(array_length(v_dates, 1), 0) > 50 then
    raise exception 'BAD_VALUE: filters' using errcode = '22023';
  end if;

  -- form-stage / payment-stage dropdowns (enum columns on application_manager; values checked against the label set)
  select array_agg(x) into v_form from jsonb_array_elements_text(coalesce(p->'form_stages', '[]'::jsonb)) x;
  if v_form is not null then
    if coalesce(array_length(v_form, 1), 0) > 20 then raise exception 'BAD_VALUE: form_stages' using errcode = '22023'; end if;
    foreach s in array v_form loop
      if not (s = any(enum_range(null::public.vm_form_stage)::text[])) then raise exception 'BAD_VALUE: form_stages' using errcode = '22023'; end if;
    end loop;
  end if;
  select array_agg(x) into v_pay from jsonb_array_elements_text(coalesce(p->'payment_stages', '[]'::jsonb)) x;
  if v_pay is not null then
    if not mgr then raise exception 'FORBIDDEN_COLUMN: payment_stage_1' using errcode = '42501'; end if;
    if coalesce(array_length(v_pay, 1), 0) > 20 then raise exception 'BAD_VALUE: payment_stages' using errcode = '22023'; end if;
    foreach s in array v_pay loop
      if not (s = any(enum_range(null::public.vm_payment_stage)::text[])) then raise exception 'BAD_VALUE: payment_stages' using errcode = '22023'; end if;
    end loop;
  end if;

  -- advanced filter builder: AND-ed clauses on real columns and on the whitelisted virtual ones (0135: VPS, eligibility,
  -- exam %, sections, proctoring — their SQL comes from vsat__grid_virt_expr, never from the request) → a set of
  -- application_ids that narrows everything
  if p ? 'filters' and jsonb_typeof(p->'filters') = 'array' then
    if jsonb_array_length(p->'filters') > 20 then raise exception 'BAD_VALUE: filters' using errcode = '22023'; end if;
    for fl in select value from jsonb_array_elements(p->'filters') loop
      if jsonb_typeof(fl) <> 'object' then raise exception 'BAD_VALUE: filters' using errcode = '22023'; end if;
      perform public.vsat__check_keys(fl, array['column', 'op', 'v']);
      fcol := nullif(btrim(coalesce(fl->>'column', '')), '');
      fop  := nullif(btrim(coalesce(fl->>'op', '')), '');
      if fcol is null or fop is null then raise exception 'BAD_VALUE: filters' using errcode = '22023'; end if;
      select * into fcat from public.vsat__grid_catalog() c where c.key = fcol;
      if not found then raise exception 'BAD_VALUE: filters' using errcode = '22023'; end if;
      if fcat.virt then
        -- stage / status / VSAT / campus … keep their dropdowns: only virtual columns with a fixed expression are filterable
        fexpr := public.vsat__grid_virt_expr(fcol);
        if fexpr is null then raise exception 'BAD_VALUE: filters' using errcode = '22023'; end if;
        fexpr := '(' || fexpr || ')';
      else
        fexpr := case when fcol = 'exam_percentile' then 'public.vsat__sheet_pctl(am.exam_percentile)' else format('am.%I', fcol) end;  -- 0196: the sheet's whole-number percentile
      end if;
      if not public.vsat__grid_may_see(fcat.sens, mgr) then raise exception 'FORBIDDEN_COLUMN: %', fcol using errcode = '42501'; end if;
      ftyp := fcat.typ;
      -- null / boolean predicates take no value
      if fop = 'isnull' then frag := format('%s is null', fexpr);
      elsif fop = 'notnull' then frag := format('%s is not null', fexpr);
      elsif ftyp = 'bool' and fop = 'true' then frag := format('%s::boolean is true', fexpr);
      elsif ftyp = 'bool' and fop = 'false' then frag := format('%s::boolean is false', fexpr);
      elsif fop = 'in' then
        if ftyp not in ('num', 'text') then raise exception 'BAD_VALUE: filters' using errcode = '22023'; end if;
        if jsonb_typeof(fl->'v') <> 'array' then raise exception 'BAD_VALUE: filters' using errcode = '22023'; end if;
        select array_agg(x) into farr from jsonb_array_elements_text(fl->'v') x where btrim(x) <> '';
        if farr is null or array_length(farr, 1) > 200 then raise exception 'BAD_VALUE: filters' using errcode = '22023'; end if;
        foreach s in array farr loop if char_length(s) > 100 then raise exception 'BAD_VALUE: filters' using errcode = '22023'; end if; end loop;
        frag := case ftyp when 'num' then format('(%s)::numeric = any(%L::numeric[])', fexpr, farr::text)
                          else format('%s::text = any(%L::text[])', fexpr, farr::text) end;
      elsif fop = 'between' then
        if ftyp not in ('num', 'date', 'ts') then raise exception 'BAD_VALUE: filters' using errcode = '22023'; end if;
        if jsonb_typeof(fl->'v') <> 'array' or jsonb_array_length(fl->'v') <> 2
           or btrim(coalesce(fl->'v'->>0, '')) = '' or btrim(coalesce(fl->'v'->>1, '')) = ''
           or char_length(fl->'v'->>0) > 100 or char_length(fl->'v'->>1) > 100 then raise exception 'BAD_VALUE: filters' using errcode = '22023'; end if;
        frag := case ftyp when 'num' then format('(%s)::numeric between %L::numeric and %L::numeric', fexpr, fl->'v'->>0, fl->'v'->>1)
                          else format('%s::date between %L::date and %L::date', fexpr, fl->'v'->>0, fl->'v'->>1) end;
      else
        -- single-value operators
        s := fl->>'v';
        if s is null or char_length(s) = 0 or char_length(s) > 100 then raise exception 'BAD_VALUE: filters' using errcode = '22023'; end if;
        fsym := case fop when 'eq' then '=' when 'ne' then '<>' when 'lt' then '<' when 'lte' then '<=' when 'gt' then '>' when 'gte' then '>='
                         when 'before' then '<' when 'after' then '>' else null end;
        if ftyp = 'num' and fop in ('eq', 'ne', 'lt', 'lte', 'gt', 'gte') then
          frag := format('(%s)::numeric %s %L::numeric', fexpr, fsym, s);
        elsif ftyp in ('date', 'ts') and fop in ('eq', 'before', 'after') then
          frag := format('%s::date %s %L::date', fexpr, case fop when 'eq' then '=' else fsym end, s);
        elsif ftyp = 'text' and fop = 'eq' then frag := format('%s::text = %L', fexpr, s);
        elsif ftyp = 'text' and fop = 'ne' then frag := format('%s::text is distinct from %L', fexpr, s);
        elsif ftyp = 'text' and fop = 'contains' then
          frag := format('lower(%s::text) like %L', fexpr, '%' || replace(replace(replace(lower(s), '\', '\\'), '%', '\%'), '_', '\_') || '%');
        else raise exception 'BAD_VALUE: filters' using errcode = '22023'; end if;
      end if;
      fwhere := fwhere || case when fwhere = '' then '' else ' and ' end || '(' || frag || ')';
    end loop;
    has_filters := true;
    fsql := 'select coalesce(array_agg(am.application_id), ''{}'') from public.application_manager am where ' || coalesce(nullif(fwhere, ''), 'true');
    begin
      execute fsql into f_ids;
    exception when others then raise exception 'BAD_VALUE: filters' using errcode = '22023'; end;
    f_ids := coalesce(f_ids, '{}'::text[]);
  end if;

  -- explicit rows (the selection) — ids only, capped
  select array_agg(x) into v_ids from jsonb_array_elements_text(coalesce(p->'application_ids', '[]'::jsonb)) x where char_length(x) between 1 and 64;
  if coalesce(array_length(v_ids, 1), 0) > 5000 then raise exception 'BAD_VALUE: application_ids' using errcode = '22023'; end if;

  -- requested columns: each must exist in the catalogue and be allowed for this role
  select array_agg(distinct x) into v_cols from jsonb_array_elements_text(coalesce(p->'columns', '[]'::jsonb)) x;
  if coalesce(array_length(v_cols, 1), 0) > 150 then raise exception 'BAD_VALUE: columns' using errcode = '22023'; end if;
  if v_cols is not null then foreach s in array v_cols loop
    select * into s_cat from public.vsat__grid_catalog() c where c.key = s;
    if not found then raise exception 'BAD_VALUE: columns' using errcode = '22023'; end if;
    if not public.vsat__grid_may_see(s_cat.sens, mgr) then raise exception 'FORBIDDEN_COLUMN: %', s using errcode = '42501'; end if;
  end loop; end if;
  need_eff := coalesce(v_cols && array['vps_effective', 'vps_override', 'vps_calculated', 'eligible_effective', 'eligible_override',
                                        'class12_result', 'class10_eligible', 'class12_eligible'], false);

  -- multi-value search on one column ('_any' = name / app no, + email / mobile for managers)
  if p->'search' is not null and jsonb_typeof(p->'search') = 'object' then
    perform public.vsat__check_keys(p->'search', array['column', 'values']);
    s_col := nullif(btrim(coalesce(p->'search'->>'column', '')), '');
    if s_col is null then raise exception 'BAD_VALUE: column' using errcode = '22023'; end if;
    if jsonb_typeof(p->'search'->'values') <> 'array' then raise exception 'BAD_VALUE: values' using errcode = '22023'; end if;
    select array_agg(distinct btrim(x)) into s_vals from jsonb_array_elements_text(p->'search'->'values') x where btrim(x) <> '';
    if s_vals is null or array_length(s_vals, 1) > 200 then raise exception 'BAD_VALUE: values' using errcode = '22023'; end if;
    foreach s in array s_vals loop
      if char_length(s) < 2 or char_length(s) > 100 then raise exception 'BAD_VALUE: values' using errcode = '22023'; end if;
    end loop;
    select array_agg('%' || replace(replace(replace(lower(x), '\', '\\'), '%', '\%'), '_', '\_') || '%') into s_pat from unnest(s_vals) x;
    -- digits only, with a leading +91 / 0 dropped so "+91 98765 00002" finds "9876500002"; short digit runs are not phone searches
    select array_agg('%' || d || '%') into s_dig
      from (select case when length(d0) = 12 and d0 like '91%' then substr(d0, 3) when length(d0) = 11 and d0 like '0%' then substr(d0, 2) else d0 end d
              from (select regexp_replace(x, '\D', '', 'g') d0 from unnest(s_vals) x) y) z
     where length(d) >= 4;
    if s_col = '_any' then
      s_any := true;
    else
      select * into s_cat from public.vsat__grid_catalog() c where c.key = s_col and not c.virt and c.typ in ('text', 'num', 'date', 'ts');
      if not found then raise exception 'BAD_VALUE: column' using errcode = '22023'; end if;
      if not public.vsat__grid_may_see(s_cat.sens, mgr) then raise exception 'FORBIDDEN_COLUMN: %', s_col using errcode = '42501'; end if;
      -- the only dynamic SQL: the column name comes from the catalogue above and is quoted with %I; values are bound
      if s_col ~ '(mobile|phone|contact)' then
        execute format('select coalesce(array_agg(am.application_id), ''{}'') from public.application_manager am where regexp_replace(coalesce(am.%I::text, ''''), ''\D'', '''', ''g'') like any($1)', s_col)
          using coalesce(s_dig, '{}'::text[]) into s_ids;
      else
        execute format('select coalesce(array_agg(am.application_id), ''{}'') from public.application_manager am where lower(am.%I::text) like any($1)', s_col)
          using s_pat into s_ids;
      end if;
    end if;
  end if;

  v_limit  := least(greatest(coalesce((p->>'limit')::numeric, 50), 1), p_max)::int;
  v_offset := greatest(coalesce((p->>'offset')::numeric, 0), 0)::int;

  with vis as materialized (
    select vp.application_id, vp.attempt_no, vp.stage, vp.status, vp.stage_changed_at, am.exam_date_id,
           public.vsat__campus_key(am.campus_applied) campus, am.form_stage_1::text form_stage, am.payment_stage_1::text pay_stage
      from public.vsat_pipeline vp join public.application_manager am on am.application_id = vp.application_id
     where (f_admin
            or (f_adm and (f_adm_all or public.vsat__campus_key(am.campus_applied) is null
                           or public.vsat__campus_key(am.campus_applied) = any(adm_campuses)))
            or (f_int and exists (select 1 from public.interview_assignments a where a.application_id = vp.application_id
                                     and a.attempt_no = vp.attempt_no and a.interviewer_id = uid))
            or (f_cou and exists (select 1 from public.counselling_assignments a where a.application_id = vp.application_id
                                     and a.attempt_no = vp.attempt_no and a.counsellor_id = uid)))
       and (v_scope is null or vp.stage = any(v_scope))
       and (v_ids is null or vp.application_id = any(v_ids))
       and (not has_filters or vp.application_id = any(f_ids))
       and (s_ids is null or vp.application_id = any(s_ids))
       and (not s_any or lower(coalesce(am.registered_name, '')) like any(s_pat) or am.application_no = any(s_vals) or am.application_id = any(s_vals)
            or (mgr and (lower(coalesce(am.registered_email, '')) like any(s_pat)
                         -- "all fields" only treats a value as a phone search when it carries at least 6 digits ("%…%" is 2 extra)
                         or regexp_replace(coalesce(am.registered_mobile, ''), '\D', '', 'g') like any(coalesce((select array_agg(d) from unnest(s_dig) d where length(d) >= 8), '{}'::text[])))))
  ), base as materialized (
    select * from vis
     where (v_stages is null or vis.stage = any(v_stages))
       and (v_statuses is null or vis.status = any(v_statuses))
       and (v_dates is null or vis.exam_date_id = any(v_dates))
       and (v_campuses is null or vis.campus = any(v_campuses))
       and (v_form is null or vis.form_stage = any(v_form))
       and (v_pay is null or vis.pay_stage = any(v_pay))
  ), page as (
    select * from base order by base.stage_changed_at desc, base.application_id limit v_limit offset v_offset
  ), pagej as materialized (
    -- one row per page row, computed ONCE (materialized): the effective VPS / eligibility call, the latest
    -- interview and counselling rows and the student's own columns as json
    select pg.application_id, pg.stage, pg.status, pg.attempt_no, pg.stage_changed_at, pg.campus, d.label vsat,
           case when need_eff then public.vsat__effective(pg.application_id) end eff,
           exists (select 1 from public.vsat_registrations vr where vr.user_id = am.lead_id and vr.registered) early_reg,
           to_jsonb(am) am_j,
           public.vsat__exam_pct(am.exam_obtained_marks, am.exam_max_marks) ex_pct, am.exam_sections ex_sec, pr.verdict proct,
           ia.who ia_who, ia.slot_datetime ia_slot, ia.attendance ia_att, ia.weighted_avg ia_score, coalesce(ia.calc_verdict, ia.result) ia_calc,
           ia.interviewer_verdict ia_verdict, ia.cheating_seen ia_cheat,
           ca.who ca_who, ca.slot_datetime ca_slot, ca.attendance ca_att, ca.scholarship_category ca_cat, ca.scholarship_pct ca_pct, ca.calculated_pct ca_calc
      from page pg
      join public.application_manager am on am.application_id = pg.application_id
      left join public.vsat_exam_dates d on d.id = am.exam_date_id
      left join public.vsat_proctoring pr on pr.application_id = pg.application_id and pr.attempt_no = pg.attempt_no
      left join lateral (select ia.slot_datetime, ia.attendance, ia.weighted_avg, ia.calc_verdict, ia.result, ia.interviewer_verdict, ia.cheating_seen,
                                coalesce(ip.full_name, ip.email) who
                           from public.interview_assignments ia left join public.profiles ip on ip.id = ia.interviewer_id
                          where ia.application_id = pg.application_id and ia.attempt_no = pg.attempt_no order by ia.created_at desc limit 1) ia on true
      left join lateral (select ca.slot_datetime, ca.attendance, ca.scholarship_category, ca.scholarship_pct, ca.calculated_pct,
                                coalesce(cp.full_name, cp.email) who
                           from public.counselling_assignments ca left join public.profiles cp on cp.id = ca.counsellor_id
                          where ca.application_id = pg.application_id and ca.attempt_no = pg.attempt_no order by ca.created_at desc limit 1) ca on true
  ), pagev as materialized (
    -- every column a row can offer, under its catalogue key; the requested ones are picked from this below
    select pj.application_id, pj.stage, pj.status, pj.attempt_no, pj.stage_changed_at,
           pj.am_j || jsonb_build_object('exam_percentile', public.vsat__sheet_pctl((pj.am_j->>'exam_percentile')::numeric)) || jsonb_build_object(
             'stage', pj.stage, 'status', pj.status, 'stage_changed_at', pj.stage_changed_at, 'attempt_no', pj.attempt_no,
             'campus', pj.campus, 'early_registration', pj.early_reg, 'vsat', pj.vsat,
             'vps_effective', pj.eff -> 'vps' -> 'value', 'vps_override', pj.eff -> 'vps' -> 'override',
             'eligible_effective', pj.eff -> 'eligible' -> 'value', 'eligible_override', pj.eff -> 'eligible' -> 'override',
             'vps_calculated', pj.eff -> 'vps' -> 'calculated',
             'class12_result', pj.eff -> 'eligible' -> 'detail' -> 'class12',
             'class10_eligible', pj.eff -> 'eligible' -> 'detail' -> 'class10_ok', 'class12_eligible', pj.eff -> 'eligible' -> 'detail' -> 'class12_ok',
             'exam_percentage', pj.ex_pct, 'proctoring', pj.proct,
             'exam_section_maths', public.vsat__section_marks(pj.ex_sec, 'maths'), 'exam_section_lr', public.vsat__section_marks(pj.ex_sec, 'lr'),
             'exam_section_cs', public.vsat__section_marks(pj.ex_sec, 'cs'),
             'interviewer', pj.ia_who, 'interview_slot', pj.ia_slot, 'interview_attendance', pj.ia_att, 'interview_score', pj.ia_score,
             'interview_calc_verdict', pj.ia_calc, 'interviewer_verdict', pj.ia_verdict, 'cheating_seen', pj.ia_cheat,
             'counsellor', pj.ca_who, 'counselling_slot', pj.ca_slot, 'counselling_attendance', pj.ca_att,
             'counselling_category', pj.ca_cat, 'counselling_pct', pj.ca_pct, 'counselling_calculated_pct', pj.ca_calc) v
      from pagej pj
  )
  select (select count(*) from base),
         case when p_facets then jsonb_build_object(
           'stage',  (select coalesce(jsonb_object_agg(x.stage, x.n), '{}'::jsonb) from (
                        select vis.stage, count(*) n from vis
                         where (v_statuses is null or vis.status = any(v_statuses)) and (v_dates is null or vis.exam_date_id = any(v_dates))
                           and (v_campuses is null or vis.campus = any(v_campuses))
                           and (v_form is null or vis.form_stage = any(v_form)) and (v_pay is null or vis.pay_stage = any(v_pay)) group by vis.stage) x),
           'status', (select coalesce(jsonb_object_agg(x.status, x.n), '{}'::jsonb) from (
                        select vis.status, count(*) n from vis
                         where (v_stages is null or vis.stage = any(v_stages)) and (v_dates is null or vis.exam_date_id = any(v_dates))
                           and (v_campuses is null or vis.campus = any(v_campuses))
                           and (v_form is null or vis.form_stage = any(v_form)) and (v_pay is null or vis.pay_stage = any(v_pay)) group by vis.status) x),
           'vsat',   (select coalesce(jsonb_object_agg(coalesce(x.exam_date_id::text, 'none'), x.n), '{}'::jsonb) from (
                        select vis.exam_date_id, count(*) n from vis
                         where (v_stages is null or vis.stage = any(v_stages)) and (v_statuses is null or vis.status = any(v_statuses))
                           and (v_campuses is null or vis.campus = any(v_campuses))
                           and (v_form is null or vis.form_stage = any(v_form)) and (v_pay is null or vis.pay_stage = any(v_pay)) group by vis.exam_date_id) x),
           'campus', (select coalesce(jsonb_object_agg(coalesce(x.campus, 'none'), x.n), '{}'::jsonb) from (
                        select vis.campus, count(*) n from vis
                         where (v_stages is null or vis.stage = any(v_stages)) and (v_statuses is null or vis.status = any(v_statuses))
                           and (v_dates is null or vis.exam_date_id = any(v_dates))
                           and (v_form is null or vis.form_stage = any(v_form)) and (v_pay is null or vis.pay_stage = any(v_pay)) group by vis.campus) x),
           'form_stage', (select coalesce(jsonb_object_agg(coalesce(x.form_stage, 'none'), x.n), '{}'::jsonb) from (
                        select vis.form_stage, count(*) n from vis
                         where (v_stages is null or vis.stage = any(v_stages)) and (v_statuses is null or vis.status = any(v_statuses))
                           and (v_dates is null or vis.exam_date_id = any(v_dates)) and (v_campuses is null or vis.campus = any(v_campuses))
                           and (v_pay is null or vis.pay_stage = any(v_pay)) group by vis.form_stage) x),
           'payment_stage', case when mgr then (select coalesce(jsonb_object_agg(coalesce(x.pay_stage, 'none'), x.n), '{}'::jsonb) from (
                        select vis.pay_stage, count(*) n from vis
                         where (v_stages is null or vis.stage = any(v_stages)) and (v_statuses is null or vis.status = any(v_statuses))
                           and (v_dates is null or vis.exam_date_id = any(v_dates)) and (v_campuses is null or vis.campus = any(v_campuses))
                           and (v_form is null or vis.form_stage = any(v_form)) group by vis.pay_stage) x) else '{}'::jsonb end) end,
         (select coalesce(jsonb_agg(
                   jsonb_build_object('application_id', pv.application_id, 'stage', pv.stage, 'status', pv.status, 'attempt_no', pv.attempt_no)
                   || coalesce((select jsonb_object_agg(c, pv.v -> c) from unnest(v_cols) c), '{}'::jsonb)
                   order by pv.stage_changed_at desc, pv.application_id), '[]'::jsonb)
            from pagev pv)
    into total, facets, rows;

  return jsonb_build_object('total', total, 'facets', facets, 'rows', rows, 'limit', v_limit, 'offset', v_offset, 'can_manage', mgr);
end $function$;
revoke all on function public.vsat__grid(jsonb,integer,boolean,boolean) from public, anon, authenticated, service_role; grant EXECUTE on function public.vsat__grid(jsonb,integer,boolean,boolean) to service_role;
-- function vsat__sheet_pctl(numeric) (production's pre-release body, md5 165fdf0f9690)
CREATE OR REPLACE FUNCTION public.vsat__sheet_pctl(p numeric)
 RETURNS numeric
 LANGUAGE sql
 IMMUTABLE
 SET search_path TO ''
AS $function$
  select case when p is null then null
              when p - floor(p) = 0.5 then case when mod(floor(p), 2) = 0 then floor(p) else floor(p) + 1 end
              else round(p) end
$function$;
revoke all on function public.vsat__sheet_pctl(numeric) from public, anon, authenticated, service_role; grant EXECUTE on function public.vsat__sheet_pctl(numeric) to service_role;
-- function vsat__vps_calculated(numeric,numeric,uuid) (production's pre-release body, md5 3d2ebfd53506)
CREATE OR REPLACE FUNCTION public.vsat__vps_calculated(p_stored numeric, p_percentile numeric, p_exam_date_id uuid)
 RETURNS numeric
 LANGUAGE sql
 STABLE
 SET search_path TO ''
AS $function$
  select coalesce(p_stored, case when p_percentile is not null then public.vsat_calc_vps(public.vsat__sheet_pctl(p_percentile), coalesce(
           (select d.vps_anchors from public.vsat_exam_dates d where d.id = p_exam_date_id),
           (select s.vps_anchors from public.vsat_exam_settings s order by s.id limit 1))) end)
$function$;
revoke all on function public.vsat__vps_calculated(numeric,numeric,uuid) from public, anon, authenticated, service_role; grant EXECUTE on function public.vsat__vps_calculated(numeric,numeric,uuid) to service_role;
-- function vsat_assign_counsellor(jsonb) (production's pre-release body, md5 e39021020106)
CREATE OR REPLACE FUNCTION public.vsat_assign_counsellor(p jsonb)
 RETURNS jsonb
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO ''
AS $function$
declare app text; cid uuid; slot timestamptz; link text; vp public.vsat_pipeline; v_campus text; n int;
begin
  if auth.uid() is null then raise exception 'NOT_SIGNED_IN' using errcode = '42501'; end if;
  perform public.vsat__check_keys(p, array['application_id', 'counsellor_id', 'slot_datetime', 'meeting_link']);
  app := public.vsat__txt(p, 'application_id', 64, true);
  select * into vp from public.vsat_pipeline where application_id = app;
  if not found then
    if public.vsat__can_manage(null) then raise exception 'NOT_IN_PIPELINE' using errcode = 'P0002'; end if;
    raise exception 'FORBIDDEN' using errcode = '42501';
  end if;
  select public.vsat__campus_key(am.campus_applied) into v_campus from public.application_manager am where am.application_id = app;
  if not public.vsat__can_manage(v_campus) then raise exception 'FORBIDDEN' using errcode = '42501'; end if;
  begin cid := (public.vsat__txt(p, 'counsellor_id', 40, true))::uuid; exception when invalid_text_representation then raise exception 'BAD_VALUE: counsellor_id' using errcode = '22023'; end;
  if public.vsat__txt(p, 'slot_datetime', 40, true) !~ '^\d{4}-\d{2}-\d{2}T\d{2}:\d{2}(:\d{2}(\.\d{1,6})?)?(Z|[+-]\d{2}:?\d{2})$' then raise exception 'BAD_VALUE: slot_datetime' using errcode = '22023'; end if;
  begin slot := (public.vsat__txt(p, 'slot_datetime', 40, true))::timestamptz; exception when others then raise exception 'BAD_VALUE: slot_datetime' using errcode = '22023'; end;
  link := public.vsat__txt(p, 'meeting_link', 300, false);
  if link is not null and link !~ '^https://[a-z0-9.-]+/' then raise exception 'BAD_VALUE: meeting_link' using errcode = '22023'; end if;
  if not exists (select 1 from public.vsat_team t where t.user_id = cid and t.role = 'counsellor' and t.active) then
    raise exception 'NOT_A_COUNSELLOR' using errcode = '22023';
  end if;
  if vp.stage not in ('pi_cleared', 'counselling_scheduled') or vp.status = 'not_selected' then
    raise exception 'WRONG_STAGE' using errcode = '22023';
  end if;
  if exists (select 1 from public.counselling_assignments a where a.counsellor_id = cid and a.slot_datetime = slot
              and not (a.application_id = app and a.attempt_no = vp.attempt_no)) then
    raise exception 'SLOT_TAKEN' using errcode = '23505';
  end if;

  update public.counselling_assignments a
     set counsellor_id = cid, slot_datetime = slot, zoom_link = coalesce(link, a.zoom_link), attendance = 'scheduled',
         reschedule_count = coalesce(a.reschedule_count, 0) + 1
   where a.application_id = app and a.attempt_no = vp.attempt_no;
  get diagnostics n = row_count;
  if n = 0 then
    insert into public.counselling_assignments (application_id, attempt_no, counsellor_id, slot_datetime, zoom_link, attendance, reschedule_count)
    values (app, vp.attempt_no, cid, slot, link, 'scheduled', 0);
  end if;
  if vp.stage <> 'counselling_scheduled' or vp.status <> 'active' then
    perform public.vsat__move_checked(app, 'counselling_scheduled', 'active',
      case when vp.status <> 'active' then 'counselling assigned' end, null, 'manual');
  end if;
  return public.vsat_student(app);
end $function$;
revoke all on function public.vsat_assign_counsellor(jsonb) from public, anon, authenticated, service_role; grant EXECUTE on function public.vsat_assign_counsellor(jsonb) to authenticated; grant EXECUTE on function public.vsat_assign_counsellor(jsonb) to service_role;
-- function vsat_assign_interview(jsonb) (production's pre-release body, md5 8789e4c02e45)
CREATE OR REPLACE FUNCTION public.vsat_assign_interview(p jsonb)
 RETURNS jsonb
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO ''
AS $function$
declare app text; iid uuid; slot timestamptz; link text; vp public.vsat_pipeline; v_campus text; n int;
begin
  if auth.uid() is null then raise exception 'NOT_SIGNED_IN' using errcode = '42501'; end if;
  perform public.vsat__check_keys(p, array['application_id', 'interviewer_id', 'slot_datetime', 'meet_link']);
  app := public.vsat__txt(p, 'application_id', 64, true);
  select * into vp from public.vsat_pipeline where application_id = app;
  if not found then
    if public.vsat__can_manage(null) then raise exception 'NOT_IN_PIPELINE' using errcode = 'P0002'; end if;
    raise exception 'FORBIDDEN' using errcode = '42501';
  end if;
  select public.vsat__campus_key(am.campus_applied) into v_campus from public.application_manager am where am.application_id = app;
  if not public.vsat__can_manage(v_campus) then raise exception 'FORBIDDEN' using errcode = '42501'; end if;
  begin iid := (public.vsat__txt(p, 'interviewer_id', 40, true))::uuid; exception when invalid_text_representation then raise exception 'BAD_VALUE: interviewer_id' using errcode = '22023'; end;
  if public.vsat__txt(p, 'slot_datetime', 40, true) !~ '^\d{4}-\d{2}-\d{2}T\d{2}:\d{2}(:\d{2}(\.\d{1,6})?)?(Z|[+-]\d{2}:?\d{2})$' then raise exception 'BAD_VALUE: slot_datetime' using errcode = '22023'; end if;
  begin slot := (public.vsat__txt(p, 'slot_datetime', 40, true))::timestamptz; exception when others then raise exception 'BAD_VALUE: slot_datetime' using errcode = '22023'; end;
  link := public.vsat__txt(p, 'meet_link', 300, false);
  if link is not null and link !~ '^https://[a-z0-9.-]+/' then raise exception 'BAD_VALUE: meet_link' using errcode = '22023'; end if;
  if not exists (select 1 from public.vsat_team t where t.user_id = iid and t.role = 'interviewer' and t.active) then
    raise exception 'NOT_AN_INTERVIEWER' using errcode = '22023';
  end if;
  if vp.stage not in ('vsat_cleared', 'interview_scheduled') or vp.status = 'not_selected' then
    raise exception 'WRONG_STAGE' using errcode = '22023';
  end if;
  if exists (select 1 from public.interview_assignments a where a.interviewer_id = iid and a.slot_datetime = slot
              and not (a.application_id = app and a.attempt_no = vp.attempt_no)) then
    raise exception 'SLOT_TAKEN' using errcode = '23505';
  end if;

  update public.interview_assignments a
     set interviewer_id = iid, slot_datetime = slot, meet_link = coalesce(link, a.meet_link), attendance = 'scheduled',
         reschedule_count = coalesce(a.reschedule_count, 0) + 1
   where a.application_id = app and a.attempt_no = vp.attempt_no;
  get diagnostics n = row_count;
  if n = 0 then
    insert into public.interview_assignments (application_id, attempt_no, interviewer_id, slot_datetime, meet_link, attendance, reschedule_count)
    values (app, vp.attempt_no, iid, slot, link, 'scheduled', 0);
  end if;
  if vp.stage <> 'interview_scheduled' or vp.status <> 'active' then
    perform public.vsat__move_checked(app, 'interview_scheduled', 'active',
      case when vp.status <> 'active' then 'interview assigned' end, null, 'manual');
  end if;
  return public.vsat_student(app);
end $function$;
revoke all on function public.vsat_assign_interview(jsonb) from public, anon, authenticated, service_role; grant EXECUTE on function public.vsat_assign_interview(jsonb) to authenticated; grant EXECUTE on function public.vsat_assign_interview(jsonb) to service_role;
-- function vsat_exam_analysis(jsonb) (production's pre-release body, md5 aaff284f0cc9)
CREATE OR REPLACE FUNCTION public.vsat_exam_analysis(p jsonb)
 RETURNS jsonb
 LANGUAGE plpgsql
 STABLE SECURITY DEFINER
 SET search_path TO ''
AS $function$
declare
  uid uuid := auth.uid(); f_admin boolean; f_adm boolean; f_adm_all boolean; adm_campuses text[];
  v_dates uuid[]; v_cut numeric; v_vps numeric; r jsonb;
begin
  if uid is null then raise exception 'NOT_SIGNED_IN' using errcode = '42501'; end if;
  perform public.vsat__check_keys(p, array['exam_date_ids', 'percentile']);
  f_admin := coalesce(public.is_admin(), false);
  select bool_or(true), bool_or(t.campus is null), array_agg(t.campus) filter (where t.campus is not null)
    into f_adm, f_adm_all, adm_campuses
    from public.vsat_team t where t.user_id = uid and t.role = 'admissions' and t.active;
  f_adm := coalesce(f_adm, false); f_adm_all := coalesce(f_adm_all, false);
  if not (f_admin or f_adm) then raise exception 'FORBIDDEN' using errcode = '42501'; end if;

  if jsonb_typeof(p->'exam_date_ids') is distinct from 'array' or jsonb_array_length(p->'exam_date_ids') not between 1 and 20 then
    raise exception 'BAD_VALUE: exam_date_ids' using errcode = '22023';
  end if;
  begin
    select array_agg(x::uuid) into v_dates from jsonb_array_elements_text(p->'exam_date_ids') x;
  exception when others then raise exception 'BAD_VALUE: exam_date_ids' using errcode = '22023'; end;
  v_cut := public.vsat__settings_num(p, 'percentile', 0, 100, false);
  if v_cut is not null and array_length(v_dates, 1) = 1 then
    select (public.vsat__cut_curve(v_cut, coalesce(d.vps_anchors, s.vps_anchors))->>'vps')::numeric into v_vps
      from public.vsat_exam_dates d cross join (select * from public.vsat_exam_settings order by id limit 1) s where d.id = v_dates[1];
  end if;

  with pop as materialized (
    select public.vsat__sheet_pctl(am.exam_percentile) pctl, public.vsat__exam_pct(am.exam_obtained_marks, am.exam_max_marks) pct,
           case when lower(btrim(coalesce(am.gender, ''))) in ('male', 'm') then 'male'
                when lower(btrim(coalesce(am.gender, ''))) in ('female', 'f') then 'female' else 'other' end g,
           coalesce(public.vsat__campus_key(am.campus_applied), 'none') campus,
           coalesce(pr.verdict = 'disqualified', false) dq
      from public.vsat_pipeline vp
      join public.application_manager am on am.application_id = vp.application_id
      left join public.vsat_proctoring pr on pr.application_id = vp.application_id and pr.attempt_no = vp.attempt_no
     where am.exam_date_id = any(v_dates)
       and (f_admin or f_adm_all or public.vsat__campus_key(am.campus_applied) is null
            or public.vsat__campus_key(am.campus_applied) = any(adm_campuses))
  ), t as (select * from pop where pctl is not null), ok as (select * from t where not dq),
  cut as (select * from ok where v_cut is not null and pctl >= v_cut)
  select jsonb_build_object(
    'booked',         (select count(*) from pop),
    'takers',         (select count(*) from t),
    'disqualified',   (select count(*) from t where dq),
    'avg_percentage', (select round(avg(pct), 2) from t),
    'avg_percentile', (select round(avg(pctl), 2) from t),
    'above_70',       (select count(*) from t where pctl > 70),
    'slabs', jsonb_build_array(
      jsonb_build_object('label', '0–20',  'n', (select count(*) from ok where pctl < 20)),
      jsonb_build_object('label', '20–40', 'n', (select count(*) from ok where pctl >= 20 and pctl < 40)),
      jsonb_build_object('label', '40–60', 'n', (select count(*) from ok where pctl >= 40 and pctl < 60)),
      jsonb_build_object('label', '60–80', 'n', (select count(*) from ok where pctl >= 60 and pctl < 80)),
      jsonb_build_object('label', '80+',   'n', (select count(*) from ok where pctl >= 80))),
    'gender', jsonb_build_object('male', (select count(*) from ok where g = 'male'), 'female', (select count(*) from ok where g = 'female'),
                                 'other', (select count(*) from ok where g = 'other')),
    'cutoff', case when v_cut is null then null else jsonb_build_object(
      'percentile', v_cut, 'vps', v_vps,
      'total', (select count(*) from cut),
      'by_campus', (select coalesce(jsonb_object_agg(c.campus, c.v), '{}'::jsonb) from (
                      select cut.campus, jsonb_build_object('male', count(*) filter (where g = 'male'), 'female', count(*) filter (where g = 'female'),
                                                            'other', count(*) filter (where g = 'other'), 'total', count(*)) v
                        from cut group by cut.campus) c),
      'overall', jsonb_build_object('male', (select count(*) from cut where g = 'male'), 'female', (select count(*) from cut where g = 'female'),
                                    'other', (select count(*) from cut where g = 'other'))) end)
    into r;
  return r;
end $function$;
revoke all on function public.vsat_exam_analysis(jsonb) from public, anon, authenticated, service_role; grant EXECUTE on function public.vsat_exam_analysis(jsonb) to authenticated; grant EXECUTE on function public.vsat_exam_analysis(jsonb) to service_role;
-- function vsat_profile_start(text) (production's pre-release body, md5 d3ba685dee08)
CREATE OR REPLACE FUNCTION public.vsat_profile_start(p_application_id text)
 RETURNS jsonb
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO ''
AS $function$
declare
  vp public.vsat_pipeline; am public.application_manager; ia public.interview_assignments; ca public.counselling_assignments;
  v_campus text; run uuid; f jsonb; iv_name text; vsat_pct numeric;
begin
  if auth.uid() is null then raise exception 'NOT_SIGNED_IN' using errcode = '42501'; end if;
  if p_application_id is null or char_length(p_application_id) > 64 then raise exception 'BAD_VALUE: application_id' using errcode = '22023'; end if;
  select * into vp from public.vsat_pipeline where application_id = p_application_id;
  if not found then raise exception 'FORBIDDEN' using errcode = '42501'; end if;
  select * into am from public.application_manager where application_id = p_application_id;
  v_campus := public.vsat__campus_key(am.campus_applied);
  if not public.vsat__can_manage(v_campus) and not public.vsat__is_assigned('counsellor', p_application_id, vp.attempt_no) then
    raise exception 'FORBIDDEN' using errcode = '42501';
  end if;
  select * into ca from public.counselling_assignments c
   where c.application_id = p_application_id and c.attempt_no = vp.attempt_no order by c.created_at desc limit 1;
  if not found then raise exception 'NEEDS_COUNSELLOR' using errcode = '22023'; end if;

  if (select count(*) from public.vsat_profile_runs r where r.user_id = auth.uid() and r.created_at > now() - interval '1 hour') >= 30 then
    raise exception 'RATE_LIMITED' using errcode = '54000';
  end if;
  if exists (select 1 from public.vsat_profile_runs r where r.application_id = p_application_id and r.status = 'started'
               and r.created_at > now() - interval '2 minutes') then
    raise exception 'IN_PROGRESS' using errcode = '55006';
  end if;

  select * into ia from public.interview_assignments a
   where a.application_id = p_application_id and a.attempt_no = vp.attempt_no order by a.created_at desc limit 1;
  select coalesce(p.full_name, p.email) into iv_name from public.profiles p where p.id = ia.interviewer_id;
  vsat_pct := case when am.exam_max_marks > 0 then round(am.exam_obtained_marks / am.exam_max_marks * 100, 2) end;

  select coalesce(jsonb_agg(jsonb_build_array(x.label, x.val) order by x.n), '[]'::jsonb) into f
    from (values
      (1,  'Name', am.registered_name),
      (2,  'Gender', am.gender),
      (3,  'DOB', am.date_of_birth::text),
      (4,  'Campus Preference', am.campus_applied),
      (5,  'State', am.state),
      (6,  'City', am.city),
      (7,  'Year Of Passing 10th Class', am.class10_year::text),
      (8,  'Class 10th Percentage', am.class10_percentage::text),
      (9,  'Math Score In Xth/SSC', am.class10_maths_percentage::text),
      (10, 'Year Of Passing 12th Class', am.class12_year::text),
      (11, 'Score / Slabs (12th)', am.class12_percentage::text),
      (12, 'Math Score In XIIth', am.class12_maths_percentage::text),
      (13, 'PCM marks in 12th (Physics / Chemistry / Maths)',
           case when coalesce(am.marks_physics_12, am.marks_chemistry_12, am.marks_maths_12) is not null
                then concat_ws(' / ', am.marks_physics_12, am.marks_chemistry_12, am.marks_maths_12) end),
      (14, 'Registered For JEE Mains', case am.jee_registered when true then 'Yes' when false then 'No' end),
      (15, 'When Did You Appear For JEE Mains', am.jee_appeared_when::text),
      (16, 'JEE Mains Percentile', coalesce(ia.jee_pct, case when am.jee_registered then am.entrance_percentile end)::text),
      (17, 'JEE Mains Maths Percentile', coalesce(ia.jee_maths_pct, case when am.jee_registered then am.jee_main_maths_percentile end)::text),
      (18, 'Studied Computer Science', case am.studied_cs when true then 'Yes' when false then 'No' end),
      (19, 'Computer Science Experience', am.cs_experience::text),
      (20, 'VPS (out of 10)', am.vps_score::text),
      (21, 'VSAT Score (marks obtained, out of the maximum marks)', case when am.exam_obtained_marks is null then null when am.exam_max_marks > 0 then trim_scale(am.exam_obtained_marks)::text || ' out of ' || trim_scale(am.exam_max_marks)::text else am.exam_obtained_marks::text end),
      (22, 'VSAT Percentage', vsat_pct::text),
      (23, 'VSAT section marks (each out of its section maximum)', public.vsat__profile_sections(am.application_id)),
      (24, 'Interview Score (out of 5)', ia.weighted_avg::text),
      (25, 'Interviewer Name', iv_name),
      (26, 'Fathers Occupation', am.father_occupation),
      (27, 'Mothers Occupation', am.mother_occupation),
      (28, 'Communication & Behavioural Skills (out of 5)', ia.rubric_behavioural::text),
      (29, 'Behavioural & Communication — Remarks', ia.remarks->>'communication'),
      (30, 'Guesstimate & Logical Reasoning (out of 5)', ia.rubric_math::text),
      (31, 'Cheating seen while solving questions', case ia.cheating_seen when true then 'Yes' when false then 'No' end),
      (32, 'Passion & Motivation for Computer Science (out of 5)', ia.rubric_passion::text),
      (33, 'Passion & Motivation for CS — Remarks', ia.remarks->>'passion'),
      (34, 'Achievements & Extracurricular Activities (out of 5)', ia.rubric_achievements::text),
      (35, 'National-level certificate asked to be shared', case ia.cert_asked when true then 'Yes' when false then 'No' end),
      (36, 'Achievement & Extracurricular — Remarks', ia.remarks->>'achievements'),
      (37, 'Why This Program? (out of 5)', ia.rubric_why_program::text),
      (38, 'Why This Program — Remarks', ia.remarks->>'why_program'),
      (39, 'Guesstimate & Logical Reasoning — Remarks', ia.remarks->>'logic'),
      (40, 'Financial Capability (High: ₹15L+ a year; Medium: ₹6–15L; Low: under ₹6L)', initcap(ia.financial_capability)),
      (41, 'Why? (Financial explanation)', ia.financial_reason),
      (42, 'Why should Vedam accept your application and what could the batch learn from you?', ia.why_accept),
      (43, 'Scholarship Awarded (%)', coalesce(ca.actual_pct, ca.scholarship_pct)::text),
      (44, 'Final Verdict', coalesce(ia.interviewer_verdict, ia.result))
    ) x(n, label, val)
   where x.val is not null and btrim(x.val) <> '';

  insert into public.vsat_profile_runs (application_id, attempt_no, user_id) values (p_application_id, vp.attempt_no, auth.uid())
  returning id into run;
  return jsonb_build_object('run_id', run, 'fields', f);
end $function$;
revoke all on function public.vsat_profile_start(text) from public, anon, authenticated, service_role; grant EXECUTE on function public.vsat_profile_start(text) to authenticated; grant EXECUTE on function public.vsat_profile_start(text) to service_role;
-- function vsat_select_for_pi(jsonb) (production's pre-release body, md5 23c41963f1a8)
CREATE OR REPLACE FUNCTION public.vsat_select_for_pi(p jsonb)
 RETURNS jsonb
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO ''
AS $function$
declare
  v_date uuid; v_cut numeric; v_apply boolean := false; v_note text; v_expected int; v_label text; v_anchors jsonb; v_vps numeric; v_curve jsonb; v_new jsonb;
  v_old jsonb; v_reason text; rec record; r jsonb; n_sel int; picks jsonb;
  moved int := 0; unchanged int := 0; skipped jsonb := '[]'::jsonb; summary jsonb;
begin
  perform public.vsat__settings_admin();   -- NOT_SIGNED_IN / FORBIDDEN (admins only: it sets the VSAT's cut-off)
  perform public.vsat__check_keys(p, array['exam_date_id', 'percentile', 'apply', 'note', 'expected_count']);
  begin v_date := (p->>'exam_date_id')::uuid; exception when others then raise exception 'BAD_VALUE: exam_date_id' using errcode = '22023'; end;
  select d.label, coalesce(d.vps_anchors, s.vps_anchors), jsonb_build_object('vps_anchors', d.vps_anchors, 'cleared_vps_cutoff', d.cleared_vps_cutoff)
    into v_label, v_anchors, v_old
    from public.vsat_exam_dates d cross join (select * from public.vsat_exam_settings order by id limit 1) s where d.id = v_date;
  if v_date is null or v_label is null then raise exception 'BAD_VALUE: exam_date_id' using errcode = '22023'; end if;
  v_cut := public.vsat__settings_num(p, 'percentile', 0, 100, true);
  if p ? 'apply' then
    if jsonb_typeof(p->'apply') <> 'boolean' then raise exception 'BAD_VALUE: apply' using errcode = '22023'; end if;
    v_apply := (p->>'apply')::boolean;
  end if;
  if p ? 'note' and jsonb_typeof(p->'note') not in ('string', 'null') then raise exception 'BAD_VALUE: note' using errcode = '22023'; end if;
  v_note := nullif(btrim(coalesce(p->>'note', '')), '');
  if char_length(coalesce(v_note, '')) > 300 then raise exception 'BAD_VALUE: note' using errcode = '22023'; end if;
  if p ? 'expected_count' then
    if jsonb_typeof(p->'expected_count') <> 'number' then raise exception 'BAD_VALUE: expected_count' using errcode = '22023'; end if;
    v_expected := (p->>'expected_count')::numeric::int;
  end if;
  v_curve := public.vsat__cut_curve(v_cut, v_anchors);  -- 0195: the cut-off percentile gets the curve's pass VPS (sheet: "VPS (65)")
  v_vps := (v_curve->>'vps')::numeric;

  -- every student of this VSAT, with the one bucket they fall in (kept as json so preview and apply read the same list)
  select coalesce(jsonb_agg(jsonb_build_object('application_id', x.application_id, 'application_no', x.application_no, 'name', x.name,
           'stage', x.stage, 'pctl', x.pctl, 'g', x.g, 'campus', x.campus,
           'bucket', case when x.pctl is null then 'no_result'
                          when x.dq then 'disqualified'
                          when x.pctl < v_cut then 'below_cutoff'
                          when public.vsat__stage_order(x.stage) >= public.vsat__stage_order('vsat_cleared') then 'already_selected'
                          when x.status <> 'active' then 'not_active'
                          when x.eligible is false then 'not_eligible'
                          else 'selected' end)), '[]'::jsonb)
    into picks
    from (
      select vp.application_id, am.application_no, am.registered_name name, vp.stage, vp.status, public.vsat__sheet_pctl(am.exam_percentile) pctl,
             case when lower(btrim(coalesce(am.gender, ''))) in ('male', 'm') then 'male'
                  when lower(btrim(coalesce(am.gender, ''))) in ('female', 'f') then 'female' else 'other' end g,
             public.vsat__campus_key(am.campus_applied) campus,
             coalesce(pr.verdict = 'disqualified', false) dq,
             coalesce((public.vsat__override_of(am.application_id, 'eligible') #>> '{}')::boolean,
                      (public.vsat__elig(am.class10_year, am.class12_year, am.marks_physics_12, am.marks_chemistry_12, am.marks_maths_12,
                                         am.class12_percentage)->>'eligible')::boolean) eligible
        from public.vsat_pipeline vp
        join public.application_manager am on am.application_id = vp.application_id
        left join public.vsat_proctoring pr on pr.application_id = vp.application_id and pr.attempt_no = vp.attempt_no
       where am.exam_date_id = v_date) x;

  with k as (select * from jsonb_to_recordset(picks) as t(application_id text, application_no text, name text, stage text, pctl numeric,
                                                          g text, campus text, bucket text)),
       s as (select * from k where k.bucket = 'selected')
  select count(*)::int, jsonb_build_object(
    'vsat', v_label, 'exam_date_id', v_date, 'percentile', v_cut, 'vps_cutoff', v_vps, 'vps_anchors', case when (v_curve->>'moved')::boolean then v_curve->'anchors' end,
    'counts', (select jsonb_object_agg(b.bucket, (select count(*) from k where k.bucket = b.bucket))
                 from unnest(array['selected', 'below_cutoff', 'disqualified', 'no_result', 'already_selected', 'not_active', 'not_eligible']) b(bucket)),
    'selected', jsonb_build_object(
      'total', count(*),
      'male', count(*) filter (where s.g = 'male'), 'female', count(*) filter (where s.g = 'female'), 'other', count(*) filter (where s.g = 'other'),
      'pune', count(*) filter (where s.campus = 'pune'), 'gurugram', count(*) filter (where s.campus = 'gurugram')),
    'candidates', (select coalesce(jsonb_agg(jsonb_build_object('application_id', c.application_id, 'application_no', c.application_no, 'name', c.name,
                                                               'percentile', c.pctl, 'gender', c.g, 'campus', c.campus, 'stage', c.stage)
                                             order by c.pctl desc, c.application_id), '[]'::jsonb)
                     from (select * from s order by s.pctl desc, s.application_id limit 1000) c))
    into n_sel, summary
    from s;

  if not v_apply then return summary || jsonb_build_object('applied', false); end if;

  if v_expected is not null and v_expected <> n_sel then raise exception 'COUNT_CHANGED' using errcode = '40001'; end if;
  if n_sel > 1000 then raise exception 'TOO_MANY_ROWS' using errcode = '54000'; end if;
  v_reason := left(format('Selected for PI · %s · percentile ≥ %s (VPS ≥ %s)', v_label, v_cut, coalesce(v_vps::text, '—'))
                   || coalesce(' · ' || v_note, ''), 500);
  for rec in select t.application_id, t.stage from jsonb_to_recordset(picks) as t(application_id text, stage text, pctl numeric, bucket text)
              where t.bucket = 'selected' order by t.pctl desc, t.application_id loop
    begin
      r := public.vsat__move_checked(rec.application_id, 'vsat_cleared', 'active', v_reason, rec.stage, 'bulk');
      if (r->>'changed')::boolean then moved := moved + 1; else unchanged := unchanged + 1; end if;
    exception when others then
      skipped := skipped || jsonb_build_object('application_id', rec.application_id, 'code', sqlerrm);
    end;
  end loop;
  -- the VSAT remembers the VPS cut-off it was cleared at (reference; audited like a settings change)
  v_new := case when (v_curve->>'moved')::boolean then v_curve->'anchors' else v_old->'vps_anchors' end;
  if v_old->'cleared_vps_cutoff' is distinct from to_jsonb(v_vps) or v_old->'vps_anchors' is distinct from v_new then
    update public.vsat_exam_dates set cleared_vps_cutoff = v_vps, updated_at = now(),
           vps_anchors = case when (v_curve->>'moved')::boolean then v_curve->'anchors' else vps_anchors end where id = v_date;
    perform public.vsat__settings_log('vsat', v_date::text, v_old,
      jsonb_build_object('vps_anchors', v_new, 'cleared_vps_cutoff', v_vps, 'source', 'select_for_pi', 'percentile', v_cut));
  end if;
  return summary || jsonb_build_object('applied', true, 'moved', moved, 'unchanged', unchanged, 'skipped', skipped);
end $function$;
revoke all on function public.vsat_select_for_pi(jsonb) from public, anon, authenticated, service_role; grant EXECUTE on function public.vsat_select_for_pi(jsonb) to authenticated; grant EXECUTE on function public.vsat_select_for_pi(jsonb) to service_role;
-- function vsat_submit_counselling(jsonb) (production's pre-release body, md5 c2bec6b52031)
CREATE OR REPLACE FUNCTION public.vsat_submit_counselling(p jsonb)
 RETURNS jsonb
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO ''
AS $function$
declare
  app text; vp public.vsat_pipeline; ca public.counselling_assignments; v_campus text; mgr boolean;
  pre jsonb; step numeric; rating int; fin jsonb; actual numeric; calc numeric; v_given numeric; v_reason text; v_fb text;
begin
  if auth.uid() is null then raise exception 'NOT_SIGNED_IN' using errcode = '42501'; end if;
  perform public.vsat__check_keys(p, array['application_id', 'remarks', 'actual_pct', 'actual_reason', 'feedback']);
  app := public.vsat__txt(p, 'application_id', 64, true);
  select * into vp from public.vsat_pipeline where application_id = app;
  if not found then raise exception 'FORBIDDEN' using errcode = '42501'; end if;
  select public.vsat__campus_key(am.campus_applied) into v_campus from public.application_manager am where am.application_id = app;
  mgr := public.vsat__can_manage(v_campus);
  if not mgr and not public.vsat__is_assigned('counsellor', app, vp.attempt_no) then raise exception 'FORBIDDEN' using errcode = '42501'; end if;
  if vp.stage <> 'counselling_scheduled' then raise exception 'WRONG_STAGE' using errcode = '22023'; end if;
  select * into ca from public.counselling_assignments c where c.application_id = app and c.attempt_no = vp.attempt_no order by c.created_at desc limit 1;
  if not found then raise exception 'NEEDS_COUNSELLOR' using errcode = '22023'; end if;
  -- 0227: "Likeliness to pay" (High / Medium / Low = likely / may_or_may_not / unlikely) is required
  v_fb := public.vsat__txt(p, 'feedback', 20, false);
  if v_fb is null then raise exception 'FEEDBACK_REQUIRED' using errcode = '22023'; end if;
  if v_fb not in ('likely', 'may_or_may_not', 'unlikely') then raise exception 'BAD_VALUE: feedback' using errcode = '22023'; end if;

  pre := public.vsat_scholarship_preview(app);
  step := (pre->>'auto_step')::numeric;
  if step is null then raise exception 'NO_BAND' using errcode = '22023'; end if;
  rating := (pre->>'special_rating')::int;
  fin := public.vsat_calc_final_scholarship(step, (pre->>'jee_floor')::numeric, rating, v_campus);
  calc := (fin->>'pct')::numeric;

  -- 0215: the counsellor may give another whole-number % (0-100); a reason is required when it differs from the system's
  v_given := public.vsat__num(p, 'actual_pct', 0, 100, false);
  if v_given is not null and v_given <> trunc(v_given) then raise exception 'BAD_VALUE: actual_pct' using errcode = '22023'; end if;
  v_reason := nullif(btrim(coalesce(public.vsat__txt(p, 'actual_reason', 500, false), '')), '');
  actual := coalesce(v_given, calc);
  if actual <> calc and (v_reason is null or char_length(v_reason) < 3) then raise exception 'REASON_REQUIRED' using errcode = '22023'; end if;

  update public.counselling_assignments c set
    calc_score = (pre->>'score')::numeric, calc_case = pre->>'case', calc_category = (pre->>'category')::int, award_steps = pre->'award_steps',
    calc_inputs = pre->'inputs', chosen_step = step, jee_floor = (pre->>'jee_floor')::numeric, special_rating = rating,
    bonus_applied = (fin->>'bonus_applied')::boolean, calculated_pct = calc, actual_pct = actual,
    actual_reason = case when actual <> calc then v_reason end, counsellor_remarks = public.vsat__txt(p, 'remarks', 2000, false),
    counsellor_feedback = v_fb,
    scholarship_pct = actual, scholarship_category = (pre->>'category')::int,
    pay_timeline_days = (select s.offer_days from public.vsat_campus_settings s where s.campus = v_campus),
    attendance = 'done', submitted_at = now(), submitted_by = auth.uid()
   where c.id = ca.id;

  if vp.attempt_no = 2 then
    update public.application_manager set counselling_status_2 = 'done', scholarship_pct_2 = actual, scholarship_category_2 = (pre->>'category')::int,
           scholarship_percentage = actual where application_id = app;
  else
    update public.application_manager set counselling_status_1 = 'done', scholarship_pct_1 = actual, scholarship_category_1 = (pre->>'category')::int,
           scholarship_percentage = actual where application_id = app;
  end if;

  perform public.vsat__move(app, 'counselled', 'active', null, 'manual', auth.uid(), null);
  return jsonb_build_object('step', step, 'calculated_pct', fin->'pct', 'actual_pct', actual, 'overridden', actual <> calc, 'category', pre->'category',
                            'bonus_applied', fin->'bonus_applied', 'special_rating', rating, 'jee_floor_applied', fin->'jee_floor_applied', 'stage', 'counselled');
end $function$;
revoke all on function public.vsat_submit_counselling(jsonb) from public, anon, authenticated, service_role; grant EXECUTE on function public.vsat_submit_counselling(jsonb) to authenticated; grant EXECUTE on function public.vsat_submit_counselling(jsonb) to service_role;
-- function vsat_submit_interview(jsonb) (production's pre-release body, md5 6b3236b70aed)
CREATE OR REPLACE FUNCTION public.vsat_submit_interview(p jsonb)
 RETURNS jsonb
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO ''
AS $function$
declare
  app text; vp public.vsat_pipeline; ia public.interview_assignments; v_campus text; mgr boolean;
  c numeric; l numeric; pa numeric; ac numeric; w numeric; rem jsonb := '{}'::jsonb; k text; calc jsonb; cheat boolean; verdict text;
  fin text;
begin
  if auth.uid() is null then raise exception 'NOT_SIGNED_IN' using errcode = '42501'; end if;
  perform public.vsat__check_keys(p, array['application_id', 'communication', 'logic', 'passion', 'achievements', 'why_program', 'remarks',
    'cheating_seen', 'interviewer_verdict', 'coding_talent', 'cert_asked', 'drop_year', 'previous_jee', 'jee_pct', 'jee_maths_pct',
    'expected_jee_pct', 'other_exams', 'class10_pct', 'class11_pct', 'class12_pct', 'financial_capability', 'financial_reason', 'why_accept']);
  app := public.vsat__txt(p, 'application_id', 64, true);
  select * into vp from public.vsat_pipeline where application_id = app;
  if not found then raise exception 'FORBIDDEN' using errcode = '42501'; end if;
  select public.vsat__campus_key(am.campus_applied) into v_campus from public.application_manager am where am.application_id = app;
  mgr := public.vsat__can_manage(v_campus);
  if not mgr and not public.vsat__is_assigned('interviewer', app, vp.attempt_no) then raise exception 'FORBIDDEN' using errcode = '42501'; end if;
  if vp.stage <> 'interview_scheduled' then raise exception 'WRONG_STAGE' using errcode = '22023'; end if;
  select * into ia from public.interview_assignments a where a.application_id = app and a.attempt_no = vp.attempt_no order by a.created_at desc limit 1;
  if not found then raise exception 'NEEDS_INTERVIEWER' using errcode = '22023'; end if;

  foreach k in array array['communication', 'logic', 'passion', 'achievements', 'why_program'] loop
    if public.vsat__num(p, k, 1, 5, true) not in (1, 2, 3, 4, 5) then raise exception 'BAD_VALUE: %', k using errcode = '22023'; end if;
  end loop;
  c := (p->>'communication')::numeric; l := (p->>'logic')::numeric; pa := (p->>'passion')::numeric;
  ac := (p->>'achievements')::numeric; w := (p->>'why_program')::numeric;
  if p ? 'remarks' and jsonb_typeof(p->'remarks') <> 'null' then
    if jsonb_typeof(p->'remarks') <> 'object' then raise exception 'BAD_VALUE: remarks' using errcode = '22023'; end if;
    perform public.vsat__check_keys(p->'remarks', array['communication', 'logic', 'passion', 'achievements', 'why_program']);
    foreach k in array array['communication', 'logic', 'passion', 'achievements', 'why_program'] loop
      if public.vsat__txt(p->'remarks', k, 1000, false) is not null then rem := rem || jsonb_build_object(k, public.vsat__txt(p->'remarks', k, 1000, false)); end if;
    end loop;
  end if;
  cheat := public.vsat__bool(p, 'cheating_seen', true);
  verdict := public.vsat__txt(p, 'interviewer_verdict', 20, true);
  if verdict not in ('selected', 'maybe', 'not_selected') then raise exception 'BAD_VALUE: interviewer_verdict' using errcode = '22023'; end if;
  fin := public.vsat__txt(p, 'financial_capability', 10, false);
  if fin is not null and fin not in ('low', 'medium', 'high') then raise exception 'BAD_VALUE: financial_capability' using errcode = '22023'; end if;

  calc := public.vsat_calc_interview(c, l, pa, ac, w, coalesce(ia.slot_datetime, now())::date);

  update public.interview_assignments a set
    rubric_behavioural = c, rubric_math = l, rubric_passion = pa, rubric_achievements = ac, rubric_why_program = w,
    weighted_avg = (calc->>'score')::numeric, weights_from = (calc->>'weights_from')::date, calc_verdict = calc->>'suggested_verdict',
    interviewer_verdict = verdict, result = case when cheat then 'not_selected' else calc->>'suggested_verdict' end,
    remarks = nullif(rem, '{}'::jsonb), cheating_seen = cheat,
    coding_talent = public.vsat__bool(p, 'coding_talent', false), cert_asked = public.vsat__bool(p, 'cert_asked', false),
    drop_year = public.vsat__bool(p, 'drop_year', false), previous_jee = public.vsat__txt(p, 'previous_jee', 200, false),
    jee_pct = public.vsat__num(p, 'jee_pct', 0, 100, false), jee_maths_pct = public.vsat__num(p, 'jee_maths_pct', 0, 100, false),
    expected_jee_pct = public.vsat__num(p, 'expected_jee_pct', 0, 100, false), other_exams = public.vsat__txt(p, 'other_exams', 300, false),
    class10_pct = public.vsat__num(p, 'class10_pct', 0, 100, false), class11_pct = public.vsat__num(p, 'class11_pct', 0, 100, false),
    class12_pct = public.vsat__num(p, 'class12_pct', 0, 100, false), financial_capability = fin,
    financial_reason = public.vsat__txt(p, 'financial_reason', 500, false), why_accept = public.vsat__txt(p, 'why_accept', 1500, false),
    attendance = 'done', submitted_at = now(), submitted_by = auth.uid()
   where a.id = ia.id;

  if vp.attempt_no = 2 then
    update public.application_manager set interview_weighted_avg_2 = (calc->>'score')::numeric,
           interview_result_2 = case when cheat then 'not_selected' else calc->>'suggested_verdict' end where application_id = app;
  else
    update public.application_manager set interview_weighted_avg_1 = (calc->>'score')::numeric,
           interview_result_1 = case when cheat then 'not_selected' else calc->>'suggested_verdict' end where application_id = app;
  end if;

  perform public.vsat__move(app, 'interviewed', 'active', null, 'manual', auth.uid(), null);
  if cheat then
    perform public.vsat__move(app, 'interviewed', 'not_selected', 'cheating seen in interview', 'auto', auth.uid(), null);
  elsif calc->>'suggested_verdict' = 'selected' and verdict = 'selected' then
    perform public.vsat__move(app, 'pi_cleared', 'active', 'calculated and interviewer verdicts both selected', 'auto', auth.uid(), null);
  end if;
  return jsonb_build_object('score', calc->'score', 'ranking', calc->'ranking', 'calc_verdict', calc->'suggested_verdict',
                            'interviewer_verdict', verdict, 'stage', (select vp2.stage from public.vsat_pipeline vp2 where vp2.application_id = app),
                            'status', (select vp2.status from public.vsat_pipeline vp2 where vp2.application_id = app));
end $function$;
revoke all on function public.vsat_submit_interview(jsonb) from public, anon, authenticated, service_role; grant EXECUTE on function public.vsat_submit_interview(jsonb) to authenticated; grant EXECUTE on function public.vsat_submit_interview(jsonb) to service_role;
commit;
