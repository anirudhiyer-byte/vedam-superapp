# Calling CRM · TeleCMI telephony (migration 0147)

Click-to-call, call recordings and call-event ingest for the Calling CRM. **Off by
default** — nothing calls TeleCMI until the env vars are set and the flag is flipped.

## What it does

- A caller taps **Call** on a lead in the Console (`/caller`). The route
  `POST /api/calling/call` asks `calling_telecmi_prepare` (checks the caller role, that
  the lead is assigned to them, the flag, and their TeleCMI mapping), then POSTs TeleCMI
  `click2call` with the **app secret from env**. The caller's own phone (**mobile**
  follow-me) or **browser softphone** rings first, then the lead.
- When the call ends TeleCMI POSTs a CDR to `/api/telecmi/webhook/<secret>`, which the
  service role hands to `calling_telecmi_ingest`. It matches the call to a lead by phone
  (last 10 digits) and to the caller by TeleCMI agent id, and stores status / duration /
  recording on a `calling_call_events` row. Unmatched calls are still stored.
- Recordings stream through `/api/calling/recording/<file>` (auth checked; **admins only since
  0277**, see "Call Log" below), only once the recording endpoint is configured.

Per-caller **call mode** is chosen by the admin: `mobile` or `softphone`.

## Going live (staging first, then prod)

1. **TeleCMI dashboard** (doc.telecmi.com): note the **app secret** (business number →
   DEVELOPER → APP SECRET) and each caller's **user id** (e.g. `208_1111112`). Register the
   webhook: Settings → Webhooks → Add → type **call report** (CDR) only — not "call notification"
   (live events are acknowledged but not stored since 0246) — method POST, URL
   `https://<host>/api/telecmi/webhook/<TELECMI_WEBHOOK_SECRET>`.
2. **Env vars** (Vercel → the right environment; **staging values on staging first**):
   - `TELECMI_SECRET` — the TeleCMI app secret (used by click2call).
   - `TELECMI_WEBHOOK_SECRET` — a random string; must equal the `<secret>` path segment
     in the webhook URL you registered.
   - `TELECMI_CALLERID` — *(optional)* default caller-id DID shown to leads, digits only.
   - `TELECMI_RECORDING_URL` — *(optional)* recording fetch URL template containing
     `{file}` (e.g. `https://…/recording?file={file}&…secret…`). Until set, recording
     links return `NOT_CONFIGURED` — nothing else breaks.
3. **Map the callers**: Admin → Growth → Calling → **Callers** → *Telephony*. Set each
   caller's TeleCMI user id + mode (+ optional caller id), Active on.
