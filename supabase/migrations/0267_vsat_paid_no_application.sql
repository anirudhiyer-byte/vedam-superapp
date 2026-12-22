-- 0267 · VSAT Applications: "Paid, no application" list (owner's request, 22 Dec 2026) — STAGING FIRST
--
-- Why: students who paid the VSAT fee but never opened an application (mostly Elevate / offline pushes, 0172: a push
-- never creates an application_manager row) are invisible on VSAT Applications, whose rows are applications. On
-- production on 22 Dec, 119 of the 174 Season Dashboard "Paid" students for VSAT 2 were such students.
--
-- What: a read-only list of them, for admins and admissions (admissions: their own campus + students with no campus,
-- the same rule as VSAT Leads, 0159). Interviewers / counsellors are refused.
--   Who is in it: a vsat_payments row (one per lead, its primary key) + a lead_manager row + NO application_manager row
--   for that lead + not an internal email (app__is_internal_email, the same rule as the Season Dashboard).
--   Elevate details (school, BDM, city, state) come from the student's Elevate push: the prepaid push first, then the
--   latest (the same choice as 0213), only when lead_manager has nothing.
--
--   vsat_paid_no_app_list(p)    one page (≤ 200) + counts for the Campus and Paid via dropdowns
--   vsat_paid_no_app_export(p)  the whole filtered set (≤ 5000) for Export CSV; one vsat_grid_audit row per export
--   request keys: campuses ['pune' | 'gurugram' | 'none'], via ['partner' | 'cashfree' | 'other'],
--                 search (name / email / mobile, 2–100 characters), limit, offset. Any other key → UNKNOWN_KEY.
--
-- Cost: one pass over vsat_payments with an anti-join on application_manager(lead_id) (indexed), a hash join on
-- lead_manager and one DISTINCT ON over partner_leads → O(P log A) for P payments and A applications.
-- NOT changed: vsat__grid / VSAT Applications, VSAT Leads, the Season Dashboard, any table or data (apart from the
-- export's audit row, as every export already does).
--
-- Rollback: supabase/rollback/0267_vsat_paid_no_application_down.sql
-- Tests:    supabase/tests/vsat_paid_no_application.test.sql

create or replace function public.vsat__paid_no_app(p jsonb, p_max integer)
returns jsonb
language plpgsql
stable
security definer
set search_path to ''
as $fn$
declare
  uid uuid := auth.uid(); f_admin boolean; f_adm boolean; f_adm_all boolean; adm_campuses text[];
  v_campuses text[]; v_via text[]; v_q text; v_pat text; v_dig text; v_limit int; v_offset int; k text; s text;
  total int; facets jsonb; rows jsonb;
begin
  if uid is null then raise exception 'NOT_SIGNED_IN' using errcode = '42501'; end if;
  p := coalesce(p, '{}'::jsonb);
  if jsonb_typeof(p) <> 'object' then raise exception 'BAD_REQUEST' using errcode = '22023'; end if;
  perform public.vsat__check_keys(p, array['campuses', 'via', 'search', 'limit', 'offset']);
  foreach k in array array['campuses', 'via'] loop
    if p ? k and jsonb_typeof(p->k) not in ('array', 'null') then raise exception 'BAD_VALUE: %', k using errcode = '22023'; end if;
  end loop;
  foreach k in array array['limit', 'offset'] loop
    if p ? k and jsonb_typeof(p->k) not in ('number', 'null') then raise exception 'BAD_VALUE: %', k using errcode = '22023'; end if;
  end loop;
  if p ? 'search' and jsonb_typeof(p->'search') not in ('string', 'null') then raise exception 'BAD_VALUE: search' using errcode = '22023'; end if;

  -- roles: admin, or admissions (campus-scoped) — the same check as VSAT Leads (0159)
  f_admin := coalesce(public.is_admin(), false);
  select bool_or(true), bool_or(t.campus is null), array_agg(t.campus) filter (where t.campus is not null)
    into f_adm, f_adm_all, adm_campuses
    from public.vsat_team t where t.user_id = uid and t.role = 'admissions' and t.active;
  f_adm := coalesce(f_adm, false); f_adm_all := coalesce(f_adm_all, false);
  if not (f_admin or f_adm) then raise exception 'FORBIDDEN' using errcode = '42501'; end if;

  select array_agg(distinct x) into v_campuses from jsonb_array_elements_text(coalesce(p->'campuses', '[]'::jsonb)) x;
  if v_campuses is not null then foreach s in array v_campuses loop
    if s not in ('pune', 'gurugram', 'none') then raise exception 'BAD_VALUE: campuses' using errcode = '22023'; end if; end loop; end if;
  select array_agg(distinct x) into v_via from jsonb_array_elements_text(coalesce(p->'via', '[]'::jsonb)) x;
  if v_via is not null then foreach s in array v_via loop
    if s not in ('partner', 'cashfree', 'other') then raise exception 'BAD_VALUE: via' using errcode = '22023'; end if; end loop; end if;

  v_q := nullif(btrim(coalesce(p->>'search', '')), '');
  if v_q is not null then
    if char_length(v_q) < 2 or char_length(v_q) > 100 then raise exception 'BAD_VALUE: search' using errcode = '22023'; end if;
    v_pat := '%' || replace(replace(replace(lower(v_q), '\', '\\'), '%', '\%'), '_', '\_') || '%';
    v_dig := regexp_replace(v_q, '\D', '', 'g');
    v_dig := case when length(v_dig) = 12 and v_dig like '91%' then substr(v_dig, 3)
                  when length(v_dig) = 11 and v_dig like '0%' then substr(v_dig, 2) else v_dig end;
    v_dig := case when length(v_dig) >= 4 then '%' || v_dig || '%' end;
  end if;

  v_limit  := least(greatest(coalesce((p->>'limit')::numeric, 50), 1), p_max)::int;
  v_offset := least(greatest(coalesce((p->>'offset')::numeric, 0), 0), 1000000)::int;

  with pl as materialized (   -- the student's Elevate push: the prepaid push first, then the latest (0213)
    select distinct on (x.claimed_by) x.claimed_by, x.extra
      from public.partner_leads x
     where x.claimed_by is not null
     order by x.claimed_by, x.prepaid desc nulls last, x.created_at desc
  ), vis as materialized (
    select vp.lead_id, vp.paid_at, vp.provider,
           case when vp.provider in ('partner', 'cashfree') then vp.provider else 'other' end k_via,
           coalesce(public.vsat__campus_key(lm.campus_preference), 'none') k_campus,
           lm.registered_name, lm.registered_mobile, lm.registered_email, lm.lead_source,
           coalesce(nullif(btrim(lm.city), ''), nullif(btrim(pl.extra->>'city'), '')) city,
           coalesce(nullif(btrim(lm.state), ''), nullif(btrim(pl.extra->>'state'), '')) state,
           coalesce(nullif(btrim(lm.school_name), ''), nullif(btrim(pl.extra->>'school_name'), '')) school,
           coalesce(nullif(btrim(pl.extra->>'bdm'), ''), nullif(btrim(pl.extra->>'bdm_name'), '')) bdm
      from public.vsat_payments vp
      join public.lead_manager lm on lm.lead_id = vp.lead_id
      left join pl on pl.claimed_by = vp.lead_id
     where not exists (select 1 from public.application_manager am where am.lead_id = vp.lead_id)
       and not public.app__is_internal_email(lm.registered_email)
       and (f_admin or f_adm_all
            or public.vsat__campus_key(lm.campus_preference) is null
            or public.vsat__campus_key(lm.campus_preference) = any(adm_campuses))
       and (v_pat is null
            or lower(coalesce(lm.registered_name, '')) like v_pat
            or lower(coalesce(lm.registered_email, '')) like v_pat
            or (v_dig is not null and regexp_replace(coalesce(lm.registered_mobile, ''), '\D', '', 'g') like v_dig))
  ), base as materialized (
    select * from vis where (v_campuses is null or vis.k_campus = any(v_campuses)) and (v_via is null or vis.k_via = any(v_via))
  )
  select (select count(*) from base),
         jsonb_build_object(
           'campus', (select coalesce(jsonb_object_agg(x.k_campus, x.n), '{}'::jsonb) from (
                        select vis.k_campus, count(*) n from vis where (v_via is null or vis.k_via = any(v_via)) group by vis.k_campus) x),
           'via',    (select coalesce(jsonb_object_agg(x.k_via, x.n), '{}'::jsonb) from (
                        select vis.k_via, count(*) n from vis where (v_campuses is null or vis.k_campus = any(v_campuses)) group by vis.k_via) x)),
         (select coalesce(jsonb_agg(jsonb_build_object(
                   'lead_id', pg.lead_id, 'name', pg.registered_name, 'mobile', pg.registered_mobile, 'email', pg.registered_email,
                   'city', pg.city, 'state', pg.state, 'school', pg.school, 'bdm', pg.bdm, 'campus', pg.k_campus,
                   'source', pg.lead_source, 'via', pg.k_via, 'paid_at', pg.paid_at,
                   'days', (now() at time zone 'Asia/Kolkata')::date - (pg.paid_at at time zone 'Asia/Kolkata')::date)
                   order by pg.paid_at desc nulls last, pg.lead_id), '[]'::jsonb)
            from (select * from base order by base.paid_at desc nulls last, base.lead_id limit v_limit offset v_offset) pg)
    into total, facets, rows;

  return jsonb_build_object('total', total, 'facets', facets, 'rows', rows, 'limit', v_limit, 'offset', v_offset);
end $fn$;
revoke all on function public.vsat__paid_no_app(jsonb, integer) from public, anon, authenticated;

create or replace function public.vsat_paid_no_app_list(p jsonb)
returns jsonb
language plpgsql
stable
security definer
set search_path to ''
as $fn$
begin
  return public.vsat__paid_no_app(p, 200);
end $fn$;
revoke all on function public.vsat_paid_no_app_list(jsonb) from public, anon;
grant execute on function public.vsat_paid_no_app_list(jsonb) to authenticated;

create or replace function public.vsat_paid_no_app_export(p jsonb)
returns jsonb
language plpgsql
security definer
set search_path to ''
as $fn$
declare q jsonb; r jsonb; n int;
begin
  if auth.uid() is null then raise exception 'NOT_SIGNED_IN' using errcode = '42501'; end if;
  if p is null or jsonb_typeof(p) <> 'object' then raise exception 'BAD_REQUEST' using errcode = '22023'; end if;
  q := (p - 'limit' - 'offset') || jsonb_build_object('limit', 5000, 'offset', 0);
  r := public.vsat__paid_no_app(q, 5000);   -- checks role, campus and every key
  n := (r->>'total')::int;
  if n > 5000 then raise exception 'TOO_MANY_ROWS' using errcode = '54000'; end if;
  insert into public.vsat_grid_audit (user_id, purpose, filters, columns, row_count)
  values (auth.uid(), 'csv', (q - 'limit' - 'offset') || '{"view": "paid_no_application"}'::jsonb,
          array['name', 'mobile', 'email', 'city', 'state', 'school', 'bdm', 'campus', 'source', 'via', 'paid_at', 'days'], n);
  return jsonb_build_object('total', n, 'rows', r->'rows');
end $fn$;
revoke all on function public.vsat_paid_no_app_export(jsonb) from public, anon;
grant execute on function public.vsat_paid_no_app_export(jsonb) to authenticated;

comment on function public.vsat_paid_no_app_list(jsonb) is
  '0267: VSAT Applications → Paid, no application. Paid (vsat_payments) students with no application_manager row. Admin / admissions (campus) only.';
