-- Rollback of 0225 · the Season Dashboard's Total Spend functions go away.
-- Run on staging first. No data is touched and no other function changes (0225 only added these two).
-- Roll the app back first (or with it): the new Season Dashboard calls growth_season_spend; without it the Total Spend
-- card shows "could not be loaded" and the three other cards keep working.

drop function if exists public.growth_season_spend(jsonb);
drop function if exists public.growth__season_spend(date, date);
