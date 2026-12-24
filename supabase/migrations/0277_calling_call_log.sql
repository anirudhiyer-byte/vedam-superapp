-- 0277 · Calling · Call Log for admins, recordings for admins only (STAGING FIRST; production only with the owner's OK).
--
-- What this adds
--   calling_call_log(p)   admin: every call (calling_call_events) with the student, the caller, talk seconds, the
--                         recording link and the result + note the caller saved after that call.
--                         { from?, to?, caller?, answered?, search?, limit?, cursor? }
--                           from / to   IST days 'YYYY-MM-DD', both included
--                           caller      a caller's user id
--                           answered    'yes' (status completed / answered) | 'no' (status missed)
--                           search      a name, or a phone number (digits, + ( ) - and spaces only)
--                           limit       rows a page: 50 by default, never more than 100
--                           cursor      { at, id } = "next" from the page before
--                         Answers { ok, rows, next, totals, limit }. "next" is null on the last page.
--                         "totals" (calls, answered, not_answered, no_report, talk_sec) cover the same filters and
--                         come with the first page only (no cursor); later pages answer totals = null.
--   calling_call_events_created_idx   (created_at desc, id desc): the page order. Without it every page read the
--                         whole table and sorted it (EXPLAIN on 50,000 calls, see docs/calling/telecmi.md).
--
-- What this changes
--   calling_recording_ok(p)   (0147) a recording is now for admins only. A caller gets { ok: false }, the same
--                         answer they already got for another caller's recording. Same name, arguments and return
--                         shape; anyone who is neither admin nor caller is still refused ('forbidden').
--
-- Result of a call = the first 'disposition' event (calling_lead_events) of the same lead by the same caller, saved
-- at or after the call started and before that lead's next call. None = null (the page shows "Not saved").
--
-- Paging is keyset on (created_at, id), newest first: a page costs O(log n + page) with the index and never repeats
-- or skips a row when new calls arrive. Result lookup: two index reads per row (calling_call_events_lead,
-- calling_lead_events_lead_idx). Totals and search read the calls inside the filters once: O(m).
-- The filters are joined from fixed text only; every value goes in as a parameter (execute … using).
--
-- Security: SECURITY DEFINER, search_path '', is_admin() checked inside, unknown keys refused, revoked from
-- public / anon, granted to authenticated. No table grant changes.
--
-- Not changed: tables' columns, calling_lead_calls, calling_dispose, calling__tick, calling_telecmi_ingest, the API
-- routes, any flag.
-- Rollback: supabase/rollback/0277_calling_call_log_down.sql
-- Tests:    supabase/tests/calling_call_log.test.sql

-- ── 1. page order ───────────────────────────────────────────────────────────────
create index if not exists calling_call_events_created_idx on public.calling_call_events (created_at desc, id desc);

-- ── 2. admin: the call log ──────────────────────────────────────────────────────
create or replace function public.calling_call_log(p jsonb default '{}'::jsonb)
returns jsonb language plpgsql stable security definer set search_path to '' as $fn$
declare
  k text;
  v_from date; v_to date;
  v_from_ts timestamptz; v_to_ts timestamptz;
  v_caller uuid;
  v_answered text;
  v_search text; v_name_like text; v_phone_like text;
  v_limit int := 50;
  v_cur_at timestamptz; v_cur_id uuid;
  v_join text := '';
  v_where text := ' where true';
  v_rows jsonb; v_next jsonb; v_totals jsonb; v_seen int;
begin
  if not public.is_admin() then raise exception 'forbidden' using errcode = '42501'; end if;
  p := coalesce(p, '{}'::jsonb);
  if jsonb_typeof(p) <> 'object' then return jsonb_build_object('ok', false, 'error', 'bad_request'); end if;
  for k in select jsonb_object_keys(p) loop
    if k not in ('from', 'to', 'caller', 'answered', 'search', 'limit', 'cursor') then
      return jsonb_build_object('ok', false, 'error', 'unknown_key', 'key', k);
    end if;
  end loop;

  -- dates: IST days, both included
  if coalesce(jsonb_typeof(p->'from'), 'null') <> 'null' then
    if jsonb_typeof(p->'from') <> 'string' or (p->>'from') !~ '^[0-9]{4}-[0-9]{2}-[0-9]{2}$' then
      return jsonb_build_object('ok', false, 'error', 'invalid_value', 'key', 'from');
    end if;
    begin
      v_from := (p->>'from')::date;
    exception when others then
      return jsonb_build_object('ok', false, 'error', 'invalid_value', 'key', 'from');
    end;
    v_from_ts := v_from::timestamp at time zone 'Asia/Kolkata';
  end if;
  if coalesce(jsonb_typeof(p->'to'), 'null') <> 'null' then
    if jsonb_typeof(p->'to') <> 'string' or (p->>'to') !~ '^[0-9]{4}-[0-9]{2}-[0-9]{2}$' then
      return jsonb_build_object('ok', false, 'error', 'invalid_value', 'key', 'to');
    end if;
    begin
      v_to := (p->>'to')::date;
    exception when others then
      return jsonb_build_object('ok', false, 'error', 'invalid_value', 'key', 'to');
    end;
    v_to_ts := (v_to + 1)::timestamp at time zone 'Asia/Kolkata';
  end if;
  if v_from > v_to then return jsonb_build_object('ok', false, 'error', 'invalid_value', 'key', 'to'); end if;

  if coalesce(jsonb_typeof(p->'caller'), 'null') <> 'null' then
    v_caller := case when jsonb_typeof(p->'caller') = 'string' then public.calling__uuid(p->>'caller') end;
    if v_caller is null then return jsonb_build_object('ok', false, 'error', 'invalid_value', 'key', 'caller'); end if;
  end if;

  if coalesce(jsonb_typeof(p->'answered'), 'null') <> 'null' then
    v_answered := case when jsonb_typeof(p->'answered') = 'string' then p->>'answered' end;
    if v_answered is null or v_answered not in ('yes', 'no') then
      return jsonb_build_object('ok', false, 'error', 'invalid_value', 'key', 'answered');
    end if;
  end if;

  if coalesce(jsonb_typeof(p->'search'), 'null') <> 'null' then
    if jsonb_typeof(p->'search') <> 'string' or length(p->>'search') > 100 then
      return jsonb_build_object('ok', false, 'error', 'invalid_value', 'key', 'search');
    end if;
    v_search := nullif(btrim(p->>'search'), '');
  end if;

  if coalesce(jsonb_typeof(p->'limit'), 'null') <> 'null' then
    if jsonb_typeof(p->'limit') <> 'number' or (p->>'limit') !~ '^[0-9]{1,6}$' or (p->>'limit')::int < 1 then
      return jsonb_build_object('ok', false, 'error', 'invalid_value', 'key', 'limit');
    end if;
    v_limit := least((p->>'limit')::int, 100);
  end if;

  if coalesce(jsonb_typeof(p->'cursor'), 'null') <> 'null' then
    if jsonb_typeof(p->'cursor') <> 'object'
       or exists (select 1 from jsonb_object_keys(p->'cursor') ck where ck not in ('at', 'id'))
       or jsonb_typeof(p->'cursor'->'at') is distinct from 'string'
       or jsonb_typeof(p->'cursor'->'id') is distinct from 'string' then
      return jsonb_build_object('ok', false, 'error', 'invalid_value', 'key', 'cursor');
    end if;
    v_cur_id := public.calling__uuid(p->'cursor'->>'id');
    begin
      v_cur_at := (p->'cursor'->>'at')::timestamptz;
    exception when others then
      v_cur_at := null;
    end;
    if v_cur_id is null or v_cur_at is null or not isfinite(v_cur_at) then
      return jsonb_build_object('ok', false, 'error', 'invalid_value', 'key', 'cursor');
    end if;
  end if;

  -- filters: fixed text only, values are parameters ($1 from, $2 to, $3 caller, $4 name, $5 phone, $6 $7 cursor, $8 limit + 1)
  if v_from_ts is not null then v_where := v_where || ' and e.created_at >= $1'; end if;
  if v_to_ts is not null then v_where := v_where || ' and e.created_at < $2'; end if;
  if v_caller is not null then v_where := v_where || ' and e.caller_id = $3'; end if;
  if v_answered = 'yes' then v_where := v_where || ' and e.status in (''completed'', ''answered'')';
  elsif v_answered = 'no' then v_where := v_where || ' and e.status = ''missed'''; end if;
  if v_search is not null then
    v_join := ' left join public.calling_leads l on l.id = e.lead_id';
    v_phone_like := case when v_search ~ '^[0-9+() -]+$' then right(regexp_replace(v_search, '\D', '', 'g'), 10) end;
    if coalesce(v_phone_like, '') <> '' then
      v_phone_like := '%' || v_phone_like || '%';
      v_where := v_where || ' and (e.to_phone10 like $5 or l.phone10 like $5)';
    else
      v_name_like := '%' || replace(replace(replace(v_search, '\', '\\'), '%', '\%'), '_', '\_') || '%';
      v_where := v_where || ' and l.name ilike $4';
    end if;
  end if;

  -- totals for the filters: with the first page only
  if v_cur_at is null then
    execute
      'select jsonb_build_object(
                ''calls'', count(*),
                ''answered'', count(*) filter (where e.status in (''completed'', ''answered'')),
                ''not_answered'', count(*) filter (where e.status = ''missed''),
                ''no_report'', count(*) filter (where e.status = ''initiated''),
                ''talk_sec'', coalesce(sum(e.billedsec), 0))
         from public.calling_call_events e' || v_join || v_where
      into v_totals
      using v_from_ts, v_to_ts, v_caller, v_name_like, v_phone_like, v_cur_at, v_cur_id, v_limit + 1;
  end if;

  -- one page (limit + 1 rows: the extra row only says there is a next page)
  execute
    'with pg as (
       select e.id, e.created_at, e.lead_id, e.caller_id, e.direction, e.to_phone, e.status, e.billedsec, e.recording_url
         from public.calling_call_events e' || v_join || v_where
      || case when v_cur_at is not null then ' and (e.created_at, e.id) < ($6, $7)' else '' end || '
        order by e.created_at desc, e.id desc
        limit $8
     ),
     x as (
       select pg.*, row_number() over (order by pg.created_at desc, pg.id desc) as rn,
              cl.name as student, coalesce(pg.to_phone, cl.phone) as phone,
              public.calling__user_name(pg.caller_id) as caller,
              d.outcome, d.reason, d.note, d.saved_at
         from pg
         left join public.calling_leads cl on cl.id = pg.lead_id
         left join lateral (
           select ev.after->>''outcome'' as outcome, ev.after->>''reason'' as reason, ev.note, ev.created_at as saved_at
             from public.calling_lead_events ev
            where ev.lead_id = pg.lead_id and ev.kind = ''disposition'' and ev.actor = pg.caller_id
              and ev.created_at >= pg.created_at
              and ev.created_at < coalesce((select min(n.created_at) from public.calling_call_events n
                                             where n.lead_id = pg.lead_id and n.created_at > pg.created_at),
                                           ''infinity''::timestamptz)
            order by ev.created_at, ev.id
            limit 1) d on true
     )
     select coalesce(jsonb_agg(jsonb_build_object(
                       ''id'', x.id, ''at'', x.created_at, ''lead_id'', x.lead_id, ''student'', x.student, ''phone'', x.phone,
                       ''caller_id'', x.caller_id, ''caller'', x.caller, ''direction'', x.direction, ''status'', x.status,
                       ''talk_sec'', x.billedsec, ''recording_url'', x.recording_url,
                       ''result'', x.outcome, ''reason'', x.reason, ''note'', x.note, ''result_at'', x.saved_at)
                     order by x.rn) filter (where x.rn < $8), ''[]''::jsonb),
            count(*)::int,
            (select jsonb_build_object(''at'', y.created_at, ''id'', y.id) from x y where y.rn = $8 - 1)
       from x'
    into v_rows, v_seen, v_next
    using v_from_ts, v_to_ts, v_caller, v_name_like, v_phone_like, v_cur_at, v_cur_id, v_limit + 1;
  if v_seen <= v_limit then v_next := null; end if;

  return jsonb_build_object('ok', true, 'rows', v_rows, 'next', v_next, 'totals', v_totals, 'limit', v_limit);
end; $fn$;
revoke all on function public.calling_call_log(jsonb) from public, anon;
grant execute on function public.calling_call_log(jsonb) to authenticated;

-- ── 3. recordings: admins only ──────────────────────────────────────────────────
create or replace function public.calling_recording_ok(p jsonb)
returns jsonb language plpgsql stable security definer set search_path to '' as $fn$
declare v_file text := nullif(btrim(p->>'file'),''); v_admin boolean := public.is_admin(); v_ok boolean;
begin
  if not (v_admin or public.is_caller()) then raise exception 'forbidden' using errcode = '42501'; end if;
  if v_file is null then return jsonb_build_object('ok', false); end if;
  -- 0277: only an admin may hear a recording; a caller gets the same "no" as for someone else's recording
  select v_admin and exists (
    select 1 from public.calling_call_events e where e.recording_file = v_file
  ) into v_ok;
  return jsonb_build_object('ok', v_ok, 'file', v_file);
end; $fn$;
revoke all on function public.calling_recording_ok(jsonb) from public, anon;
grant execute on function public.calling_recording_ok(jsonb) to authenticated;
