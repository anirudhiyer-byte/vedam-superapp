-- Rollback of 0270_vsat_offer_tracker.sql: removes the Offer Tracker function. Nothing else used it; no table or data
-- was changed. Roll the app code back too (the Offer Tracker page in the VSAT sidebar).

drop function if exists public.vsat_offer_tracker(jsonb);
