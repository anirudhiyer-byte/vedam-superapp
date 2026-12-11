# SaaS playbook — design & architecture rules (Vedam One)

Read for design / architecture / new-module work. Trimmed to what this repo uses:
Next.js + TypeScript + Tailwind, Supabase (Postgres, Auth, Storage, RLS), Vercel, Sentry, PostHog, Cashfree.

## Working loop (every task)
- Plan first, no code until the plan is clear; for big changes write it down and get an OK.
- Small steps, one feature per branch (`feature/…` off `staging`), one concern per commit.
- Prove it: `pnpm test`, `pnpm typecheck`, eslint on changed files — show the output.
- Before saying "done": list changed files, anything skipped/stubbed/mocked/hard-coded, assumptions to confirm.
- Record non-obvious decisions in `docs/decisions/NNNN-short-title.md` (Context, Decision, Alternatives, Consequences).

## System design (new module / feature)
- Pin down first: who uses it (public / logged-in / admin), core flows, what data, what is out of scope.
- Write the "out of scope" list, or scope keeps growing.
- Ownership model here is per user (`auth.uid()`) plus admin, not multi-org: every data rule is phrased that way.
- Rough load estimate for peak (VSAT / event days), name the first bottleneck.

## Architecture
- Stay a modular monolith: Next.js app + Supabase. No new services or infra unless measured need.
- Business logic in `src/lib/<module>/` (testable), route handlers and components stay thin.
- Data rules live in the DB: `SECURITY DEFINER` functions, RLS on — UI only hides.
- Slow work (emails, WhatsApp, third-party calls, exports) out of the request path (cron / queue table), idempotent, with retries and logged failures.
- No new dependency without asking; every dependency must have a reason. Reuse zod, sanitize-html, existing helpers.

## Database & storage
- Every change = numbered migration + rollback file (see `supabase/MIGRATIONS.md`). Never edit the DB by hand.
- Constraints (NOT NULL, UNIQUE, CHECK, FK) in the DB, not only in app code; `created_at` / `updated_at` on new tables.
- Index every FK and every column you filter/sort by; paginate list endpoints; no `select *` where few columns are needed.
- Money as integer paise, never float.
- Files private by default, paths scoped by owner, short-lived signed URLs after an auth check, type/size checked server-side.

## APIs & backend
- Validate every input with zod at the boundary; reject unknown keys.
- One error shape across endpoints; garbage JSON → clean 400, never a stack trace.
- Webhooks (Cashfree, Zoom, Wheebox): verify signature, treat webhook as source of truth (not the redirect), idempotent by event id.

## Frontend
- Every data view handles loading, empty, error (with retry) and success; works at 375px width.
- Forms: client checks mirror server rules, submit disabled while pending, inline errors.
- Accessibility basics: labels, keyboard use, visible focus, contrast.
- Only `NEXT_PUBLIC_*` values reach the browser — no keys or private URLs in client code.

## Ship, hosting, observability
- CI (`.github/workflows/ci.yml`) must be green; a failing test blocks the merge.
- Staging and production use different Supabase projects and keys; config only through env vars, nothing hard-coded.
- Errors go to Sentry with user id + request context, no emails/personal data; no empty `catch` blocks.
- No `console.log` of tokens, passwords, phone/email. Debug routes only on staging.

## Scaling & caching (only when measured)
- Measure first (load test on staging), fix the actual bottleneck, keep before/after numbers.
- Never cache authenticated / per-user responses at a shared CDN layer.

## Golden rules
- Owner decides, agent builds. Server is the source of truth. Never edit a test to make it pass.
- Fresh-eyes review (new session / reviewer subagent) for security-sensitive changes. Read the diff.
