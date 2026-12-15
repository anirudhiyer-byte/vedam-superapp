-- Rollback of 0245_calling_distribution.sql — puts back the 0243 job, the 0241 import and the 0182 admin list, and
-- drops what 0245 added. Shift / capacity / pause settings and calling_queue.sla_at are lost (by design: they only exist
-- for 0245). Leads keep the owner they have now (distribution / reassign results are not undone).


-- the job, as 0243
create or replace function public.calling__tick()
returns jsonb language plpgsql security definer set search_path to '' as $fn$
declare
  v_now timestamptz := now();
  v_t0 timestamptz := clock_timestamp();
  v_linked int := 0; v_inserted int := 0; v_qnew int := 0; v_qchanged int := 0; v_events int := 0;
  v_leases int := 0; v_handed int := 0;
  v_errors text[] := '{}';
  v_grace int;
  v_ids uuid[];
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
      select l.id, l.is_trashed, l.linked_profile_id, l.created_at, l.assigned_to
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
      select cl.id as lead_id, cl.is_trashed, cl.assigned_to, (q.lead_id is not null) as has_q,
             q.stage as o_stage, q.pipeline_status as o_status, q.stage_entered_at as o_entered,
             q.closed_reason as o_reason, q.closed_by as o_by, q.closed_at as o_closed_at,
             q.owner as o_owner, q.hold as o_hold, q.next_at as o_next, coalesce(q.attempts, 0) as o_attempts,
             q.callback_at as o_cb, q.callback_by as o_cb_by, coalesce(q.callback_count, 0) as o_cb_n,
             q.lease_owner as o_lease, q.lease_until as o_lease_until, q.rank as o_rank,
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
             (b.has_q and b.o_stage is distinct from b.n_stage) as n_moved,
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
    b3 as (
      select b2.*,
             case when b2.n_by is not null then null
                  when b2.n_moved and b2.o_hold in ('retry', 'backlog') then null
                  else b2.o_hold end as n_hold,
             case when b2.n_by is not null or b2.n_moved then null else b2.o_next end as n_next,
             case when b2.n_moved then 0 else b2.o_attempts end as n_attempts,
             case when b2.n_by is not null then null else b2.o_cb end as n_cb,
             case when b2.n_by is not null then null else b2.o_cb_by end as n_cb_by,
             case when b2.n_by is not null then 0 else b2.o_cb_n end as n_cb_n,
             case when b2.n_by is not null or b2.is_trashed then null else b2.o_lease end as n_lease,
             case when b2.n_by is not null or b2.is_trashed then null else b2.o_lease_until end as n_lease_until
        from b2
    ),
    calc as (
      select b3.*,
             case when b3.n_by is null then null
                  when b3.n_by is not distinct from b3.o_by and b3.n_reason is not distinct from b3.o_reason then b3.o_closed_at
                  else v_now end as n_closed_at,
             sl.level as n_level, sl.rank as n_rank
        from b3
        cross join lateral public.calling__slot(b3.kind, coalesce(b3.n_status = 'on_hold', false), b3.weight,
                                                b3.n_entered, b3.arrived, v_now, b3.n_by is not null, b3.is_trashed,
                                                b3.n_hold, b3.n_cb, b3.n_next, b3.o_rank) sl
    ),
    ins as (
      insert into public.calling_queue (lead_id, stage, pipeline_status, stage_entered_at, arrived_at, level, rank,
                                        closed_reason, closed_by, closed_at, changed_at, owner)
      select c.lead_id, c.n_stage, c.n_status, c.n_entered, c.arrived, c.n_level, c.n_rank,
             c.n_reason, c.n_by, c.n_closed_at, v_now, c.assigned_to
        from calc c where not c.has_q
      on conflict (lead_id) do nothing
      returning lead_id
    ),
    upd as (
      update public.calling_queue q
         set stage = c.n_stage, pipeline_status = c.n_status, stage_entered_at = c.n_entered,
             level = c.n_level, rank = c.n_rank,
             closed_reason = c.n_reason, closed_by = c.n_by, closed_at = c.n_closed_at, changed_at = v_now,
             owner = c.assigned_to, hold = c.n_hold, next_at = c.n_next, attempts = c.n_attempts,
             callback_at = c.n_cb, callback_by = c.n_cb_by, callback_count = c.n_cb_n,
             lease_owner = c.n_lease, lease_until = c.n_lease_until
        from calc c
       where q.lead_id = c.lead_id and c.has_q
         and (q.stage, q.pipeline_status, q.stage_entered_at, q.level, q.rank, q.closed_reason, q.closed_by, q.closed_at,
              q.owner, q.hold, q.next_at, q.attempts, q.callback_at, q.callback_by, q.callback_count, q.lease_owner, q.lease_until)
             is distinct from
             (c.n_stage, c.n_status, c.n_entered, c.n_level, c.n_rank, c.n_reason, c.n_by, c.n_closed_at,
              c.assigned_to, c.n_hold, c.n_next, c.n_attempts, c.n_cb, c.n_cb_by, c.n_cb_n, c.n_lease, c.n_lease_until)
         -- a row a caller / admin / trigger changed after this run read it is left for the next run (no lost update)
         and (q.owner, q.hold, q.next_at, q.attempts, q.callback_at, q.callback_by, q.callback_count,
              q.lease_owner, q.lease_until, q.closed_by, q.closed_reason)
             is not distinct from
             (c.o_owner, c.o_hold, c.o_next, c.o_attempts, c.o_cb, c.o_cb_by, c.o_cb_n,
              c.o_lease, c.o_lease_until, c.o_by, c.o_reason)
      returning q.lead_id
    ),
    done as (
      select lead_id from ins union all select lead_id from upd
    ),
    ev as (
      insert into public.calling_lead_events (lead_id, kind, before, after)
      select c.lead_id, 'stage_change',
             jsonb_build_object('stage', c.o_stage, 'status', c.o_status),
             jsonb_build_object('stage', c.n_stage, 'status', c.n_status)
        from calc c
       where c.has_q and (c.o_stage is distinct from c.n_stage or c.o_status is distinct from c.n_status)
         and c.lead_id in (select lead_id from done)
      union all
      select c.lead_id, 'closed',
             jsonb_build_object('stage', c.o_stage, 'closed_reason', c.o_reason),
             jsonb_build_object('stage', c.n_stage, 'closed_reason', c.n_reason, 'closed_by', 'stage')
        from calc c
       where c.n_by = 'stage' and (c.o_by is distinct from 'stage' or c.o_reason is distinct from c.n_reason)
         and c.lead_id in (select lead_id from done)
      union all
      select c.lead_id, 'reopened',
             jsonb_build_object('closed_reason', c.o_reason),
             jsonb_build_object('stage', c.n_stage)
        from calc c
       where c.has_q and c.o_by = 'stage' and c.n_by is null
         and c.lead_id in (select lead_id from done)
      returning 1
    )
    select (select count(*) from ins), (select count(*) from upd), v_events + (select count(*) from ev)
      into v_qnew, v_qchanged, v_events;
  exception when others then
    v_errors := v_errors || 'refresh';
    raise warning 'calling__tick refresh: % (%)', sqlerrm, sqlstate;
  end;

  -- c. leases that ran out (the lead stays with its owner) ------------------------
  begin
    with old as (
      select q.lead_id, q.lease_owner, q.lease_until
        from public.calling_queue q
       where q.lease_until < v_now
       for update of q skip locked
    ),
    up as (
      update public.calling_queue q set lease_owner = null, lease_until = null
        from old where q.lead_id = old.lead_id
      returning q.lead_id
    ),
    ev as (
      insert into public.calling_lead_events (lead_id, actor, kind, before, after)
      select old.lead_id, (select au.id from auth.users au where au.id = old.lease_owner), 'lease_expired',
             jsonb_build_object('lease_owner', old.lease_owner, 'lease_until', old.lease_until),
             jsonb_build_object('why', 'expired')
        from old
      returning 1
    )
    select (select count(*) from up), v_events + (select count(*) from ev) into v_leases, v_events;
  exception when others then
    v_errors := v_errors || 'leases';
    raise warning 'calling__tick leases: % (%)', sqlerrm, sqlstate;
  end;

  -- d. callbacks past grace, or whose owner is gone → back to the pool, top of L1, admin alert --
  begin
    select callback_grace_min into v_grace from public.calling_settings where id = 1;
    with c as (
      select q.lead_id
        from public.calling_queue q
       where q.callback_at is not null and q.closed_by is null and q.level is not null
         and (q.callback_at + make_interval(mins => v_grace) < v_now
              or q.owner is null
              or not exists (select 1 from public.user_roles ur where ur.user_id = q.owner and ur.role::text = 'caller'))
       for update of q skip locked
    )
    select coalesce(array_agg(x.id), '{}') into v_ids
      from (select l.id from public.calling_leads l where l.id in (select c.lead_id from c)
               for update of l skip locked) x;

    if cardinality(v_ids) > 0 then
      insert into public.calling_lead_events (lead_id, kind, before, after, note, alert)
      select q.lead_id, 'reassign',
             jsonb_build_object('owner', q.owner, 'callback_at', q.callback_at, 'callback_by', q.callback_by),
             jsonb_build_object('owner', null, 'hold', 'priority',
                                'why', case when q.owner is null then 'no_owner'
                                            when not exists (select 1 from public.user_roles ur
                                                              where ur.user_id = q.owner and ur.role::text = 'caller') then 'owner_inactive'
                                            else 'grace' end),
             'callback promised by ' || coalesce(public.calling__user_name(q.callback_by), 'a caller') || ' at '
               || to_char(q.callback_at at time zone 'Asia/Kolkata', 'DD Mon HH24:MI') || ' IST',
             true
        from public.calling_queue q where q.lead_id = any (v_ids);

      update public.calling_leads
         set assigned_to = null, assigned_at = null, assigned_by = null, stage_at_assignment = null
       where id = any (v_ids) and assigned_to is not null;

      update public.calling_queue
         set callback_at = null, callback_by = null, callback_count = 0, hold = 'priority',
             next_at = case when callback_at > v_now then callback_at end,
             lease_owner = null, lease_until = null, owner = null,
             level = 1, rank = extract(epoch from v_now), changed_at = v_now
       where lead_id = any (v_ids);

      v_handed := cardinality(v_ids);
      v_events := v_events + v_handed;
    end if;
  exception when others then
    v_errors := v_errors || 'callbacks';
    raise warning 'calling__tick callbacks: % (%)', sqlerrm, sqlstate;
  end;

  perform set_config('calling.quiet', '', true);
  if v_inserted > 0 or v_handed > 0 then
    begin
      perform realtime.send(jsonb_build_object('at', extract(epoch from clock_timestamp())), 'change', 'calling_leads', true);
    exception when others then
      raise warning 'calling__tick broadcast: % (%)', sqlerrm, sqlstate;
    end;
  end if;

  return jsonb_build_object('ok', cardinality(v_errors) = 0, 'linked', v_linked, 'inserted', v_inserted,
                            'queue_new', v_qnew, 'queue_changed', v_qchanged, 'events', v_events,
                            'leases_expired', v_leases, 'callbacks_handed_back', v_handed,
                            'errors', to_jsonb(v_errors),
                            'ms', round((extract(epoch from clock_timestamp() - v_t0) * 1000)::numeric, 1));
