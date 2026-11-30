/**
 * VSAT exam · admin BULK pull-result — fetch every student's REAL-exam result for one VSAT date
 * from Wheebox and store it, mapped to each student (application_id / lead_id).
 *
 * Admin-only (is_admin, or a confirmed @vedam.org login). Body: { exam_date_id: uuid }.
 * Cohort = everyone assigned to that VSAT date without a stored result for the date's test. The
 * Wheebox result API is keyed by domainName + testName (strings stored on the date row, 0165),
 * NOT the numeric test id, so we send those. A fetch that isn't a real result (error body / no
 * marks) is NOT stored, so a failed/not-submitted pull never writes a bogus "result". Idempotent
 * and RESUMABLE — re-run until remaining = 0; each run processes up to BATCH students.
 *
 * Mock results are pulled separately (not date-scoped) by /api/vsat/exam/pull-mock.
 */
import { NextResponse } from "next/server";
import { createClient as createTokenClient } from "@supabase/supabase-js";
import { createClient as createCookieClient } from "@/lib/supabase/server";
import { adminDb } from "@/lib/peerpath/meet-sync";
import { bearerToken, sameOrigin, readJsonObject } from "@/lib/peerpath/book-request";
import { wheeboxCreds } from "@/lib/wheebox/crypto";
import { fetchResult, resultDateCandidates } from "@/lib/wheebox/api";
import { parseWheeboxResult, isWheeboxOk, hasResultData, wheeboxReplySummary } from "@/lib/wheebox/exam";

export const dynamic = "force-dynamic";
export const maxDuration = 60;
export const preferredRegion = "bom1";

const json = (body: unknown, status = 200) => NextResponse.json(body, { status });
const BATCH = 40; // students per call; re-run to continue
const PROBE_STUDENTS = 3; // failing students per call that get every dateOfExam form

export async function POST(req: Request) {
  const token = bearerToken(req);
  if (!token && !sameOrigin(req)) return json({ ok: false, code: "FORBIDDEN" }, 403);
  const raw = (await readJsonObject(req)) ?? {};
  const examDateId = typeof raw.exam_date_id === "string" ? raw.exam_date_id.trim() : "";
  if (!examDateId) return json({ ok: false, code: "INVALID" }, 400);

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
  let isAdmin = (user.email ?? "").toLowerCase().endsWith("@vedam.org") && !!user.email_confirmed_at;
  if (!isAdmin) { const { data } = await sb.rpc("is_admin"); isAdmin = !!data; }
  if (!isAdmin) return json({ ok: false, code: "FORBIDDEN" }, 403);

  const creds = wheeboxCreds();
  if (!creds) return json({ ok: false, code: "WHEEBOX_NOT_CONFIGURED" }, 503);

  const admin = adminDb();
  const { data: date } = await admin.from("vsat_exam_dates").select("wheebox_test_id, test_name, domain_name, exam_date, start_at, label").eq("id", examDateId).maybeSingle();
  if (!date?.wheebox_test_id) return json({ ok: false, code: "DATE_UNAVAILABLE" }, 409);
  const testId = String(date.wheebox_test_id);
  const examDate = date.exam_date ? new Date(date.exam_date) : new Date();

  const { data: settings } = await admin.from("vsat_exam_settings").select("osr_format").eq("id", 1).maybeSingle();
  const osr = (settings?.osr_format || "o").toString();
  // result lookup keys: per-date stored names first, then env, then the old (wrong) fallbacks.
  const domainName = date.domain_name || process.env.WHEEBOX_DOMAIN_NAME || creds.companyCode;
  const testName = date.test_name || process.env.WHEEBOX_TEST_NAME || testId;

  const { data: apps } = await admin
    .from("application_manager")
    .select("application_id, lead_id, wheebox_login_id")
    .eq("exam_date_id", examDateId);
  const all = (apps as { application_id: string; lead_id: string; wheebox_login_id: string | null }[] | null) ?? [];
  if (all.length === 0) return json({ ok: true, total: 0, pulled: 0, failed: 0, remaining: 0, results: [], vsat: date.label });

  const { data: done } = await admin
    .from("vsat_exam_results").select("application_id").eq("wheebox_test_id", testId).eq("is_mock", false);
  const haveResult = new Set((done as { application_id: string }[] | null)?.map((r) => r.application_id) ?? []);
  const pending = all.filter((a) => !haveResult.has(a.application_id));
  const slice = pending.slice(0, BATCH);

  // `detail` (admins only — this whole route is admin-only) = a short copy of Wheebox's reply, so a
  // failed pull shows WHY (wrong name, no record, report link only…) without reading server logs.
  const results: { application_id: string; ok: boolean; percentile?: number | null; error?: string; detail?: string }[] = [];
  // dateOfExam forms to try (date only first, as before). Once one returns marks it is used first for
  // everyone after; until then only the first PROBE_STUDENTS failing students get every form, so a
  // VSAT where nobody has submitted yet doesn't cost 4 calls per student.
  const dateForms = resultDateCandidates(examDate, date.start_at ?? null);
  let winner: string | null = null;
  let probesLeft = PROBE_STUDENTS;
  let pulled = 0, failed = 0;
  for (const a of slice) {
    const loginId = a.wheebox_login_id || a.application_id;
    try {
      const tryList: string[] = winner ? [winner] : probesLeft > 0 ? dateForms : dateForms.slice(0, 1);
      let result: unknown = null;
      let parsed = parseWheeboxResult(null);
      let found = false;
      for (const dateOfExam of tryList) {
        result = await fetchResult({ domainName, testName, loginId, osr, dateOfExam }, creds);
        parsed = parseWheeboxResult(result);
        if (isWheeboxOk(result) && hasResultData(parsed)) { found = true; winner ??= dateOfExam; break; }
      }
      // only store a REAL result — skip error bodies / not-submitted-yet so we never write junk.
      if (!found) {
        if (!winner && probesLeft > 0) probesLeft--;
        failed++;
        results.push({ application_id: a.application_id, ok: false, error: "no result yet", detail: wheeboxReplySummary(result) });
        continue;
      }
      await admin.from("vsat_exam_results").insert({
        application_id: a.application_id, lead_id: a.lead_id, wheebox_test_id: testId, is_mock: false,
        overall_result: parsed.overall, obtained_marks: parsed.obtainedMarks, max_marks: parsed.maxMarks,
        percentile: parsed.percentile, sections: parsed.sections,
        raw: (result && typeof result === "object" ? result : { raw: String(result) }) as Record<string, unknown>,
      });
      await admin.from("application_manager").update({
        exam_given: true, exam_overall: parsed.overall, exam_obtained_marks: parsed.obtainedMarks,
        exam_max_marks: parsed.maxMarks, exam_percentile: parsed.percentile, exam_sections: parsed.sections,
      }).eq("lead_id", a.lead_id);
      pulled++; results.push({ application_id: a.application_id, ok: true, percentile: parsed.percentile });
    } catch (e) {
      failed++; results.push({ application_id: a.application_id, ok: false, error: e instanceof Error ? e.message : "WHEEBOX_ERROR" });
    }
  }

  return json({
    ok: true, vsat: date.label, total: all.length, pulled, failed,
    remaining: Math.max(0, pending.length - slice.length), results,
    // what we asked Wheebox for (no secrets: names + date only), shown with a failed pull
    lookup: {
      domainName: domainName === creds.companyCode ? "(not set — company code used)" : domainName, testName,
      dateOfExam: winner ?? dateForms.join(" | "),
    },
    dateFormat: winner, // the dateOfExam form that returned marks (null = none did)
  });
}
