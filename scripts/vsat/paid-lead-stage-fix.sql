-- One-time data fix · leads that PAID but still say "applicant_unpaid".
--
-- Why: /api/vsat/application used to write lead_stage = 'applicant_unpaid' for every new application, also
-- when the student had paid before applying (School Connect / Elevate). The route is fixed; this repairs the
-- rows it already set back. "Paid" = a row in vsat_payments, never payment_stage_*.
-- Changes one column (lead_stage) of lead_manager. No message, payment or application row is touched.
--
-- How: release the route fix FIRST (or new rows can appear). Then run in the SQL editor, staging first,
-- production only with the owner's OK: part 0 with step 1, then part 0 with step 2, and so on (pg_temp
-- functions live for one session). Keep the "tag" that step 3 returns: the rollback needs it.
-- Cost: one pass over leads at 'applicant_unpaid' with a primary-key lookup in vsat_payments each: O(n).

-- ═══ PART 0 · functions (temporary, gone after the session) ═══
create or replace function pg_temp.paid_stage_fix(p_expect int, p_dry boolean default true)
returns jsonb language plpgsql as $$
declare n int;
begin
  update public.lead_manager l set lead_stage = 'applicant_paid'
   where l.lead_stage = 'applicant_unpaid'
     and exists (select 1 from public.vsat_payments p where p.lead_id = l.lead_id);
  get diagnostics n = row_count;
  if n <> p_expect then raise exception 'STOP: % rows match, % expected. Nothing changed.', n, p_expect; end if;
  if p_dry then raise exception 'ZDRY0 dry run ok: % rows would change. Nothing changed.', n; end if;
  return jsonb_build_object('changed', n, 'tag', now()::text);
end $$;

-- puts back only the rows that run changed (audit_log has them, stamped with the tag) and that nobody moved since
create or replace function pg_temp.paid_stage_rollback(p_tag timestamptz, p_expect int, p_dry boolean default true)
returns jsonb language plpgsql as $$
declare n int;
begin
  update public.lead_manager l set lead_stage = 'applicant_unpaid'
   where l.lead_stage = 'applicant_paid'
     and l.lead_id in (select (a.new_data->>'lead_id')::uuid from public.audit_log a
                        where a.created_at = p_tag and a.table_name = 'lead_manager' and a.action = 'UPDATE'
                          and a.old_data->>'lead_stage' = 'applicant_unpaid' and a.new_data->>'lead_stage' = 'applicant_paid');
  get diagnostics n = row_count;
  if n <> p_expect then raise exception 'STOP: % rows to put back, % expected. Nothing changed.', n, p_expect; end if;
  if p_dry then raise exception 'ZDRY0 dry run ok: % rows would go back. Nothing changed.', n; end if;
  return jsonb_build_object('put_back', n);
end $$;

-- ═══ STEP 1 · before (read-only): how many, and is the application marked paid too? ═══
-- select am.payment_stage_1, vp.stage, count(*) from public.lead_manager l join public.vsat_payments p using (lead_id)
--   left join public.application_manager am using (lead_id) left join public.vsat_pipeline vp on vp.application_id = am.application_id
--  where l.lead_stage = 'applicant_unpaid' group by 1, 2;

-- ═══ STEP 2 · dry run (must end in ZDRY0) ═══   select pg_temp.paid_stage_fix(<count from step 1>, true);
-- ═══ STEP 3 · apply (note the tag) ═══          select pg_temp.paid_stage_fix(<count from step 1>, false);
-- ═══ STEP 4 · after (read-only, expect 0) ═══   select count(*) from public.lead_manager l join public.vsat_payments p using (lead_id) where l.lead_stage = 'applicant_unpaid';
-- ═══ ROLLBACK ═══                               select pg_temp.paid_stage_rollback('<tag>', <changed>, true);  -- then false