end; $fn$;
revoke all on function public.calling__tick() from public, anon, authenticated;

-- admin import, as 0241
create or replace function public.calling_import(p jsonb)
returns jsonb language plpgsql security definer set search_path to '' as $fn$
declare r jsonb; v_ins int := 0; v_skip int := 0; v_n int;
  v_dedupe boolean := coalesce((p->>'dedupe')::boolean,true);
  v_src text := coalesce(nullif(p->>'source',''),'csv'); v_p10 text;
begin
  if not public.is_admin() then raise exception 'forbidden' using errcode='42501'; end if;
  if v_src not in ('school_connect','csv','inbound','manual') then v_src := 'csv'; end if;
  for r in select value from jsonb_array_elements(coalesce(p->'rows','[]')) loop
    v_p10 := public.phone10(r->>'phone');
    if v_p10 is null or length(v_p10) < 10 then v_skip := v_skip+1; continue; end if;
    if v_dedupe and exists (select 1 from public.calling_leads where phone10=v_p10) then v_skip := v_skip+1; continue; end if;
    insert into public.calling_leads(name,stream,phone,email,source,utm_source,utm_medium,utm_campaign,remarks)
    values (nullif(r->>'name',''), nullif(r->>'stream',''), r->>'phone', nullif(r->>'email',''), v_src,
            nullif(r->>'utm_source',''), nullif(r->>'utm_medium',''), nullif(r->>'utm_campaign',''), nullif(r->>'remarks',''))
    on conflict (phone10) where not is_trashed do nothing;   -- 0241: one live lead per phone
    get diagnostics v_n = row_count;
    if v_n = 1 then v_ins := v_ins+1; else v_skip := v_skip+1; end if;
  end loop;
  return jsonb_build_object('ok',true,'inserted',v_ins,'skipped',v_skip);
