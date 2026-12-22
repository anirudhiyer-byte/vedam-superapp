-- 0242 · Calling · Smart Queue, part 1 — the background job (STAGING FIRST; production only with the owner's OK).
--
-- calling__tick() runs every 2 minutes (pg_cron 'calling-tick'). While app_flags.calling_autofill is not 'on' it
-- returns at once and changes nothing — so with the flag off the Calling module works exactly as before.
--
-- With the flag on, each run:
--   a. sync   — brings VSAT leads (lead_manager) into the calling pool, once each:
--               · skipped: lead_source 'growth_demo', no valid 10-digit mobile, or a closed stage (re-checked every run)
--               · a live calling lead with the same phone already exists → only linked (linked_profile_id, if empty)
--               · else a new calling lead: name / phone / email from lead_manager, source 'inbound', linked to the profile.
--                 utm_* stay empty, so the Elevate trigger never pushes these rows.
--               · two VSAT leads with one phone: the older one is inserted, the other is linked on the next run.
--               Remembered in calling_sync_seen, so a lead an admin trashes never comes back by itself.
--   b. refresh — one set-based pass over every live calling lead (and trashed ones that already have a queue row):
--               current stage (same rule as calling__vsat_stage: newest application), level and rank
--               (calling__queue_slot), close / reopen by stage. Only rows whose values changed are written; the audit
--               gets stage_change / closed / reopened. calling_leads itself is never updated here.
--   One realtime broadcast at the end if new leads were inserted (the per-row trigger stays quiet during the run).
--
-- Cost: (a) one scan of lead_manager not yet seen + index lookups; (b) O(N) over calling leads with index joins.
-- Each part runs in its own sub-block: a failure is logged as a warning and the other part still runs.
-- Two runs never overlap (transaction advisory lock). Browsers cannot call it (no grant to anon / authenticated).
--
-- Rollback: supabase/rollback/0242_calling_tick_down.sql
-- Tests:    supabase/tests/calling_tick.test.sql

-- VSAT leads the job may bring in (not yet seen, valid phone, not growth_demo, stage not closed)
create or replace function public.calling__sync_candidates()
returns table (vsat_lead_id uuid, p10 text, name text, phone text, email text, profile_id uuid, created_at timestamptz, stage text)
language sql stable security definer set search_path to '' as $fn$
  with lm as (
    select l.lead_id, public.phone10(l.registered_mobile) as p10, l.registered_name, l.registered_mobile,
           l.registered_email, l.created_at
      from public.lead_manager l
     where lower(coalesce(l.lead_source, '')) <> 'growth_demo'
       and not exists (select 1 from public.calling_sync_seen s where s.lead_id = l.lead_id)
  ), ok as (
    select * from lm where lm.p10 ~ '^[0-9]{10}$'
  ), st as (
    select distinct on (am.lead_id) am.lead_id, vp.stage
      from public.application_manager am
      join public.vsat_pipeline vp on vp.application_id = am.application_id
     where am.lead_id in (select ok.lead_id from ok)
     order by am.lead_id, vp.created_at desc, vp.application_id desc
  )
  select ok.lead_id, ok.p10, nullif(btrim(ok.registered_name), ''), ok.registered_mobile, nullif(btrim(ok.registered_email), ''),
         (select p.id from public.profiles p where p.id = ok.lead_id),
         ok.created_at, coalesce(st.stage, 'no_application')
    from ok left join st on st.lead_id = ok.lead_id
   where coalesce((select r.kind from public.calling_stage_rules r where r.stage = coalesce(st.stage, 'no_application')), 'wait') <> 'closed'
$fn$;
revoke all on function public.calling__sync_candidates() from public, anon, authenticated;

create or replace function public.calling__tick()
returns jsonb language plpgsql security definer set search_path to '' as $fn$
declare
  v_now timestamptz := now();
  v_t0 timestamptz := clock_timestamp();
  v_linked int := 0; v_inserted int := 0; v_qnew int := 0; v_qchanged int := 0; v_events int := 0;
  v_errors text[] := '{}';
begin
  if coalesce((select value from public.app_flags where key = 'calling_autofill'), 'off') <> 'on' then
    return jsonb_build_object('ok', true, 'skipped', 'flag_off');
  end if;
  if not pg_try_advisory_xact_lock(hashtext('public.calling__tick')) then
    return jsonb_build_object('ok', true, 'skipped', 'busy');
  end if;
  perform set_config('calling.quiet', 'on', true);

  -- a. sync ------------------------------------------------------------------
  begin
    -- a1. same phone already live in the pool → link
    with c as (select * from public.calling__sync_candidates()),
    t as (
      select c.vsat_lead_id, c.profile_id, c.created_at, l.id as cl_id, l.linked_profile_id
        from c join public.calling_leads l on l.phone10 = c.p10 and not l.is_trashed
    ),
    t1 as (  -- one VSAT lead per calling lead may fill an empty link: the oldest
      select distinct on (t.cl_id) t.cl_id, t.profile_id from t
       where t.linked_profile_id is null and t.profile_id is not null
       order by t.cl_id, t.created_at nulls last, t.vsat_lead_id
    ),
    up as (
      update public.calling_leads l set linked_profile_id = t1.profile_id
        from t1 where l.id = t1.cl_id and l.linked_profile_id is null
      returning l.id, l.linked_profile_id
    ),
    seen as (
      insert into public.calling_sync_seen (lead_id, calling_lead_id, action)
      select t.vsat_lead_id, t.cl_id, 'linked' from t
      on conflict (lead_id) do nothing
      returning lead_id, calling_lead_id
    ),
    ev as (
      insert into public.calling_lead_events (lead_id, kind, before, after)
      select s.calling_lead_id, 'sync_link',
             jsonb_build_object('linked_profile_id', t.linked_profile_id),
             jsonb_build_object('vsat_lead_id', s.lead_id, 'linked_profile_id', coalesce(up.linked_profile_id, t.linked_profile_id))
        from seen s join t on t.vsat_lead_id = s.lead_id
        left join up on up.id = s.calling_lead_id
      returning 1
    )
    select (select count(*) from seen), v_events + (select count(*) from ev) into v_linked, v_events;

    -- a2. new phone → insert (the oldest VSAT lead per phone)
    with c as (
      select * from public.calling__sync_candidates() c
       where not exists (select 1 from public.calling_leads l where l.phone10 = c.p10 and not l.is_trashed)
    ),
    pick as (
      select distinct on (c.p10) * from c order by c.p10, c.created_at nulls last, c.vsat_lead_id
    ),
    ins as (
      insert into public.calling_leads (name, phone, email, source, linked_profile_id)
      select pick.name, pick.phone, pick.email, 'inbound', pick.profile_id from pick
      on conflict (phone10) where not is_trashed do nothing
      returning id, phone10
    ),
    seen as (
      insert into public.calling_sync_seen (lead_id, calling_lead_id, action)
      select pick.vsat_lead_id, ins.id, 'inserted' from ins join pick on pick.p10 = ins.phone10
      on conflict (lead_id) do nothing
      returning lead_id, calling_lead_id
    ),
    ev as (
      insert into public.calling_lead_events (lead_id, kind, after)
      select s.calling_lead_id, 'sync_insert', jsonb_build_object('vsat_lead_id', s.lead_id, 'stage', pick.stage)
        from seen s join pick on pick.vsat_lead_id = s.lead_id
      returning 1
    )
    select (select count(*) from ins), v_events + (select count(*) from ev) into v_inserted, v_events;
  exception when others then
    v_errors := v_errors || 'sync';
    raise warning 'calling__tick sync: % (%)', sqlerrm, sqlstate;
  end;

  -- b. refresh ---------------------------------------------------------------
  begin
    with cl as (
      select l.id, l.is_trashed, l.linked_profile_id, l.created_at
        from public.calling_leads l
       where not l.is_trashed or exists (select 1 from public.calling_queue q where q.lead_id = l.id)
    ),
    st as (
      select distinct on (am.lead_id) am.lead_id, vp.stage, vp.status, coalesce(vp.stage_changed_at, vp.created_at) as entered
        from public.application_manager am
        join public.vsat_pipeline vp on vp.application_id = am.application_id
       where am.lead_id in (select cl.linked_profile_id from cl where cl.linked_profile_id is not null)
       order by am.lead_id, vp.created_at desc, vp.application_id desc
    ),
    base as (
      select cl.id as lead_id, cl.is_trashed, (q.lead_id is not null) as has_q,
             q.stage as o_stage, q.pipeline_status as o_status, q.stage_entered_at as o_entered,
             q.closed_reason as o_reason, q.closed_by as o_by, q.closed_at as o_closed_at,
             coalesce(q.arrived_at,
                      (select coalesce(lm.created_at, cl.created_at)
                         from public.calling_sync_seen s join public.lead_manager lm on lm.lead_id = s.lead_id
                        where s.calling_lead_id = cl.id and s.action = 'inserted' limit 1),
                      cl.created_at) as arrived,
             case when cl.linked_profile_id is null then 'not_registered' else coalesce(st.stage, 'no_application') end as n_stage,
             st.status as n_status, st.entered as p_entered
        from cl
        left join public.calling_queue q on q.lead_id = cl.id
        left join st on st.lead_id = cl.linked_profile_id
    ),
    b2 as (
      select b.*, r.kind, r.weight,
             coalesce(b.p_entered,
                      case when b.has_q and b.o_stage is not distinct from b.n_stage then b.o_entered
                           when b.has_q then v_now
                           else b.arrived end) as n_entered,
             case when b.o_by in ('caller', 'admin') then b.o_by
                  when r.kind = 'closed' then 'stage' end as n_by,
             case when b.o_by in ('caller', 'admin') then b.o_reason
                  when r.kind = 'closed' then case b.n_stage when 'enrolled' then 'self_converted' else b.n_stage end end as n_reason
        from base b left join public.calling_stage_rules r on r.stage = b.n_stage
    ),
    calc as (
      select b2.*,
             case when b2.n_by is null then null
                  when b2.n_by is not distinct from b2.o_by and b2.n_reason is not distinct from b2.o_reason then b2.o_closed_at
                  else v_now end as n_closed_at,
             case when b2.is_trashed or b2.n_by is not null then null else sl.level end as n_level,
             case when b2.is_trashed or b2.n_by is not null then null else sl.rank end as n_rank
        from b2
        cross join lateral public.calling__queue_slot(b2.kind, coalesce(b2.n_status = 'on_hold', false), b2.weight,
                                                      b2.n_entered, b2.arrived, v_now) sl
    ),
    ins as (
      insert into public.calling_queue (lead_id, stage, pipeline_status, stage_entered_at, arrived_at, level, rank,
                                        closed_reason, closed_by, closed_at, changed_at)
      select c.lead_id, c.n_stage, c.n_status, c.n_entered, c.arrived, c.n_level, c.n_rank,
             c.n_reason, c.n_by, c.n_closed_at, v_now
        from calc c where not c.has_q
      on conflict (lead_id) do nothing
      returning lead_id
    ),
    upd as (
      update public.calling_queue q
         set stage = c.n_stage, pipeline_status = c.n_status, stage_entered_at = c.n_entered,
             level = c.n_level, rank = c.n_rank,
             closed_reason = c.n_reason, closed_by = c.n_by, closed_at = c.n_closed_at, changed_at = v_now
        from calc c
       where q.lead_id = c.lead_id and c.has_q
         and (q.stage, q.pipeline_status, q.stage_entered_at, q.level, q.rank, q.closed_reason, q.closed_by, q.closed_at)
             is distinct from
             (c.n_stage, c.n_status, c.n_entered, c.n_level, c.n_rank, c.n_reason, c.n_by, c.n_closed_at)
      returning q.lead_id
    ),
    ev as (
      insert into public.calling_lead_events (lead_id, kind, before, after)
      select c.lead_id, 'stage_change',
             jsonb_build_object('stage', c.o_stage, 'status', c.o_status),
             jsonb_build_object('stage', c.n_stage, 'status', c.n_status)
        from calc c
       where c.has_q and (c.o_stage is distinct from c.n_stage or c.o_status is distinct from c.n_status)
      union all
      select c.lead_id, 'closed',
             jsonb_build_object('stage', c.o_stage, 'closed_reason', c.o_reason),
             jsonb_build_object('stage', c.n_stage, 'closed_reason', c.n_reason, 'closed_by', 'stage')
        from calc c
       where c.n_by = 'stage' and (c.o_by is distinct from 'stage' or c.o_reason is distinct from c.n_reason)
      union all
      select c.lead_id, 'reopened',
             jsonb_build_object('closed_reason', c.o_reason),
             jsonb_build_object('stage', c.n_stage)
        from calc c
       where c.has_q and c.o_by = 'stage' and c.n_by is null
      returning 1
    )
    select (select count(*) from ins), (select count(*) from upd), v_events + (select count(*) from ev)
      into v_qnew, v_qchanged, v_events;
  exception when others then
    v_errors := v_errors || 'refresh';
    raise warning 'calling__tick refresh: % (%)', sqlerrm, sqlstate;
  end;

  perform set_config('calling.quiet', '', true);
  if v_inserted > 0 then
    begin
      perform realtime.send(jsonb_build_object('at', extract(epoch from clock_timestamp())), 'change', 'calling_leads', true);
    exception when others then
      raise warning 'calling__tick broadcast: % (%)', sqlerrm, sqlstate;
    end;
  end if;

  return jsonb_build_object('ok', cardinality(v_errors) = 0, 'linked', v_linked, 'inserted', v_inserted,
                            'queue_new', v_qnew, 'queue_changed', v_qchanged, 'events', v_events,
                            'errors', to_jsonb(v_errors),
                            'ms', round((extract(epoch from clock_timestamp() - v_t0) * 1000)::numeric, 1));
end; $fn$;
revoke all on function public.calling__tick() from public, anon, authenticated;

-- every 2 minutes (does nothing while calling_autofill is off)
do $$
begin
  if exists (select 1 from pg_extension where extname = 'pg_cron') then
    if exists (select 1 from cron.job where jobname = 'calling-tick') then
      perform cron.unschedule('calling-tick');
    end if;
    perform cron.schedule('calling-tick', '*/2 * * * *', 'select public.calling__tick()');
  else
    raise notice 'pg_cron is not installed: run select public.calling__tick() every 2 minutes some other way';
  end if;
end $$;
