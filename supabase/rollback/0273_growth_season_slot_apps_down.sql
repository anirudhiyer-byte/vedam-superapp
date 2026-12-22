-- Rollback of 0273 (Season Dashboard → Paid Applications → Slot selected). Removes the one read-only function.
-- Nothing else was changed by 0273, so nothing else needs restoring.
drop function if exists public.growth_season_slot_apps(jsonb);