end; $fn$;
revoke execute on function public.calling_import(jsonb) from public, anon;
grant execute on function public.calling_import(jsonb) to authenticated;

-- admin list, as 0182
create or replace function public.calling_admin_list(p jsonb default '{}'::jsonb)
 returns jsonb
 language plpgsql
 stable security definer
 set search_path to ''
as $function$
declare
  v_status text := nullif(p->>'status',''); v_interested text := nullif(p->>'interested','');
  v_source text := nullif(p->>'source',''); v_stream text := nullif(p->>'stream','');
  v_assigned text := nullif(p->>'assigned_to',''); v_registered text := nullif(p->>'registered','');
  v_paid text := nullif(p->>'vsat_paid',''); v_search text := nullif(btrim(p->>'search'),'');
  v_trashed boolean := coalesce((p->>'trashed')::boolean,false);
  v_limit int := least(greatest(coalesce((p->>'limit')::int,50),1),500);
  v_offset int := greatest(coalesce((p->>'offset')::int,0),0);
  v_rows jsonb; v_total bigint;
begin
  if not public.is_admin() then raise exception 'forbidden' using errcode='42501'; end if;
  -- 0182: the phone part of the search only applies when the text has digits (a name used to match every lead)
  -- 0181: vsat_stage is worked out for this page's rows only (after the limit)
  select coalesce(jsonb_agg(((to_jsonb(x) - 'tot') || jsonb_build_object('vsat_stage', public.calling__vsat_stage(x.linked_profile_id)))
                            order by x.updated_at desc),'[]'::jsonb), coalesce(max(x.tot),0)
    into v_rows, v_total
  from (
    select cl.*, au.email as assignee_email, count(*) over() as tot
    from public.calling_leads cl left join auth.users au on au.id = cl.assigned_to
    where cl.is_trashed = v_trashed
      and (v_status is null or cl.call_status=v_status)
      and (v_interested is null or cl.interested=v_interested)
      and (v_source is null or cl.source=v_source)
      and (v_stream is null or cl.stream=v_stream)
      and (v_assigned is null or (v_assigned='unassigned' and cl.assigned_to is null) or (v_assigned<>'unassigned' and cl.assigned_to = v_assigned::uuid))
      and (v_registered is null or (v_registered='yes' and cl.linked_profile_id is not null) or (v_registered='no' and cl.linked_profile_id is null))
      and (v_paid is null or (v_paid='yes' and cl.vsat_paid) or (v_paid='no' and not cl.vsat_paid))
      and (v_search is null or cl.name ilike '%'||v_search||'%' or (public.phone10(v_search) <> '' and cl.phone10 like '%'||public.phone10(v_search)||'%') or cl.email ilike '%'||v_search||'%')
    order by cl.updated_at desc limit v_limit offset v_offset
  ) x;
  return jsonb_build_object('rows', v_rows, 'total', v_total);
end; $function$;

drop function if exists public.calling__distribute(timestamptz);
drop function if exists public.calling_live_board(jsonb);
drop function if exists public.calling_reassign(jsonb);
drop function if exists public.calling_caller_set(jsonb);
drop function if exists public.calling_shift(jsonb);
drop function if exists public.calling__live_source(uuid);
drop function if exists public.calling__release_lease(uuid, text, boolean);

drop index if exists public.calling_lead_events_kind_at_idx;
drop index if exists public.calling_queue_sla_idx;
alter table public.calling_queue drop column if exists sla_at;

alter table public.calling_caller_state
  drop constraint if exists calling_caller_state_shift_check,
  drop constraint if exists calling_caller_state_capacity_check,
  drop column if exists last_assigned_at,
  drop column if exists capacity,
  drop column if exists shift_started_at,
  drop column if exists on_shift,
  drop column if exists active;

