-- 0197 · Growth → School Connect: "schoolconnect" and "school connect" are the same source
--
-- Elevate sends utm_source "school connect" (with a space). A link typed as "schoolconnect" (no space), or a lead
-- pushed without a source (/api/partner/lead defaults to "schoolconnect"), used to count as a different UTM, so a
-- Listing row could show 0 sign-ups for the very students it brought in.
--
-- Rule (School Connect only): a UTM key whose SOURCE part is "schoolconnect" is read as "school connect".
--   regexp_replace(key, '^schoolconnect(/|$)', 'school connect\1')   -- keys are already lower-cased + trimmed
-- Applied on both sides of the match and in the duplicate check:
--   growth__sc_key_trg   the key stored on a Listing row
--   growth__sc_utm_owner same UTM in the same VSAT = duplicate, whichever spelling
--   growth__sc_save      the lock taken while saving uses the same key
--   growth__sc_signups   a sign-up's first-touch UTM (profiles.utm_primary)
--   growth_sc_import     CSV upsert finds the row by the same key
-- Each function is the 0146 text with only that one expression added. Signatures, SECURITY DEFINER, search_path ''
-- and grants are unchanged (create or replace keeps them). NOT changed: vsat__norm_utm / growth__utm_key (shared
-- by Ads, Influencers, Telegram, Vedantu, Consultants, Insights), Season Dashboard, Insights, the Elevate intake.
--
-- Data: stored keys of existing rows that start with "schoolconnect" are rewritten to the new rule (no other column
-- changes; the audit trigger records it).
--
-- Rollback: supabase/rollback/0197_growth_sc_source_alias_down.sql
-- Tests:    supabase/tests/growth_sc_source_alias.test.sql (and growth_schoolconnect.test.sql must still pass)

create or replace function public.growth__sc_key_trg()
returns trigger language plpgsql set search_path to '' as $fn$
begin
  new.utm_key := regexp_replace(public.growth__utm_key(new.utm_link), '^schoolconnect(/|$)', 'school connect\1');
  return new;
end $fn$;

create or replace function public.growth__sc_utm_owner(p_link text, p_date date, p_id uuid)
returns text language plpgsql stable security definer set search_path to '' as $fn$
declare v_k text := regexp_replace(public.growth__utm_key(p_link), '^schoolconnect(/|$)', 'school connect\1'); v_l text := lower(btrim(p_link)); v_c uuid := public.growth__vd_campaign(p_date); v_name text;
begin
  select r.channel into v_name from public.growth_sc_rows r
   where r.deleted_at is null and r.id is distinct from p_id
     and (lower(btrim(r.utm_link)) = v_l or (v_k is not null and r.utm_key = v_k))
     and public.growth__vd_campaign(r.live_date) is not distinct from v_c
   order by r.created_at, r.id limit 1;
  return v_name;
end $fn$;

create or replace function public.growth__sc_save(p jsonb)
returns uuid language plpgsql security definer set search_path to '' as $fn$
declare v_id uuid := null; v_old jsonb; v_extra jsonb; v_channel text; v_link text; v_utm text; v_date date; v_dup text;
begin
  if p is null or jsonb_typeof(p) <> 'object' then raise exception 'BAD_REQUEST' using errcode = '22023'; end if;
  perform public.growth__keys(p, array['id', 'channel', 'live_link', 'utm_link', 'live_date', 'notes', 'extra']);
  if p ? 'id' and jsonb_typeof(p->'id') <> 'null' then
    begin v_id := (p->>'id')::uuid; exception when others then raise exception 'BAD_VALUE: id' using errcode = '22023'; end;
    select extra into v_old from public.growth_sc_rows where id = v_id and deleted_at is null;
    if not found then raise exception 'NOT_FOUND' using errcode = '22023'; end if;
  end if;

  v_channel := public.growth__txt(p, 'channel', 120);
  if v_channel is null then raise exception 'REQUIRED: channel' using errcode = '22023'; end if;
  v_link := public.growth__url(p, 'live_link');
  v_utm := public.growth__url(p, 'utm_link');
  if v_utm is null then raise exception 'REQUIRED: utm_link' using errcode = '22023'; end if;
  v_date := public.growth__date(p, 'live_date');
  if v_date is null then raise exception 'REQUIRED: live_date' using errcode = '22023'; end if;
  v_extra := public.growth__sc_extra(p->'extra', v_old);

  perform pg_advisory_xact_lock(hashtextextended(coalesce(regexp_replace(public.growth__utm_key(v_utm), '^schoolconnect(/|$)', 'school connect\1'), lower(btrim(v_utm))), 0));
  v_dup := public.growth__sc_utm_owner(v_utm, v_date, v_id);
  if v_dup is not null then raise exception 'DUPLICATE_UTM' using errcode = '22023', detail = v_dup; end if;

  if v_id is null then
    insert into public.growth_sc_rows (channel, live_link, utm_link, live_date, notes, extra, created_by)
    values (v_channel, v_link, v_utm, v_date, public.growth__txt(p, 'notes', 500), v_extra, auth.uid())
    returning id into v_id;
  else
    update public.growth_sc_rows set
      channel = v_channel, live_link = v_link, utm_link = v_utm, live_date = v_date,
      notes = public.growth__txt(p, 'notes', 500), extra = v_extra, updated_at = now()
    where id = v_id;
  end if;
  return v_id;
