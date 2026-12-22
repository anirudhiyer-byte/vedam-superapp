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

## Part 2 · Next Lead (migration 0243)

Shown to callers only while `calling_next_lead` is ON (and it needs `calling_autofill` ON too, else `queue_off`). Both OFF = the console exactly as before.

**What the caller does:** Next Lead → card (stage, why call, what to say, source, notes) → Call (existing TeleCMI route, or a `tel:` link) → **must** save what happened → Next Lead again. Callbacks they promised are in **My callbacks**. My Queue and My Stats stay.

**Order** (`calling_next_lead`): my due callbacks (L0) → L1 → L2 → L3 → L4 → L5; inside a level, my own leads before the pool. Every `fresh_quota`-th fetch looks at L4/L5 first so old leads are not starved. Outside calling hours it answers `outside_hours` + when it opens, never a lead.

**Traffic control:**
- One lead per caller at a time: a per-caller lock plus a unique index on `calling_queue.lease_owner`. Asking again returns the same lead until it is saved or the hold (`lease_min`) ends.
- No lead goes to two callers: rows are taken with `FOR UPDATE SKIP LOCKED` (callers never wait on each other). Lock order is always `calling_leads` → `calling_queue`.
- Taking a pool lead makes the caller its owner (`calling_leads.assigned_to`). A claim sends no realtime broadcast.
- The job never overwrites a change made while it was running (each update checks the row is still what it read).

**What happened** (`calling_dispose`, only on your own lead):

| Outcome | Result |
|---|---|
| Connected | same owner, offered again after 24 h |
| Not connected | +1 attempt, L4 retry after `retry_gap_min`; at `max_attempts` → L5 backlog |
| Interested | interested = yes; callback optional (→ L0), else +24 h |
| Callback | L0 at the set time, locked to this caller |
| Not interested + reason (fees, location, JEE, parents, other) | closed |
| Wrong number | closed |
| DND | closed for good (call status blocked) |

Callback time must be in the future and inside calling hours (IST). First callback + 3 reschedules; the next one is refused (`callback_limit`). Outcome, interested, remarks and follow-up time are also written to `calling_leads`.

**Callback lock:** a hold ending never moves a callback. The job (every 2 minutes) hands it back when it is more than `callback_grace_min` late, or when its owner is no longer a caller: the lead is unassigned and goes to the top of L1 ("priority"), with the note "callback promised by X at T" and an admin alert. If the promised time is still ahead, it is not offered before that time. **Admin → Calling → Callers → Alerts** lists the last 50.

A stage change clears retries, attempts and backlog. Callbacks and leads a caller closed are kept.

New audit kinds: claim, lease_expired, disposition, callback_set, reassign.

## Part 3 · Shifts, distribution, SLA, reassign (migration 0245)

Runs only when `calling_autofill` **and** `calling_next_lead` are ON, inside calling hours (IST). No new flag.

**Caller.** With `calling_next_lead` ON the console shows only **Next Lead**, **My callbacks** and a **Start / End shift** button (My Queue and My Stats are hidden). Flag OFF = the console as before.
- Start shift needs: both flags ON, not paused by an admin, inside calling hours.
- End shift: the caller keeps their leads; the lead they hold right now is released.

**The job, step e (every 2 minutes):**
1. Shifts end on their own outside calling hours, for a paused caller, or one who lost the caller role. (The lead held right then is not cut off; its lease runs out on its own.)
2. SLA: an L1 / L3 lead not called (no call and no outcome) within `sla_min` of being assigned goes to another on-shift caller under capacity, with an admin alert. Assigned overnight → the clock starts at opening. Not for a lead held right now or with a callback. One reroute per lead; no free caller → the lead stays and one alert.
3. Distribution: ready pool leads, best first (L1 → L5), at most 200 per run, to on-shift active callers under capacity — least loaded first, then the one who got a lead longest ago. Load = open leads owned (callbacks included). Capacity is never crossed. An owner keeps their leads.

One realtime broadcast per run, not per lead. The job never waits for a row a caller is using (SKIP LOCKED).

**Admin.**
- Calling → Callers → *Shifts & capacity*: pause / un-pause, end shift, capacity per caller (blank = `caller_capacity`), **Move all open leads A → B**.
- Calling Data: bulk *Assign to…* moves leads with `calling_reassign`. Leads with a promised callback ask for a confirm; the callback moves to the new caller. *Unassign* is unchanged.
- Calling Data: the Source column also shows the live source from the student's Vedam One lead (read, never copied).
- *+ Add (CSV)*: optional *Assign to*; the report shows imported / linked to Vedam One / skipped / assigned.
- Calling → Dashboard: **Live board** on top — per caller shift, load / capacity, ready, callbacks today, calls today, connected, last outcome, idle (on shift, no outcome for 15 min); totals: calls, connect rate, callbacks due today, SLA breaches, pool.
- Alerts list: also *Not called in time · moved* and *Not called in time · no free caller*.

Every reassign writes one `reassign` event per lead (who, from, to, callback moved).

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
- `supabase/tests/calling_next_lead.test.sql` (0243): 63 checks, including the smoke path lead_manager → job → Next Lead → callback → owner's L0.
- `scripts/staging/calling-next-lead-load/`: 10 callers × 20 parallel calls per round → zero duplicate leads (run from a machine that can reach staging; see its README).
- `src/lib/calling/next-lead.test.ts`
- `supabase/tests/calling_distribution.test.sql` (0245): shifts, distribution (capacity never crossed, off-shift / paused get nothing, tie-break), SLA reroute / no-target alert / once only, reassign with callbacks (confirm, lock moves, audit, one broadcast), CSV counts, live board, security.
- `src/lib/calling/distribution.test.ts`

## Rollback

0. `supabase/rollback/0245_calling_distribution_down.sql` restores the 0243 job, the 0241 import and the 0182 admin list, and drops shifts / capacity / pause / SLA markers. Leads keep the owner they have.
0. `supabase/rollback/0243_calling_next_lead_down.sql` restores the 0242 job and removes Next Lead. Holds, callbacks, attempts and alerts are lost; outcomes already written to `calling_leads` stay.
1. `supabase/rollback/0242_calling_tick_down.sql` stops the job. Leads it already created stay in the pool.
2. Then `supabase/rollback/0241_calling_queue_foundation_down.sql`.

## Not in parts 1–3

- Write-back to lead_manager, WhatsApp, the TeleCMI webhook, AI summaries.
