# Referral Program ("Refer a friend") — how it works and how it is protected

Status: Phases 1–3 and Ma'am's decisions (0234) on staging only. Production: not released.
Plan: "Referral Program on Vedam One: discussion notes and roadmap" (12 Dec 2026).

## Decisions (Ma'am, 14 Dec 2026)

| # | Decision | Where it lives |
| --- | --- | --- |
| D3 | Friend gets **₹800** off the VSAT fee | `app_flags.referral_friend_discount` = 800 (0234); locked into each invite when it is made |
| D4 | **Anyone who has not yet paid for the VSAT** can be invited, existing leads included | `referral__friend_paid` (0234), checked on every invite and re-send. The older "new to Vedam only" rule is kept as `referral_new_lead_only`, now `off` |
| D10 | The old **referral.vedam.org is shut down** when this goes live | Release step below (outside this repo) |
| Rest | Our recommendations stand (who can refer: campus list + paid applicants; 48 h; rewards from the June 2026 menu; one re-send; WhatsApp with template, cap and opt-out) | 0231 settings |

## What exists

| Part | Where |
| --- | --- |
| Tables, settings, student + admin functions | `supabase/migrations/0231_referral_core.sql` |
| Attempt limits, attempt log, stricter name rule, block lock | `supabase/migrations/0232_referral_hardening.sql` |
| Ma'am's decisions: ₹800, "not yet paid" friend rule | `supabase/migrations/0234_referral_decisions.sql` |
| Sending queue (claim / done), send settings, "not sent" | `supabase/migrations/0235_referral_sending.sql` |
| The message (WhatsApp template + e-mail), sender, cron | `src/lib/referral/messages.ts`, `src/lib/referral/send.ts`, `src/app/api/cron/referral-send/route.ts` |
| Invite API (CSRF, per-IP limit, runs as the user) | `src/app/api/referral/invite/route.ts` |
| Result codes, input rules, answer parsing (pure, unit-tested) | `src/lib/referral/` |
| Dashboard card (hidden unless the person may refer) | `src/components/referral/refer-friend-card.tsx` |
| Refer a friend + My referrals page | `src/app/apply/dashboard/referrals/page.tsx`, `src/components/referral/` |

Not built yet: the friend's link `/r/<token>` and checkout (Phase 4), credit on payment and rewards (Phase 5),
admin pages (Phase 6). Until Phase 4 the link in the message opens a 404, so keep `referral_send` on `off` or `test`.
Until Phase 4, a referral code does **not** work at checkout (existing coupon code reads `coupon_type = 'vsat'` only).

## Rules that must not be broken

- **Who is referring comes only from the login** (`auth.uid()`), never from the request.
- **The database decides everything**: eligibility, limits, the "not yet paid" friend rule, the coupon, the expiry.
- **"Paid" means a `vsat_payments` row only** (never `payment_stage_*`), for the referrer and for the friend.
  The form's checks are only for a quick answer.
- **Browsers get no table access** (RLS on, no policies). Private helpers (`referral__*`) are not callable by clients.
- **The invite link token and coupon code are never returned to the referrer.** They go to the friend only.
- **Counts are worked out live**; "expired" is never stored.
- The service-role key in the route is used only for the private limiter (`pp_rate_hit`) and to log a per-IP block.

## Limits

| Limit | Value | Where |
| --- | --- | --- |
| Invites created per referrer per 24 h | `referral_daily_invite_cap` (10) | database |
| Open invites per referrer | `referral_live_invite_cap` (20) | database |
| Invite **attempts** per referrer | 20 an hour, 40 a day | database (0232) |
| Invite attempts per IP | 60 an hour | route |
| One live invite per friend (across all referrers); re-send to the same friend | `referral_resend_limit` (1) | database |

## Threats and what stops them

| Threat | Control |
| --- | --- |
| Finding out whether a number has already paid for the VSAT by trying it (`FRIEND_NOT_NEW`) | One answer code for "paid", "already invited" and (if switched on) "already a lead", so the reason is not shown. Attempt limits per user and per IP; every attempt logged in `referral_invite_attempts`. Residual: about 30 probes a day per paid / campus account. |
| An unpaid lead asking a paid friend to "refer" them just to get ₹800 off | Allowed by D4 by design. Limits: one live invite per friend, one re-send, daily and open-invite caps per referrer; rewards need admin approval (Phase 5). |
| Referrer credit for a lead that came from ads or a consultant | Allowed by D4 (existing leads can be invited). Rewards need admin approval before they are sent. |
| Using Vedam's own message to carry a link ("Claim prize at evil.com" as the friend's name) | Name rule: letters only, a dot only before a space or at the end, no hidden / direction-changing characters, 60 characters. |
| Cross-site request with the victim's cookie | Origin check on cookie requests; JSON only. |
| Sending price, status, discount, referrer id from the browser | The route forwards three fields only; the database refuses unknown keys. |
| Reading someone else's referrals | `referral_my_invites` reads `referrer_id = auth.uid()` only; contacts are masked. |
| Self-referral | Friend's contact is compared with the referrer's own login, profile, lead and application contacts. A second SIM is NOT caught here (planned: device / IP review flag, Phase 7). |
| Markup in a friend's name shown on a page | Refused on input; rendered as text only (render test). |
| Flooding with junk tokens | Per-IP limit runs before the login check; limiter failure → 503 (fail closed). |
| Blocking a referrer while they create an invite | Same advisory lock in both paths (0232). |
| A name with a link or markup inside Vedam's message | Friend's and referrer's names re-checked with the same rule when the message is built (`safeName`); a failing name becomes "there" / "Your friend"; everything HTML-escaped in the e-mail. Referrer name is also checked in the database (`referral__display_name`). |
| Messaging someone who said stop | WhatsApp STOP and e-mail unsubscribe are honoured before every send; an invite whose every contact opted out is closed. |
| The same message sent twice | Claim with skip locked; only the claim holder (same `claimed_at`) can finish it; a channel that went out is never retried. |
| Invite link or coupon code in logs | Never logged; only the friend's message carries them. |

