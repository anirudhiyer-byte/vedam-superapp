-- Rollback of 0271 (VSAT → Offer Tracker "as on date" report + refunds).
-- Removes the two functions and the two refund tables. 0270 (vsat_offer_tracker) is not touched.
--
-- Safety: refund records are real money records. If any exist, this script stops instead of deleting them —
-- export vsat_offer_refunds and vsat_offer_refund_events first, then remove them by hand on purpose.

do $guard$
begin
  if to_regclass('public.vsat_offer_refund_events') is not null
     and exists (select 1 from public.vsat_offer_refund_events) then
    raise exception 'REFUNDS_EXIST: export vsat_offer_refunds and vsat_offer_refund_events before rolling back 0271';
  end if;
  if to_regclass('public.vsat_offer_refunds') is not null
     and exists (select 1 from public.vsat_offer_refunds) then
    raise exception 'REFUNDS_EXIST: export vsat_offer_refunds and vsat_offer_refund_events before rolling back 0271';
  end if;
end $guard$;

drop function if exists public.vsat_offer_report(jsonb);
drop function if exists public.vsat_offer_refund(jsonb);
drop table if exists public.vsat_offer_refund_events;
drop table if exists public.vsat_offer_refunds;
