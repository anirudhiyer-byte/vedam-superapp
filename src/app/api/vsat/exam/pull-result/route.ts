/**
 * VSAT exam · admin pull-result — an admin fetches a candidate's result straight
 * from Wheebox (the fallback to the callback ingest).
 *
 * Admin-only (is_admin, or a confirmed @vedam.org login). Body:
 *   { applicationId: string, kind?: "mock" | "exam" }
 * Resolves the login id + test id + exam date, calls the Wheebox result API, and
 * stores it exactly like the callback does (mock → student-visible; main VSAT →
 * admin-only columns + ledger; never vps_score).
 *
 * The Wheebox result API keys the lookup by domain + test NAME. Those are stored per
 * test (0165: the exam date row / the mock settings), else come from env
 * (WHEEBOX_DOMAIN_NAME / WHEEBOX_TEST_NAME), else fall back to the company code / test id.
 *
 * We ask for every attempt (fetchAllResults). Main VSAT keeps the attempts that ended on the
 * student's exam date (two dates can share one Wheebox test); the mock keeps them all. They are
 * stored oldest first, as the callback would have delivered them: every attempt goes to the
 * ledger and the application ends on the latest one (docs/decisions/0004-wheebox-result-pull.md).
 */
import { NextResponse } from "next/server";
import { createClient as createTokenClient } from "@supabase/supabase-js";
import { createClient as createCookieClient } from "@/lib/supabase/server";
import { adminDb } from "@/lib/peerpath/meet-sync";
import { bearerToken, sameOrigin, readJsonObject } from "@/lib/peerpath/book-request";
import { wheeboxCreds } from "@/lib/wheebox/crypto";
import { fetchAllResults } from "@/lib/wheebox/api";
import { resultAttempts, pulledWrite, pullFailure, type ParsedResult } from "@/lib/wheebox/exam";
import { isAdminUser } from "@/lib/auth/is-admin";

export const dynamic = "force-dynamic";
export const maxDuration = 30;
export const preferredRegion = "bom1";

const json = (body: unknown, status = 200) => NextResponse.json(body, { status });
const ymd = (d: Date) => new Intl.DateTimeFormat("en-CA", { timeZone: "Asia/Kolkata", year: "numeric", month: "2-digit", day: "2-digit" }).format(d);

export async function POST(req: Request) {
  const token = bearerToken(req);
  if (!token && !sameOrigin(req)) return json({ ok: false, code: "FORBIDDEN" }, 403);
  const raw = (await readJsonObject(req)) ?? {};
  const applicationId = typeof raw.applicationId === "string" ? raw.applicationId.trim() : "";
  const kind = raw.kind === "mock" ? "mock" : "exam";
  if (!applicationId) return json({ ok: false, code: "INVALID" }, 400);

  // ── admin only ─────────────────────────────────────────────────────────────
  const sb = token
    ? createTokenClient(process.env.NEXT_PUBLIC_SUPABASE_URL!, process.env.NEXT_PUBLIC_SUPABASE_ANON_KEY!, {
        auth: { persistSession: false, autoRefreshToken: false },
        global: { headers: { Authorization: `Bearer ${token}` } },
      })
    : await createCookieClient();
  const { data: authData } = token ? await sb.auth.getUser(token) : await sb.auth.getUser();
  const user = authData?.user;
  if (!user) return json({ ok: false, code: "NOT_LOGGED_IN" }, 401);
  const isAdmin = await isAdminUser(sb);
  if (!isAdmin) return json({ ok: false, code: "FORBIDDEN" }, 403);

  const creds = wheeboxCreds();
  if (!creds) return json({ ok: false, code: "WHEEBOX_NOT_CONFIGURED" }, 503);

  const admin = adminDb();
  const { data: app } = await admin
    .from("application_manager")
    .select("lead_id, application_id, wheebox_login_id, exam_date_id")
    .eq("application_id", applicationId)
    .maybeSingle();
  if (!app?.application_id) return json({ ok: false, code: "NOT_FOUND" }, 404);

  const { data: settings } = await admin.from("vsat_exam_settings").select("mock_test_id, mock_test_name, mock_domain_name").eq("id", 1).maybeSingle();

  // Resolve test id + exam date + the result-lookup names (Wheebox keys results by domain + test NAME).
  let testId: string | null = null;
  let examDate = new Date();
  let tName: string | null = null;
  let dName: string | null = null;
  if (kind === "mock") {
    testId = settings?.mock_test_id ? String(settings.mock_test_id) : null;
    tName = settings?.mock_test_name ?? null; dName = settings?.mock_domain_name ?? null;
  } else if (app.exam_date_id) {
    const { data: d } = await admin.from("vsat_exam_dates").select("wheebox_test_id, test_name, domain_name, exam_date").eq("id", app.exam_date_id).maybeSingle();
    if (d?.wheebox_test_id) { testId = String(d.wheebox_test_id); if (d.exam_date) examDate = new Date(d.exam_date); tName = d.test_name ?? null; dName = d.domain_name ?? null; }
  }
  if (!testId) return json({ ok: false, code: kind === "mock" ? "MOCK_NOT_CONFIGURED" : "NO_SLOT" }, 409);

  const loginId = app.wheebox_login_id || app.application_id;
  const domainName = dName || process.env.WHEEBOX_DOMAIN_NAME || creds.companyCode;
  const testName = tName || process.env.WHEEBOX_TEST_NAME || testId;

  try {
    const result = await fetchAllResults({ domainName, testName, loginId }, creds);
    const isMock = kind === "mock";
    // only store REAL attempts — an error body / not-submitted-yet must not become a stored result
    const attempts = resultAttempts(result, isMock ? null : ymd(examDate));
    if (attempts.length === 0) return json({ ok: false, code: "NO_RESULT", reason: pullFailure(result) }, 409);

    let parsed: ParsedResult | null = null;
    for (const attempt of attempts) {
      const w = pulledWrite(app, testId, isMock, attempt);
      await admin.from("vsat_exam_results").insert(w.ledger);
      await admin.from("application_manager").update(w.appUpdate).eq("lead_id", app.lead_id);
      parsed = w.parsed;
    }

    return json({ ok: true, parsed });
  } catch (e) {
    const msg = e instanceof Error ? e.message : "WHEEBOX_ERROR";
    return json({ ok: false, code: msg === "WHEEBOX_NOT_CONFIGURED" ? msg : "WHEEBOX_ERROR" }, 502);
  }
}
