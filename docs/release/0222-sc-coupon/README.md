# 0222 — School Connect Listing: VSAT coupon tracking — production release checklist

Feature: PR #416 (staging, 10 Dec 2026). It adds Coupon Code and the "Applications (Coupon)" and "Enrollments (Coupon)"
counts to Growth → Marketing channels → School Connect → Listing. The Performance page is not changed.
**Production is not touched until the owner says go. Every ⚠️ step needs the owner's OK.**

| File | Where / when | What |
|---|---|---|
| `precheck.sql` | production, before 0222 (read only) | 1–9: 0222 not applied yet; School Connect exists; the 4 functions 0222 replaces are exactly the version it was built on; the functions it uses match staging; the order/payment columns it reads exist; the 3 Listing keys are free; info counts |
| `postcheck.sql` | production, right after 0222 (read only) | 1–8: in history; column, limit and index; function fingerprints = staging; SECURITY DEFINER + empty search_path; grants; the 3 Listing columns; the count runs |
| `supabase/migrations/0222_growth_sc_coupon.sql` | production, ⚠️ | the migration |
| `supabase/rollback/0222_growth_sc_coupon_down.sql` | production, only if needed | puts back the exact pre-0222 functions; drops the column, index, helper and the 3 columns |

Status values: `ok` · `STOP` (do not go on) · `DECIDE` (a person compares first) · `ROLLBACK` · `info`.
The scripts return counts only, no personal data.

## Before release day

- School Connect itself (0146, 0197, 0205, 0211) must already be on production. If it is not, 0222 goes in the same
  release, after them. `precheck.sql` row 2 tells you.
- 0221 (scholarship slab) is unrelated. Apply the two in number order: 0221, then 0222.

## Order: code first, then 0222 (important)

- New code with the old database works: the coupon fields come from the database, so they just don't show yet.
- The old code with 0222 breaks Add Row and Edit Row (`UNKNOWN_KEY: coupon_code`).
- So **deploy the code (with #416) first, then apply 0222** in the same window, a few minutes apart.

## Steps

1. ⚠️ Owner OK. Note the production backup / PITR restore point.
2. ⚠️ Run `precheck.sql` on production. Every row must be `ok` or `info`.
   - `STOP`: do not go on.
   - `DECIDE` (row 4): a function 0222 uses differs from staging. Compare the text first (counts could differ).
3. ⚠️ Deploy the code (staging → main, including #416). The Listing must still load; no coupon columns yet.
4. ⚠️ Apply `supabase/migrations/0222_growth_sc_coupon.sql` **with the name `0222_growth_sc_coupon`**, using the
   Supabase MCP `apply_migration` or the SQL editor plus a history row.
5. Run `postcheck.sql` on production. Every row must be `ok` or `info`. Any `ROLLBACK` → step 7.
6. Smoke test as an admin on production:
   - Listing loads and shows the 3 new columns after Notes.
   - Type a real coupon on one row: the counts show "via coupon". Add Row and Edit Row save.
   - Search by coupon works, and CSV export has the coupon columns.
   - Then clear the test coupon.
   - Do **not** run `supabase/tests/*.test.sql` on production: they are for staging and refuse to run elsewhere.
7. Rollback, only if needed: run `supabase/rollback/0222_growth_sc_coupon_down.sql`.
   - Coupons typed since the release are lost.
   - The new code keeps working on the old database.
   - After the rollback, `precheck.sql` rows 1, 3 and 6 are `ok` again.

## Tested on staging (10 Dec 2026)

- `postcheck.sql`: every row `ok`.
- `precheck.sql`: on staging as it is (0222 applied), rows 1, 3 and 6 say "already applied", as designed; every other row
  is `ok` or `info`.
- `precheck.sql` on the pre-0222 state: rows 1, 3 and 6 were checked after running the rollback inside a transaction that
  was then thrown away, and all three were `ok`. Staging was unchanged afterwards.
- The migration's own tests: `growth_sc_coupon` 29/29, the other School Connect tests pass, and the rollback test passes
  (down → md5 + ACLs match → up).
