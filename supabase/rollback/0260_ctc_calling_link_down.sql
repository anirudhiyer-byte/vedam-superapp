-- Rollback of 0260_ctc_calling_link.sql (Talk to your Counsellor Phase 2). STAGING FIRST.
-- Deploy order when rolling back: the web app first (the admin list reads the "calling" field), then this.
--
-- Data notes
--   • calling_lead_events rows of kind 'callback_requested' (the question on the lead card) are DELETED, because the
--     original kind check does not allow them.
--   • Calling leads that 0260 created (source 'inbound', utm_source 'talk_to_counsellor') and the priority it set in
--     calling_queue STAY: they are ordinary calling leads now. To take the priority off by hand (staging first):
--       update public.calling_queue q set hold = null where hold = 'priority' and lead_id in
--         (select calling_lead_id from public.counsellor_requests where calling_lead_id is not null);
--     (calling__tick recomputes level/rank on its next run when calling_autofill is on.)
--   • counsellor_requests keeps every request; only the columns calling_lead_id / calling_skip go.

drop trigger if exists trg_ctc_disposition on public.calling_lead_events;
drop trigger if exists trg_ctc_request_status on public.counsellor_requests;
drop trigger if exists trg_ctc_request_calling on public.counsellor_requests;
drop function if exists public.ctc__on_disposition();
drop function if exists public.ctc__on_request_status();
drop function if exists public.ctc__on_request_insert();
drop function if exists public.ctc__unprioritise(uuid);
drop function if exists public.ctc__link_calling(uuid);

-- ctc_admin_list exactly as in 0258
create or replace function public.ctc_admin_list(p jsonb default '{}'::jsonb)
returns jsonb language plpgsql stable security definer set search_path to '' as $fn$
declare v_status text; v_limit int; v_rows jsonb; v_counts jsonb;
begin
  if auth.uid() is null then return jsonb_build_object('ok', false, 'code', 'NOT_LOGGED_IN'); end if;
  if not public.is_admin() then return jsonb_build_object('ok', false, 'code', 'FORBIDDEN'); end if;

  p := coalesce(p, '{}'::jsonb);
  if jsonb_typeof(p) <> 'object'
     or exists (select 1 from jsonb_each(p) e where e.key not in ('status', 'limit'))
     or coalesce(jsonb_typeof(p->'status'), 'string') <> 'string'
     or coalesce(jsonb_typeof(p->'limit'), 'number') <> 'number' then
    return jsonb_build_object('ok', false, 'code', 'BAD_REQUEST');
  end if;
  v_status := coalesce(p->>'status', 'waiting');
  if v_status not in ('waiting', 'open', 'no_answer', 'called', 'closed', 'all') then
    return jsonb_build_object('ok', false, 'code', 'BAD_REQUEST');
  end if;
  if p ? 'limit' and (p->>'limit') !~ '^[0-9]{1,4}$' then
    return jsonb_build_object('ok', false, 'code', 'BAD_REQUEST');
  end if;
  v_limit := least(greatest(coalesce((p->>'limit')::int, 500), 1), 2000);

  select coalesce(jsonb_agg(t.x order by t.at desc, t.id), '[]'::jsonb) into v_rows
  from (
    select c.created_at as at, c.id, jsonb_build_object(
             'id', c.id, 'created_at', c.created_at, 'updated_at', c.updated_at, 'status', c.status,
             'source', c.source, 'question', c.question, 'note', c.note, 'closed_at', c.closed_at,
             'closed_by', cb.email,
             'name', coalesce(nullif(lm.registered_name, ''), pr.full_name),
             'phone', coalesce(nullif(lm.registered_mobile, ''), pr.phone),
             'email', coalesce(nullif(lm.registered_email, ''), pr.email),
             'lead_stage', lm.lead_stage) as x
      from public.counsellor_requests c
      left join public.lead_manager lm on lm.lead_id = c.user_id
      left join public.profiles pr on pr.id = c.user_id
      left join public.profiles cb on cb.id = c.closed_by
     where case v_status when 'all' then true
                         when 'waiting' then c.status in ('open', 'no_answer')
                         else c.status = v_status end
     order by c.created_at desc
     limit v_limit
  ) t;

  select jsonb_build_object(
           'open', count(*) filter (where status = 'open'),
           'no_answer', count(*) filter (where status = 'no_answer'),
           'called', count(*) filter (where status = 'called'),
           'closed', count(*) filter (where status = 'closed'),
           'all', count(*))
    into v_counts from public.counsellor_requests;

  return jsonb_build_object('ok', true, 'code', 'OK', 'rows', v_rows, 'counts', v_counts);
end $fn$;
revoke all on function public.ctc_admin_list(jsonb) from public, anon;
grant execute on function public.ctc_admin_list(jsonb) to authenticated;

delete from public.calling_lead_events where kind = 'callback_requested';
alter table public.calling_lead_events drop constraint calling_lead_events_kind_check;
alter table public.calling_lead_events add constraint calling_lead_events_kind_check check (kind = any (array[
  'sync_insert', 'sync_link', 'stage_change', 'closed', 'reopened', 'assign', 'reassign', 'claim', 'lease_expired',
  'disposition', 'callback_set', 'sla_reroute']));

drop index if exists public.counsellor_requests_calling_lead;
alter table public.counsellor_requests drop column if exists calling_skip, drop column if exists calling_lead_id;