4. **Flip the flag** (staging first; prod only with the owner's OK):
   ```sql
   update public.app_flags set value = 'on', updated_at = now(), updated_by = '<name>'
    where key = 'telecmi_enabled';
   ```

To turn it off again, set the flag back to `off` — the Call button disappears and the
routes refuse calls; existing call history stays.

## Security

- RLS on, no policies, all grants revoked on both new tables — browsers have zero table
  access; everything goes through the admin/caller-checked RPCs.
- `calling_telecmi_ingest` is revoked from **every** client role (service key only), so a
  browser can never fabricate a call record. The webhook is guarded by the secret path
  segment (constant-time compare), like `wheebox-callback`.
- The app secret and webhook secret live only in env — never in the DB, never committed.
- `/api/calling/call` checks Origin (CSRF) on cookie requests and applies a per-IP limit.

Tests: `supabase/tests/calling_telecmi.test.sql` (staging only). Rollback:
`supabase/rollback/0147_calling_telecmi_down.sql`.

## Hardening (migration 0233)

Found in the pre-go-live review, fixed before the flag is ever switched on:

- **A bad value never loses a call record.** Seconds, time and file name are read safely; a
  value that is not a plain number (or a safe file name) is treated as missing and the record
  is still stored. If the database does refuse a record, the webhook logs the error **code**
  (never the payload) and answers **500** `INGEST_FAILED` instead of a silent 200.
- **Status needs proof.** `completed` = billed seconds > 0; `missed` = a duration with nothing
  billed. An event with no seconds (ringing, started, hang-up) leaves the row as it is — a
  new row starts as `initiated`.
- **One TeleCMI user id = one caller** (unique index). Saving an id that another caller has
  answers `telecmi_user_in_use`.
- **Recording link only for a safe file name** (`A-Z a-z 0-9 . _ -`, 1–128 characters).
- **A live lead wins** over a trashed lead with the same number. A lead id that is not a
  uuid answers `lead_not_found`. `request_id` is kept to 128 characters.
- A logged attempt is adopted only while it has no TeleCMI call id, so a second call to the
  same number can never overwrite the first call's id.

Still open until a real TeleCMI payload is seen: the exact webhook field names (0246 reads the
names from TeleCMI's docs — see below), and a repeated record that carries no call id (it is
stored twice).

Tests: `supabase/tests/calling_telecmi_hardening.test.sql` (staging only) and
`src/lib/calling/telecmi-webhook.test.ts`. Rollback:
`supabase/rollback/0233_calling_telecmi_hardening_down.sql`.

Note for whoever applies 0233: paste the migration file **as it is** (comments included).
0147 was applied without the three comment lines inside `calling_telecmi_ingest`, so the
live function text is not byte-equal to the 0147 file; the 0233 rollback restores the live
text, not the file text.

## Browser phone for web call (migration 0236)

A click-to-call in `softphone` mode (TeleCMI `webrtc: true`) rings the caller's **TeleCMI
softphone first**, then dials the lead. The Caller Console is that softphone: while `/caller`
is open it signs the caller's own TeleCMI user in to TeleCMI's browser SDK
(`@telecmi/piopiyjs`, pinned), which also keeps that user online. Nothing else needs to be open.

- **Env (one per TeleCMI user):** `TELECMI_PW_<telecmi user id>` — that user's TeleCMI
  password, e.g. `TELECMI_PW_208_1111112`. Optional `TELECMI_SBC` (default
  `sbcind.telecmi.com`; only `sbc*.telecmi.com` hosts are accepted).
- **Who gets the login:** `POST /api/calling/softphone` — same-origin cookie session only,
  per-IP limit, then `calling_telecmi_softphone()` (0236) as the user: caller/admin, flag on,
  their **own active** mapping, mode `softphone`. Only then is that one user's password sent,
  `no-store`. The password is never in the DB and never logged. TeleCMI's SDK logs in over
  SIP with the password, so it does reach that caller's browser — accepted; use a TeleCMI
  user per caller and change the password if a caller leaves.
- **Console:** a bar shows *connecting / connected / not connected + Retry*. Pressing Call
  first asks for the microphone, then the ring TeleCMI sends within 60 s is answered by
  itself (Mute / Hang up shown). Any other incoming call shows Answer / Reject. One TeleCMI
  user can be signed in in one place: a second tab shows "already open in another tab".
- **Off switch:** the flag (`telecmi_enabled = off`) — the route then refuses and the bar hides.

Tests: `src/app/api/calling/softphone/route.test.ts`, `src/lib/calling/softphone-config.test.ts`,
`supabase/tests/calling_telecmi_softphone.test.sql`. Rollback:
`supabase/rollback/0236_calling_telecmi_softphone_down.sql`.

## CDR webhook field names (migration 0246)

TeleCMI's **call report webhook** (CHUB India docs, "Outgoing Answered / Missed Webhooks") does not
use the report-API names the ingest read before. Sample from the docs:

```json
{ "type": "cdr", "appid": 1111113, "to": 9100000000, "cmiuuid": "760df326-…", "status": "answered",
  "user": "103_1111113", "time": 1570184401056, "direction": "outbound", "answeredsec": 13,
  "click_to_call": "true", "record": "true", "filename": "157018440105699392452463833_1111113.mp3" }
```

`calling_telecmi_ingest` now reads:

| What | Webhook name (read first) | Old name (fallback) |
|---|---|---|
| call id | `cmiuuid` | `cmiuid` |
| caller (TeleCMI user id) | `user` | `agent` |
| talk seconds | `answeredsec` | `billedsec` |

- A CDR (`type = cdr`) with no seconds takes its outcome from `status`: `missed` → missed,
  `answered` → answered. Other records keep the 0233 rule (an outcome needs seconds).
- A `completed` call stays completed, and its talk seconds are only replaced by a positive value.
- A live event (`type = event`, the "call notification" webhook) is answered `ok` and **not stored**:
  its two legs carry different `cmiuuid`s and no seconds. Live events are a separate, later change.
- `direction` is stored as sent when it is `inbound` / `outbound` (new rows).
- Not changed: placing a call (`prepare`, `log_attempt`, softphone, the call route), tables, grants.

Before production: register the **staging** webhook, make one real test call, and compare the
stored `raw` payload with these names. Tests: `supabase/tests/calling_telecmi_cdr.test.sql`
(staging only) and `src/lib/calling/telecmi-webhook.test.ts`. Rollback:
`supabase/rollback/0246_calling_telecmi_cdr_names_down.sql` (restores the 0233 function).

## One click-to-call = two CDRs (migration 0269)

TeleCMI sends **two** call reports for one click-to-call. Both carry the same `request_id`; each has its
own `cmiuuid` (seen on staging, 22 Dec 2026):

| | leg `a` — the caller's own leg | leg `b` — the student's leg |
|---|---|---|
| `to` | a dummy number (`919999999999`) | the real number |
| `answeredsec` | the caller's time on the line | the talk seconds |
| `filename` | none | the recording |
| stored? | **no** — answered `ok`, `ignored: true` | yes — fills the logged attempt |

- Ignored only when **all** hold: `type = cdr`, `leg = a`, `direction = outbound`, and a `request_id`.
  Nothing is stored and `last_called_at` is not touched. One call = one row, in either order.
- Inbound CDRs, CDRs without a `leg`, and leg `b` work as in 0246.
- If the caller never picks up, there may be no leg `b`: the logged attempt then stays `initiated`.

Tests: `supabase/tests/calling_telecmi_two_leg.test.sql` (staging only). Rollback:
`supabase/rollback/0269_calling_telecmi_two_leg_cdr_down.sql` (restores the 0246 function).

## Call Log for admins, recordings for admins only (migration 0277)

**Admin → Growth → Calling → Call Log** lists every call (`calling_call_events`), newest first: time (IST), student,
phone, caller, status, talk time, the result + note the caller saved, and a Play button for the recording.

- **Who:** admins only. `calling_call_log(p)` checks `is_admin()` in the database and refuses unknown keys; callers,
  growth users, staff and anon are refused. The whole Calling menu is already shown to admins only (Growth members
  do not see it); anyone else who reaches the page gets "Only admins can see the call log."
- **Filters:** IST date range (`from` / `to`, both days included), `caller`, `answered` (`yes` = completed / answered,
  `no` = missed), `search` (a name; or a phone when the text is only digits, `+ ( ) -` and spaces).
- **Status names on the page:** completed / answered = "Answered", missed = "Not answered", initiated = "No report yet".
- **Result of a call** = the first `disposition` event of the same lead by the same caller, saved at or after the call
  started and before that lead's next call. None = "Not saved". Results exist only for the Next Lead flow (0243).
- **Totals** (calls, answered, not answered, talk time) cover the same filters. They come with the first page only.
- **Paging:** 50 rows (never more than 100), keyset on `(created_at, id)`. "Load more" sends the `next` cursor back.
  A new call arriving while an admin reads never repeats or hides a row.
- **Recordings:** `calling_recording_ok` (0147) now says yes only to an admin. A caller gets `{ ok: false }`, the same
  answer as for someone else's recording, so the route answers 404. The Caller Console still shows its
  "▶ recording" link (not changed here); for a caller that link now opens the 404 answer.

Load check on staging (50,000 calls, 5,000 leads, 20,000 saved results, inside a rolled-back transaction):

| Query | Without the index | With `calling_call_events_created_idx` |
|---|---|---|
| Page 1, no filter | Seq Scan of 50,015 rows + top-N sort, 20.2 ms | Index Scan, 51 rows, 2.2 ms |
| Page 500 (cursor 25,000 rows deep) | Seq Scan of 25,014 rows, 15.6 ms | Index Scan, 51 rows, 1.8 ms |
| Page 1, last 7 days | Seq Scan, 10.4 ms | Index Scan, 0.4 ms |
| Page 1, one caller | `calling_call_events_caller`, 0.5 ms | the same, 0.5 ms |
| Totals, no filter | Seq Scan, 13.4 ms | Seq Scan, 13.6 ms (reads every call in the filters once) |

The function itself: first page + totals 24 ms, a later page 5 ms; walking all 501 pages at 100 rows returned each of
the 50,015 calls exactly once. The result lookup uses `calling_call_events_lead` and `calling_lead_events_lead_idx`.
Finding a recording by file name is still a Seq Scan (8.5 ms at 50,000 calls); no index was added for it.

Tests: `supabase/tests/calling_call_log.test.sql` (staging only), `src/lib/calling/call-log.test.ts`. Rollback:
`supabase/rollback/0277_calling_call_log_down.sql` (a caller may again hear their own lead's recording; the call log
function and its index are dropped).
