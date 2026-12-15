# Calling · Smart Queue

Status: **part 1 of 3** (migrations 0241 + 0242). Staging only until the owner approves auto-fill.

Both flags are `off` by default. With both off, the Calling module works exactly as before.

| Flag (`app_flags`) | What it switches on | Part |
|---|---|---|
| `calling_autofill` | The background job: bring VSAT leads into the calling pool, keep the queue up to date | 1 |
| `calling_next_lead` | The caller console's **Next Lead** button and **My callbacks** | 2 |

```sql
-- staging first; production only with the owner's OK
update public.app_flags set value = 'on', updated_at = now(), updated_by = '<name>' where key = 'calling_autofill';
```

## What part 1 adds

**One live lead per phone.** The unique index is `calling_leads(phone10) where not is_trashed`.
- A CSV import with *dedupe off* now skips a duplicate phone. It no longer inserts a second row.
- A trashed lead does not block a new one.
- Un-trashing a lead fails if another live lead has the same phone.

**The job** is `calling__tick()`. pg_cron runs it as `calling-tick` every 2 minutes. Browsers cannot call it.

1. **Sync.** Each VSAT lead (`lead_manager`) is brought in once.
   - Skipped: `lead_source = growth_demo`, no valid 10-digit mobile, or a closed stage. Closed-stage leads are checked again on every run.
   - If the phone is already a live calling lead, the job only links the profile.
   - Otherwise it creates a new `inbound` lead with name, phone and email copied from VSAT. `utm_*` stay empty, so Elevate never receives these leads.
   - `calling_sync_seen` remembers every lead it brought in. A lead that an admin trashes is never added again.
2. **Refresh.** One pass over the whole pool works out each lead's stage, level and rank. The stage uses the same rule as the Calling Data column: the newest application.
   - Only rows that changed are written.
   - `calling_leads` itself is never updated by the refresh, so the caller console order does not move.
   - Changes are logged in `calling_lead_events`: sync_insert, sync_link, stage_change, closed, reopened.
3. **Broadcast.** A run sends at most one realtime broadcast: one if it added leads, none otherwise. It does not send one per lead.

**Levels** (in `calling_queue`, kept separate from `calling_leads`):

| Level | Who | Order |
|---|---|---|
| L1 | Hot stage, entered less than 2 h ago | newest first |
| L2 | Hot stage, older | score = weight + 1 per hour waiting |
| L3 | Fresh lead (`no_application` / `not_registered`), arrived less than 48 h ago | newest first |
| L5 | Older fresh leads, waiting stages (`exam_taken`, `interviewed`, `counselled`), anything on hold | score |
| — | Closed: `enrolled` (reason `self_converted`), `pi_not_cleared`, `vsat_not_cleared`, `offer_lapsed`, `offer_cancelled`; or trashed | not offered |

Part 2 adds L0 (callbacks) and L4 (retries).

The stored rank is `weight × 3600 − epoch(since)`. The live score uses the same "now" for every row, so this value gives the same order and never needs to be recomputed.

**Admin → Calling → Callers** adds two read-only lists and one form:
- the two flags (read-only);
- the queue settings form (`calling_settings_get` / `calling_settings_save`);
- the stage rules (`calling_stage_rules_list`, read-only).

The settings take effect from part 2.

## Tests

- `supabase/tests/calling_queue_foundation.test.sql` (0241)
- `supabase/tests/calling_tick.test.sql` (0242)
- `scripts/staging/calling-tick-load.sql`: 5,000 leads, rolled back. Measured on staging on 15 Dec:

  | Run | Time |
  |---|---|
  | First run (adds 4,855 leads) | 1.46 s |
  | No changes | 0.25 s |
  | 500 stage changes | 0.27 s |
- `src/lib/calling/queue-settings.test.ts`

## Rollback

1. `supabase/rollback/0242_calling_tick_down.sql` stops the job. Leads it already created stay in the pool.
2. Then `supabase/rollback/0241_calling_queue_foundation_down.sql`.

## Not in part 1

- Next Lead, leases, dispositions, callbacks (part 2).
- Shifts, auto-distribution, SLA, reassign, reports (part 3).
- Write-back to lead_manager, WhatsApp, the TeleCMI webhook, AI summaries.
