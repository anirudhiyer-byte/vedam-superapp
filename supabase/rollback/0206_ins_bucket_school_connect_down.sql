-- Rollback of 0206: ins__bucket exactly as it ran before 0206 (0143 as applied, without the repo copy's extra comment
-- line, so md5(pg_get_functiondef) is the same as before). "school_connect" goes back to "Other".
-- Grants are kept by create or replace and set again below exactly as 0143 does. Safe to run twice.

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
    when p_src in ('schoolconnect','vsatoffline') then 'School Connect'
    when p_src is null or p_src = '' or p_src in ('unknown','direct') then 'Direct/Unknown'
    else 'Other'
  end
$function$;
revoke all on function public.ins__bucket(text, text) from public, anon;
grant execute on function public.ins__bucket(text, text) to authenticated;
