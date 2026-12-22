-- 0245 · Calling · Smart Queue, part 3 — shifts, distribution, SLA reroute, admin reassign, live board (STAGING FIRST;
-- production only with the owner's OK).
--
-- Switched by the flags that already exist: distribution and SLA run only when app_flags.calling_autofill AND
-- app_flags.calling_next_lead are 'on', inside calling hours (IST). Off = nothing new runs; the admin screens keep working.
--
-- What it adds
--   calling_caller_state   active (admin pause), on_shift / shift_started_at, capacity (null = calling_settings.caller_capacity),
--                          last_assigned_at (tie-break: the caller who got a lead longest ago goes first).
--   calling_queue.sla_at   set when the SLA check acted on a lead (one reroute / one alert per lead; an admin reassign or a
--                          new distribution clears it).
--
--   calling_shift(p)        caller: {} → my shift state; { on: true } start (flag on, not paused, calling hours);
--                           { on: false } end — my leads stay mine, the lead I hold now is released.
--   calling_caller_set(p)   admin: { user_id, active?, capacity? (null = default), end_shift? } for one caller.
--   calling_reassign(p)     admin: { ids | from, to, confirm? } — move chosen leads, or all open leads of one caller, to a
--                           caller. Leads with a pending callback need confirm: true; the callback lock moves with the lead.
--                           One 'reassign' event per lead. (calling_assign stays as it was; Unassign still uses it.)
--   calling_live_board(p)   admin: per caller load / ready / callbacks today / calls today / idle, and today's totals.
--   calling_import(p)       as 0241 + unknown keys refused, optional assignee (a caller), and a "linked" count (new leads
--                           whose phone matches a Vedam One profile are linked at once).
--   calling_admin_list(p)   as 0182 + unknown keys refused + live_source (read from lead_manager, never copied).
--
--   calling__tick() gains a last step (calling__distribute):
--     1. shifts end on their own outside calling hours, or for a paused caller / one who lost the caller role.
--     2. SLA (calling hours only): an L1 / L3 lead assigned to a caller, not called and no outcome saved within sla_min of
--        assignment (counted from today's opening if assigned overnight), not held and no callback, goes to another
--        on-shift caller under capacity, with an admin alert. No such caller → the lead stays, one alert.
--     3. distribution: ready pool leads (L1 → L5, best first, at most 200 a run) go to on-shift, active callers under
--        capacity — least loaded first, then the one who got a lead longest ago. Load = open leads owned (callbacks
--        included; closed / trashed not). Capacity is never crossed. An owner keeps a lead (sticky).
--
-- Locking: the job takes calling_queue rows FOR UPDATE SKIP LOCKED and then calling_leads SKIP LOCKED (as in 0243), so it
-- never waits for a caller. Admin reassign locks calling_leads → calling_queue in id order (the documented order).
-- The job and reassign are quiet on realtime per row and send one broadcast at the end.
--
-- Rollback: supabase/rollback/0245_calling_distribution_down.sql
-- Tests:    supabase/tests/calling_distribution.test.sql

-- ── 1. columns ─────────────────────────────────────────────────────────────────
alter table public.calling_caller_state
  add column active boolean not null default true,
  add column on_shift boolean not null default false,
  add column shift_started_at timestamptz,
  add column capacity integer,
  add column last_assigned_at timestamptz;

alter table public.calling_caller_state
  add constraint calling_caller_state_capacity_check check (capacity is null or capacity between 1 and 2000),
  add constraint calling_caller_state_shift_check check (on_shift = (shift_started_at is not null));

alter table public.calling_queue add column sla_at timestamptz;

-- SLA candidates (small: owned L1 / L3 rows the check has not acted on)
create index calling_queue_sla_idx on public.calling_queue (level)
  where owner is not null and sla_at is null and level in (1, 3);
-- live board: today's outcomes / SLA events
create index calling_lead_events_kind_at_idx on public.calling_lead_events (kind, created_at);

-- ── 2. helpers (server only) ───────────────────────────────────────────────────
-- release the lead a caller holds right now (the lead stays theirs). p_skip_locked: the job never waits.
create or replace function public.calling__release_lease(p_user uuid, p_why text, p_skip_locked boolean)
returns integer language plpgsql security definer set search_path to '' as $fn$
declare r record; v_n int := 0;
begin
  if p_skip_locked then
    for r in select q.lead_id, q.lease_until from public.calling_queue q where q.lease_owner = p_user for update skip locked loop
      update public.calling_queue set lease_owner = null, lease_until = null where lead_id = r.lead_id;
      insert into public.calling_lead_events (lead_id, actor, kind, before, after)
      values (r.lead_id, auth.uid(), 'lease_expired', jsonb_build_object('lease_owner', p_user, 'lease_until', r.lease_until),
              jsonb_build_object('why', p_why));
      v_n := v_n + 1;
    end loop;
  else
    for r in select q.lead_id, q.lease_until from public.calling_queue q where q.lease_owner = p_user for update loop
      update public.calling_queue set lease_owner = null, lease_until = null where lead_id = r.lead_id;
      insert into public.calling_lead_events (lead_id, actor, kind, before, after)
      values (r.lead_id, auth.uid(), 'lease_expired', jsonb_build_object('lease_owner', p_user, 'lease_until', r.lease_until),
              jsonb_build_object('why', p_why));
      v_n := v_n + 1;
    end loop;
  end if;
  return v_n;
end; $fn$;
revoke all on function public.calling__release_lease(uuid, text, boolean) from public, anon, authenticated;

-- live source of a linked lead (first lead_manager row), never copied
create or replace function public.calling__live_source(p_profile uuid)
returns jsonb language sql stable security definer set search_path to '' as $fn$
  select jsonb_build_object('lead_source', lm.lead_source, 'utm_source', lm.primary_utm_source,
                            'utm_medium', lm.primary_utm_medium, 'utm_campaign', lm.primary_utm_campaign)
    from public.lead_manager lm where p_profile is not null and lm.lead_id = p_profile
   order by lm.created_at limit 1
$fn$;
revoke all on function public.calling__live_source(uuid) from public, anon, authenticated;

-- ── 3. caller: shift ───────────────────────────────────────────────────────────
create or replace function public.calling_shift(p jsonb default '{}'::jsonb)
returns jsonb language plpgsql security definer set search_path to '' as $fn$
declare
  v_me uuid := auth.uid();
  k text;
  v_on boolean;
  cs public.calling_caller_state;
  v_h record;
  v_rel int := 0;
begin
  if not public.is_caller() then raise exception 'forbidden' using errcode = '42501'; end if;
  p := coalesce(p, '{}'::jsonb);
  if jsonb_typeof(p) <> 'object' then return jsonb_build_object('ok', false, 'error', 'bad_request'); end if;
  for k in select jsonb_object_keys(p) loop
    if k <> 'on' then return jsonb_build_object('ok', false, 'error', 'unknown_key', 'key', k); end if;
  end loop;

  if not p ? 'on' then
    select * into cs from public.calling_caller_state where user_id = v_me;
    return jsonb_build_object('ok', true, 'on_shift', coalesce(cs.on_shift, false), 'shift_started_at', cs.shift_started_at,
                              'active', coalesce(cs.active, true));
  end if;
  if jsonb_typeof(p->'on') <> 'boolean' then return jsonb_build_object('ok', false, 'error', 'invalid_value', 'key', 'on'); end if;
  v_on := (p->>'on')::boolean;

  if v_on then
    if not (public.calling__flag_on('calling_next_lead') and public.calling__flag_on('calling_autofill')) then
      return jsonb_build_object('ok', false, 'error', 'off');
    end if;
    select * into v_h from public.calling__hours(now());
    if not v_h.is_open then return jsonb_build_object('ok', false, 'error', 'outside_hours', 'opens_at', v_h.opens_at); end if;
    insert into public.calling_caller_state as s (user_id, on_shift, shift_started_at) values (v_me, true, now())
    on conflict (user_id) do update set on_shift = true, shift_started_at = coalesce(s.shift_started_at, excluded.shift_started_at)
      where s.active
    returning * into cs;
    if cs.user_id is null then return jsonb_build_object('ok', false, 'error', 'inactive'); end if;
  else
    update public.calling_caller_state set on_shift = false, shift_started_at = null where user_id = v_me
    returning * into cs;
    v_rel := public.calling__release_lease(v_me, 'shift_end', false);
  end if;

  return jsonb_build_object('ok', true, 'on_shift', coalesce(cs.on_shift, false), 'shift_started_at', cs.shift_started_at,
                            'active', coalesce(cs.active, true), 'released', v_rel);
end; $fn$;
revoke all on function public.calling_shift(jsonb) from public, anon;
grant execute on function public.calling_shift(jsonb) to authenticated;

-- ── 4. admin: one caller's settings ────────────────────────────────────────────
create or replace function public.calling_caller_set(p jsonb)
returns jsonb language plpgsql security definer set search_path to '' as $fn$
declare
  k text;
  v_uid uuid;
  v_active boolean;
  v_cap integer;
  v_set_cap boolean := false;
  v_end boolean := false;
  cs public.calling_caller_state;
  v_rel int := 0;
begin
  if not public.is_admin() then raise exception 'forbidden' using errcode = '42501'; end if;
  if p is null or jsonb_typeof(p) <> 'object' then return jsonb_build_object('ok', false, 'error', 'bad_request'); end if;
  for k in select jsonb_object_keys(p) loop
    if k not in ('user_id', 'active', 'capacity', 'end_shift') then
      return jsonb_build_object('ok', false, 'error', 'unknown_key', 'key', k);
    end if;
  end loop;
  v_uid := case when jsonb_typeof(p->'user_id') = 'string' then public.calling__uuid(p->>'user_id') end;
  if v_uid is null then return jsonb_build_object('ok', false, 'error', 'invalid_value', 'key', 'user_id'); end if;
  if p ? 'active' then
    if jsonb_typeof(p->'active') <> 'boolean' then return jsonb_build_object('ok', false, 'error', 'invalid_value', 'key', 'active'); end if;
    v_active := (p->>'active')::boolean;
  end if;
  if p ? 'capacity' then
    v_set_cap := true;
    if jsonb_typeof(p->'capacity') = 'null' then v_cap := null;
    elsif jsonb_typeof(p->'capacity') = 'number' and (p->>'capacity') ~ '^[0-9]{1,4}$' and (p->>'capacity')::int between 1 and 2000 then
      v_cap := (p->>'capacity')::int;
    else return jsonb_build_object('ok', false, 'error', 'invalid_value', 'key', 'capacity');
    end if;
  end if;
  if p ? 'end_shift' then
    if jsonb_typeof(p->'end_shift') <> 'boolean' then return jsonb_build_object('ok', false, 'error', 'invalid_value', 'key', 'end_shift'); end if;
    v_end := (p->>'end_shift')::boolean;
  end if;
  if v_active is null and not v_set_cap and not v_end then return jsonb_build_object('ok', false, 'error', 'nothing_to_do'); end if;
  if not exists (select 1 from public.user_roles ur where ur.user_id = v_uid and ur.role::text = 'caller') then
    return jsonb_build_object('ok', false, 'error', 'not_a_caller');
  end if;

  insert into public.calling_caller_state (user_id) values (v_uid) on conflict (user_id) do nothing;
  v_end := v_end or v_active is false;
  update public.calling_caller_state
     set active = coalesce(v_active, active),
         capacity = case when v_set_cap then v_cap else capacity end,
         on_shift = case when v_end then false else on_shift end,
         shift_started_at = case when v_end then null else shift_started_at end
   where user_id = v_uid
  returning * into cs;
  if v_end then v_rel := public.calling__release_lease(v_uid, 'shift_end', false); end if;

  return jsonb_build_object('ok', true, 'user_id', v_uid, 'active', cs.active, 'capacity', cs.capacity,
                            'on_shift', cs.on_shift, 'released', v_rel);
end; $fn$;
revoke all on function public.calling_caller_set(jsonb) from public, anon;
grant execute on function public.calling_caller_set(jsonb) to authenticated;

-- ── 5. admin: reassign ─────────────────────────────────────────────────────────
create or replace function public.calling_reassign(p jsonb)
returns jsonb language plpgsql security definer set search_path to '' as $fn$
declare
  v_me uuid := auth.uid();
  v_now timestamptz := now();
  k text;
  v_in uuid[];
  v_from uuid;
  v_to uuid;
  v_confirm boolean := false;
  v_ids uuid[];
  v_cb int;
  v_x text;
  v_asked int := 0;
  v_to_name text;
begin
  if not public.is_admin() then raise exception 'forbidden' using errcode = '42501'; end if;
  if p is null or jsonb_typeof(p) <> 'object' then return jsonb_build_object('ok', false, 'error', 'bad_request'); end if;
  for k in select jsonb_object_keys(p) loop
    if k not in ('ids', 'from', 'to', 'confirm') then return jsonb_build_object('ok', false, 'error', 'unknown_key', 'key', k); end if;
  end loop;
  if (p ? 'ids') = (p ? 'from') then return jsonb_build_object('ok', false, 'error', 'ids_or_from'); end if;
  if p ? 'ids' then
    if jsonb_typeof(p->'ids') <> 'array' or jsonb_array_length(p->'ids') not between 1 and 5000 then
      return jsonb_build_object('ok', false, 'error', 'invalid_value', 'key', 'ids');
    end if;
    if exists (select 1 from jsonb_array_elements(p->'ids') e where jsonb_typeof(e) <> 'string') then
      return jsonb_build_object('ok', false, 'error', 'invalid_value', 'key', 'ids');
    end if;
    v_in := '{}';
    for v_x in select value #>> '{}' from jsonb_array_elements(p->'ids') loop
      if public.calling__uuid(v_x) is null then return jsonb_build_object('ok', false, 'error', 'invalid_value', 'key', 'ids'); end if;
      v_in := v_in || public.calling__uuid(v_x);
    end loop;
    v_in := array(select distinct u from unnest(v_in) u);
    v_asked := cardinality(v_in);
  else
    v_from := case when jsonb_typeof(p->'from') = 'string' then public.calling__uuid(p->>'from') end;
    if v_from is null then return jsonb_build_object('ok', false, 'error', 'invalid_value', 'key', 'from'); end if;
  end if;
  v_to := case when jsonb_typeof(p->'to') = 'string' then public.calling__uuid(p->>'to') end;
  if v_to is null then return jsonb_build_object('ok', false, 'error', 'invalid_value', 'key', 'to'); end if;
  if v_from = v_to then return jsonb_build_object('ok', false, 'error', 'same_caller'); end if;
  if p ? 'confirm' then
    if jsonb_typeof(p->'confirm') <> 'boolean' then return jsonb_build_object('ok', false, 'error', 'invalid_value', 'key', 'confirm'); end if;
    v_confirm := (p->>'confirm')::boolean;
  end if;
  if not exists (select 1 from public.user_roles ur where ur.user_id = v_to and ur.role::text = 'caller') then
    return jsonb_build_object('ok', false, 'error', 'not_a_caller');
  end if;

  -- lock order calling_leads → calling_queue, in id order (two admins never deadlock). Chosen leads: any live lead;
  -- "all of A": A's open leads (not closed).
  select coalesce(array_agg(x.id order by x.id), '{}') into v_ids
    from (select l.id from public.calling_leads l
           where not l.is_trashed and l.assigned_to is distinct from v_to
             and (case when v_in is not null then l.id = any (v_in)
                       else l.assigned_to = v_from
                            and not exists (select 1 from public.calling_queue q where q.lead_id = l.id and q.closed_by is not null) end)
           order by l.id
           for update of l) x;
  if cardinality(v_ids) > 5000 then
    return jsonb_build_object('ok', false, 'error', 'too_many', 'leads', cardinality(v_ids));
  end if;
  perform 1 from public.calling_queue q where q.lead_id = any (v_ids) order by q.lead_id for update of q;

  select count(*) into v_cb from public.calling_queue q where q.lead_id = any (v_ids) and q.callback_at is not null;
  if v_cb > 0 and not v_confirm then
    return jsonb_build_object('ok', false, 'error', 'confirm_callbacks', 'leads', cardinality(v_ids), 'callbacks', v_cb);
  end if;
  if cardinality(v_ids) = 0 then
    return jsonb_build_object('ok', true, 'moved', 0, 'callbacks_moved', 0, 'skipped', v_asked);
  end if;

  perform set_config('calling.quiet', 'on', true);
  v_to_name := coalesce(public.calling__user_name(v_to), 'a caller');

  insert into public.calling_lead_events (lead_id, actor, kind, before, after, note)
  select l.id, v_me, 'reassign',
         jsonb_build_object('owner', l.assigned_to, 'callback_at', q.callback_at, 'callback_by', q.callback_by),
         jsonb_build_object('owner', v_to, 'why', 'admin', 'callback_moved', q.callback_at is not null),
         case when q.callback_at is not null then
           'callback at ' || to_char(q.callback_at at time zone 'Asia/Kolkata', 'DD Mon HH24:MI') || ' IST moved from '
           || coalesce(public.calling__user_name(q.callback_by), 'a caller') || ' to ' || v_to_name end
    from public.calling_leads l left join public.calling_queue q on q.lead_id = l.id
   where l.id = any (v_ids);

  update public.calling_leads
     set assigned_to = v_to, assigned_at = v_now, assigned_by = v_me,
         stage_at_assignment = public.calling__vsat_stage(linked_profile_id)
   where id = any (v_ids);

  update public.calling_queue
     set callback_by = case when callback_at is not null then v_to else callback_by end, sla_at = null
   where lead_id = any (v_ids);

  perform set_config('calling.quiet', '', true);
  begin
    perform realtime.send(jsonb_build_object('at', extract(epoch from clock_timestamp())), 'change', 'calling_leads', true);
  exception when others then
    raise warning 'calling_reassign broadcast: % (%)', sqlerrm, sqlstate;
  end;

  return jsonb_build_object('ok', true, 'moved', cardinality(v_ids), 'callbacks_moved', v_cb,
                            'skipped', greatest(v_asked - cardinality(v_ids), 0));
end; $fn$;
revoke all on function public.calling_reassign(jsonb) from public, anon;
grant execute on function public.calling_reassign(jsonb) to authenticated;

-- ── 6. admin: live board ───────────────────────────────────────────────────────
create or replace function public.calling_live_board(p jsonb default '{}'::jsonb)
returns jsonb language plpgsql stable security definer set search_path to '' as $fn$
declare
  v_now timestamptz := now();
  v_day timestamptz := (v_now at time zone 'Asia/Kolkata')::date at time zone 'Asia/Kolkata';
  v_cap int;
  v_callers jsonb;
  v_totals jsonb;
begin
  if not public.is_admin() then raise exception 'forbidden' using errcode = '42501'; end if;
  p := coalesce(p, '{}'::jsonb);
  if jsonb_typeof(p) <> 'object' then return jsonb_build_object('ok', false, 'error', 'bad_request'); end if;
  if p <> '{}'::jsonb then
    return jsonb_build_object('ok', false, 'error', 'unknown_key', 'key', (select min(k) from jsonb_object_keys(p) k));
  end if;
  select caller_capacity into v_cap from public.calling_settings where id = 1;

  with c as (
    select ur.user_id, coalesce(cs.active, true) as active, coalesce(cs.on_shift, false) as on_shift,
           cs.shift_started_at, cs.capacity
      from public.user_roles ur left join public.calling_caller_state cs on cs.user_id = ur.user_id
     where ur.role::text = 'caller'
  ),
  d as (  -- today's outcomes, per caller
    select e.actor, count(*) as calls,
           count(*) filter (where e.after->>'outcome' in ('connected', 'interested', 'not_interested', 'callback')) as connected,
           max(e.created_at) as last_at
      from public.calling_lead_events e
     where e.kind = 'disposition' and e.created_at >= v_day
     group by e.actor
  ),
  rr as (
    select c.*, public.calling__user_name(c.user_id) as name,
           (select count(*) from public.calling_queue q where q.owner = c.user_id and q.level is not null) as load,
           (select count(*) from public.calling_queue q where q.owner = c.user_id and q.level is not null and q.lease_owner is null
               and (q.next_at is null or q.next_at <= v_now) and (q.callback_at is null or q.callback_at <= v_now)) as ready,
           (select count(*) from public.calling_queue q where q.owner = c.user_id and q.level is not null and q.callback_at >= v_day
               and q.callback_at < v_day + interval '1 day') as callbacks_today,
           exists (select 1 from public.calling_queue q where q.lease_owner = c.user_id) as on_lead,
           coalesce(d.calls, 0) as calls_today, coalesce(d.connected, 0) as connected_today, d.last_at as last_outcome_at
      from c left join d on d.actor = c.user_id
  )
  select coalesce(jsonb_agg(jsonb_build_object(
           'user_id', r.user_id, 'name', r.name, 'active', r.active, 'on_shift', r.on_shift,
           'shift_started_at', r.shift_started_at, 'capacity', coalesce(r.capacity, v_cap), 'capacity_custom', r.capacity is not null,
           'load', r.load, 'ready', r.ready, 'callbacks_today', r.callbacks_today, 'on_lead', r.on_lead,
           'calls_today', r.calls_today, 'connected_today', r.connected_today, 'last_outcome_at', r.last_outcome_at,
           'idle', r.on_shift and greatest(coalesce(r.last_outcome_at, r.shift_started_at), r.shift_started_at)
                                  < v_now - interval '15 minutes')
         order by r.on_shift desc, r.name), '[]'::jsonb)
    into v_callers from rr r;

  select jsonb_build_object(
           'callbacks_due_today', (select count(*) from public.calling_queue q
                                    where q.callback_at >= v_day and q.callback_at < v_day + interval '1 day' and q.level is not null),
           'sla_today', (select count(*) from public.calling_lead_events e where e.kind = 'sla_reroute' and e.created_at >= v_day),
           'calls_today', x.calls, 'connected_today', x.connected,
           'connect_rate', case when x.calls > 0 then round(x.connected * 100.0 / x.calls, 1) end,
           'pool_ready', (select count(*) from public.calling_queue q
                           where q.owner is null and q.lease_owner is null and q.level is not null and q.callback_at is null
                             and q.closed_by is null and (q.next_at is null or q.next_at <= v_now)))
    into v_totals
    from (select count(*) as calls,
                 count(*) filter (where e.after->>'outcome' in ('connected', 'interested', 'not_interested', 'callback')) as connected
            from public.calling_lead_events e where e.kind = 'disposition' and e.created_at >= v_day) x;

  return jsonb_build_object('ok', true, 'at', v_now, 'day_start', v_day,
                            'flags', jsonb_build_object('queue', public.calling__flag_on('calling_autofill'),
                                                        'next_lead', public.calling__flag_on('calling_next_lead')),
                            'hours_open', (select h.is_open from public.calling__hours(v_now) h),
                            'callers', v_callers, 'totals', v_totals);
end; $fn$;
revoke all on function public.calling_live_board(jsonb) from public, anon;
grant execute on function public.calling_live_board(jsonb) to authenticated;

-- ── 7. admin: CSV import (as 0241 + strict keys, assignee, linked count) ─────────
create or replace function public.calling_import(p jsonb)
returns jsonb language plpgsql security definer set search_path to '' as $fn$
declare
  k text; r jsonb; v_ins int := 0; v_skip int := 0; v_linked int := 0; v_assigned int := 0;
  v_dedupe boolean := true; v_src text := 'csv'; v_p10 text; v_to uuid; v_id uuid; v_ids uuid[] := '{}';
begin
  if not public.is_admin() then raise exception 'forbidden' using errcode='42501'; end if;
  if p is null or jsonb_typeof(p) <> 'object' then return jsonb_build_object('ok', false, 'error', 'bad_request'); end if;
  for k in select jsonb_object_keys(p) loop
    if k not in ('rows', 'source', 'dedupe', 'assignee') then return jsonb_build_object('ok', false, 'error', 'unknown_key', 'key', k); end if;
  end loop;
  if jsonb_typeof(p->'rows') is distinct from 'array' then return jsonb_build_object('ok', false, 'error', 'invalid_value', 'key', 'rows'); end if;
  if coalesce(jsonb_typeof(p->'dedupe'), 'null') <> 'null' then
    if jsonb_typeof(p->'dedupe') <> 'boolean' then return jsonb_build_object('ok', false, 'error', 'invalid_value', 'key', 'dedupe'); end if;
    v_dedupe := (p->>'dedupe')::boolean;
  end if;
  if coalesce(jsonb_typeof(p->'source'), 'null') <> 'null' then
    if jsonb_typeof(p->'source') <> 'string' then return jsonb_build_object('ok', false, 'error', 'invalid_value', 'key', 'source'); end if;
    v_src := coalesce(nullif(p->>'source', ''), 'csv');
  end if;
  if v_src not in ('school_connect','csv','inbound','manual') then v_src := 'csv'; end if;
  if coalesce(jsonb_typeof(p->'assignee'), 'null') <> 'null' and p->>'assignee' <> '' then
    v_to := case when jsonb_typeof(p->'assignee') = 'string' then public.calling__uuid(p->>'assignee') end;
    if v_to is null then return jsonb_build_object('ok', false, 'error', 'invalid_value', 'key', 'assignee'); end if;
    if not exists (select 1 from public.user_roles ur where ur.user_id = v_to and ur.role::text = 'caller') then
      return jsonb_build_object('ok', false, 'error', 'not_a_caller');
    end if;
  end if;

  perform set_config('calling.quiet', 'on', true);
  for r in select value from jsonb_array_elements(p->'rows') loop
    v_p10 := public.phone10(r->>'phone');
    if v_p10 is null or length(v_p10) < 10 then v_skip := v_skip+1; continue; end if;
    if v_dedupe and exists (select 1 from public.calling_leads where phone10=v_p10) then v_skip := v_skip+1; continue; end if;
    v_id := null;
    insert into public.calling_leads(name,stream,phone,email,source,utm_source,utm_medium,utm_campaign,remarks)
    values (nullif(r->>'name',''), nullif(r->>'stream',''), r->>'phone', nullif(r->>'email',''), v_src,
            nullif(r->>'utm_source',''), nullif(r->>'utm_medium',''), nullif(r->>'utm_campaign',''), nullif(r->>'remarks',''))
    on conflict (phone10) where not is_trashed do nothing   -- one live lead per phone
    returning id into v_id;
    if v_id is not null then v_ins := v_ins+1; v_ids := v_ids || v_id; else v_skip := v_skip+1; end if;
  end loop;

  if cardinality(v_ids) > 0 then
    -- link new leads to a Vedam One profile with the same phone (the oldest profile wins), one pass over profiles
    update public.calling_leads l set linked_profile_id = m.id
      from (select distinct on (public.phone10(pr.phone)) pr.id, public.phone10(pr.phone) as p10
              from public.profiles pr
             where pr.phone is not null
               and public.phone10(pr.phone) in (select cl.phone10 from public.calling_leads cl where cl.id = any (v_ids))
             order by public.phone10(pr.phone), pr.created_at, pr.id) m
     where l.id = any (v_ids) and l.phone10 = m.p10 and l.linked_profile_id is null;
    get diagnostics v_linked = row_count;

    if v_to is not null then
      update public.calling_leads
         set assigned_to = v_to, assigned_at = now(), assigned_by = auth.uid(),
             stage_at_assignment = public.calling__vsat_stage(linked_profile_id)
       where id = any (v_ids);
      get diagnostics v_assigned = row_count;
      insert into public.calling_lead_events (lead_id, actor, kind, after)
      select u, auth.uid(), 'assign', jsonb_build_object('owner', v_to, 'by', 'import') from unnest(v_ids) u;
    end if;
  end if;

  perform set_config('calling.quiet', '', true);
  if v_ins > 0 then
    begin
      perform realtime.send(jsonb_build_object('at', extract(epoch from clock_timestamp())), 'change', 'calling_leads', true);
    exception when others then
      raise warning 'calling_import broadcast: % (%)', sqlerrm, sqlstate;
    end;
  end if;
  return jsonb_build_object('ok', true, 'inserted', v_ins, 'linked', v_linked, 'skipped', v_skip, 'assigned', v_assigned);
end; $fn$;
revoke execute on function public.calling_import(jsonb) from public, anon;
grant execute on function public.calling_import(jsonb) to authenticated;

-- ── 8. admin list (as 0182 + strict keys + live_source) ──────────────────────────
create or replace function public.calling_admin_list(p jsonb default '{}'::jsonb)
 returns jsonb
 language plpgsql
 stable security definer
 set search_path to ''
as $function$
declare
  k text;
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
  -- 0245: unknown keys are refused
  if p is not null and jsonb_typeof(p) = 'object' then
    for k in select jsonb_object_keys(p) loop
      if k not in ('status','interested','source','stream','assigned_to','registered','vsat_paid','search','trashed','limit','offset') then
        return jsonb_build_object('ok', false, 'error', 'unknown_key', 'key', k);
      end if;
    end loop;
  end if;
  -- 0182: the phone part of the search only applies when the text has digits (a name used to match every lead)
  -- 0181: vsat_stage is worked out for this page's rows only (after the limit)
  -- 0245: live_source (lead_manager, read live) for this page's rows only
  select coalesce(jsonb_agg(((to_jsonb(x) - 'tot') || jsonb_build_object('vsat_stage', public.calling__vsat_stage(x.linked_profile_id),
                                                                         'live_source', public.calling__live_source(x.linked_profile_id)))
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

-- ── 9. the job's last step: shifts, SLA, distribution (server only) ─────────────
create or replace function public.calling__distribute(p_now timestamptz)
returns jsonb language plpgsql security definer set search_path to '' as $fn$
declare
  s public.calling_settings;
  v_open boolean;
  v_day_open timestamptz;
  v_ended int := 0; v_rerouted int := 0; v_alerts int := 0; v_dist int := 0;
  c_id uuid[]; c_load int[]; c_cap int[]; c_last timestamptz[];
  v_n int := 0;
  v_free int := 0;
  i int; v_best int; v_old int;
  r record;
  v_lead public.calling_leads;
  v_name text;
begin
  select * into s from public.calling_settings where id = 1;
  select h.is_open into v_open from public.calling__hours(p_now) h;

  -- 1. shifts end outside calling hours, for a paused caller, or one without the caller role
  --    (the lead held right now is not cut off: its lease runs out on its own)
  update public.calling_caller_state cs set on_shift = false, shift_started_at = null
   where cs.on_shift
     and (not v_open or not cs.active
          or not exists (select 1 from public.user_roles ur where ur.user_id = cs.user_id and ur.role::text = 'caller'));
  get diagnostics v_ended = row_count;

  if not v_open or not public.calling__flag_on('calling_next_lead') then
    return jsonb_build_object('shifts_ended', v_ended, 'sla_rerouted', 0, 'sla_alerts', 0, 'distributed', 0);
  end if;

  -- 2. who can take leads: on shift, active, caller; load = open leads owned (callbacks included)
  select coalesce(array_agg(x.user_id order by x.user_id), '{}'), coalesce(array_agg(x.load order by x.user_id), '{}'),
         coalesce(array_agg(x.cap order by x.user_id), '{}'), coalesce(array_agg(x.last order by x.user_id), '{}')
    into c_id, c_load, c_cap, c_last
    from (select cs.user_id, coalesce(cs.capacity, s.caller_capacity) as cap, cs.last_assigned_at as last,
                 (select count(*) from public.calling_queue q where q.owner = cs.user_id and q.level is not null)::int as load
            from public.calling_caller_state cs
           where cs.on_shift and cs.active
             and exists (select 1 from public.user_roles ur where ur.user_id = cs.user_id and ur.role::text = 'caller')) x;
  v_n := cardinality(c_id);

  -- 3. SLA: L1 / L3 lead not called and no outcome within sla_min of assignment → another caller (or one alert)
  v_day_open := ((p_now at time zone 'Asia/Kolkata')::date + s.hours_start) at time zone 'Asia/Kolkata';
  for r in
    select q.lead_id, q.owner, q.level
      from public.calling_queue q join public.calling_leads l on l.id = q.lead_id
     where q.owner is not null and q.level in (1, 3) and q.sla_at is null
       and q.lease_owner is null and q.callback_at is null and q.closed_by is null
       and not l.is_trashed and l.assigned_to = q.owner and l.assigned_at is not null
       and greatest(l.assigned_at, v_day_open) + make_interval(mins => s.sla_min) < p_now
       and (l.last_called_at is null or l.last_called_at < l.assigned_at)
       and not exists (select 1 from public.calling_lead_events e
                        where e.lead_id = q.lead_id and e.kind = 'disposition' and e.created_at >= l.assigned_at)
     order by l.assigned_at, q.lead_id
     limit 200
     for update of q skip locked
  loop
    select * into v_lead from public.calling_leads where id = r.lead_id for update skip locked;
    continue when not found or v_lead.is_trashed or v_lead.assigned_to is distinct from r.owner;

    v_best := null;
    for i in 1 .. v_n loop
      if c_id[i] <> r.owner and c_load[i] < c_cap[i]
         and (v_best is null or c_load[i] < c_load[v_best]
              or (c_load[i] = c_load[v_best] and c_last[v_best] is not null and (c_last[i] is null or c_last[i] < c_last[v_best]))) then
        v_best := i;
      end if;
    end loop;
    v_name := coalesce(public.calling__user_name(r.owner), 'a caller');

    if v_best is null then
      update public.calling_queue set sla_at = p_now where lead_id = r.lead_id;
      insert into public.calling_lead_events (lead_id, kind, before, after, note, alert)
      values (r.lead_id, 'sla_reroute', jsonb_build_object('owner', r.owner, 'level', r.level),
              jsonb_build_object('owner', r.owner, 'why', 'sla_no_target'),
              'not called within ' || s.sla_min || ' min by ' || v_name || '; no other caller free', true);
      v_alerts := v_alerts + 1;
    else
      update public.calling_leads
         set assigned_to = c_id[v_best], assigned_at = p_now, assigned_by = null,
             stage_at_assignment = public.calling__vsat_stage(linked_profile_id)
       where id = r.lead_id;
      update public.calling_queue set sla_at = p_now where lead_id = r.lead_id;
      insert into public.calling_lead_events (lead_id, kind, before, after, note, alert)
      values (r.lead_id, 'sla_reroute', jsonb_build_object('owner', r.owner, 'level', r.level),
              jsonb_build_object('owner', c_id[v_best], 'why', 'sla'),
              'not called within ' || s.sla_min || ' min by ' || v_name || '; moved to '
                || coalesce(public.calling__user_name(c_id[v_best]), 'a caller'), true);
      c_load[v_best] := c_load[v_best] + 1;
      c_last[v_best] := clock_timestamp();
      v_old := array_position(c_id, r.owner);
      if v_old is not null then c_load[v_old] := c_load[v_old] - 1; end if;
      v_rerouted := v_rerouted + 1;
    end if;
  end loop;

  -- 4. distribution: ready pool leads, best first, never over capacity
  for i in 1 .. v_n loop v_free := v_free + greatest(c_cap[i] - c_load[i], 0); end loop;
  if v_free > 0 then
    for r in
      select q.lead_id, q.level
        from public.calling_queue q
       where q.owner is null and q.lease_owner is null and q.level is not null
         and q.callback_at is null and q.closed_by is null and (q.next_at is null or q.next_at <= p_now)
       order by q.level, q.rank desc
       limit least(200, v_free)
       for update of q skip locked
    loop
      v_best := null;
      for i in 1 .. v_n loop
        if c_load[i] < c_cap[i]
           and (v_best is null or c_load[i] < c_load[v_best]
                or (c_load[i] = c_load[v_best] and c_last[v_best] is not null and (c_last[i] is null or c_last[i] < c_last[v_best]))) then
          v_best := i;
        end if;
      end loop;
      exit when v_best is null;

      select * into v_lead from public.calling_leads where id = r.lead_id for update skip locked;
      continue when not found or v_lead.is_trashed or v_lead.assigned_to is not null;

      update public.calling_leads
         set assigned_to = c_id[v_best], assigned_at = p_now, assigned_by = null,
             stage_at_assignment = public.calling__vsat_stage(linked_profile_id)
       where id = r.lead_id;
      update public.calling_queue set sla_at = null where lead_id = r.lead_id;
      insert into public.calling_lead_events (lead_id, kind, after)
      values (r.lead_id, 'assign', jsonb_build_object('owner', c_id[v_best], 'by', 'distribution', 'level', r.level));
      c_load[v_best] := c_load[v_best] + 1;
      c_last[v_best] := clock_timestamp();
      v_dist := v_dist + 1;
    end loop;
  end if;

  if v_rerouted + v_dist > 0 then
    update public.calling_caller_state cs set last_assigned_at = x.t
      from unnest(c_id, c_last) as x(id, t)
     where cs.user_id = x.id and x.t is distinct from cs.last_assigned_at;
  end if;

  return jsonb_build_object('shifts_ended', v_ended, 'sla_rerouted', v_rerouted, 'sla_alerts', v_alerts, 'distributed', v_dist);
end; $fn$;
revoke all on function public.calling__distribute(timestamptz) from public, anon, authenticated;

-- ── 10. the job: as 0243 + step e (calling__distribute) ─────────────────────────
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
  v_p3 jsonb := '{}'::jsonb;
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

  -- e. shifts, SLA reroute, distribution (0245) --------------------------------
  begin
    v_p3 := public.calling__distribute(v_now);
    v_events := v_events + coalesce((v_p3->>'sla_rerouted')::int, 0) + coalesce((v_p3->>'sla_alerts')::int, 0)
                         + coalesce((v_p3->>'distributed')::int, 0);
  exception when others then
    v_errors := v_errors || 'distribution';
    raise warning 'calling__tick distribution: % (%)', sqlerrm, sqlstate;
  end;

  perform set_config('calling.quiet', '', true);
  if v_inserted > 0 or v_handed > 0
     or coalesce((v_p3->>'distributed')::int, 0) > 0 or coalesce((v_p3->>'sla_rerouted')::int, 0) > 0 then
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
                            'ms', round((extract(epoch from clock_timestamp() - v_t0) * 1000)::numeric, 1)) || v_p3;
end; $fn$;
revoke all on function public.calling__tick() from public, anon, authenticated;
