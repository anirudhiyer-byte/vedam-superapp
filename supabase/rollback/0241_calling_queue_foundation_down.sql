-- Rollback of 0241. Run 0242's rollback first if 0242 is applied. Safe to run twice.
--
-- Puts calling_import and rt__calling_assign back exactly as 0071 / 0149 left them (bodies copied from the live
-- functions; ACLs are kept by create or replace), drops the phone index, the new functions and tables, and the two
-- flags. Calling leads themselves are not touched.
--
-- Lost on rollback: the queue state, the lead audit (calling_lead_events) and the record of which VSAT leads the job
-- already brought in (calling_sync_seen). Leads the job created stay in calling_leads as normal 'inbound' leads.

create or replace function public.calling_import(p jsonb)
 returns jsonb
 language plpgsql
 security definer
 set search_path to ''
as $function$
declare r jsonb; v_ins int := 0; v_skip int := 0;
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
            nullif(r->>'utm_source',''), nullif(r->>'utm_medium',''), nullif(r->>'utm_campaign',''), nullif(r->>'remarks',''));
    v_ins := v_ins+1;
  end loop;
  return jsonb_build_object('ok',true,'inserted',v_ins,'skipped',v_skip);
end; $function$;

create or replace function public.rt__calling_assign()
 returns trigger
 language plpgsql
 security definer
 set search_path to ''
as $function$
begin
  if tg_op = 'INSERT' or (old.assigned_to is distinct from new.assigned_to) then
    perform realtime.send(jsonb_build_object('at', extract(epoch from clock_timestamp())), 'change', 'calling_leads', true);
  end if;
  return null;
end $function$;

drop index if exists public.calling_leads_phone10_live_uq;

drop function if exists public.calling__queue_slot(text, boolean, int, timestamptz, timestamptz, timestamptz);
drop function if exists public.calling_stage_rules_list();
drop function if exists public.calling_settings_save(jsonb);
drop function if exists public.calling_settings_get();
drop function if exists public.calling__settings_json();

drop table if exists public.calling_sync_seen;
drop table if exists public.calling_lead_events;
drop table if exists public.calling_queue;
drop table if exists public.calling_stage_rules;
drop table if exists public.calling_settings;

delete from public.app_flags where key in ('calling_autofill', 'calling_next_lead');
