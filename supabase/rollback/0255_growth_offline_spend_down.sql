-- Rollback of 0255: growth_season_spend back to 0225 (no manual / by_mode), the three Offline spend RPCs and the
-- private helper dropped, then the table dropped. WARNING: dropping the table deletes every School Connect /
-- Education Fair spend entry. Export them first (growth_offline_spend_list) if they are needed. Safe to run twice.

create or replace function public.growth_season_spend(p jsonb)
returns jsonb language plpgsql stable security definer set search_path to '' as $fn$
declare w record; v_by jsonb; v_total numeric;
begin
  perform public.growth__admin();
  perform public.growth__keys(p, array['from', 'to', 'campaign_id']);
  select * into w from public.growth__season_window(p);
  select coalesce(jsonb_object_agg(s.channel, s.amount), '{}'::jsonb), coalesce(sum(s.amount), 0)
    into v_by, v_total
    from public.growth__season_spend(w.d_from, w.d_to) s;
  return jsonb_build_object('spend', v_total, 'by_channel', v_by,
                            'from', w.d_from, 'to', w.d_to, 'locked', w.locked, 'campaign', w.camp_name);
end $fn$;

revoke all on function public.growth_season_spend(jsonb) from public, anon;
grant execute on function public.growth_season_spend(jsonb) to authenticated;

drop function if exists public.growth_offline_spend_delete(jsonb);
drop function if exists public.growth_offline_spend_save(jsonb);
drop function if exists public.growth_offline_spend_list(jsonb);
drop function if exists public.growth__offline_spend(date, date);
drop table if exists public.growth_offline_spend;
