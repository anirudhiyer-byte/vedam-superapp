# Referral Program ("Refer a friend") — how it works and how it is protected

Status: Phases 1–2 on staging only. The feature is **off** (`app_flags.referral_live = 'off'`).
Plan: "Referral Program on Vedam One: discussion notes and roadmap" (12 Dec 2026).

## What exists

| Part | Where |
| --- | --- |
| Tables, settings, student + admin functions | `supabase/migrations/0231_referral_core.sql` |
| Attempt limits, attempt log, stricter name rule, block lock | `supabase/migrations/0232_referral_hardening.sql` |
| Invite API (CSRF, per-IP limit, runs as the user) | `src/app/api/referral/invite/route.ts` |
| Result codes, input rules, answer parsing (pure, unit-tested) | `src/lib/referral/` |
| Dashboard card (hidden unless the person may refer) | `src/components/referral/refer-friend-card.tsx` |
| Refer a friend + My referrals page | `src/app/apply/dashboard/referrals/page.tsx`, `src/components/referral/` |

Not built yet: sending the WhatsApp / e-mail (Phase 3), the friend's link and checkout (Phase 4),
credit on payment and rewards (Phase 5), admin pages (Phase 6). Until Phase 3, an invite stays "Sending".
Until Phase 4, a referral code does **not** work at checkout (existing coupon code reads `coupon_type = 'vsat'` only).

## Rules that must not be broken

- **Who is referring comes only from the login** (`auth.uid()`), never from the request.
- **The database decides everything**: eligibility, limits, "new friends only", the coupon, the expiry.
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
| Finding out who is already a Vedam lead by trying numbers (`FRIEND_NOT_NEW`) | Attempt limits per user and per IP; every attempt logged in `referral_invite_attempts`. Residual: about 30 probes a day per paid / campus account. |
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
- Database (staging): `supabase/tests/referral_phase1.test.sql`, `supabase/tests/referral_hardening.test.sql`

## Production release (later, in one step)

Apply by name, in order: `0231_referral_core`, `0232_referral_hardening`. Both only add objects.
Rollbacks: `supabase/rollback/0232_referral_hardening_down.sql`, then `0231_referral_core_down.sql`.
Instant stop without a deploy: set `referral_live` to `off`.
