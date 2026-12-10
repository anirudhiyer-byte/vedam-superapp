-- Rollback of 0222 (School Connect coupon tracking). Puts back exactly what was there before 0222:
--   growth__sc_obj, growth_sc_bulk_update, growth_sc_list = the 0146 text; growth__sc_save = the 0197 text.
--   md5(pg_get_functiondef) on staging before 0222 (10 Dec 2026):
--     growth_sc_list(jsonb)        338506419028e77d47ac68e72a1a96be
--     growth__sc_save(jsonb)       daa43bcd2567321c1d420c03906c0891
--     growth__sc_obj(uuid)         2151844d8c81b09f6a924a28c87fe3ad
--     growth_sc_bulk_update(jsonb) f918b66021e0db4ff1deb43a943c4294
-- Then drops the new helper, the 3 Listing columns (Coupon Code, Applications (Coupon), Enrollments (Coupon)), the index
-- and the coupon_code column. Coupon codes typed on rows are lost (the column is dropped).
-- Same signatures, so grants stay; the revoke/grant lines are repeated so this file stands on its own.

create or replace function public.growth__sc_obj(p_id uuid)
returns jsonb language sql stable security definer set search_path to '' as $fn$
  select jsonb_build_object('id', r.id, 'channel', r.channel, 'live_link', r.live_link, 'utm_link', r.utm_link,
           'live_date', r.live_date::text, 'notes', r.notes)
    from public.growth_sc_rows r where r.id = p_id and r.deleted_at is null;
$fn$;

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

create or replace function public.growth_sc_bulk_update(p jsonb)
returns jsonb language plpgsql security definer set search_path to '' as $fn$
declare v_ids uuid[]; k text; v_id uuid; o jsonb; n int := 0; v_custom boolean;
begin
  perform public.growth__admin();
  perform public.growth__keys(p, array['ids', 'key', 'value']);
  v_ids := public.growth__vd_ids(p);
  if jsonb_typeof(p->'key') is distinct from 'string' then raise exception 'BAD_VALUE: key' using errcode = '22023'; end if;
  k := p->>'key';
  if p ? 'value' and jsonb_typeof(p->'value') not in ('string', 'number', 'null') then raise exception 'BAD_VALUE: value' using errcode = '22023'; end if;
  if k in ('channel', 'live_link', 'live_date', 'notes') then
    v_custom := false;
  elsif exists (select 1 from public.growth_sc_columns where col_key = k and not is_standard and deleted_at is null) then
    v_custom := true;
  else
    raise exception 'BAD_VALUE: key' using errcode = '22023';
  end if;
  if exists (select 1 from unnest(v_ids) x where not exists (select 1 from public.growth_sc_rows r where r.id = x and r.deleted_at is null)) then
    raise exception 'NOT_FOUND' using errcode = '22023';
  end if;
  foreach v_id in array v_ids loop
    o := public.growth__sc_obj(v_id);
    if v_custom then o := o || jsonb_build_object('extra', jsonb_build_object(k, coalesce(p->'value', 'null'::jsonb)));
    else o := o || jsonb_build_object(k, coalesce(p->'value', 'null'::jsonb)); end if;
    perform public.growth__sc_save(o);
    n := n + 1;
  end loop;
  return jsonb_build_object('changed', n);
end $fn$;

create or replace function public.growth_sc_list(p jsonb)
returns jsonb language plpgsql stable security definer set search_path to '' as $fn$
declare v_trash boolean; v_rows jsonb;
begin
  perform public.growth__admin();
  perform public.growth__keys(p, array['view']);
  if coalesce(p->>'view', 'active') not in ('active', 'trash') then raise exception 'BAD_VALUE: view' using errcode = '22023'; end if;
  v_trash := coalesce(p->>'view', 'active') = 'trash';
  select coalesce(jsonb_agg(jsonb_build_object(
      'id', r.id, 'channel', r.channel, 'live_link', r.live_link, 'utm_link', r.utm_link, 'live_date', r.live_date,
      'campaign_id', t.campaign_id, 'campaign', t.campaign, 'notes', r.notes, 'extra', r.extra,
      'created_at', r.created_at, 'updated_at', r.updated_at, 'deleted_at', r.deleted_at, 'utm_key', t.utm_key,
      'signups', t.signups, 'leads', t.leads, 'applications', t.applications, 'payments', t.payments, 'enrollments', t.enrollments,
      'signups_all', t.signups_all, 'leads_all', t.leads_all, 'applications_all', t.applications_all,
      'payments_all', t.payments_all, 'enrollments_all', t.enrollments_all)
      order by r.live_date desc, r.created_at, r.id), '[]'::jsonb)
    into v_rows
    from public.growth_sc_rows r
    join public.growth__sc_attr(v_trash) t on t.id = r.id;
  return jsonb_build_object(
    'rows', v_rows,
    'counts', jsonb_build_object('active', (select count(*) from public.growth_sc_rows where deleted_at is null),
                                 'trash',  (select count(*) from public.growth_sc_rows where deleted_at is not null)),
    'columns', coalesce((select jsonb_agg(jsonb_build_object('key', c.col_key, 'label', c.label, 'type', c.col_type,
        'required', c.required, 'standard', c.is_standard, 'hidden', c.is_hidden) order by c.display_order, c.created_at)
        from public.growth_sc_columns c where c.deleted_at is null), '[]'::jsonb));
end $fn$;

drop function if exists public.growth__coupon_sc_counts(boolean);

delete from public.growth_sc_columns where col_key in ('coupon_code', 'apps_coupon', 'enr_coupon') and is_standard;

drop index if exists public.growth_sc_rows_coupon;
alter table public.growth_sc_rows drop column if exists coupon_code;

revoke all on function public.growth__sc_obj(uuid)            from public, anon, authenticated;
revoke all on function public.growth__sc_save(jsonb)          from public, anon, authenticated;
revoke all on function public.growth_sc_bulk_update(jsonb)    from public, anon;
revoke all on function public.growth_sc_list(jsonb)           from public, anon;
grant execute on function public.growth_sc_bulk_update(jsonb) to authenticated;
grant execute on function public.growth_sc_list(jsonb)        to authenticated;
