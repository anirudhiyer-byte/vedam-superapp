-- Rollback for 0202_comms_merge_fields.sql — removes the personal-fields lookup. Nothing else used it.
-- (The app then refuses to send a template that contains {{fields}}; templates without fields are unaffected.)
drop function if exists public.comms_merge_fields(jsonb);
