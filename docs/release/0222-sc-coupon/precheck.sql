-- 0222 · School Connect Listing coupon tracking — PRE-check. Read only: run on PRODUCTION right before applying 0222
-- (only with the owner's OK). Nothing is written; no personal data is returned (counts only).
--
-- Status: ok · STOP (do not apply) · DECIDE (a person looks first) · info.
-- Apply 0222 only when every row is "ok" or "info".
-- On staging (already has 0222) rows 1, 3 and 6 say "already applied" by design.

with
-- md5(pg_get_functiondef) on staging, 10 Dec 2026, BEFORE 0222 (what 0222 was built and tested on)
replaced(fn, want, after_0222) as (values
  ('growth_sc_list(jsonb)',        '338506419028e77d47ac68e72a1a96be', '1c3ffc250dad3f0bff0479a43ded953c'),
  ('growth__sc_save(jsonb)',       'daa43bcd2567321c1d420c03906c0891', 'a8724be727364703f4cc74503db666c8'),
  ('growth__sc_obj(uuid)',         '2151844d8c81b09f6a924a28c87fe3ad', '036554975b69deb5ec6d7b4150eb805a'),
  ('growth_sc_bulk_update(jsonb)', 'f918b66021e0db4ff1deb43a943c4294', 'a4c324a112304e5473a85d261c6c1f30')
),
-- functions 0222 calls but does not change (same text as on staging = same counting and checks as tested)
used(fn, want) as (values
  ('growth__sc_signups(text[])',           'bc861bc9092fd781db19482bfeb4852c'),
  ('growth__sc_attr(boolean)',             'c26cad21b72e6737bb166f0a6adeb237'),
  ('growth_sc_import(jsonb)',              '47faf07fa6c735158ee7cf526863c62e'),
  ('growth__sc_utm_owner(text,date,uuid)', '89948093cdba718977f66b3c630b981c'),
  ('growth__sc_extra(jsonb,jsonb)',        'b1a50b28543b3d4a3acc6b94d0e5361b'),
  ('app__is_internal_email(text)',         '30cf4a500bf40d2d458df21dce624bb4'),
  ('growth__keys(jsonb,text[])',           'dae552d1627085fd735c09db27bd864b'),
  ('growth__txt(jsonb,text,integer)',      '66ff0a43933a54bb20bbbc4b0f11521c'),
  ('growth__url(jsonb,text)',              'ad765e9dfea3714e0a42570bb27e8411'),
  ('growth__date(jsonb,text)',             '7df85847fa05607fb725a9a8b570335e'),
  ('growth__admin()',                      'd2f7fc525114f782157b73f3f1769afe'),
  ('growth__vd_ids(jsonb)',                '0e317893aba9d6dee48243f9df0b5230'),
  ('growth__utm_key(text)',                '1602b5010c4fba62173cc03defa4bb4b')
),
-- columns the coupon count reads
cols(tbl, col) as (values
  ('vsat_payment_orders', 'lead_id'), ('vsat_payment_orders', 'status'), ('vsat_payment_orders', 'kind'),
  ('vsat_payment_orders', 'discount_coupon'), ('vsat_payment_orders', 'created_at'), ('vsat_payment_orders', 'cf_order_id'),
  ('vsat_payments', 'lead_id'), ('application_manager', 'lead_id'), ('application_manager', 'enrollment_stage'),
  ('profiles', 'id'), ('profiles', 'email'), ('profiles', 'utm_campaign'), ('profiles', 'utm_medium')
),
fp as (
  select r.fn, r.want, r.after_0222, md5(pg_get_functiondef(to_regprocedure('public.' || r.fn))) have from replaced r
),
fu as (
  select u.fn, u.want, md5(pg_get_functiondef(to_regprocedure('public.' || u.fn))) have from used u
),
st as (
  select exists (select 1 from information_schema.columns where table_schema = 'public' and table_name = 'growth_sc_rows' and column_name = 'coupon_code') col,
         to_regprocedure('public.growth__coupon_sc_counts(boolean)') is not null helper
)
select 1 as n, '0222 not applied yet (coupon_code column + helper)' as check,
       case when not st.col and not st.helper then 'ok'
            when st.col and st.helper then 'already applied'
            else 'STOP' end as status,
       format('column %s, helper %s', st.col, st.helper) as detail
  from st
union all
select 2, 'School Connect tables exist (0146)',
       case when to_regclass('public.growth_sc_rows') is not null and to_regclass('public.growth_sc_columns') is not null
            then 'ok' else 'STOP' end,
       'STOP = School Connect is not on this database: 0146, 0197, 0205, 0211 must ship first'
union all
select 3, 'functions 0222 replaces = the version it was built on',
       case when bool_and(have = want) then 'ok'
            when bool_and(have = after_0222) then 'already applied'
            else 'STOP' end,
       coalesce(string_agg(case when have is distinct from want then fn || ' (' || coalesce(have, 'missing') || ')' end, ', '), 'all match')
  from fp
union all
select 4, 'functions 0222 uses = same as on staging',
       case when bool_and(have is not null and have = want) then 'ok'
            when bool_and(have is not null) then 'DECIDE'
            else 'STOP' end,
       coalesce(string_agg(case when have is distinct from want then fn || ' (' || coalesce(have, 'missing') || ')' end, ', '), 'all match')
  from fu
union all
select 5, 'columns the coupon count reads exist',
       case when count(*) filter (where c.column_name is null) = 0 then 'ok' else 'STOP' end,
       coalesce(string_agg(case when c.column_name is null then k.tbl || '.' || k.col end, ', '), 'all there')
  from cols k left join information_schema.columns c
    on c.table_schema = 'public' and c.table_name = k.tbl and c.column_name = k.col
union all
select 6, 'Listing keys coupon_code / apps_coupon / enr_coupon are free (or 0222 already added them)',
       case when not exists (select 1 from public.growth_sc_columns where col_key in ('coupon_code', 'apps_coupon', 'enr_coupon')) then 'ok'
            when (select count(*) from public.growth_sc_columns
                   where col_key in ('coupon_code', 'apps_coupon', 'enr_coupon') and is_standard and deleted_at is null) = 3
             and (select col from st) then 'already applied'
            else 'STOP' end,
       coalesce((select string_agg(col_key || case when is_standard then ' (standard)' else ' (custom)' end, ', ')
                   from public.growth_sc_columns where col_key in ('coupon_code', 'apps_coupon', 'enr_coupon')), 'none')
union all
select 7, 'info: live School Connect rows', 'info',
       (select count(*)::text from public.growth_sc_rows where deleted_at is null)
union all
select 8, 'info: paid VSAT-fee orders with a coupon (what coupon counts can use)', 'info',
       (select count(*)::text from public.vsat_payment_orders
         where status = 'paid' and kind = 'vsat_fee' and nullif(btrim(discount_coupon), '') is not null)
union all
select 9, 'info: 0221 (scholarship slab) in history — independent of 0222, apply in number order', 'info',
       case when exists (select 1 from supabase_migrations.schema_migrations where name = '0221_vsat_scholarship_slab_dec2026')
            then 'applied' else 'not yet' end
order by 1;