end $fn$;

create or replace function public.growth__sc_signups(p_keys text[])
returns table (user_id uuid, k text, signup_d date, is_lead boolean, applied_d date, paid_d date, enrolled_d date)
language sql stable security definer set search_path to '' as $fn$
  select p.id,
         regexp_replace(public.vsat__norm_utm(p.utm_primary), '^schoolconnect(/|$)', 'school connect\1') as k,
         (p.created_at at time zone 'Asia/Kolkata')::date as signup_d,
         exists (select 1 from public.lead_manager lm where lm.lead_id = p.id) as is_lead,
         (select (min(a.created_at) at time zone 'Asia/Kolkata')::date
            from public.application_manager a where a.lead_id = p.id) as applied_d,
         (select (min(vp.paid_at) at time zone 'Asia/Kolkata')::date
            from public.vsat_payments vp where vp.lead_id = p.id) as paid_d,
         (select (min(coalesce(a.enrollment_paid_at, a.last_updated_date)) at time zone 'Asia/Kolkata')::date
            from public.application_manager a where a.lead_id = p.id and a.enrollment_stage = 'approved') as enrolled_d
    from public.profiles p
   where regexp_replace(public.vsat__norm_utm(p.utm_primary), '^schoolconnect(/|$)', 'school connect\1') = any (p_keys)
     and not public.app__is_internal_email(p.email)
     and coalesce(p.utm_campaign, '') <> 'zz_dummy_campaign'
     and lower(coalesce(p.utm_medium, '')) <> 'dummy';
$fn$;

create or replace function public.growth_sc_import(p jsonb)
returns jsonb language plpgsql security definer set search_path to '' as $fn$
declare r jsonb; i int := 0; errs jsonb := '[]'::jsonb; v_mode text; v_id uuid; v_k text; v_c uuid; v_d date; o jsonb; v_add int := 0; v_upd int := 0;
begin
  perform public.growth__admin();
  perform public.growth__keys(p, array['rows', 'mode']);
  v_mode := coalesce(p->>'mode', 'upsert');
  if v_mode not in ('add', 'upsert') then raise exception 'BAD_VALUE: mode' using errcode = '22023'; end if;
  if jsonb_typeof(p->'rows') is distinct from 'array' or jsonb_array_length(p->'rows') = 0 then raise exception 'BAD_VALUE: rows' using errcode = '22023'; end if;
  if jsonb_array_length(p->'rows') > 2000 then raise exception 'TOO_MANY_ROWS' using errcode = '22023'; end if;
  for r in select x from jsonb_array_elements(p->'rows') x loop
    i := i + 1;
    begin
      if jsonb_typeof(r) <> 'object' or r ? 'id' then raise exception 'BAD_REQUEST' using errcode = '22023'; end if;
      v_id := null;
      if v_mode = 'upsert' and jsonb_typeof(r->'utm_link') = 'string' then
        v_k := regexp_replace(public.growth__utm_key(r->>'utm_link'), '^schoolconnect(/|$)', 'school connect\1');
        v_d := public.growth__date(r, 'live_date');
        v_c := public.growth__vd_campaign(v_d);
        select x.id into v_id from public.growth_sc_rows x
         where x.deleted_at is null
           and (lower(btrim(x.utm_link)) = lower(btrim(r->>'utm_link')) or (v_k is not null and x.utm_key = v_k))
           and (v_d is null or public.growth__vd_campaign(x.live_date) is not distinct from v_c)
         order by x.created_at, x.id limit 1;
      end if;
      if v_id is null then
        perform public.growth__sc_save(r); v_add := v_add + 1;
      else
        o := public.growth__sc_obj(v_id) || (r - 'utm_link');
        perform public.growth__sc_save(o); v_upd := v_upd + 1;
      end if;
    exception when sqlstate '22023' then
      if jsonb_array_length(errs) < 50 then errs := errs || jsonb_build_object('row', i, 'error', sqlerrm); end if;
    end;
  end loop;
  if jsonb_array_length(errs) > 0 then raise exception 'IMPORT_FAILED' using errcode = 'P0001', detail = errs::text; end if;
  return jsonb_build_object('added', v_add, 'updated', v_upd);
end $fn$;

-- existing rows: store the key by the new rule (only rows whose key starts with "schoolconnect")
update public.growth_sc_rows
   set utm_key = regexp_replace(utm_key, '^schoolconnect(/|$)', 'school connect\1')
 where utm_key ~ '^schoolconnect(/|$)';
