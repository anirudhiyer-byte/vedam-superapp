-- Rollback of 0224 · back to 0223: growth_sc_list as in 0222, the auto helper gone, growth_sc_bdm_coupons back.
-- Run on staging first. Data is not touched (0224 changed functions only).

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

drop function if exists public.growth__coupon_sc_auto(boolean);

-- the BDM Coupons page function, as in 0223
create or replace function public.growth_sc_bdm_coupons(p jsonb)
returns jsonb language plpgsql stable security definer set search_path to '' as $fn$
declare v_bdms jsonb; v_students jsonb;
begin
  perform public.growth__admin();
  perform public.growth__keys(p, array[]::text[]);

  with cp as materialized (          -- the BDM coupons
    select c.id, c.code, lower(btrim(c.code)) k, c.amount, c.discount_type, c.active, c.used_count, c.created_at,
           coalesce(nullif(btrim(regexp_replace(c.note, '^\s*offline\s*connect\s*[-–—:|]*\s*', '', 'i')), ''), '(No name)') bdm
      from public.vsat_coupons c
     where c.coupon_type = 'vsat' and c.code is not null and btrim(c.code) <> ''
       and c.note ~* '^\s*offline\s*connect'
  ), b as materialized (             -- one key per BDM name; the name as written on the oldest code
    select cp.*, lower(regexp_replace(cp.bdm, '\s+', ' ', 'g')) bkey,
           first_value(cp.bdm) over (partition by lower(regexp_replace(cp.bdm, '\s+', ' ', 'g')) order by cp.created_at, cp.code) bname
      from cp
  ), st as materialized (            -- paid students, each once (first paid order with a BDM coupon)
    select distinct on (o.lead_id) o.lead_id, lower(btrim(o.discount_coupon)) k, o.created_at, o.amount
      from public.vsat_payment_orders o
      join public.profiles pr on pr.id = o.lead_id
     where o.status = 'paid' and o.kind = 'vsat_fee'
       and lower(btrim(o.discount_coupon)) in (select b.k from b)
       and exists (select 1 from public.vsat_payments vp where vp.lead_id = o.lead_id)
       and not public.app__is_internal_email(pr.email)
       and coalesce(pr.utm_campaign, '') <> 'zz_dummy_campaign'
       and lower(coalesce(pr.utm_medium, '')) <> 'dummy'
     order by o.lead_id, o.created_at, o.cf_order_id
  ), s as materialized (             -- + their BDM and enrolment
    select st.*, b.bkey, b.bname, b.code,
           exists (select 1 from public.application_manager am
                    where am.lead_id = st.lead_id and am.enrollment_stage = 'approved') enrolled
      from st join b on b.k = st.k
  ), per_code as (
    select b.bkey, b.bname, b.code, b.amount, b.discount_type, b.active, b.used_count, b.created_at,
           (select count(*) from s where s.k = b.k)::int paid,
           (select count(*) from s where s.k = b.k and s.enrolled)::int enrolled
      from b
  ), per_bdm as (
    select pc.bkey, min(pc.bname) bname, sum(pc.paid)::int paid, sum(pc.enrolled)::int enrolled,
           jsonb_agg(jsonb_build_object('code', pc.code, 'amount', pc.amount, 'discount_type', pc.discount_type,
                                        'active', pc.active, 'used_count', pc.used_count,
                                        'paid', pc.paid, 'enrolled', pc.enrolled)
                     order by pc.amount, pc.code) codes
      from per_code pc group by pc.bkey
  )
  select coalesce(jsonb_agg(jsonb_build_object('key', x.bkey, 'bdm', x.bname, 'paid', x.paid, 'enrolled', x.enrolled,
                                               'codes', x.codes)
                            order by x.paid desc, lower(x.bname), x.bkey), '[]'::jsonb),
         coalesce((select jsonb_agg(jsonb_build_object(
                     'bdm_key', s.bkey, 'bdm', s.bname, 'coupon', s.code,
                     'user_id', pr.public_id, 'full_name', pr.full_name, 'email', pr.email, 'phone', pr.phone,
                     'paid_on', (s.created_at at time zone 'Asia/Kolkata')::date, 'amount', s.amount,
                     'application_no', am.application_no, 'enrollment_stage', am.enrollment_stage, 'enrolled', s.enrolled)
                     order by s.created_at desc, s.lead_id)
                     from s
                     join public.profiles pr on pr.id = s.lead_id
                     left join lateral (select a.application_no, a.enrollment_stage from public.application_manager a
                                         where a.lead_id = s.lead_id
                                         order by a.last_updated_date desc nulls last, a.created_at desc limit 1) am on true),
                  '[]'::jsonb)
    into v_bdms, v_students
    from per_bdm x;

  return jsonb_build_object('bdms', v_bdms, 'students', v_students);
end $fn$;

revoke all on function public.growth_sc_bdm_coupons(jsonb) from public, anon;
grant execute on function public.growth_sc_bdm_coupons(jsonb) to authenticated;

revoke all on function public.growth_sc_list(jsonb)             from public, anon;
grant execute on function public.growth_sc_list(jsonb)          to authenticated;
