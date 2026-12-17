-- Rollback of 0256: growth_season_spend back to its 0255 body (spend counts the whole window, dates after today too).
-- Same grants as 0255. Safe to run twice. Touches nothing else.

create or replace function public.growth_season_spend(p jsonb)
returns jsonb language plpgsql stable security definer set search_path to '' as $fn$
declare w record; v_by jsonb; v_total numeric; v_man jsonb; v_man_total numeric;
begin
  perform public.growth__admin();
  perform public.growth__keys(p, array['from', 'to', 'campaign_id']);
  select * into w from public.growth__season_window(p);
  select coalesce(jsonb_object_agg(s.channel, s.amount), '{}'::jsonb), coalesce(sum(s.amount), 0)
    into v_by, v_total
    from public.growth__season_spend(w.d_from, w.d_to) s;
  select coalesce(jsonb_object_agg(m.channel, m.amount), '{}'::jsonb), coalesce(sum(m.amount), 0)
    into v_man, v_man_total
    from public.growth__offline_spend(w.d_from, w.d_to) m;
  return jsonb_build_object(
    'spend', v_total + v_man_total,
    'by_channel', v_by,
    'manual', v_man,
    'by_mode', jsonb_build_object(
      'online',  coalesce((v_by->>'ads')::numeric, 0) + coalesce((v_by->>'influencers')::numeric, 0)
               + coalesce((v_by->>'telegram')::numeric, 0) + coalesce((v_by->>'vedantu')::numeric, 0),
      'offline', coalesce((v_by->>'consultants')::numeric, 0) + v_man_total),
    'from', w.d_from, 'to', w.d_to, 'locked', w.locked, 'campaign', w.camp_name);
end $fn$;

revoke all on function public.growth_season_spend(jsonb) from public, anon;
grant execute on function public.growth_season_spend(jsonb) to authenticated;
