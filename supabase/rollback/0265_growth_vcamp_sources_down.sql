-- Rollback 0265 · remove the "Source-wise performance (online)" table's functions.
-- 0265 only ADDED five functions (no table, no change to an existing function), so dropping them restores the database.
-- The screen then shows "could not load" for that one table; the 7-row report above it is untouched.
-- After running it, delete 0265's row from supabase_migrations.schema_migrations.

drop function if exists public.growth_vcamp_sources(jsonb);
drop function if exists public.growth__vcamp_sources_data(uuid, date);
drop function if exists public.growth__vcamp_source_ids(date, date);
drop function if exists public.growth__vcamp_source_spend(date, date);
drop function if exists public.growth__vcamp_product_leads(date, date);
