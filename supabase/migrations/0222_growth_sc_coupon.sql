-- 0222 · Growth → Marketing channels → School Connect → Listing: VSAT discount-coupon tracking (as Consultants)
--
-- What: a Coupon Code on each School Connect row, and two counts on each Listing row:
--   Applications (Coupon) = students who PAID the VSAT fee with the row's coupon (vsat_payment_orders: status 'paid',
--                           kind 'vsat_fee', matched on lower(btrim(discount_coupon))), each student once (first paid order).
--   Enrollments (Coupon)  = those students with an approved enrolment (application_manager.enrollment_stage = 'approved').
-- Rules (Consultants, newest version 0142 growth__cons_attr):
--   • UTM first. A student is counted by coupon only if their own School Connect UTM key does NOT belong to any live
--     School Connect row. "Their own key" is exactly what growth__sc_signups (0211) gives — this file does not
--     re-implement attribution: the live rows' keys are passed to growth__sc_signups and every student it returns is
--     already counted by UTM, so the coupon side leaves them out.
--   • Two rows with the same coupon: the oldest row (created_at, then id) owns it; the other shows 0.
--   • Staff (@vedam.org / @vedamcoms.org, app__is_internal_email) and dummy leads (zz_dummy_campaign / medium 'dummy')
--     are left out with the same profile filters as the rest of School Connect.
--   • application_manager.discount_coupon is NOT used (it is filled when payment starts, before it is paid).
--   • Elevate payments (vsat_payments.provider 'partner') have no order, so they never count by coupon (expected).
--   • Auto rows (0205) are made without a coupon: their coupon counts are 0. 0205 is not changed.
--
-- How (cost): new private helper growth__coupon_sc_counts(p_trash) → (id, apps_coupon, enr_coupon), joined by
-- growth_sc_list. Named growth__coupon_… on purpose (as 0205's growth__auto_sc_sync): the 0146 test counts the
-- growth__sc… helpers. growth__sc_attr is NOT changed (its return type would need a drop).
--   P = profiles, E = partner_leads, O = paid VSAT-fee orders, n = rows.  O(P + E + O log O + n):
--   one growth__sc_signups pass for the claimed set (hash anti-join), a filter + hash semi-join of the orders to the
--   owned coupons, a sort for "first paid order per student". When no row in view has a coupon the order CTE is
--   empty and the claimed set is never built.
--
-- Changed (create or replace, same signatures, so grants stay; each is the previous text + coupon_code only):
--   growth__sc_obj        (0146) row as a save request: + coupon_code (bulk update and CSV upsert keep it)
--   growth__sc_save       (0197) + coupon_code: allowed key, checked here (text, trimmed, '' → null, max 120)
--   growth_sc_bulk_update (0146) + coupon_code may be bulk-set
--   growth_sc_list        (0146) + coupon_code, apps_coupon, enr_coupon per row
-- growth_sc_import needs no change: it goes through growth__sc_save / growth__sc_obj.
-- NOT changed: Performance (growth__scperf_*, growth_sc_perf_drill), growth__sc_attr, growth__sc_signups, auto rows
-- (0205), Consultants, Season Dashboard, vsat_coupons, the payment code.
--
-- Security: unchanged. Admin only (growth__admin), unknown keys refused (growth__keys), SECURITY DEFINER,
-- search_path '', new helper not callable by public / anon / authenticated.
-- Rollback: supabase/rollback/0222_growth_sc_coupon_down.sql   Tests: supabase/tests/growth_sc_coupon.test.sql

-- ═══════════════════════════════ column, index, listing columns ═══════════════════════════════
alter table public.growth_sc_rows
  add column if not exists coupon_code text check (coupon_code is null or char_length(coupon_code) <= 120);
create index if not exists growth_sc_rows_coupon on public.growth_sc_rows (lower(btrim(coupon_code))) where coupon_code is not null;

insert into public.growth_sc_columns (col_key, label, col_type, required, is_standard, is_hidden, display_order)
select v.k, v.l, v.t, false, true, false, (select coalesce(max(display_order), 0) from public.growth_sc_columns where deleted_at is null) + v.o
  from (values
    ('coupon_code', 'Coupon Code',           'text',     1),
    ('apps_coupon', 'Applications (Coupon)', 'computed', 2),
    ('enr_coupon',  'Enrollments (Coupon)',  'computed', 3)
  ) as v(k, l, t, o)
 where not exists (select 1 from public.growth_sc_columns c where c.col_key = v.k and c.deleted_at is null);

-- ═══════════════════════════════ private helper: coupon counts ═══════════════════════════════
create or replace function public.growth__coupon_sc_counts(p_trash boolean)
returns table (id uuid, apps_coupon int, enr_coupon int)
language sql stable security definer set search_path to '' as $fn$
  with r as materialized (          -- rows in view that carry a coupon
    select a.id, lower(btrim(a.coupon_code)) cp, a.created_at
      from public.growth_sc_rows a
     where (a.deleted_at is not null) = p_trash and nullif(btrim(a.coupon_code), '') is not null
  ), own as materialized (          -- one row per coupon: the oldest
    select distinct on (r.cp) r.cp, r.id from r order by r.cp, r.created_at, r.id
  ), claimed as materialized (      -- students already counted by UTM under a live row (0211 rule + filters)
    select distinct s.user_id
      from public.growth__sc_signups(array(select distinct x.utm_key from public.growth_sc_rows x
                                            where x.deleted_at is null and x.utm_key is not null)) s
  ), cl as materialized (           -- paid VSAT-fee students by coupon, each once (their first paid order)
    select distinct on (o.lead_id) o.lead_id, lower(btrim(o.discount_coupon)) cp
      from public.vsat_payment_orders o
      join public.profiles p on p.id = o.lead_id
     where o.status = 'paid' and o.kind = 'vsat_fee'
       and lower(btrim(o.discount_coupon)) in (select own.cp from own)
       and exists (select 1 from public.vsat_payments vp where vp.lead_id = o.lead_id)
       and not public.app__is_internal_email(p.email)
       and coalesce(p.utm_campaign, '') <> 'zz_dummy_campaign'
       and lower(coalesce(p.utm_medium, '')) <> 'dummy'
       and not exists (select 1 from claimed c where c.user_id = o.lead_id)
     order by o.lead_id, o.created_at, o.cf_order_id
  )
  select own.id, count(*)::int,
         count(*) filter (where exists (select 1 from public.application_manager am
                                         where am.lead_id = cl.lead_id and am.enrollment_stage = 'approved'))::int
    from cl join own on own.cp = cl.cp
   group by own.id;
$fn$;

-- ═══════════════════════════════ changed functions ═══════════════════════════════

-- a live row as a save request (used by bulk update and CSV upsert) — 0146 + coupon_code
create or replace function public.growth__sc_obj(p_id uuid)
returns jsonb language sql stable security definer set search_path to '' as $fn$
  select jsonb_build_object('id', r.id, 'channel', r.channel, 'live_link', r.live_link, 'utm_link', r.utm_link,
           'live_date', r.live_date::text, 'notes', r.notes, 'coupon_code', r.coupon_code)
    from public.growth_sc_rows r where r.id = p_id and r.deleted_at is null;
$fn$;

-- add or edit one live row; returns its id. Every value is checked here. — 0197 + coupon_code
create or replace function public.growth__sc_save(p jsonb)
returns uuid language plpgsql security definer set search_path to '' as $fn$
declare v_id uuid := null; v_old jsonb; v_extra jsonb; v_channel text; v_link text; v_utm text; v_date date; v_dup text; v_coupon text;
begin
  if p is null or jsonb_typeof(p) <> 'object' then raise exception 'BAD_REQUEST' using errcode = '22023'; end if;
  perform public.growth__keys(p, array['id', 'channel', 'live_link', 'utm_link', 'live_date', 'notes', 'coupon_code', 'extra']);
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
  v_coupon := public.growth__txt(p, 'coupon_code', 120);
  v_extra := public.growth__sc_extra(p->'extra', v_old);

  perform pg_advisory_xact_lock(hashtextextended(coalesce(regexp_replace(public.growth__utm_key(v_utm), '^schoolconnect(/|$)', 'school connect\1'), lower(btrim(v_utm))), 0));
  v_dup := public.growth__sc_utm_owner(v_utm, v_date, v_id);
  if v_dup is not null then raise exception 'DUPLICATE_UTM' using errcode = '22023', detail = v_dup; end if;

  if v_id is null then
    insert into public.growth_sc_rows (channel, live_link, utm_link, live_date, notes, coupon_code, extra, created_by)
    values (v_channel, v_link, v_utm, v_date, public.growth__txt(p, 'notes', 500), v_coupon, v_extra, auth.uid())
    returning id into v_id;
  else
    update public.growth_sc_rows set
      channel = v_channel, live_link = v_link, utm_link = v_utm, live_date = v_date,
      notes = public.growth__txt(p, 'notes', 500), coupon_code = v_coupon, extra = v_extra, updated_at = now()
    where id = v_id;
  end if;
  return v_id;
end $fn$;

-- 0146 + coupon_code may be bulk-set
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
  if k in ('channel', 'live_link', 'live_date', 'notes', 'coupon_code') then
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

-- 0146 + coupon_code, apps_coupon, enr_coupon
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
      'campaign_id', t.campaign_id, 'campaign', t.campaign, 'notes', r.notes, 'coupon_code', r.coupon_code, 'extra', r.extra,
      'created_at', r.created_at, 'updated_at', r.updated_at, 'deleted_at', r.deleted_at, 'utm_key', t.utm_key,
      'signups', t.signups, 'leads', t.leads, 'applications', t.applications, 'payments', t.payments, 'enrollments', t.enrollments,
      'signups_all', t.signups_all, 'leads_all', t.leads_all, 'applications_all', t.applications_all,
      'payments_all', t.payments_all, 'enrollments_all', t.enrollments_all,
      'apps_coupon', coalesce(cc.apps_coupon, 0), 'enr_coupon', coalesce(cc.enr_coupon, 0))
      order by r.live_date desc, r.created_at, r.id), '[]'::jsonb)
    into v_rows
    from public.growth_sc_rows r
    join public.growth__sc_attr(v_trash) t on t.id = r.id
    left join public.growth__coupon_sc_counts(v_trash) cc on cc.id = r.id;
  return jsonb_build_object(
    'rows', v_rows,
    'counts', jsonb_build_object('active', (select count(*) from public.growth_sc_rows where deleted_at is null),
                                 'trash',  (select count(*) from public.growth_sc_rows where deleted_at is not null)),
    'columns', coalesce((select jsonb_agg(jsonb_build_object('key', c.col_key, 'label', c.label, 'type', c.col_type,
        'required', c.required, 'standard', c.is_standard, 'hidden', c.is_hidden) order by c.display_order, c.created_at)
        from public.growth_sc_columns c where c.deleted_at is null), '[]'::jsonb));
end $fn$;

-- ═══════════════════════════════ grants ═══════════════════════════════
-- create or replace keeps the existing grants; repeated so this file stands on its own
revoke all on function public.growth__coupon_sc_counts(boolean) from public, anon, authenticated;
revoke all on function public.growth__sc_obj(uuid)              from public, anon, authenticated;
revoke all on function public.growth__sc_save(jsonb)            from public, anon, authenticated;
revoke all on function public.growth_sc_bulk_update(jsonb)      from public, anon;
revoke all on function public.growth_sc_list(jsonb)             from public, anon;
grant execute on function public.growth_sc_bulk_update(jsonb)   to authenticated;
grant execute on function public.growth_sc_list(jsonb)          to authenticated;
