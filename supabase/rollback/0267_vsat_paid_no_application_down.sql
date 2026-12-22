-- Rollback of 0267_vsat_paid_no_application.sql: removes the "Paid, no application" list functions.
-- Nothing else used them; no table or data was changed (export audit rows stay, like every other export's).
-- Roll the app code back too (the Paid, no application button on VSAT Applications).

drop function if exists public.vsat_paid_no_app_export(jsonb);
drop function if exists public.vsat_paid_no_app_list(jsonb);
drop function if exists public.vsat__paid_no_app(jsonb, integer);
