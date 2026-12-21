# Referral Program ("Refer a friend") — how it works and how it is protected

Status: Phases 1–6, Ma'am's decisions (0234) and the second-SIM review flag (0251) on staging only. Production: not released.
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
| Reward menu for the referrer's page (reward stage, Your rewards) | `supabase/migrations/0247_referral_reward_menu.sql`, `src/lib/referral/reward-menu.ts`, `src/components/referral/reward-stream.tsx`, `reward-list.tsx` |
| Reward photos (admin upload, shown in Your rewards) | `supabase/migrations/0248_referral_reward_photos.sql`, `src/app/api/admin/referral/reward-image/route.ts`, `src/lib/referral/reward-image.ts` |
| Campus students by verified mobile + account link | `supabase/migrations/0250_referral_campus_mobile.sql`, `src/lib/referral/admin.ts` (`parseCampusPaste`, `campusMobile`), `src/components/referral/my-referrals.tsx` (claim) |
| Review flag for a second-number self-referral | `supabase/migrations/0251_referral_review_flag.sql`, `src/lib/referral/signal.ts`, `src/lib/referral/admin.ts` (`reviewBadges`), `src/components/admin/marketing/referral/rewards.tsx` |
| One-time celebrations (invite sent, reward earned once per account) | `supabase/migrations/0253_referral_reward_seen.sql`, `src/components/referral/celebrate.tsx`, `src/app/globals.css` ("Referral page · one-time celebrations"), `src/lib/referral/reward-menu.ts` (`unseen`, `fresh`, `seenBody`) |

| Admin pages (Growth → Marketing channels → Referral Channel) | `src/components/admin/marketing/referral/`, `src/lib/referral/admin.ts`, `supabase/migrations/0240_referral_admin.sql` |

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
| Self-referral | Friend's contact is compared with the referrer's own login, profile, lead and application contacts. A second SIM passes that check; it is caught as a **review flag** in the Rewards Queue (same device / same network, 0251) — a hint for the admin, never a block. |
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

WhatsApp invite template: **`ref_15dec`** (made by the team on 15 Dec 2026, category **MARKETING**). It replaces
`vedam_referral_invite`, which is no longer used. Definition and variable order: `WA_TEMPLATE` / `waBodyvar` in
`src/lib/referral/messages.ts`.

- Header: **image**, stored with the template, so the send uses `message_type = "media"` and sends no image link.
- Body (4 variables): Hi {{1}}, you have been referred by {{2}} for the 4 year on-campus CS & AI programme at Vedam School
  of Technology. Referral Code: {{3}}. Complete your application here: {{4}}. This referral is valid for 48 hours.
  Footer: Reply STOP to pause messages.
- 1 friend's name · 2 referrer's name · 3 referral code · 4 personal link (`/r/<token>`).
- **"48 hours" is fixed text** in the template. Before changing `referral_valid_hours`, make and approve a new template.
  The ₹800 discount and the exact end time are in the e-mail only.
- Set `referral_wa_template` to `ref_15dec` (Referral Settings page, or `referral_admin_setting_set`).

## Switching it on (staging first; production only with the owner's OK)

```sql
-- 'campus' = pilot (campus students on the list only) · 'on' = campus students + applicants · 'off' = closed
select public.referral_admin_setting_set('{"key":"referral_live","value":"campus"}');   -- as an admin
```

Campus students are matched against `referral_campus_students` (import with `referral_admin_campus_import`) by their
**verified login e-mail or verified login mobile** (0250). A typed e-mail or phone never counts. See "Campus students
(migration 0250)" below.

## Tests

- Unit + route + render: `pnpm exec vitest run src/lib/referral src/app/api/referral src/components/referral`
- Database (staging): `supabase/tests/referral_phase1.test.sql`, `supabase/tests/referral_hardening.test.sql`,
  `supabase/tests/referral_decisions.test.sql`, `supabase/tests/referral_sending.test.sql`,
  `supabase/tests/referral_friend_link.test.sql`, `supabase/tests/referral_paid.test.sql`, `supabase/tests/referral_admin.test.sql`,
  `supabase/tests/referral_reward_menu.test.sql`, `supabase/tests/referral_reward_photos.test.sql`,
  `supabase/tests/referral_reward_seen.test.sql`, `supabase/tests/referral_campus_mobile.test.sql`,
  `supabase/tests/referral_review_flag.test.sql`
