-- Rollback of 0223 (School Connect → BDM Coupons). 0223 only added one read-only function, so the rollback drops it.
-- No table, column or data was changed by 0223; nothing else to put back.
-- After this the BDM Coupons page shows "Could not load" (the app code calls the function); deploy the code without
-- the page first if it should disappear too.

drop function if exists public.growth_sc_bdm_coupons(jsonb);
