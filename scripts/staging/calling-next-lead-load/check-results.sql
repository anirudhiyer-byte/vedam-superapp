-- STAGING ONLY · read-only checks after run.mjs. Every row should say ok = true.
with t as (select id from public.calling_leads where phone10 between '7000013001' and '7000013300'),
claims as (select e.lead_id, count(*) n from public.calling_lead_events e join t on t.id = e.lead_id
            where e.kind = 'claim' and e.after->>'from' = 'pool' group by e.lead_id)
select 'no lead claimed from the pool twice' as check, coalesce(max(n), 0) <= 1 as ok, coalesce(max(n), 0)::text as detail from claims
union all
select 'no caller holds two leads', not exists (select 1 from public.calling_queue where lease_owner is not null
        group by lease_owner having count(*) > 1), ''
union all
select 'every claimed lead is owned by its claimer',
       not exists (select 1 from public.calling_lead_events e join t on t.id = e.lead_id
                   join public.calling_leads l on l.id = e.lead_id
                   where e.kind = 'claim' and l.assigned_to is distinct from e.actor
                     and not exists (select 1 from public.calling_lead_events e2 where e2.lead_id = e.lead_id
                                     and e2.created_at > e.created_at and e2.kind in ('reassign', 'claim'))), ''
union all
select 'queue owner matches calling_leads.assigned_to',
       not exists (select 1 from public.calling_queue q join t on t.id = q.lead_id join public.calling_leads l on l.id = q.lead_id
                   where q.owner is distinct from l.assigned_to), '';