- Whole program (Phase 7): `supabase/tests/referral_breakit.test.sql`, `supabase/tests/referral_load.test.sql`

## The friend's link and the code at checkout (Phase 4, migration 0238)

- `one.vedam.org/r/<token>` (`src/app/r/[token]/route.ts`): checks the invite (`referral_link_open`, service role,
  30 opens per IP per 10 minutes), stores **only the token** in an httpOnly cookie `vedam_ref` (Secure, SameSite=Lax,
  ends with the invite) and sends the friend to `/apply?utm_source=referral&utm_medium=friend_invite&utm_campaign=vsat_referral`.
  A dead or unknown link goes to the same page with no cookie, so nothing is revealed. Link previews (WhatsApp,
  Telegram, crawlers) are not counted as "opened" and get no cookie.
- Checkout (`vsat-quote` and `vsat-create-order`, shared rule in `src/lib/referral/checkout.ts`): a typed code is looked
  up in the normal catalog first; an unknown code shaped `REFxxxxxxx` is tried as a referral code (30 tries per user per
  hour). With nothing typed, the link cookie is used. Best-discount-wins is unchanged; a winning referral code is saved
  as `discount_coupon = <code>`, `discount_source = referral_invite`.
- Who may use a referral code is decided in the database (`referral_coupon_for`): the invite is live and its coupon
  unused; the user is not the referrer and has not paid; and the invite is already theirs, OR their **verified** login
  phone is the invited phone, OR their verified login e-mail is the invited e-mail, OR (e-mail-only invite opened
  through its link) they are the first logged-in account. Then the invite is bound to them and becomes "signed up".
- The payment card prefills the code, says who referred them and shows "Referral offer ends in …".
- Messages from a preview deployment (staging) link to that deployment's own URL (`VERCEL_ENV` / `VERCEL_BRANCH_URL`);
  production links to `NEXT_PUBLIC_SITE_URL` (one.vedam.org). Staging links sit behind Vercel's login.

| Threat | Answer |
| --- | --- |
| Code posted on Reddit / in a group | Works only for the invited phone or e-mail (verified) — anyone else gets "sent to someone else" |
| Guessing links or codes | 128-bit tokens; per-IP limit on links, per-user limit on pasted codes; the answer reveals nothing |
| Stealing the code from the page | The browser holds only the token (httpOnly); the code is shown only to the matched friend |
| Price from the browser | Amount always worked out on the server; unknown request keys are refused by the database |

## Friend paid / enrolled, rewards and the "your friend paid" notice (Phase 5, migration 0239)

- Runs in the database, so every payment path is covered: a `vsat_payments` insert (write-once) calls
  `referral__on_paid`; `application_manager.enrollment_stage → approved` calls `referral__on_enrolled`. A failure in the
  referral step never blocks the payment or the enrolment; it is logged in `referral_invite_attempts` (`*_HOOK_ERROR`).
- Credit: the open invite bound to this friend (0238), preferring the one whose code they paid with. It counts if they
  paid with that code, or while the invite was still live. Internal friends (`app__is_internal_email`, e.g. @vedam.org)
  and blocked referrers: the invite becomes Paid but earns nothing and sends nothing. The coupon is counted once and
  switched off.
- Rewards (`referral_slabs`, active only), all **earned** (an admin approves in Phase 6): `each_paid` per paid friend,
  `paid_milestone` once when the paid count reaches it, `each_enrolled` per enrolled friend.
- Notice: one `referral_notifications` row per paid friend, sent by **`/api/cron/referral-notify`** (every 5 minutes on
  production; on staging call it by hand like `referral-send`). Same `referral_send` off | test | live and test
  recipients. E-mail kind `referral_update` (an unsubscribe is respected). WhatsApp only after
  `referral_paid_wa_template` is set to an approved template; text in `src/lib/referral/notify.ts` (`PAID_WA_TEMPLATE`).
