-- Rollback for 0196_growth_season_sources.sql: removes the one function it added. Nothing else was changed.
drop function if exists public.growth_season_sources(jsonb);
