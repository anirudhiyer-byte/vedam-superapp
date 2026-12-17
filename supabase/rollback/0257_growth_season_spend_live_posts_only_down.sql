-- Rollback of 0257: growth__season_spend back to its 0225 body (Planned influencer posts count again).
-- Same grants as 0225. Safe to run twice. Touches nothing else. Run it BEFORE rolling back 0256.

create or replace function public.growth__season_spend(p_from date, p_to date)
returns table (channel text, amount numeric)
language sql stable security definer set search_path to '' as $fn$
  select 'ads'::text, coalesce(sum(a.spend), 0)::numeric
    from public.growth_ad_rows a
   where a.deleted_at is null and a.live_date between p_from and p_to
  union all
  select 'influencers', coalesce(sum(a.cost), 0)
    from public.growth_infl_posts a
   where a.deleted_at is null and a.live_date between p_from and p_to
  union all
  select 'vedantu', coalesce(sum(a.video_spend + a.cpa * t.payments_all), 0)
    from public.growth_vd_rows a
    join public.growth__vd_attr(false) t on t.id = a.id
   where a.deleted_at is null and a.live_date between p_from and p_to
  union all
  select 'telegram', coalesce(sum(r.cpl * m.leads + r.cpa * m.payments), 0)
    from public.growth_tg_rows r
    join (select x.row_id,
                 count(*) filter (where x.created_d between p_from and p_to) leads,
                 count(*) filter (where x.paid_d between p_from and p_to) payments
            from public.growth__tgperf_people(null, null) x
           group by x.row_id) m on m.row_id = r.id
   where r.deleted_at is null
  union all
  select 'consultants', coalesce(sum(a.enrollment_spend + a.slab_spend), 0)
    from public.growth_cons_rows a
   where a.deleted_at is null;
$fn$;
revoke all on function public.growth__season_spend(date, date) from public, anon, authenticated;
