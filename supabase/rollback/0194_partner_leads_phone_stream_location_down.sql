-- Rollback 0194 · Elevate-lead fixes undone: functions back to 0175 / 0162, data back from partner_0194_backfill.
--
-- Limit: vsat_payments is write-once (vsat_payments_guard). A prepaid lead materialised by the backfill keeps its
-- payment row; everything else returns to the before values.
-- Order: functions first, then data (profiles before leads, because the profile trigger also writes leads),
-- then the new columns / helpers / snapshot.

-- 1. claim-on-login: exact phone compare again
do $$
declare d text;
begin
  d := pg_get_functiondef('public.partner_claim'::regproc);
  if position('right(phone_norm, 10)' in d) = 0 then return; end if;
  execute replace(d, 'where status = ''pending'' and right(phone_norm, 10) = right(v_phone_norm, 10)',
                     'where status = ''pending'' and phone_norm = v_phone_norm');
end $$;

-- 2. profiles → leads trigger: remove the three 0194 additions
do $$
declare d text;
begin
  d := pg_get_functiondef('public.fn_sync_lead_from_profile'::regproc);
  if position('source_bdm' in d) = 0 then return; end if;
  d := replace(d, ' school_name, source_bdm, session_date,', '');
  d := replace(d, ' NEW.source_school, NEW.source_bdm, NEW.session_date,', '');
  d := replace(d, ' school_name = coalesce(leads.school_name, excluded.school_name),'
               || ' source_bdm = coalesce(excluded.source_bdm, leads.source_bdm),'
               || ' session_date = coalesce(excluded.session_date, leads.session_date),', '');
  execute d;
end $$;

-- 3. materialize as in 0175 (verbatim from staging)
CREATE OR REPLACE FUNCTION public.partner_materialize(p_lead_id uuid, p_phone text, p_email text)
 RETURNS jsonb
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO ''
AS $function$
declare
  v_phone_norm text := nullif(regexp_replace(coalesce(p_phone, ''), '[^0-9]', '', 'g'), '');
  v_email      text := nullif(lower(btrim(coalesce(p_email, ''))), '');
  pl           public.partner_leads;
  v_amount     numeric;
  v_already    boolean;
  v_school     text;
  v_bdm        text;
  v_session    date;
begin
  if p_lead_id is null then return jsonb_build_object('materialized', false); end if;

  if v_phone_norm is not null and char_length(v_phone_norm) >= 6 then
    select * into pl from public.partner_leads
     where status = 'pending' and phone_norm = v_phone_norm order by created_at desc limit 1;
  end if;
  if pl.id is null and v_email is not null then
    select * into pl from public.partner_leads
     where status = 'pending' and lower(email) = v_email order by created_at desc limit 1;
  end if;
  if pl.id is null then return jsonb_build_object('materialized', false); end if;

  update public.partner_leads
     set status = 'claimed', claimed_by = p_lead_id, claimed_at = now()
   where id = pl.id and status = 'pending';

  v_school  := nullif(pl.extra->>'school_name', '');
  v_bdm     := coalesce(nullif(pl.extra->>'bdm', ''), nullif(pl.utm_campaign, ''));
  v_session := case when (pl.extra->>'session_date') ~ '^\d{4}-\d{2}-\d{2}$' then (pl.extra->>'session_date')::date else null end;

  update public.profiles set
    full_name     = coalesce(full_name, pl.name),
    stream        = coalesce(stream, nullif(pl.extra->>'stream', '')),
    grad_year     = coalesce(grad_year, case when (pl.extra->>'graduation_year') ~ '^\d+$' then (pl.extra->>'graduation_year')::int else null end),
    utm_source    = coalesce(nullif(utm_source, ''), nullif(pl.utm_source, ''), 'schoolconnect'),
    utm_medium    = coalesce(nullif(utm_medium, ''), nullif(pl.utm_medium, ''), 'offline'),
    utm_campaign  = coalesce(utm_campaign, pl.utm_campaign),
    source_school = coalesce(source_school, v_school),
    source_bdm    = coalesce(source_bdm, v_bdm),
    session_date  = coalesce(session_date, v_session)
  where id = p_lead_id;

  insert into public.lead_manager (lead_id, registered_name, registered_email, registered_mobile,
                                   campus_preference, lead_source, utm_source, utm_medium, utm_campaign,
                                   source_school, source_bdm, session_date,
                                   lead_stage, user_registration_date)
  values (p_lead_id, pl.name, pl.email, pl.phone, pl.campus, 'schoolconnect',
          coalesce(nullif(pl.utm_source, ''), 'schoolconnect'), coalesce(nullif(pl.utm_medium, ''), 'offline'),
          pl.utm_campaign, v_school, v_bdm, v_session, 'lead', now())
  on conflict (lead_id) do update set
    registered_name   = coalesce(lead_manager.registered_name, excluded.registered_name),
    campus_preference = coalesce(lead_manager.campus_preference, excluded.campus_preference),
    lead_source       = 'schoolconnect',
    utm_source        = excluded.utm_source,
    utm_medium        = excluded.utm_medium,
    utm_campaign      = excluded.utm_campaign,
    source_school     = coalesce(excluded.source_school, lead_manager.source_school),
    source_bdm        = coalesce(excluded.source_bdm, lead_manager.source_bdm),
    session_date      = coalesce(excluded.session_date, lead_manager.session_date);

  if not (coalesce(pl.prepaid, false) and coalesce(pl.prepaid_amount, 0) > 0) then
    return jsonb_build_object('materialized', true, 'prepaid', false, 'partner_lead_id', pl.id);
  end if;

  select exists (select 1 from public.vsat_payments vp where vp.lead_id = p_lead_id) into v_already;
  if v_already then
    return jsonb_build_object('materialized', true, 'prepaid', true, 'already_paid', true, 'partner_lead_id', pl.id);
  end if;

  v_amount := pl.prepaid_amount;
  insert into public.vsat_payments (lead_id, paid_at, payment_ref, provider, provider_event_id, amount, currency)
  values (p_lead_id, now(), 'partner:' || pl.id::text, 'partner', 'partner:' || pl.id::text, v_amount, 'INR')
  on conflict (lead_id) do nothing;

  update public.lead_manager set lead_stage = 'applicant_paid'
   where lead_id = p_lead_id and lead_stage in ('lead', 'applicant_unpaid');

  begin
    insert into public.crm_activity_log (entity_type, application_id, lead_id, action, stage_type, to_value, metadata, actor, path)
    values ('lead', null, p_lead_id, 'stage_change', 'payment', 'payment_approved',
            jsonb_build_object('source', 'partner', 'partner_lead_id', pl.id, 'amount', v_amount), 'system', '/api/partner/lead');
  exception when others then null;
  end;

  return jsonb_build_object('materialized', true, 'prepaid', true, 'amount', v_amount, 'partner_lead_id', pl.id);
