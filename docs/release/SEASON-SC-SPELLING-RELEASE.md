# Release runbook — Season Dashboard: "schoolconnect" = "school connect" (0207)

**Status:** LIVE on production since 9 Dec 2026 (PR #381). Pre-check 14/14 ok, post-check 9/9 ok, fingerprint
`5 fns · 350db1a42363` unchanged. Smoke test: the Leads donut shows one "School Connect" row (550 + 2 = 552) and its list
opens 552 rows; Leads donut 900 = Total Leads card; Paid donut 149 = Paid card.
**Owner sign-off is required before every step marked ⚠️.**
**Golden rule:** staging → test → production. Database first, code second.

## 1. What this release contains

| Part | Files |
| --- | --- |
| Database | 1 migration: `supabase/migrations/0207_growth_season_sc_spelling.sql` (rollback: `supabase/rollback/0207_growth_season_sc_spelling_down.sql`) |
| Tests | `supabase/tests/growth_season_sc_spelling.test.sql` (new) and one md5 line in `supabase/tests/growth_season_partner_paid.test.sql` (staging only) |
| Checks | `scripts/release/season-sc-spelling-pre.sql`, `scripts/release/season-sc-spelling-post.sql` (read only) |
| App code | none |

What 0207 does: the Season Dashboard reads a lead source stored as `schoolconnect` (any case or spaces, exact match) as
`school connect`, in three functions:
- `growth_season_sources` (Leads donut): School Connect becomes **one row** instead of two (production on 8 Dec: 550 + 2).
- `growth__season_rows` (`campaign_source` of the Leads, Paid and Enrolments lists): clicking School Connect opens every lead.
- `growth_season_source_paid` (Paid donut): the same rule for leads per source, paid source and lead source.

The 0201 rule (a fee paid by Elevate = School Connect) is kept. No table, no data, no other function, no screen changes.
`schoolconnectx` or any other source is not touched.

**Not in this release:** the migrations that are on `staging` only (for example 0208). This branch was cut from `main`.
0207 does not need them.

## 2. What was checked before writing this (8–9 Dec 2026)

- Production and staging had the same `md5(pg_get_functiondef)` and grants for all Season functions before 0207
  (read-only check on production, 8 Dec, with the owner's OK).
- The rollback file is built from the live text: the md5 of each function body in the rollback equals the live function
  on staging (= production) before anything was applied.
- Staging tests after 0207: `growth_season_sc_spelling` 29/29, `growth_season` 69/69, `growth_season_0109` 10/10,
  `growth_season_sources` 24/24, `growth_season_source_paid` 31/31, `growth_season_partner_paid` 22/22 (its U check now holds
  the 0207 md5 of `growth_season_sources`, approved by the owner). 0207 and 0201 tests run again after 0208 reached staging.
- Rollback on staging, done three times: up → down → `md5` and grants equal the pre-0207 snapshot → up → same md5 as before.
- **Rehearsal on staging (9 Dec):** post-check (all ok) → down → pre-check (every `needs` row ok, fingerprint
  `5 fns · 350db1a42363`) → the migration as stored → post-check (8/8 ok, same fingerprint).
  On staging the pre-check row `fresh: no migration named 0207…` is `false` only because staging's history already has 0207.
  On production it must be `true`.

## 3. Steps

1. [x] **Pull request to `main`.** Fetch `main` first; if it moved, merge `origin/main` into this branch. CI (Build) must be
       green (if Build fails with `next/font … Cannot read properties of null`, re-run it: that is the known font-download flake).
       Do not merge yet.
2. [x] **Pre-check on production** (read only): run `scripts/release/season-sc-spelling-pre.sql`. Every row `ok = true`.
       Any `false` → stop. Save the `fingerprint:` value (expected `5 fns · 350db1a42363`). The `info:` rows show how many leads
       will join School Connect (8 Dec: 2 `schoolconnect`, 550 `school connect`, 0 applications).
3. [x] ⚠️ **Apply 0207 to production.** Use the file exactly as it is in the repo, as a supervised apply with the migration
       name `0207_growth_season_sc_spelling`. Do **not** use `supabase db push`.
4. [x] **Post-check on production** (read only): run `scripts/release/season-sc-spelling-post.sql`. Every row `ok = true`.
       The fingerprint equals step 2. Any `false` → roll back (section 5).
5. [x] ⚠️ **Merge the pull request** (squash; records the files on `main`; no app change is deployed).
6. [x] **Smoke test as an admin:** Growth → Season Dashboard → Leads donut: **one** "School Connect" row (about 550 + the
       `info:` number). Click it: the Total Leads list total equals the row. Paid donut: School Connect still adds up to the
       Paid card. Other sources look the same as before.

## 4. Stop conditions

Stop and ask the owner when: a pre-check or post-check row is `false`; the migration gives an error; the fingerprint changed;
the Build is red after one re-run; `main` moved and the merge is not clean.

## 5. Rollback

- **Database:** run `supabase/rollback/0207_growth_season_sc_spelling_down.sql` (safe to run twice), then
  `delete from supabase_migrations.schema_migrations where name = '0207_growth_season_sc_spelling';`
  The two spellings show as two rows again. Nothing else changes.
- Check after rollback: the three functions have the md5 values in the pre-check (`4ce50fa6…`, `52508f10…`, `6adaea9b…`).

## 6. Known side effects (accepted)

- Leads list search: typing `schoolconnect` no longer finds those rows; type `school connect`. CSV export shows `school connect`.
- The Paid donut note ("N of M paid have a different source…") may drop by 1: a spelling difference alone is no longer
  counted as a different source.
