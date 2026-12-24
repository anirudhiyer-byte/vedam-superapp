-- 0276 · Staff test accounts are not counted in the VSAT panels (owner's OK, 22 Dec 2026, option B) — STAGING FIRST
--
-- Why: three @vedam.org staff accounts paid ₹1 on 1 Dec 2026 to test VSAT-1 (VED-100768, VED-100769, VED-100888). They show up
-- in VSAT Applications / Exam / Interview / Counselling, Export CSV and Send Communication, so "Fee paid" read 17 instead of
-- 15 and VSAT-1 "Booked" 12 instead of 11 (production, read-only, 22 Dec). Growth already leaves staff out.
--
-- What:
--   1. Table public.vsat_test_accounts (lead_id → lead_manager). RLS on, no policies, no grants: browsers never see it.
--      Marking a new test account = one insert, staging first, by migration.
--   2. Seeds the three production staff test accounts by lead_id. A seed row is written only if that lead exists AND its
--      registered_email is @vedam.org, so a real student can never be marked by this file (on staging nothing matches).
--   3. vsat__grid (every VSAT panel list, its counts and facets, Export CSV, Send Communication) skips rows whose lead is in
--      the table. Patched like 0266 / 0274: one text, found exactly once, else nothing is applied; marked "0276".
--      Nothing else reads the table; payments, pipeline and Growth are untouched.
--
-- Cost: one primary-key look-up per pipeline row inside the existing rows step (vis0) — O(1) each, O(n) for the grid.
-- Rollback: supabase/rollback/0276_vsat_test_accounts_down.sql (removes the 0276 line, then drops the table).
-- Tests:    supabase/tests/vsat_test_accounts.test.sql

create table if not exists public.vsat_test_accounts (
  lead_id  uuid primary key references public.lead_manager(lead_id) on delete cascade,
  note     text not null check (char_length(btrim(note)) between 1 and 200),
  added_by text not null check (char_length(btrim(added_by)) between 1 and 100),
  added_at timestamptz not null default now()
);
comment on table public.vsat_test_accounts is
  '0276: staff/test leads hidden from the VSAT panels (vsat__grid). Add rows by migration, staging first.';
alter table public.vsat_test_accounts enable row level security;
revoke all on table public.vsat_test_accounts from public, anon, authenticated;

insert into public.vsat_test_accounts (lead_id, note, added_by)
select lm.lead_id, s.note, 'migration:0276'
  from (values
    ('8ac13e7d-70cf-4bd0-a037-78359524b23f'::uuid, 'VED-100768 · staff ₹1 test payment, 1 Dec 2026'),
    ('3de3f142-9b82-4157-9e92-fc1f43e58160'::uuid, 'VED-100769 · staff ₹1 test payment, 1 Dec 2026'),
    ('b6c8a6a3-5b2c-4989-ad35-8bd196d84cb1'::uuid, 'VED-100888 · staff ₹1 test payment, 1 Dec 2026')
  ) s(lead_id, note)
  join public.lead_manager lm on lm.lead_id = s.lead_id
 where lm.registered_email ilike '%@vedam.org'
on conflict (lead_id) do nothing;

do $grid$
declare
  fn regprocedure := 'public.vsat__grid(jsonb, integer, boolean, boolean)'::regprocedure;
  d text; m text; n int;
  a text := $o$and a.attempt_no = vp.attempt_no and a.counsellor_id = uid)))
       and (v_scope is null or vp.stage = any(v_scope))$o$;
  b text := $n$and a.attempt_no = vp.attempt_no and a.counsellor_id = uid)))
       and not exists (select 1 from public.vsat_test_accounts t0276 where t0276.lead_id = am.lead_id) /* 0276: test accounts */
       and (v_scope is null or vp.stage = any(v_scope))$n$;
begin
  d := pg_get_functiondef(fn);
  m := md5(d);
  if position('/* 0276' in d) > 0 then raise notice '0276: vsat__grid already skips test accounts (md5 %), left alone', m; return; end if;
  n := (length(d) - length(replace(d, a, ''))) / length(a);
  if n <> 1 then raise exception '0276: vsat__grid (md5 %) — text found % times (must be 1)', m, n; end if;
  d := replace(d, a, b);
  if position('/* 0276' in d) = 0 then raise exception '0276: the patch did not take'; end if;
  execute d;
  raise notice '0276: vsat__grid md5 % → %', m, md5(pg_get_functiondef(fn));
end $grid$;
