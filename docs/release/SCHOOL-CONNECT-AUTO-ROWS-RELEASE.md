# Release runbook — School Connect Listing rows made automatically (0205)

**Status:** LIVE on production since 8 Dec 2026 (PR #372). Pre-check and post-check all ok; 36 rows made
(= the dry run), 553 sign-ups counted; fingerprints unchanged; the first cron run at 12:00 IST succeeded and made no new row.
Still open: trash the rows of Elevate's test sessions (karan-mehta) in the Listing.
**Owner sign-off is required before every step marked ⚠️.**
**Golden rule:** staging → test → production. Database first, code second.

## 1. What this release contains

| Part | Files |
| --- | --- |
| Database | 1 migration: `supabase/migrations/0205_growth_sc_auto_rows.sql` (rollback: `supabase/rollback/0205_growth_sc_auto_rows_down.sql`) |
| Tests | `supabase/tests/growth_sc_auto_rows.test.sql` (new) and a test-only change in `supabase/tests/growth_schoolconnect.test.sql` (7 drill calls now pass the test's own channel; expected numbers unchanged) |
| Checks | `scripts/release/sc-auto-rows-pre.sql`, `scripts/release/sc-auto-rows-post.sql` (read only) |
| App code | none. No page, API route or component changes. |

What 0205 does: a background job (pg_cron, every 15 minutes) adds a Growth → School Connect Listing row for every School
Connect session that Elevate has pushed and that has no row yet. One row per session (source / medium / campaign) per VSAT
campaign. Live Date = the first push day (IST) in that VSAT. Notes = "Auto from Elevate". A hand-made row with the same UTM
in the same VSAT wins. A row the job made is made once only: if an admin trashes it, it does not come back.

**Not in this release:** the VSAT migrations that are on `staging` only (`0140` – `0195`). This branch was cut from `main`,
not from `staging`, so none of that work comes along.

## 2. What was checked before writing this (7 Dec 2026)

- Staging: new tests 28 / 28; `growth_schoolconnect.test.sql` 95 / 95; `growth_sc_source_alias.test.sql` 24 / 24;
  `pnpm typecheck` only the 13 known errors; `pnpm test` 1662 + 17 pass. The cron job has run on staging every 15 minutes
  since 7 Dec 17:00 IST, all runs succeeded. The Listing page on staging shows the auto row correctly (checked in the browser).
- Rollback on staging: down twice, then compared with the snapshot taken before 0205 (functions, ACLs, cron jobs, data): equal.
  Then up again.
- **Full rehearsal on staging** (inside one rolled-back block): down → `sc-auto-rows-pre.sql` (42 rows, all ok) → the
  migration exactly as stored → `sc-auto-rows-post.sql` (16 rows, all ok). The three fingerprints were the same before and
  after. The files used had the same md5 as the repo files.
- 0205 only uses things that are already on `main`: `utm_triple` (0009), `vsat__norm_utm` (0092), `growth__utm_key` (0105),
  `growth__vd_campaign` (0136), the School Connect module (0146, 0197), `partner_leads` (0155). None of the staging-only
  migrations changes any of these.
- **Production was not read.** The pre-check in step 4 is the first look at production. Its dry-run rows show exactly
  which rows the first run will make there.

## 3. Why database first

- No app code changes, so there is no broken moment in either order. Database first keeps the usual rule and lets the
  post-check pass before anything is merged.
- The migration runs the job once at the end, so the rows appear as soon as the migration finishes.

## 4. Steps

1. [ ] ⚠️ **Backup.** Supabase dashboard → Database → Backups: confirm a backup from today (or PITR). Note the time.
2. [ ] **Decide two things with the owner:**
       - Do **not** import the School Connect CSV. 0205 makes those rows. (If it was already imported, that is fine: those
         sessions are skipped, no duplicates.)
       - Who runs steps 4 – 6 on production.
3. [ ] **Pull request to `main`.** Fetch `main` first; if it moved, merge `origin/main` into this branch and re-run the
       checks. Vercel preview must be green. Do not merge yet.
4. [ ] **Pre-check on production** (read only): run `scripts/release/sc-auto-rows-pre.sql` in the SQL editor.
       Every row `ok = true`. Any `false` → stop. Save the three `fingerprint:` values. Read the `will make:` rows: this is
       the list of rows the first run will make (Elevate's test sessions, e.g. DPS45 / karan-mehta, will be in it).
5. [ ] ⚠️ **Apply 0205 to production.** Use the file exactly as it is in the repo, as a supervised apply with the migration
       name `0205_growth_sc_auto_rows` (the same way it was applied on staging, so it is recorded in the migration history).
       Do **not** use `supabase db push` unless you have checked that production's history already has every other file in
       `supabase/migrations/` on `main`; otherwise it would push those files too.
       If it gives an error: stop and run the rollback file (section 6). It is safe on a partly applied state.
6. [ ] **Post-check on production** (read only): run `scripts/release/sc-auto-rows-post.sql`. Every row `ok = true`.
       The three fingerprints equal step 4 (the hand-made Listing one only if no admin edited the Listing in between).
       The `made:` rows match the `will make:` rows of step 4. Any `false` → stop and roll back (section 6).
       (If the migration was pasted in the SQL editor instead of a supervised apply, only the "in the history" row is false.)
7. [ ] ⚠️ **Merge the pull request** (records the files on `main`; no app change is deployed). Fetch `main` once more first.
8. [ ] **Smoke test on production as an admin:**
       - Growth → School Connect → Listing: the new rows show channel "School Connect", notes "Auto from Elevate",
         Campaign = the VSAT of the Live Date, sign-ups not 0 for real sessions.
       - School Connect Performance opens without error and shows the students.
       - Trash (do not delete) the rows of Elevate's test sessions. They will not come back.
9. [ ] **After 15 minutes:** run `sc-auto-rows-post.sql` again. "job runs so far" shows at least 1 succeeded, 0 not.
10. [ ] Tell the team it is live. Update the status line at the top of this file.

## 5. Stop conditions

Stop and ask the owner when: a pre-check or post-check row is `false`; the migration gives an error; the number of
`made:` rows is not the number of `will make:` rows; a "must NOT change" fingerprint changed; the Vercel build is red;
`main` moved and the merge is not clean.

## 6. Rollback

- **Database:** run `supabase/rollback/0205_growth_sc_auto_rows_down.sql`. It stops the job, deletes only the Listing rows
  the job made (hand-made rows are not touched), and drops the function and the table. Safe to run twice. Tested on staging.
  Then remove the history row: `delete from supabase_migrations.schema_migrations where name = '0205_growth_sc_auto_rows';`
- **Careful:** an auto row that an admin edited after the release is still deleted by the rollback. Export the Listing
  first if admins have worked on it.
- **Code:** nothing to roll back (no app code). Revert the merge commit only to keep `main` honest.

## 7. Known and accepted (not blockers)

- Live Date is the first **push** day, not the first sign-up day. A CSV made by hand may have used the sign-up day.
- A session whose medium or campaign has `&` or `#` gets no row: it is counted as failed and logged as a warning, and the
  pre-check shows it under `will fail:`.
- If an admin trashes a hand-made row, the job makes one auto row for that session in that VSAT.
- Insights still shows Elevate students under "Other" (`ins__bucket` does not know `school_connect`). Separate fix.
