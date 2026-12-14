-- Rollback 0236 · remove the softphone lookup (the only object 0236 created). No data is changed.
drop function if exists public.calling_telecmi_softphone();
