# 0256 + 0257 + spend-rule frontend — production release runbook

One release for three things that only make sense together (rules: `docs/metrics/spend-rules.md`):

| Part | What | Where it was built |
|---|---|---|
| 0256 | Season Dashboard spend stops at today (IST); a window that starts after today gives 0 | PR #511 (staging) |
| 0257 | an influencer post counts in Season spend only when `live_status = 'Live'` | branch `fix/spend-rule-final` |
| frontend | `spend-rule.ts`; Performance / Vedantu Performance / Influencer Listing totals follow the same rule; Season card notes; (i) notes | PR #511 + `fix/spend-rule-final` |

**Production is not touched until the owner says go. Every ⚠️ step needs the owner's OK.** Nothing here was run on
production while it was written.

| File | Where / when | What |
|---|---|---|
| `precheck.sql` | production, before (read only) | not applied yet; the two functions are exactly the bodies 0256 / 0257 were built on; helpers match staging; info: what stops counting |
| `postcheck.sql` | production, after each migration (read only) | in history; prosrc md5 = the file; SECURITY DEFINER + empty search_path; grants |
| `smoke.sql` | production, after the deploy (read only) | the four invariants (a)–(d) below, no fixed amounts |
| `supabase/migrations/0256_growth_season_spend_till_today.sql` | ⚠️ | migration 1 |
| `supabase/migrations/0257_growth_season_spend_live_posts_only.sql` | ⚠️ | migration 2 |
| `supabase/rollback/0257_…_down.sql`, then `supabase/rollback/0256_…_down.sql` | only if needed | rollback, in that order |

Status values in the scripts: `ok` · `STOP` (do not go on) · `DECIDE` (a person compares first) · `ROLLBACK` · `info`.
The scripts return counts and amounts only, no names, emails or phones.

## Fingerprints (md5 of `pg_proc.prosrc` = md5 of the text between `$fn$ … $fn$` in the file)

| Function | Before (production should show this) | After 0256 | After 0257 |
|---|---|---|---|
| `growth_season_spend(jsonb)` | `79f330df58c1cdd8ff29d843be693b66` (0255) | `0f2f1466b3f8ac56703aacf77dc530d4` | unchanged |
| `growth__season_spend(date,date)` | `c25c0b84793c33bf99d91ac6705baa56` (0225) | unchanged | `72e5091fda2fd6ce01c29d4ca4d6ee29` |

On staging `md5(pg_get_functiondef(…))` is `ef568696981eca77e635bc542bde3612` (0256) and
`ee55e67d5b3e27999a700aca4165a24b` (0257). `pg_get_functiondef` can differ by Postgres version, so the release
checks `prosrc`; the functiondef md5 is shown as `info` only.

## Order: database first, then code

- Old code + new database works: the answer keeps the same keys; only the numbers follow the new rules.
- New code + old database is misleading: the card would say "Influencers (Live posts only)" while the database still
  counts Planned posts. So **apply 0256, then 0257, then deploy the code**, in one window.

## Steps

1. ⚠️ Owner OK. Note the production backup / PITR restore point.
2. ⚠️ Run `precheck.sql` on production (read only). Every row must be `ok` or `info`.
   - `STOP`: do not go on.
   - `DECIDE`: a helper differs from staging. Compare its text first.
3. ⚠️ Apply `supabase/migrations/0256_growth_season_spend_till_today.sql` with its exact file text, name
   `0256_growth_season_spend_till_today` (Supabase MCP `apply_migration`, or the SQL editor plus a history row).
4. Run `postcheck.sql`. Rows for 0256 must be `ok`; rows for 0257 say `info` (not applied yet).
5. ⚠️ Apply `supabase/migrations/0257_growth_season_spend_live_posts_only.sql` with its exact file text, name
   `0257_growth_season_spend_live_posts_only`.
6. Run `postcheck.sql` again. Every row must be `ok`. Any `ROLLBACK` → Rollback below.
7. ⚠️ Deploy the code: merge `staging` → `main` (PR #511 + `fix/spend-rule-final`).
8. Run `smoke.sql` as written (it picks the latest campaign; change the id at the top to check another). Every row must
   be `ok` or `info`.
9. UI check as an admin (owner's Claude chat):
   - Season Dashboard: card note "Ads + Influencers (Live posts only) + …"; with a campaign that ends after today the line
     "Spend counted till <today>"; the consultant line when consultant spend > 0.
   - Ads / Influencer Performance and Vedantu Performance: the (i) next to Total spend / Total cost.

## Smoke invariants (no fixed amounts)

For a campaign C with dates [S, E] and today T (IST):

- (a) Season influencer spend for C = the sum of `cost` of posts not in the Trash, `live_status = 'Live'`,
  `live_date` between S and least(E, T).
- (b) "No campaign" with C's dates (From S, To E) gives the same spend, by_channel, manual and by_mode as C.
- (c) A window that contains C's dates (S − 7 … E + 7) gives spend ≥ C's spend.
- (d) When every post dated in C's window is tagged C, and no Live post tagged C is dated outside the window (up to
  today), Influencer Performance for C (rows of `growth_perf`, counted by the S3 rule: Live, dated, ≤ today) = Season
  influencer spend for C. If the condition does not hold, the row says `info` with the reason, not a failure.

## Rollback (only if needed)

1. ⚠️ Revert the code first (new code + old database is the misleading combination).
2. ⚠️ Run `supabase/rollback/0257_growth_season_spend_live_posts_only_down.sql` (puts back the exact 0225 helper).
3. ⚠️ Run `supabase/rollback/0256_growth_season_spend_till_today_down.sql` (puts back the exact 0255 function).
4. Run `precheck.sql`: rows 2 and 3 must be `ok` again (the "before" fingerprints). Remove the two history rows if
   your process keeps history in step with the schema.
