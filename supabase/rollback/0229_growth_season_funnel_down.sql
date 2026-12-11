-- Rollback of 0229_growth_season_funnel.sql: removes the two functions it added. Nothing else was changed by 0229.
-- Roll the app back first (or with it): without growth_season_funnel the funnel card shows an error with "Try again".
drop function if exists public.growth_season_funnel(jsonb);
drop function if exists public.growth__season_funnel(date, date, date);
