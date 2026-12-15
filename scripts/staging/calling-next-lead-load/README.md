# Next Lead concurrency test (STAGING ONLY)

Proves that `calling_next_lead` (migration 0243) never gives one lead to two callers: 10 callers × 20 parallel calls (200 requests in flight) per round, 5 rounds, then a database check. Same pattern as `../peerpath-load`: it runs from a machine that can reach staging (a laptop or a GitHub Actions job); the cloud workspace used to build the feature cannot reach staging. Every script refuses to run on anything except staging `kyhakenhbgcissmaacws`. Keys come from environment variables and are never printed or committed.

| Name | Where it comes from |
|---|---|
| `STAGING_SUPABASE_URL` | `https://kyhakenhbgcissmaacws.supabase.co` |
| `ANON_KEY` | Staging publishable / anon key |
| `STAGING_JWT_SECRET` | Staging JWT secret (only to sign 30-minute tokens for the `cnl-load-*` test callers) |

Run inside calling hours (Admin → Calling → Callers → Smart queue settings), otherwise every call answers `outside_hours`.

1. **Tell the team** — while the test runs, `calling_autofill` and `calling_next_lead` are ON on staging, so every staging caller sees Next Lead.
2. Staging SQL editor: `create-test-data.sql` → 10 `cnl-load-NN@example.invalid` callers, 300 CSV leads (phones 7000013001–7000013300), both flags ON, one queue run. It refuses if a flag is already on or the test leads already exist.
3. `node run.mjs` (optional `PARALLEL=20 ROUNDS=5`). Prints p50 / p95 / max latency and `duplicate_leads`; exits 1 on any failure.
4. Staging SQL editor: `check-results.sql` → every row `ok = true`.
5. Staging SQL editor: `cleanup-test-data.sql` → both flags OFF, test leads / callers / their events removed. Run it even when step 3 fails.

What a pass means: in every round each caller's 20 parallel calls return the same single lead (one lead per caller at a time, per-caller lock + unique index), no lead is handed to two callers (`FOR UPDATE SKIP LOCKED`), and a lead saved as "connected" is not offered again in the next round (24-hour wait).

Mail / SMS: none. `.invalid` addresses never receive mail and rows are inserted directly. No phone is dialled: the script only calls `calling_next_lead` and `calling_dispose`, never `/api/calling/call`.
