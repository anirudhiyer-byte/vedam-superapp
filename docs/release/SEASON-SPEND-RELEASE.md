# Release runbook — Season Dashboard: Online vs Offline with spend + School Connect → Spend (0254, 0255)

**Status:** READY (on `staging`: PR #508 and #509 merged, screen-checked on staging 17 Dec 2026). Not on production yet.
**Owner sign-off is required before every step marked ⚠️.**
**Golden rule:** staging → test → production. Database first, then app code.
**No dummy data:** the migrations hold no data. 0255 creates an empty table. The DB tests in `supabase/tests/` are
staging only and are not run on production. The production smoke test only looks; it saves nothing.

## 1. What this release contains

| Part | Files |
| --- | --- |
| Database | `supabase/migrations/0254_growth_season_modes_vedantu.sql`, `supabase/migrations/0255_growth_offline_spend.sql` (rollbacks: `supabase/rollback/0254_…_down.sql`, `supabase/rollback/0255_…_down.sql`) |
| App code | `season-modes.tsx` (butterfly chart), `season-panel.tsx`, `schoolconnect/spend.tsx` (new page), `schoolconnect-panel.tsx`, `vsat-admin-panel.tsx`, `src/lib/growth/season-modes.ts`, `src/lib/growth/offline-spend.ts` |
| Tests | `supabase/tests/growth_season_modes_vedantu.test.sql`, `growth_offline_spend.test.sql` (new, staging only); `growth_season_modes.test.sql` and `season-modes.test.ts` updated to 9 buckets (owner approved); `offline-spend.test.ts` (new) |
| Checks | `scripts/release/season-spend-pre.sql`, `scripts/release/season-spend-post.sql` (read only) |

Why (Ranita Ma'am, 17 Dec 2026): the Online vs Offline chart must show spend too. Spend at Online / Offline level.
Telegram is part of Influencer; Vedantu is its own Online bucket. School Connect and Education Fair spend is filled by
hand (₹0 until filled), for any period.

- **0254:** Telegram (source or UTM of a live Telegram row) → Influencer; new Online bucket `vedantu` (source or UTM of
  a live Vedantu row). 9 buckets. Online and Offline totals and the Online / Offline funnels do not change.
- **0255:** table `growth_offline_spend` (RLS on, no policies, no browser access, audit trigger, soft delete) and
  `growth_offline_spend_list / save / delete` (admin or Growth role). `growth_season_spend` adds `manual` and `by_mode`;
  a period counts by its days inside the dashboard's window. `by_channel` is unchanged.
- **Not changed:** who is counted, the three cards' students, CPL / CPP / CPE formulas, any other table or function.

**Not in this release:** anything else on `staging` only. This branch was cut from `main` at `d4d1835c` and holds only the
two commits of #508 and #509 (cherry-picked). 0254 / 0255 need only 0105, 0130, 0225, 0226, 0230 and 0237, all on `main`.

## 2. What was checked before writing this (17 Dec 2026, staging)

- DB tests: `growth_season_modes_vedantu` 14/14, `growth_offline_spend` 61/61, `growth_season_modes` 24/24,
  `growth_season_spend` 40/40 (unchanged), `growth_season_funnel_modes` 24/24 (unchanged).
- Rollback proof: down → the 5 functions' md5 + ACL equal the snapshot, new objects gone → up. Function bodies = repo files.
- App: vitest + node:test pass, typecheck only the 13 known errors, eslint clean, Build green.
- Screen (staging site): chart rows equal the cards; buckets add up; date filter updates the chart; Spend page save /
  delete, To-before-From refused, a 16–18 Dec ₹300 entry counted ₹200 in a window ending 17 Dec; 320 / 375 / 768 / 1280px.
- `season-spend-post.sql` on staging: every row ok except "no data" (staging keeps 3 soft-deleted test rows): expected.

## 3. Steps

1. [ ] **Pull request to `main`.** Fetch `main` first; if it moved, merge `origin/main` into this branch. Build must be
       green (re-run once on the known `next/font` flake). Do not merge yet.
2. [ ] **Pre-check on production** (read only): `scripts/release/season-spend-pre.sql`. Every row `ok = true`, else stop.
       Save the `fingerprint` value.
3. [ ] ⚠️ **Apply 0254, then 0255, to production**, each file exactly as in the repo, as a supervised apply with the
       migration names `0254_growth_season_modes_vedantu` and `0255_growth_offline_spend`. Do not use `supabase db push`.
       Between step 3 and step 6 (a few minutes) the old app on production shows "Try again" on the Online vs Offline
       section (it expects 8 buckets). Total Spend and everything else keep working.
4. [ ] **Post-check on production** (read only): `scripts/release/season-spend-post.sql`. Every row `ok = true` (including
       "no data: 0 rows"); fingerprint equals step 2. Any `false` → roll back (section 5).
5. [ ] ⚠️ **Merge the pull request** (squash). Vercel deploys `main`.
6. [ ] **Smoke test as an admin on production, look only, save nothing:**
       - Growth → Season Dashboard: Online vs Offline shows Spend / Leads / Paid / Enrolled; Spend Online + Offline =
         Total Spend card; Leads / Paid / Enrolled Online + Offline = the three cards. Open each row: buckets add up.
       - School Connect and Education Fair spend show ₹0 (nothing filled yet).
       - Growth → School Connect → School Connect Spend: page opens, "No spend added yet", Total ₹0. Do not save a test entry.

## 4. Stop conditions

A pre-check or post-check row is `false`; a migration gives an error; the fingerprint changed; the Build is red after one
re-run; `main` moved and the merge is not clean; the smoke test numbers do not add up.

## 5. Rollback

- **App code:** revert the squash commit on `main` (Vercel redeploys the old app).
- **Database (in this order):** `supabase/rollback/0255_growth_offline_spend_down.sql` (drops the table: if anyone has
  filled real entries, export them first with `growth_offline_spend_list`), then `supabase/rollback/0254_…_down.sql`,
  then `delete from supabase_migrations.schema_migrations where name in ('0254_growth_season_modes_vedantu', '0255_growth_offline_spend');`
  Check: `season-spend-pre.sql` is all `ok` again with the same fingerprint.
- Roll back the database only after the app code is reverted (the new app expects 9 buckets and the new spend keys).
