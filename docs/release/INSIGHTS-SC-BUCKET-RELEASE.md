# Release runbook — Insights: School Connect students out of "Other" (0206)

**Status:** LIVE on production since 8 Dec 2026 (PR #374). Pre-check 11 / 11 ok, post-check 10 / 10 ok,
fingerprint of the other Insights functions unchanged. 553 sign-ups and 23 VSAT applications moved from "Other" to
"School Connect".
**Owner sign-off is required before every step marked ⚠️.**
**Golden rule:** staging → test → production. Database first, code second.

## 1. What this release contains

| Part | Files |
| --- | --- |
| Database | 1 migration: `supabase/migrations/0206_ins_bucket_school_connect.sql` (rollback: `supabase/rollback/0206_ins_bucket_school_connect_down.sql`) |
| Test | `supabase/tests/ins_bucket_school_connect.test.sql` (staging only) |
| Checks | `scripts/release/ins-sc-bucket-pre.sql`, `scripts/release/ins-sc-bucket-post.sql` (read only) |
| App code | none |

What 0206 does: in Insights → Source split, students whose source is Elevate's "school connect" (read as `school_connect`)
are counted under **School Connect** instead of **Other**. One line in `ins__bucket`. Nothing else changes: no table, no data,
no other function, no screen.

**Not in this release:** the VSAT migrations that are on `staging` only. This branch was cut from `main`.

## 2. What was checked before writing this (8 Dec 2026)

- Staging: the new test fails 4 checks without the fix and passes 10 / 10 with it. 26 other source / medium cases give the
  same bucket as before.
- Rollback on staging: down twice → `md5(pg_get_functiondef)` and grants equal the snapshot (`7d9a4c655a24`) → up again.
- **Full rehearsal on staging** (one rolled-back block): down → `ins-sc-bucket-pre.sql` (11 rows, all ok) → the migration
  exactly as stored → `ins-sc-bucket-post.sql` (9 rows, all ok). The fingerprint of the other Insights functions was the
  same before and after. The files used had the same md5 as the repo files.
- 0206 only uses `ins__src` and `ins_source_split` (0143 on `main`). No staging-only migration changes any `ins_` function.
- Note: the repo copy of `0143_insights_source_split.sql` has one comment line that the live function does not have.
  0206 and its rollback are built from the live text, so the rollback restores the function byte for byte. The pre-check
  stops the release if production's function is not that exact text.

## 3. Steps

1. [ ] **Pull request to `main`.** Fetch `main` first; if it moved, merge `origin/main` into this branch. Vercel preview
       must be green. Do not merge yet.
2. [ ] **Pre-check on production** (read only): run `scripts/release/ins-sc-bucket-pre.sql`. Every row `ok = true`.
       Any `false` → stop. Save the `fingerprint:` value. The `info:` rows show how many students will move.
3. [ ] ⚠️ **Apply 0206 to production.** Use the file exactly as it is in the repo, as a supervised apply with the migration
       name `0206_ins_bucket_school_connect`. Do **not** use `supabase db push`.
4. [ ] **Post-check on production** (read only): run `scripts/release/ins-sc-bucket-post.sql`. Every row `ok = true`.
       The fingerprint equals step 2. Any `false` → roll back (section 5).
5. [ ] ⚠️ **Merge the pull request** (records the files on `main`; no app change is deployed).
6. [ ] **Smoke test as an admin:** Insights → Source split, product "All": a "School Connect" row with about the number from
       the `info:` row, and "Other" smaller by the same number. The other rows are unchanged.

## 4. Stop conditions

Stop and ask the owner when: a pre-check or post-check row is `false`; the migration gives an error; the fingerprint changed;
the Vercel build is red; `main` moved and the merge is not clean.

## 5. Rollback

- **Database:** run `supabase/rollback/0206_ins_bucket_school_connect_down.sql` (safe to run twice), then
  `delete from supabase_migrations.schema_migrations where name = '0206_ins_bucket_school_connect';`
  Elevate's students go back under "Other". Nothing else changes.
- **Code:** nothing to roll back (no app code).
