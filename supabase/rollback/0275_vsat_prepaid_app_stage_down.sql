-- 0275 down · put vsat__app_prepaid_reflect back to its 0172 body and undo 0275's data fix.
-- Data: only rows 0275 moved (crm_activity_log path 'migration:0275') that are STILL 'mock_enabled' with no VSAT date go back
-- to 'payment_not_initiated'; a student who has since picked a date (slot_selected) or moved on is left alone.
-- Each reverted row gets a crm_activity_log line (path 'rollback:0275'). The 0275 log lines stay as history.

create or replace function public.vsat__app_prepaid_reflect()
returns trigger language plpgsql security definer set search_path to '' as $function$
declare amt numeric;
begin
  if new.payment_stage_1 is distinct from 'payment_approved'::public.vm_payment_stage then
    select vp.amount into amt from public.vsat_payments vp where vp.lead_id = new.lead_id limit 1;
    if found then
      new.payment_stage_1        := 'payment_approved';
      new.payment_status         := coalesce(new.payment_status, 'approved');
      new.payment_approved_date  := coalesce(new.payment_approved_date, now());
      new.payment_amount         := coalesce(new.payment_amount, amt);
      new.application_fee_amount := coalesce(new.application_fee_amount, amt);
    end if;
  end if;
  return new;
end $function$;

do $undo$
declare n int;
begin
  with reverted as (
    update public.application_manager am
       set application_stage_1 = 'payment_not_initiated', last_updated_date = now()
     where am.application_stage_1 = 'mock_enabled'::public.vm_app_stage
       and am.exam_date_id is null
       and am.application_id in (select l.application_id from public.crm_activity_log l where l.path = 'migration:0275')
    returning am.application_id, am.lead_id
  )
  insert into public.crm_activity_log (entity_type, application_id, lead_id, action, stage_type, from_value, to_value, attempt_no, actor, path)
  select 'application', r.application_id, r.lead_id, 'stage_change', 'application', 'mock_enabled', 'payment_not_initiated', 1,
         'system', 'rollback:0275'
    from reverted r;
  get diagnostics n = row_count;
  raise notice '0275 down: % application(s) moved back to payment_not_initiated', n;
end $undo$;