end $function$;

-- 4. data back
-- partner_leads that the backfill claimed → pending again
update public.partner_leads pl set status = s.before->>'status', claimed_by = (s.before->>'claimed_by')::uuid,
                                   claimed_at = (s.before->>'claimed_at')::timestamptz
  from public.partner_0194_backfill s where s.kind = 'partner_lead' and s.key = pl.id::text;

-- profiles created by the backfill go (their lead_manager / leads rows go with them: on delete cascade)
delete from public.profiles pr using public.partner_0194_backfill s
 where s.kind = 'profile' and not s.existed and s.key = pr.id::text;
-- lead_manager / leads rows the backfill created for existing profiles go
delete from public.lead_manager lm using public.partner_0194_backfill s
 where s.kind = 'lead_manager' and not s.existed and s.key = lm.lead_id::text;
delete from public.leads ld using public.partner_0194_backfill s
 where s.kind = 'leads' and not s.existed and s.key = ld.lead_id::text;

-- rows that existed get their before values
update public.profiles pr set
  full_name = s.before->>'full_name', stream = s.before->>'stream', stream_other = s.before->>'stream_other',
  grad_year = (s.before->>'grad_year')::int, state = s.before->>'state', city = s.before->>'city',
  utm_source = s.before->>'utm_source', utm_medium = s.before->>'utm_medium', utm_campaign = s.before->>'utm_campaign',
  source_school = s.before->>'source_school', source_bdm = s.before->>'source_bdm', session_date = (s.before->>'session_date')::date
  from public.partner_0194_backfill s where s.kind = 'profile' and s.existed and s.key = pr.id::text;
update public.lead_manager lm set
  registered_name = s.before->>'registered_name', campus_preference = s.before->>'campus_preference',
  lead_source = s.before->>'lead_source', utm_source = s.before->>'utm_source', utm_medium = s.before->>'utm_medium',
  utm_campaign = s.before->>'utm_campaign', source_school = s.before->>'source_school', source_bdm = s.before->>'source_bdm',
  session_date = (s.before->>'session_date')::date, state = s.before->>'state', city = s.before->>'city',
  class_12_stream = s.before->>'class_12_stream', passing_year = (s.before->>'passing_year')::int,
  school_name = s.before->>'school_name', lead_stage = (s.before->>'lead_stage')::public.vm_lead_stage
  from public.partner_0194_backfill s where s.kind = 'lead_manager' and s.existed and s.key = lm.lead_id::text;
update public.leads ld set
  city = s.before->>'city', state = s.before->>'state', school_name = s.before->>'school_name',
  class_12_stream = s.before->>'class_12_stream', passing_year = s.before->>'passing_year',
  registered_name = s.before->>'registered_name', registered_mobile = s.before->>'registered_mobile',
  registered_email = s.before->>'registered_email', latest_attribution = s.before->>'latest_attribution'
  from public.partner_0194_backfill s where s.kind = 'leads' and s.existed and s.key = ld.lead_id::text;

-- 5. helpers, index, columns, snapshot
drop function if exists public.partner__stream(text);
drop function if exists public.partner__stream_other(text);
drop index if exists public.partner_leads_phone10_idx;
alter table public.leads drop column if exists session_date;
alter table public.leads drop column if exists source_bdm;
drop table if exists public.partner_0194_backfill;
