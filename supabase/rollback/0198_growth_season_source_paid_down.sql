-- Rollback of 0198: remove the one function it added. Nothing else was changed.
drop function if exists public.growth_season_source_paid(jsonb);
