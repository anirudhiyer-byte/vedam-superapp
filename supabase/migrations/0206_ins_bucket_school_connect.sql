-- 0206 · Insights → Source split: Elevate's School Connect students go to "School Connect", not "Other"
--
-- Why: Elevate pushes School Connect leads with utm_source "school connect" (with a space). ins__src turns that into
-- "school_connect", but ins__bucket (0143) only knew "schoolconnect" and "vsatoffline", so every Elevate student was
-- counted under "Other" in the Source split tab.
--
-- What: ins__bucket also puts "school_connect" in the School Connect bucket. That is the only change; every other line
-- is exactly the function that runs today (0143 as applied; the repo copy of 0143 has one extra comment line that the
-- live function does not have, so it is left out here and in the rollback). "schoolconnectx" or any other source is
-- not touched.
--
-- Only caller: ins_source_split (the Source split tab). ins__src, the other Insights tabs, the School Connect module,
-- Season Dashboard and the partner flow are NOT changed. No table or data change.
--
-- Security: unchanged. Same signature, SQL, immutable, not SECURITY DEFINER, search_path ''; the grants are kept by
-- create or replace and set again below exactly as 0143 does.
--
-- Rollback: supabase/rollback/0206_ins_bucket_school_connect_down.sql
-- Test:     supabase/tests/ins_bucket_school_connect.test.sql

create or replace function public.ins__bucket(p_src text, p_med text)
 returns text language sql immutable set search_path to ''
as $function$
  select case
    when p_src = 'google' then 'Google'
    when p_src = 'paid' and lower(coalesce(p_med,'')) like '%google%' then 'Google'
    when p_src = 'meta' then 'Meta'
    when p_src = 'paid' then 'Meta'
    when p_src in ('youtube','instagram') then 'Influencers'
    when p_src = 'telegram' then 'Telegram'
    when p_src in ('whatsapp','community') then 'WhatsApp'
    when p_src in ('vedam_website','organic_search','organic') then 'Website'
    when p_src = 'email' then 'Email'
    when p_src in ('schoolconnect','school_connect','vsatoffline') then 'School Connect'
    when p_src is null or p_src = '' or p_src in ('unknown','direct') then 'Direct/Unknown'
    else 'Other'
  end
$function$;
revoke all on function public.ins__bucket(text, text) from public, anon;
grant execute on function public.ins__bucket(text, text) to authenticated;