- The VSAT fee is non-refundable (0032), so there is no refund step.

## Admin pages (Phase 6, migration 0240)

VSAT Admin → Growth → Marketing channels → **Referral Channel**. **Admins only** (owner's choice, 15 Dec 2026): the menu item
is hidden from Growth members (`ADMIN_ONLY_GROWTH` in `src/lib/growth/access.ts`) and every `referral_admin_*` function
refuses non-admins in the database (42501).

| Page | What it does | Database |
| --- | --- | --- |
| Referral Listing | One row per referrer: invites, open, signed up, paid, enrolled, expired, rewards, cost. Search / type / status filters, paging (100). "Invites" opens that referrer's invites. Block (cancels their open invites and switches off those coupons) / Unblock, with a reason | `referral_admin_referrers`, `referral_admin_invites`, `referral_admin_set_referrer` (0231 / 0232) |
| Rewards Queue | Earned → Approve → Mark sent (note, e.g. voucher id), or Cancel (reason). Sent and cancelled are final. Shows the referrer's e-mail and phone to send the reward | `referral_admin_rewards` (0240 adds contact + kind), `referral_admin_reward_set` (0231) |
| Referral Performance | Roadmap measures for a period (IST days; none = all time): invite funnel, invite-to-paid, expired unused, enrollments, referral share of all VSAT payments (and by week), reward cost per paid friend / enrollment, lead-to-paid for people who referred vs who did not, refused attempts and flagged payments by code. Staff / test accounts (`app__is_internal_email`) left out | `referral_admin_performance` (0240) |
| Referral Settings | Program switch (off / campus / on), sending (off / test / live), WhatsApp template names, test e-mail / phone. Discount, hours, caps and rules shown read-only. Reward menu (add, edit, on / off). Campus-student list (paste from a sheet / CSV, search, remove) | `referral_admin_settings` / `_setting_set`, `referral_admin_slabs` / `_slab_save`, `referral_admin_campus_list` / `_import` / `_remove` (0231–0239) |

Counting rules on Referral Performance: invites by the day they were made; payments by the day they were paid; rewards by
the day they were earned; cost = approved + sent rewards. Successful events (`OK`, `PAID`, `ENROLLED`, `ALREADY_DONE`) are
not listed as refused attempts. The Listing counts every invite as it stands (staff friends included).

## The referrer's page: reward stage (migration 0247)

Design picked by the owner on 16 Dec 2026 ("A2 · Reward stage"): a dark stage with the headline, the reward values drifting
slowly behind the invite form, then **Your rewards** (next reward with progress + every active reward), My referrals, My rewards.

- **Data is live** (owner's choice): `referral_my_reward_menu()` returns the ACTIVE rewards from Referral Settings, the
  caller's own counted paid friends and how many rewards they hold per slab. A reward an admin switches off leaves the page
  at once. Only people who may refer get a menu (program on, eligible, not blocked); everyone else gets an empty one.
  The function takes no arguments and reads by `auth.uid()` only. The ₹ value shown is `referral_slabs.reward_value`
  (owner's choice: students see it).
- **Never says an amount twice**: `rewardParts` shows the value once and takes the same amount out of the label
  ("₹500 Amazon voucher" → ₹500 · Amazon voucher).
- **"Earned" comes from the database only** (a reward row that is not cancelled), never from the friend count alone.
- **The stream is decoration**: `aria-hidden`, no pointer events, `transform`-only animation, stops for
  `prefers-reduced-motion`; one row on phones, three from 640px. The same rewards are real text in "Your rewards".
- **If the menu cannot be read** (function missing, error) the page still works: no stream, no rewards list.
- Rollback: `supabase/rollback/0247_referral_reward_menu_down.sql` (drops the one function; deploy the web app first).

## Reward photos (migration 0248)

Owner's choice (16 Dec 2026): a **product photo** (not a brand logo) per reward, shown only in the **Your rewards** list
(the flowing chips stay text), uploaded by an admin in **Referral Settings → Rewards for referrers → Edit / Add reward**.

- **Upload**: `POST /api/admin/referral/reward-image` (multipart, one field `file`). Order: CSRF (Origin or Bearer) →
  multipart + Content-Length ≤ 2 MB → per-IP limit (60/hour, trusted Vercel IP) → login → admin → exactly one file,
  1 byte–2 MB → type from the file's **first bytes** (PNG / JPEG / WebP only; SVG, HTML, GIF refused whatever the name) →
  the server makes the name `slabs/<uuid>.<ext>` and writes it with the service role (`upsert: false`). Answer: `{ ok, path }`.
- **Bucket `referral-rewards`**: public read, 2 MB, PNG / JPEG / WebP. **No write policy**, so browsers can never write;
  the route above is the only way in.
- **Save**: `referral_admin_slab_save` takes an optional `image_path`: left out → photo kept (the On/Off switch);
  `null` or `""` → removed; a path → must be the server-made shape **and** exist in the bucket, else `bad_image`.
  The column has the same CHECK. No trimming or other clean-up of the path.
- **Show**: `referral_my_reward_menu` adds `image` to a reward only when it has a photo (a reward without one keeps the
  exact 0247 keys). The page builds the public URL itself (https project URL only) and shows a 48/56 px photo with the
  state kept visible (violet ring = next, green tick = earned, lock = locked). No photo → the icon, as before.
- **Which photos**: only photos Vedam may use (its own, or from the brand's press kit within its terms); no brand logos.
  Check with whoever handles brand / legal before production.
- **Not done**: an old photo stays in the bucket when it is replaced or removed (small files; a cleanup can come later).
- Rollback: `supabase/rollback/0248_referral_reward_photos_down.sql` restores the exact 0231 / 0247 functions, drops the
  column and the bucket. It **refuses while the bucket holds photos** (empty it in the Storage dashboard first).

## Review flag: same device / same network (migration 0251)

The self-referral check compares contacts, so a second SIM passes it. This adds a hint the admin sees in the
**Rewards Queue** before approving. It never blocks an invite, a discount or a payment, and holds no reward.

- **Signals** (`referral_invite_signals`, one private row per invite): the referrer's side is noted once when the invite is
  made through `/api/referral/invite`; the friend's side when the link `/r/<token>` is opened and when the matched friend
  sees the referral price (`vsat-quote`). `vsat-create-order` is not touched.
- **What is compared**: the trusted Vercel IP ("same network") and a random device id in the httpOnly cookie `vedam_dev`
  ("same device"). The cookie is set only when someone makes an invite and is only read on the friend's side. Both values
  are stored as sha256 hashes (a hash of an IP is not strong anonymity; it only keeps the value from being read).
  After 90 days the hashes are removed by the daily cleanup; the two flags stay.
- **Flags are sticky** and are worked out when a signal is written (`referral_note_signal`, service role only).
- **Rewards Queue**: `Same device` (strong), `Same network` (weak: one home or hostel Wi-Fi is many people, so a real
  brother or room-mate also shows it), `Not checked` (the invite was not made through the app route, or is older than
  0251). Under the referrer: how many of their invites are flagged. A milestone reward has no invite, so it shows the
  referrer line only.
- **Limits**: another phone or a cleared browser gives no "same device"; mobile data gives no "same network". It raises
  the cost of a second-SIM referral and shows patterns; it does not prove anything by itself.
- **Before production**: `vedam_dev` is a new first-party cookie used only for this check — confirm with whoever handles
  privacy / legal (cookie notice), as for the reward photos.
- Tests: `supabase/tests/referral_review_flag.test.sql`, `src/lib/referral/signal.test.ts`, route tests of the invite and
  the link, `admin.test.ts` (badges).
- Rollback: `supabase/rollback/0251_referral_review_flag_down.sql` restores the exact 0240 / 0232 functions and drops the
  signal table (the flags are lost).

## Campus students (migration 0250)

- **One table**, `referral_campus_students`: e-mail (optional), mobile (optional, 10 digits, unique), name, campus, and
  `user_id` (the student's account, foreign key to `auth.users`, `ON DELETE SET NULL`, unique) + `linked_at`.
  Every row needs an e-mail or a mobile.
- **Matching** (`referral__campus_row`, one rule used by eligibility and by the sender name): a row linked to this
  account → else an unlinked row whose e-mail is the account's verified login e-mail → else an unlinked row whose
  mobile is the account's verified login mobile. Three index lookups, O(log n). A linked row matches only its own
  account, so nobody can take it over later with the same e-mail or mobile.
- **Linking**: `referral_campus_claim()` runs when the referral page opens (alongside the other reads) and pins the
  matched row to the account once. An account links to at most one row.
- **Import** (Referral Settings → Add students): columns `email, name, campus, mobile` (or a header naming them). A row is
  matched to an existing student by e-mail, else by mobile; a row whose e-mail and mobile belong to two different
  students is refused (`conflict`). Re-importing the same file changes nothing twice. The import never links accounts.
- **Remove** a student = delete the row (its link goes with it). **Deleting an account** only clears `user_id`.
- Rollback: `supabase/rollback/0250_referral_campus_mobile_down.sql` restores the exact 0231 / 0235 functions and drops
  the new columns. It **refuses while any row has no e-mail** (add e-mails or remove those rows first).

## One-time celebrations (migration 0253)

- **Look**: an original wavy-edged seal (12 waves, `src/lib/referral/seal-path.ts`) in Electric Violet `#8A18FF` with a
  Vedam Orange `#F97D03` tick. Used for the invite success message (18px; the message box is light violet `#F3ECFF`,
  text Vedam Violet `#2B135C`) and on an earned reward's photo (22px, white ring).
- **Motion** (~1.1 s, plain SVG + CSS in `globals.css` "Referral page · brand seal"; no library): the seal pops with a
  spring (`linear()` easing) and turns upright; its edge starts as a circle and the waves grow, flow and settle (SVG
  `<animate>` started with `beginElement()`); the tick draws and pops; a sheen passes over; wavy ripples (rewards: plus
  orange rhomboids and violet dots) burst and fade. The burst leaves the page after 1.6 s. The resting style is the last
  frame (checked: max pixel difference 1/255), so with "reduce motion", in a browser without `linear()`, or on any later
  visit the seal just sits there. Invite: plays every time the message appears. Reward: **once per account**, and only
  when the badge comes on screen (until then a fresh badge waits hidden, so it pops in rather than flashing first).
- **Once per account**: `referral_rewards.seen_at` (null = not shown yet). The menu sends `unseen` on a slab only when it
  is above 0 (no ids; a slab without unseen rewards keeps the 0248 keys). When an earned badge first comes on screen,
  the page calls `referral_mark_rewards_seen({ kind, threshold })` as the user: it marks only that account's own,
  non-cancelled rewards on that active slab, with the server's time. Unknown keys or odd values → `BAD_REQUEST`.
  Idempotent; a second "each paid friend" reward is new again. Each mark is written to `audit_log` by the existing trigger.
- Photo-less earned rows stay static (as before) and are not marked; their `unseen` waits until they have a photo.
- Existing rewards start unseen, so each referrer sees the animation once for what they already earned.
- Rollback: `supabase/rollback/0253_referral_reward_seen_down.sql` restores the exact 0248 menu, drops the function and
  the column (the page then shows no animation for rewards; nothing replays).

## WhatsApp icon in the "Send the invite by" toggle

- `public/brand/whatsapp/Digital_Glyph_Green_RGB_2026.svg` is Meta's **official** glyph from the WhatsApp Brand Resource
  Center logo pack (meta.com/brand/resources/whatsapp/whatsapp-brand), downloaded by the owner after accepting Meta's
  guidelines, Dec 2026. It is kept **byte-for-byte unchanged**; its SHA-256 is pinned in
  `src/components/referral/via-icons.test.ts`. Replace it only with a newer file from Meta's own pack, never an edited one.
- Meta's rules we follow (`src/components/referral/via-icons.tsx`): no change to design or colours (shown with `<img>`,
  green in both tab states); not combined with other marks; never in place of the word "WhatsApp" (the word stays next to
  it, same font); small (16px), not the most prominent thing on the page; no suggestion of partnership.
- The Email tab uses the page's own envelope icon in the brand violet.

## Break-it and load checks (Phase 7, staging; last run 21 Dec 2026, with 0251)

Two files that test the whole program at once. Both are staging-only, use fake data and roll everything back.

- **`referral_breakit.test.sql`** (14 checks). Static surface of all 45 functions and 8 tables; 80 direct table
  statements as a user and as anon; a generated matrix that reads each function's keys from its own source and sends
  each key 22 hostile values (injection text, wrong types, 100 KB text, bad ids and dates, hidden characters) as anon,
  a normal user, an admin and the server (about 4,500 calls). A call may only be refused with 42501 or return its
  normal answer; nothing may be made or changed. Hand cases: protected fields from the client, the referrer and friend
  locks behind the race guard, no token / code / full number in "my invites", a replayed "sent" report.
  A new function or key is covered without editing the file.
- **`referral_load.test.sql`** (10 checks). Builds 1,000 referrers, ~20,500 invites, 2,000 rewards, 50,000 attempt rows,
  1,000 notices and 5,000 campus students, then times each call (5 runs) against a budget, checks 11 hot lookups with
  EXPLAIN, and fires a burst of 30 invite attempts from one referrer.

Measured on staging at that volume (slowest of 5 runs):

| Call | Slowest | Budget |
| --- | --- | --- |
| Student page: status / my invites / reward menu / claim (referrer with 500 invites) | 5 / 10 / 2 / 0.4 ms | 150 ms |
| Create an invite | 21 ms | 200 ms |
| Admin: referrers page / search | 369 / 230 ms | 800 ms |
| Admin: invites of one referrer / all-invites search / rewards queue (with 0251 review) / campus search | 8 / 39 / 25 / 9 ms | 800 ms |
| Admin: Referral Performance, all time | 1,028 ms | 3,000 ms |
| Campus import of 1,000 students | 391 ms | 5,000 ms |
| Server: link open / code check / send-queue run of 50 / notice-queue run of 50 | 3 / 2 / 59 / 32 ms | 50 / 50 / 800 / 800 ms |
| Friend pays (payment + credit + reward + notice) | 16 ms | 200 ms |

All 11 hot lookups use an index. Burst of 30 attempts: 10 made (daily cap), 10 refused by the cap, 10 stopped by the
attempt limit.

Watch as the program grows (not a problem at the tested size): the referrers page works out live counts for every
referrer before paging, and Referral Performance reads all invites and leads for the period, so both grow with volume.

Not covered by these files: many users at the same moment (they run on one connection), and the Vercel routes in
front of the database on a live deployment (the route rules are unit-tested in `src/app/api/referral/invite/route.test.ts`).

## Production release (later, in one step)

Apply by name, in order: `0231_referral_core`, `0232_referral_hardening`, `0234_referral_decisions`, `0235_referral_sending`,
`0238_referral_friend_link`, `0239_referral_paid_rewards`, `0240_referral_admin`, `0247_referral_reward_menu`, `0248_referral_reward_photos`,
`0250_referral_campus_mobile`, `0251_referral_review_flag`, `0253_referral_reward_seen`.
Rollbacks, newest first: `0253_referral_reward_seen_down.sql`, `0251_referral_review_flag_down.sql`, `0250_referral_campus_mobile_down.sql`, `0248_referral_reward_photos_down.sql`, `0247_referral_reward_menu_down.sql`, `0240_referral_admin_down.sql`, `0239_referral_paid_rewards_down.sql`, `0238_referral_friend_link_down.sql`, `0235_referral_sending_down.sql`, `0234_referral_decisions_down.sql`, `0232_referral_hardening_down.sql`,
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
