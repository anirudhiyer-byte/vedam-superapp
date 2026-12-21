# 0002 · A read-only Vedantu dashboard for one Vedantu person

- **Status:** Built and tested on staging. Production: not applied — needs the owner's explicit OK.
- **Date:** 21 Dec 2026
- **Migration:** 0264 `growth_vedantu_viewer` · **Rollback:** `supabase/rollback/0264_growth_vedantu_viewer_down.sql` (round-trip tested on staging)
- **Tests:** `supabase/tests/growth_vedantu_viewer.test.sql` (28 checks) · `src/lib/growth/vedantu-viewer.test.ts` · `src/lib/auth/is-vedantu-viewer.test.ts`

## Context

Vedantu wants to see its own channel numbers on one.vedam.org: the Vedantu Listing and Vedantu Performance, **with the money columns** (Video Spend, CPA, Total CPA, Total Spend), **view only**, and **nothing else** of Vedam One. Ma'am gives one Vedantu person's email; only that person gets access. No student details (names, emails, phones), no download.

The admin Vedantu screens run on `growth_vd_list` / `growth_vd_perf_drill` (0136, 0137), which are guarded by `growth__admin()` (admin or Growth). Widening that guard would also open every write and the drill (people's details) to Vedantu.

## Decision

| Need | Design | Problem it solves |
|---|---|---|
| Only that one person, nothing else of Vedam One | **New role** `vedantu_viewer` in `user_roles` (RBAC, deny by default). `growth__admin()` is not changed, so the 83 other browser-callable `growth_*` functions keep answering FORBIDDEN (tested one by one). | A new role cannot leak into other screens by accident; the person is not Growth and not admin. |
| View only, no student details | **One separate read function** `growth_vd_viewer_list(p)` (read path apart from the write path; least privilege). It returns an **allow-list** of 16 row fields and the columns the admins show, minus Notes and added (x_) columns. The drill is not reachable. | Notes, added columns, audit fields, trash rows and people's details never leave the database, whatever the page does. |
| Same numbers as Vedam sees | The function uses the admin Listing's own attribution (`growth__vd_attr`); the page adds the cards up with the admin screens' own helpers (`lib/growth/vedantu*.ts`). A test compares every viewer row with the admin row, field by field. | No second formula that can drift. |
| Defence in depth | Middleware sends logged-out visitors to `/login?next=/partner/vedantu`; the page checks the role on the server (`canViewVedantu`); the database checks again. The page also drops any field or column it does not know (`parseViewerList`). | One layer failing does not expose anything. |
| Kept apart from admin | Its own route group `(partner)` with a bare layout, and its own read-only components (`components/partner/vedantu/`). They do not import the admin Listing / dialogs. | A change to the admin screens cannot add a button or a write to the partner page (bulkhead). |
| Audit and abuse | Each call is logged in `growth_vd_view_log` (who, when; 90 days, daily pg_cron cleanup) and limited to 60 calls a minute per person (`pp_rate_hit`). Unknown request keys are refused. | We can see when Vedantu looked; a script cannot hammer the database. |
| Low latency | One RPC feeds both tabs (switching tabs costs nothing); the cards are added up in the browser. Measured on staging: about 23 ms in the database per call (3 rows). | One round trip per open; no extra endpoint, no cache to go stale. |

Admins can open `/partner/vedantu` too, to see exactly what Vedantu sees.

## Giving access (production, with the owner's OK)

1. The Vedantu email is **not** a `@vedam.org` email, so `/login` will not create the account, and `/register` is the student signup (it asks WhatsApp, grad year, stream and records VSAT interest) — the Vedantu person must **not** use it. An admin creates the account in the Supabase dashboard (Authentication → Users → Add user → the email, auto-confirm). This only makes a `profiles` row (no lead, no VSAT row).
2. Give the role (by the account id, never by a typed email in an app form):
   ```sql
   insert into public.user_roles (user_id, role) values ('<auth user id>', 'vedantu_viewer');
   ```
3. Send the person the link `https://one.vedam.org/partner/vedantu`. They log in with the email code and land on the dashboard.
4. To take access away: `delete from public.user_roles where user_id = '<id>' and role = 'vedantu_viewer';` — the next page load or call is refused.

## Not done (on purpose)

- No CSV / download, no drill into people, no Notes, no added columns, no Trash view.
- No automatic redirect to the dashboard when the person logs in from the plain `/login` page: they use the link above (the link carries `next`).
- The `vedantu_viewer` enum value stays after a rollback (Postgres cannot drop an enum value); it is harmless.
