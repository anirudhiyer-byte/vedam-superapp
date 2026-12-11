# Testing + security checklist (Vedam One)

Read for any DB / API / auth / payment work. Runs on every feature, on **staging** (`kyhakenhbgcissmaacws`) only.

## Before starting — fill in (in the plan / PR)
- Feature, who can use it (public / logged-in / admin), tables / functions / buckets / APIs touched, third parties (Cashfree, Zoom, Wheebox, WhatsApp, email).

## Phase 1 — development discipline
### Tests first
- [ ] Bug fix: write a failing test that reproduces it, then fix code, then full suite green.
- [ ] New logic: test (input → expected output) before or with the code.
### Unit (vitest, `src/lib/**`)
- [ ] Normal input.
- [ ] Edge cases: empty, null, negative, oversized, wrong type.
- [ ] Invalid input is rejected, not silently accepted.
### Integration / DB (`supabase/tests/*.test.sql` on staging)
- [ ] Full flow: login → action → DB row → response.
- [ ] Failure paths: one step fails → clean error, no half-written data.
- [ ] Migration rollback tested (down → compare snapshot → up).
### Break it yourself
- [ ] Change an id / param → another user's data must not come back.
- [ ] Remove the auth token → refused (401), not working.
- [ ] Send protected fields (status, role, price, amount, `*_verified`) from the client → ignored by the server.
- [ ] Malformed / oversized / wrong-type input → 400, no crash.
- [ ] Repeat the action rapidly → limited.
- [ ] Note every break, fix, re-test.
### Load (busy flows only: VSAT, booking, payments, event registration)
- [ ] Simulate realistic peak on staging; no errors, no silent drops; rate limits hold under load.

### Test hygiene
- [ ] Never edit or skip a test to make it pass; if a test finds a bug, stop and report.
- [ ] Mocks only for external APIs, never for our DB rules / auth checks.
- [ ] Break one line of logic on purpose → at least one test fails.

## Phase 2 — security
### Injection & input
- [ ] SQL: parameterised / supabase-js / function args only; dynamic SQL in functions uses `format()` with `%I`/`%L`.
- [ ] XSS: no raw HTML from users; `sanitize-html` where HTML is needed; security headers (`security-headers.mjs`) intact.
- [ ] CSRF: cookie-based state-changing routes check Origin.
- [ ] Uploads: type, size and content checked server-side; extension alone is not trusted.
- [ ] SSRF: server never fetches a user-given URL without an allow-list.
### Auth & access
- [ ] Ownership checked server-side on every record (`auth.uid()` or admin) — never by typed email/phone.
- [ ] RLS on for every new table; no browser policies; `SECURITY DEFINER` + `set search_path to ''` + revoke public/anon, grant authenticated.
- [ ] Rate limit per user / per IP (trusted Vercel IP) on login, OTP and expensive endpoints.
- [ ] Permissions enforced in DB / server, UI only hides. No custom password hashing (Supabase Auth).
### Config & hygiene
- [ ] Webhook signatures verified (Cashfree, Zoom, Wheebox); idempotent; replaying the same event twice duplicates nothing.
- [ ] No wildcard CORS on sensitive routes.
- [ ] No public source maps in production; Sentry gets them privately.
- [ ] Buckets / views with personal data are private — checked explicitly.
- [ ] `pnpm audit` run for new / changed dependencies.
### Secrets
- [ ] Service-role and API keys server-side only, never in `NEXT_PUBLIC_*` or the client bundle.
- [ ] No keys in code, logs or commits; staging keys only for tests; rotate if exposed.
- [ ] No default / test credentials left anywhere.

## Done means
- [ ] `pnpm test`, `pnpm typecheck` (no new errors), eslint on changed files — output shown.
- [ ] What was not verified is written as "verify nahi kiya".
