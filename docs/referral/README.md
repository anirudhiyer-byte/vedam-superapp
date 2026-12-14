# Referral Program ("Refer a friend") — how it works and how it is protected

Status: Phases 1–2 and Ma'am's decisions (0234) on staging only. Production: not released.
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
| Invite API (CSRF, per-IP limit, runs as the user) | `src/app/api/referral/invite/route.ts` |
| Result codes, input rules, answer parsing (pure, unit-tested) | `src/lib/referral/` |
| Dashboard card (hidden unless the person may refer) | `src/components/referral/refer-friend-card.tsx` |
| Refer a friend + My referrals page | `src/app/apply/dashboard/referrals/page.tsx`, `src/components/referral/` |

Not built yet: sending the WhatsApp / e-mail (Phase 3), the friend's link and checkout (Phase 4),
credit on payment and rewards (Phase 5), admin pages (Phase 6). Until Phase 3, an invite stays "Sending".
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
  `supabase/tests/referral_decisions.test.sql`

## Production release (later, in one step)

Apply by name, in order: `0231_referral_core`, `0232_referral_hardening`, `0234_referral_decisions`.
Rollbacks, newest first: `0234_referral_decisions_down.sql`, `0232_referral_hardening_down.sql`, `0231_referral_core_down.sql`.
Instant stop without a deploy: set `referral_live` to `off`.

Old portal (D10), on the same day the referral is switched on in production — done by the team, outside this repo:

1. Stop new sign-ups and new coupons on referral.vedam.org (Apps Script web app: deploy a version that shows a
   "moved to Vedam One" page; remember Apps Script serves the pinned deployment, so a new deployment is needed).
2. Point referral.vedam.org to `https://one.vedam.org/apply/dashboard/referrals` (DNS / redirect).
3. Decide what happens to coupons the old portal already sent and that are still within their end date
   (honour until they end, or stop on the shutdown day), and tell those students.
