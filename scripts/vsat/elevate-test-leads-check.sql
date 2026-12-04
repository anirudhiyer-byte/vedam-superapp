-- Elevate test leads (3) — READ-ONLY checks before and after removing them from Vedam One.
--
-- Why: 3 test pushes from Elevate (fake phones) were stored as prepaid School Connect students with a real-looking
-- 'partner' payment, so they count in the Season Dashboard Paid card and the School Connect bar.
--   Aarav Gupta  …1234 (9876501234)   Riya Singh …0019 (9911700019)   Yashika …0001 (9899300001)
--   NOT the real Yashika …6200 (9899386200) — she is one of the 39 real Elevate paid students. Do not touch her.
--
-- HOW TO REMOVE (no SQL delete — vsat_payments is write-once and must stay that way):
--   1. Run QUERY A below in the production SQL editor (read-only). Every row must say ok_to_delete = true
--      and there must be exactly 3 rows. If not, STOP.
--   2. Confirm on the Elevate portal that none of these 3 is in Elevate's 39 paid students.
--   3. one.vedam.org → Admin → VSAT Leads → search each phone → row "Delete" → type DELETE → confirm.
--      (Function vsat_admin_delete_lead, migration 0141: admin-only, removes the VSAT footprint incl. the
--       payment, writes one audit row to vsat_admin_deletions. The Vedam One profile stays.)
--   4. Run QUERY B. Every check must be true.
--
-- Rehearsed on staging 4 Dec 2026 with a fake Elevate-paid lead: plain DELETE blocked, admin Delete removed only
-- that lead (payment, lead_manager, leads), the other lead untouched, Paid card and School Connect bar −1, audit row
-- written, profile kept.
--
-- Expected on the Season Dashboard after the 3 deletes (same window as before):
--   Paid Applications card −3, Total Leads card −3 (if their sign-up date is in the window),
--   School Connect paid bar = 39 (with migration 0201 live).

-- ═══ QUERY A — before (read-only) ═══
with t(phone) as (values ('9876501234'), ('9911700019'), ('9899300001'))
select t.phone,
       lm.lead_id,
       lm.registered_name,
       lm.registered_email,
       lm.lead_stage,
       (select string_agg(vp.provider || ' ₹' || vp.amount, ', ') from public.vsat_payments vp where vp.lead_id = lm.lead_id) as payments,
       (select count(*) from public.application_manager am where am.lead_id = lm.lead_id)                                   as applications,
       (select string_agg(pl.external_id || ' (' || pl.status || ')', ', ') from public.partner_leads pl
         where pl.claimed_by = lm.lead_id)                                                                                  as elevate_rows,
       (select count(*) from public.lead_manager x
         where right(regexp_replace(coalesce(x.registered_mobile, ''), '[^0-9]', '', 'g'), 10) = t.phone)                   as leads_with_this_phone,
       (    (select count(*) from public.lead_manager x
              where right(regexp_replace(coalesce(x.registered_mobile, ''), '[^0-9]', '', 'g'), 10) = t.phone) = 1
        and exists (select 1 from public.vsat_payments vp where vp.lead_id = lm.lead_id and vp.provider = 'partner')
        and not exists (select 1 from public.application_manager am where am.lead_id = lm.lead_id))                         as ok_to_delete
  from t
  left join public.lead_manager lm
    on right(regexp_replace(coalesce(lm.registered_mobile, ''), '[^0-9]', '', 'g'), 10) = t.phone
 order by t.phone;

-- ═══ QUERY B — after (read-only) ═══
with t(phone) as (values ('9876501234'), ('9911700019'), ('9899300001')),
     tl as (select distinct pl.claimed_by as lead_id from public.partner_leads pl, t
             where right(pl.phone_norm, 10) = t.phone and pl.claimed_by is not null),
     ep as (select count(distinct vp.lead_id) n from public.vsat_payments vp
              join public.lead_manager lm on lm.lead_id = vp.lead_id where vp.provider = 'partner')
select '1 no lead_manager row left for the 3 test phones' as check_name,
       not exists (select 1 from public.lead_manager lm, t
                    where right(regexp_replace(coalesce(lm.registered_mobile, ''), '[^0-9]', '', 'g'), 10) = t.phone) as ok,
       '' as detail
union all
select '2 no payment left for the 3 test leads',
       not exists (select 1 from public.vsat_payments vp where vp.lead_id in (select tl.lead_id from tl)), ''
union all
select '3 one audit row per test lead in vsat_admin_deletions (last 24 h)',
       (select count(distinct d.lead_id) from public.vsat_admin_deletions d
         where d.deleted_at >= now() - interval '1 day' and d.lead_id in (select tl.lead_id from tl)) = 3,
       (select count(*)::text || ' audit rows' from public.vsat_admin_deletions d
         where d.deleted_at >= now() - interval '1 day' and d.lead_id in (select tl.lead_id from tl))
union all
select '4 real Yashika …6200 still there with her payment',
       exists (select 1 from public.lead_manager lm join public.vsat_payments vp on vp.lead_id = lm.lead_id
                where right(regexp_replace(coalesce(lm.registered_mobile, ''), '[^0-9]', '', 'g'), 10) = '9899386200'), ''
union all
-- 39 on 4 Dec 2026; more only if Elevate pushed new paid students since
select '5 Elevate-paid students left (expected 39)', (select ep.n from ep) >= 39, (select ep.n::text from ep);