## Sending the invite (Phase 3, migration 0235)

- The invite row is the queue. A cron (`/api/cron/referral-send`, every 5 minutes) claims up to 50 invites
  (`referral_send_claim`, skip locked), sends, and records the result (`referral_send_done`).
- **Vercel runs crons on production only.** On staging, call the route by hand with the Preview `CRON_SECRET`
  (never paste the secret into chat or a file), e.g. from the browser console on the staging site:
  `fetch('/api/cron/referral-send', { headers: { Authorization: 'Bearer ' + prompt('CRON_SECRET') } }).then(async r => console.log(r.status, await r.text()))`
- E-mail: SMTP2GO through `deliverEmail` (kind `referral_invite`: the unsubscribe link is added and an e-mail
  opt-out is respected). WhatsApp: TrustSignal, only with an approved template; a STOP reply opts the number out.
- WhatsApp goes out from the number of the template's WABA: the sender looks the template up in TrustSignal's
  template list (once per run, cached 5 minutes) and passes its WABA, so `TRUSTSIGNAL_SENDER_<wabaId>` decides
  the number (as in the admin broadcast). If the list can't be read, or the name is approved in two WABAs, the
  default `TRUSTSIGNAL_SENDER` is used. `vedam_referral_invite` lives in WABA `2005071317139500`, which sends from
  `+918796767983`: that env var must exist in the environment that sends (Preview: added 14 Dec 2026).
- A failed WhatsApp send records TrustSignal's code in the invite's `last_send_error`, e.g. `whatsapp_http_400_114`
  (114 = invalid sender: the WABA's number is missing or wrong in the env).
- Each invite gets up to 5 tries; a failed channel is retried after 5 minutes, a channel that went out is never
  sent again; a try stuck for 10 minutes is taken back.
- An invite that can reach no one (every contact opted out, or 5 failed tries) is closed as **Not sent**: its
  coupon is switched off and the friend and the referrer's limits are free again.
- Expired or cancelled invites, and invites of a blocked referrer, are never sent.
- The invite route does not send by itself (its service-role key stays limited to the limiter and the attempt log).

Settings (admin, `referral_admin_setting_set`; `none` clears a value):

| Key | Values | Default |
| --- | --- | --- |
| `referral_send` | `off` · `test` (only to the test e-mail / phone) · `live` (to the friend) | `off` |
| `referral_wa_template` | approved TrustSignal template name | none (WhatsApp skipped, e-mail still goes) |
| `referral_test_email` / `referral_test_phone` | where `test` mode sends | none |

```sql
-- as an admin, on staging: send every new invite to yourself only
select public.referral_admin_setting_set('{"key":"referral_test_email","value":"you@vedam.org"}');
select public.referral_admin_setting_set('{"key":"referral_send","value":"test"}');
```

WhatsApp template to submit (category **MARKETING**, language `en`; the text and samples are `WA_TEMPLATE` in
`src/lib/referral/messages.ts`; variables in this order):

> Hi {{1}}, {{2}} has referred you to Vedam School of Technology for its CS & AI program. You get {{3}} off the
> VSAT fee with your personal code {{4}}. Claim it here: {{5}}
>
> This offer is only for you and ends on {{6}}. Reply STOP to opt out.

1 friend's name · 2 referrer's name · 3 discount (₹800) · 4 code · 5 personal link · 6 end time (IST).
Once approved, set `referral_wa_template` to its name.

## Switching it on (staging first; production only with the owner's OK)

```sql
-- 'campus' = pilot (campus students on the list only) · 'on' = campus students + applicants · 'off' = closed
select public.referral_admin_setting_set('{"key":"referral_live","value":"campus"}');   -- as an admin
```

Campus students are matched by their **verified login e-mail** against `referral_campus_students`
(import with `referral_admin_campus_import`). A `@vedam.org` e-mail alone is not enough.

## Tests

- Unit + route + render: `pnpm exec vitest run src/lib/referral src/app/api/referral src/components/referral`
- Database (staging): `supabase/tests/referral_phase1.test.sql`, `supabase/tests/referral_hardening.test.sql`,
  `supabase/tests/referral_decisions.test.sql`, `supabase/tests/referral_sending.test.sql`

## Production release (later, in one step)

Apply by name, in order: `0231_referral_core`, `0232_referral_hardening`, `0234_referral_decisions`, `0235_referral_sending`.
Rollbacks, newest first: `0235_referral_sending_down.sql`, `0234_referral_decisions_down.sql`, `0232_referral_hardening_down.sql`,
`0231_referral_core_down.sql`. The Vercel cron `/api/cron/referral-send` ships with the code (`vercel.json`); it sends
nothing until `referral_send` is set. Before switching it on, check that **Production** has
`TRUSTSIGNAL_SENDER_2005071317139500 = +918796767983` (or the template's current WABA number).
Instant stop without a deploy: set `referral_live` to `off`.

Old portal (D10), on the same day the referral is switched on in production — done by the team, outside this repo:

1. Stop new sign-ups and new coupons on referral.vedam.org (Apps Script web app: deploy a version that shows a
   "moved to Vedam One" page; remember Apps Script serves the pinned deployment, so a new deployment is needed).
2. Point referral.vedam.org to `https://one.vedam.org/apply/dashboard/referrals` (DNS / redirect).
3. Decide what happens to coupons the old portal already sent and that are still within their end date
   (honour until they end, or stop on the shutdown day), and tell those students.
