-- 0222 · School Connect Listing coupon tracking — POST-check. Read only: run on PRODUCTION right after applying 0222.
-- Nothing is written; no personal data is returned (counts only).
--
-- Status: ok · ROLLBACK (run supabase/rollback/0222_growth_sc_coupon_down.sql, then tell the owner) · info.
-- Every row must be "ok" or "info". Staging passes this check (10 Dec 2026).

with
-- md5(pg_get_functiondef) on staging, 10 Dec 2026, AFTER 0222
fp(fn, want) as (values
  ('growth__coupon_sc_counts(boolean)', 'c80b307d7c5de6297284b8ae77fad3b8'),
  ('growth_sc_list(jsonb)',             '1c3ffc250dad3f0bff0479a43ded953c'),
  ('growth__sc_save(jsonb)',            'a8724be727364703f4cc74503db666c8'),
  ('growth__sc_obj(uuid)',              '036554975b69deb5ec6d7b4150eb805a'),
  ('growth_sc_bulk_update(jsonb)',      'a4c324a112304e5473a85d261c6c1f30'),
  -- not changed by 0222: must still be as before
  ('growth__sc_signups(text[])',        'bc861bc9092fd781db19482bfeb4852c'),
  ('growth__sc_attr(boolean)',          'c26cad21b72e6737bb166f0a6adeb237'),
  ('growth_sc_import(jsonb)',           '47faf07fa6c735158ee7cf526863c62e')
),
f as (
  select fp.fn, fp.want, md5(pg_get_functiondef(to_regprocedure('public.' || fp.fn))) have from fp
),
priv(fn) as (values ('growth__coupon_sc_counts(boolean)'), ('growth__sc_save(jsonb)'), ('growth__sc_obj(uuid)')),
rpc(fn) as (values ('growth_sc_list(jsonb)'), ('growth_sc_bulk_update(jsonb)')),
cc as (
  select c.col_key, c.col_type, c.label, c.is_standard, c.required, c.is_hidden,
         rank() over (order by c.display_order, c.created_at) pos
    from public.growth_sc_columns c where c.deleted_at is null
)
select 1 as n, '0222 in history' as check,
       case when exists (select 1 from supabase_migrations.schema_migrations where name = '0222_growth_sc_coupon')
            then 'ok' else 'ROLLBACK' end as status,
       'apply it with the name 0222_growth_sc_coupon' as detail
union all
select 2, 'coupon_code column (max 120) + case-insensitive index',
       case when exists (select 1 from information_schema.columns
                          where table_schema = 'public' and table_name = 'growth_sc_rows' and column_name = 'coupon_code' and data_type = 'text')
             and exists (select 1 from pg_constraint where conrelid = 'public.growth_sc_rows'::regclass and contype = 'c'
                            and pg_get_constraintdef(oid) ilike '%char_length(coupon_code) <= 120%')
             and exists (select 1 from pg_indexes where schemaname = 'public' and indexname = 'growth_sc_rows_coupon'
                            and indexdef ilike '%lower(btrim(coupon_code))%')
            then 'ok' else 'ROLLBACK' end, ''
union all
select 3, 'function fingerprints = staging after 0222',
       case when bool_and(have is not distinct from want) then 'ok' else 'ROLLBACK' end,
       coalesce(string_agg(case when have is distinct from want then fn || ' (' || coalesce(have, 'missing') || ')' end, ', '), 'all match')
  from f
union all
select 4, 'security: SECURITY DEFINER + search_path empty on all 5',
       case when count(*) = 5 then 'ok' else 'ROLLBACK' end, count(*)::text || ' of 5'
  from pg_proc p
 where p.oid in (select to_regprocedure('public.' || fn) from fp
                  where fn in ('growth__coupon_sc_counts(boolean)', 'growth_sc_list(jsonb)', 'growth__sc_save(jsonb)',
                               'growth__sc_obj(uuid)', 'growth_sc_bulk_update(jsonb)'))
   and p.prosecdef and p.proconfig = array['search_path=""']
union all
select 5, 'security: helper, save, obj not callable by public / anon / authenticated',
       case when bool_and(not has_function_privilege('anon', 'public.' || fn, 'execute')
                          and not has_function_privilege('authenticated', 'public.' || fn, 'execute')
                          and not exists (select 1 from information_schema.routine_privileges rp
                                           where rp.routine_schema = 'public' and rp.grantee = 'PUBLIC'
                                             and rp.routine_name = split_part(fn, '(', 1)))
            then 'ok' else 'ROLLBACK' end, ''
  from priv
union all
select 6, 'security: list + bulk update for signed-in users only (admin checked inside), never anon',
       case when bool_and(has_function_privilege('authenticated', 'public.' || fn, 'execute')
                          and not has_function_privilege('anon', 'public.' || fn, 'execute'))
            then 'ok' else 'ROLLBACK' end, ''
  from rpc
union all
select 7, 'Listing columns: Coupon Code, Applications (Coupon), Enrollments (Coupon) — standard, optional, shown, in order',
       case when (select string_agg(col_key || ':' || col_type || ':' || label, ',' order by pos) from cc
                   where col_key in ('coupon_code', 'apps_coupon', 'enr_coupon') and is_standard and not required and not is_hidden)
                 = 'coupon_code:text:Coupon Code,apps_coupon:computed:Applications (Coupon),enr_coupon:computed:Enrollments (Coupon)'
             and (select max(pos) - min(pos) from cc where col_key in ('coupon_code', 'apps_coupon', 'enr_coupon')) = 2
            then 'ok' else 'ROLLBACK' end,
       (select count(*)::text || ' Listing columns' from cc)
union all
select 8, 'coupon count runs (rows with a coupon right after release: expected 0)', 'info',
       (select count(*)::text from public.growth__coupon_sc_counts(false))
order by 1;
