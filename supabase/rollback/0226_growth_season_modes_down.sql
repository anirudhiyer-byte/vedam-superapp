-- Rollback of 0226 · the Season Dashboard's Online vs Offline functions go away.
-- Run on staging first. No data is touched and no other function changes (0226 only added these two).
-- Roll the app back first (or with it): the new chart calls growth_season_modes; without it that chart shows an error
-- with "Try again" and the rest of the Season Dashboard keeps working.

drop function if exists public.growth_season_modes(jsonb);
drop function if exists public.growth__season_modes(date, date, date);
