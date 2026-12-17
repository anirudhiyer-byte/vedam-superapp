-- 0256 · Season Dashboard → Total Spend counts only rows dated up to today (IST)
--
-- Why (owner, 17 Dec 2026): campaign "VSAT 2" runs 3 Dec → 22 Dec. On 17 Dec its Total Spend (₹3,08,853) was bigger
--   than the 1 Nov → today range (₹2,51,169) because a ₹72,000 influencer post dated 18 Dec (Planned) was counted:
--   money not spent yet. Rule now: a row counts once its date has come (Planned or Live alike).
--
-- What: only growth_season_spend(p) changes.
--   • v_to = least(window To, today in Asia/Kolkata). Both helpers get (window From, v_to):
--       growth__season_spend (ads / influencers / vedantu by Live Date, telegram by lead / paid day, consultants as before)
--       growth__offline_spend (School Connect / Education Fair entries, split by day: an entry running past today
--       counts only its days up to today).
--   • A window that starts after today (v_to < From): every amount is 0, with the same keys as always
--     (by_channel 5, manual 2, by_mode 2). The helpers still give the keys; their amounts are not used, because
--     growth__offline_spend with To < From could return a negative share and Consultants has no date at all.
--   • The answer still echoes the window itself in 'from' / 'to' (not v_to), and locked / campaign as before.
--
-- Not changed: growth__season_spend (0225), growth__offline_spend (0255), growth__season_window (0120), every table,
--   every other function.
-- Cost: same reads as 0255 over a window that is never longer: O(rows in the window).
-- Security: unchanged. growth__admin() first (admin or Growth role), growth__keys (UNKNOWN_KEY), SECURITY DEFINER,
--   search_path ''; revoked from public / anon, granted to authenticated (same lines as 0255).
-- Rollback: supabase/rollback/0256_growth_season_spend_till_today_down.sql (the 0255 body)
-- Tests:    supabase/tests/growth_season_spend_till_today.test.sql

create or replace function public.growth_season_spend(p jsonb)
returns jsonb language plpgsql stable security definer set search_path to '' as $fn$
declare w record; v_to date; v_open boolean; v_by jsonb; v_total numeric; v_man jsonb; v_man_total numeric;
begin
  perform public.growth__admin();
  perform public.growth__keys(p, array['from', 'to', 'campaign_id']);
  select * into w from public.growth__season_window(p);
  v_to := least(w.d_to, (now() at time zone 'Asia/Kolkata')::date);   -- nothing dated after today (IST) counts
  v_open := v_to >= w.d_from;                                          -- false: the window has not started yet → all 0
  select coalesce(jsonb_object_agg(s.channel, case when v_open then s.amount else 0 end), '{}'::jsonb),
         coalesce(sum(case when v_open then s.amount else 0 end), 0)
    into v_by, v_total
    from public.growth__season_spend(w.d_from, v_to) s;
  select coalesce(jsonb_object_agg(m.channel, case when v_open then m.amount else 0 end), '{}'::jsonb),
         coalesce(sum(case when v_open then m.amount else 0 end), 0)
    into v_man, v_man_total
    from public.growth__offline_spend(w.d_from, v_to) m;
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
