-- 0201 · production runbook (Season Dashboard: Elevate-paid fee = School Connect)
-- Run each step in the PRODUCTION SQL editor, in order. Steps 1, 3, 4 are read-only.
-- Staging (kyhakenhbgcissmaacws) already has 0201 and passed every check below on 4 Dec 2026.

-- ═══ STEP 1 · before (read-only) — STOP if fn_ok is false ═══
-- The two functions must be exactly the 0110 / 0199 versions, otherwise the rollback file would not restore them.
select p.proname,
       md5(pg_get_functiondef(p.oid)) as md5,
       md5(pg_get_functiondef(p.oid)) = case p.proname when 'growth__season_rows'       then '7d231ce3b7a8f90df9323e98d203a337'
                                                        when 'growth_season_source_paid' then 'e741ebad560f870bc0baedb0c361ac46' end as fn_ok,
       p.proacl::text as acl
  from pg_proc p
 where p.pronamespace = 'public'::regnamespace and p.proname in ('growth__season_rows', 'growth_season_source_paid')
 order by 1;

-- ═══ STEP 2 · apply ═══
-- Paste and run the whole file supabase/migrations/0201_growth_season_partner_paid_sc.sql.

-- ═══ STEP 3 · after (read-only) — every value must match ═══
select p.proname,
       md5(pg_get_functiondef(p.oid)) = case p.proname when 'growth__season_rows'       then '52508f10e7f716b7bf800ad2684769df'
                                                        when 'growth_season_source_paid' then '6adaea9bf08f7d1c0b0c463bf5ed68b6' end as fn_ok,
       p.proacl::text as acl   -- must equal the acl printed in step 1
  from pg_proc p
 where p.pronamespace = 'public'::regnamespace and p.proname in ('growth__season_rows', 'growth_season_source_paid')
 order by 1;

-- ═══ STEP 4 · the numbers (read-only) — Season Dashboard default window: 1 Nov → today (IST) ═══
-- Run it in step 1 too: before 0201 school_connect_paid = what the bar shows now (31 on 4 Dec), after 0201 = 42
-- (39 real Elevate-paid + 3 test leads). paid_total must equal the Paid Applications card both times.
with w as (select date '2026-11-01' d_from, (now() at time zone 'Asia/Kolkata')::date d_to),
     rows as (select s.r from w, public.growth__season_rows('paid', w.d_from, w.d_to, null) s)
select count(*)                                                                          as paid_total,
       count(*) filter (where lower(btrim(r->>'campaign_source')) = 'school connect')     as school_connect_paid,
       count(*) filter (where lower(btrim(r->>'campaign_source')) = 'whatsapp')           as whatsapp_paid
  from rows;

-- ═══ ROLLBACK (only if something is wrong) ═══
-- Paste and run supabase/rollback/0201_growth_season_partner_paid_sc_down.sql, then STEP 1 must show fn_ok = true again.
