/**
 * POST /api/partner/repush-catchup — admin only.
 *
 * One-time catch-up for migration 0280: Elevate re-sent corrected leads before a re-push could update
 * anything, so their corrections sit in partner_leads but not on the lead. This goes through the newest
 * re-push of each external_id and applies it with the same code a live re-push uses
 * (lib/partner/repush.ts → partner_apply_update). Safe to run again: a push is processed once.
 *
 * Body (all optional):
 *   dry_run     default TRUE — only reports what would change. Send false to write.
 *   limit       1..100 (default 50) leads per call; call again until `remaining` is 0.
 *   offset      dry run only: skip this many (a dry run never shortens the list).
 *   retry_held  true = instead of new ones, retry leads whose login change is still open
 *               (failed, or the new mobile / e-mail was held by another account at the time).
 *
 * The answer has counts, external_ids and field NAMES only — never a name, phone or e-mail.
 */
import { NextResponse } from "next/server";
import { createClient as createTokenClient } from "@supabase/supabase-js";
import { createClient as createCookieClient } from "@/lib/supabase/server";
import { adminDb } from "@/lib/peerpath/meet-sync";
import { bearerToken, sameOrigin, readJsonObject } from "@/lib/peerpath/book-request";
import { isAdminUser } from "@/lib/auth/is-admin";
import { applyPartnerUpdate, type RepushOutcome } from "@/lib/partner/repush";

export const runtime = "nodejs";
export const dynamic = "force-dynamic";
export const maxDuration = 60;
export const preferredRegion = "bom1";

const json = (body: unknown, status = 200) => NextResponse.json(body, { status });
const MAX = 100;

export async function POST(req: Request) {
  const token = bearerToken(req);
  if (!token && !sameOrigin(req)) return json({ ok: false, code: "FORBIDDEN" }, 403);
  const raw = (await readJsonObject(req)) ?? {};

  // ── admin only ─────────────────────────────────────────────────────────────
  const sb = token
    ? createTokenClient(process.env.NEXT_PUBLIC_SUPABASE_URL!, process.env.NEXT_PUBLIC_SUPABASE_ANON_KEY!, {
        auth: { persistSession: false, autoRefreshToken: false },
        global: { headers: { Authorization: `Bearer ${token}` } },
      })
    : await createCookieClient();
  const { data: authData } = token ? await sb.auth.getUser(token) : await sb.auth.getUser();
  if (!authData?.user) return json({ ok: false, code: "NOT_LOGGED_IN" }, 401);
  if (!(await isAdminUser(sb))) return json({ ok: false, code: "FORBIDDEN" }, 403);

  // dry run unless the caller says false in so many words
  const dryRun = raw.dry_run !== false;
  const retryHeld = raw.retry_held === true;
  const num = (v: unknown, def: number) => (typeof v === "number" && Number.isInteger(v) ? v : def);
  const limit = Math.min(Math.max(num(raw.limit, 50), 1), MAX);
  // a real run always starts at the top (processed leads leave the list); a retry list does not shrink, so it may page
  const offset = dryRun || retryHeld ? Math.max(num(raw.offset, 0), 0) : 0;

  const admin = adminDb();
  // one more than asked, to know whether anything is left after this call
  const { data, error } = await admin.rpc("partner_repush_pending", { p_limit: limit + 1, p_offset: offset, p_retry_held: retryHeld });
  if (error) return json({ ok: false, code: "LIST_FAILED" }, 500);
  const all = (data as { lead_id: string; partner_lead_id: string; external_id: string }[] | null) ?? [];
  const batch = all.slice(0, limit);

  const results: ({ external_id: string } & RepushOutcome)[] = [];
  for (const p of batch) {
    try {
      results.push({ external_id: p.external_id, ...(await applyPartnerUpdate(admin, p.lead_id, p.partner_lead_id, "catchup", dryRun)) });
    } catch {
      results.push({ external_id: p.external_id, applied: false, reason: "exception", fields: [], login: {} });
    }
  }

  const count = (f: (r: RepushOutcome) => boolean) => results.filter(f).length;
  const loginIs = (s: string) => (r: RepushOutcome) => r.login.mobile === s || r.login.email === s;
  return json({
    ok: true,
    dry_run: dryRun,
    retry_held: retryHeld,
    checked: results.length,
    // dry run: leads that WOULD change; real run: leads that were changed
    with_changes: count((r) => (dryRun ? r.fields.length > 0 || loginIs("change")(r) : r.applied)),
    no_change: count((r) => (dryRun ? r.fields.length === 0 && !loginIs("change")(r) && !r.reason : r.reason === "no_change")),
    refused: count((r) => !!r.reason && r.reason !== "no_change"),
    login_changed: count(loginIs("changed")),
    login_to_change: count(loginIs("change")),
    login_failed: count(loginIs("failed")),
    login_held_signed_in: count(loginIs("held_signed_in")),
    login_held_in_use: count(loginIs("held_in_use")),
    more: all.length > limit,
    next_offset: dryRun || retryHeld ? offset + batch.length : 0,
    results,
  });
}
