-- 0275 · Prepaid (Elevate / partner) students: set the journey stage too, not only the payment stage — STAGING FIRST
--
-- Why (found 22 Dec 2026, production read-only): a student who pays on the Elevate portal BEFORE starting the Vedam One
-- form gets the form row from /api/vsat/application with application_stage_1 = 'payment_not_initiated'. The BEFORE INSERT
-- trigger vsat__app_prepaid_reflect (0172) sees the payment and marks payment_stage_1 = 'payment_approved', but leaves
-- application_stage_1 as 'payment_not_initiated'. The Cashfree path (src/lib/payments/vsat-confirm.ts) and the partner
-- claim (0162) both set application_stage_1 = 'mock_enabled'. 23 production students came this way; 22 healed when they
-- picked a VSAT date (slot_selected). One (VED-103054) still shows "Not initiated" and sits in "payment not initiated"
-- communication lists.
--
-- What:
--   1. vsat__app_prepaid_reflect also sets application_stage_1 = 'mock_enabled' when a payment exists, the row is attempt 1
--      and the stage is empty or 'payment_not_initiated' (the same rule 0070 uses). Body otherwise unchanged; marked 0275.
--      Refuses to run if the live body is neither the known 0172 body (md5 8b2b42f37e8338ec3f59985af88f0950) nor 0275's.
--   2. One-time data fix: attempt-1 rows with a vsat_payments row, no VSAT date and application_stage_1 still
--      'payment_not_initiated' → 'mock_enabled'. Each fixed row gets a crm_activity_log line (path 'migration:0275').
--      Refuses to run if more than 5 rows match (production had 1 on 22 Dec), except on staging (app_flags.environment =
--      'staging'), whose demo rows (GDEMO-…) all match. No Elevate message: elevate_enqueue dedupes by
--      event_id and has no status for 'mock_enabled'. No pipeline change (its trigger only watches exam_date_id / exam_given).
--
-- Cost: the trigger already does one indexed look-up on vsat_payments(lead_id); nothing new is read. The data fix is one pass.
-- Grants: create or replace keeps the ACL ({postgres, service_role}); trigger functions are not callable by browsers.
-- Rollback: supabase/rollback/0275_vsat_prepaid_app_stage_down.sql
-- Tests:    supabase/tests/vsat_prepaid_app_stage.test.sql

do $guard$
declare m text := md5(pg_get_functiondef('public.vsat__app_prepaid_reflect()'::regprocedure));
begin
  if position('0275' in pg_get_functiondef('public.vsat__app_prepaid_reflect()'::regprocedure)) = 0
     and m <> '8b2b42f37e8338ec3f59985af88f0950' then
    raise exception '0275: vsat__app_prepaid_reflect has an unexpected body (md5 %); review before patching', m;
  end if;
end $guard$;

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
      -- 0275: the journey stage follows the payment, like the Cashfree path and the partner claim (attempt 1 only)
      if coalesce(new.current_attempt, 1) < 2
         and (new.application_stage_1 is null or new.application_stage_1 = 'payment_not_initiated'::public.vm_app_stage) then
        new.application_stage_1 := 'mock_enabled';
      end if;
    end if;
  end if;
  return new;
end $function$;

do $fix$
declare n int;
begin
  select count(*) into n
    from public.application_manager am
   where am.application_stage_1 = 'payment_not_initiated'::public.vm_app_stage
     and coalesce(am.current_attempt, 1) = 1
     and am.exam_date_id is null
     and exists (select 1 from public.vsat_payments vp where vp.lead_id = am.lead_id);
  -- staging carries demo rows (GDEMO-…, 76 on 22 Dec), so the cap applies everywhere except app_flags.environment = 'staging'
  if n > 5 and coalesce((select f.value from public.app_flags f where f.key = 'environment'), '') <> 'staging' then
    raise exception '0275: % rows would change (expected at most 5); review before fixing', n;
  end if;

  with fixed as (
    update public.application_manager am
       set application_stage_1 = 'mock_enabled', last_updated_date = now()
     where am.application_stage_1 = 'payment_not_initiated'::public.vm_app_stage
       and coalesce(am.current_attempt, 1) = 1
       and am.exam_date_id is null
       and exists (select 1 from public.vsat_payments vp where vp.lead_id = am.lead_id)
    returning am.application_id, am.lead_id
  )
  insert into public.crm_activity_log (entity_type, application_id, lead_id, action, stage_type, from_value, to_value, attempt_no, actor, path, metadata)
  select 'application', f.application_id, f.lead_id, 'stage_change', 'application', 'payment_not_initiated', 'mock_enabled', 1,
         'system', 'migration:0275', jsonb_build_object('reason', 'prepaid payment existed; journey stage was not set')
    from fixed f;
  get diagnostics n = row_count;
  raise notice '0275: % application(s) moved payment_not_initiated → mock_enabled', n;
end $fix$;
