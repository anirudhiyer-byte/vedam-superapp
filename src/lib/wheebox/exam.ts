/**
 * Wheebox exam orchestration — pure, server-only helpers shared by the exam API
 * routes (launch / callback / pull-result). The network + DB glue lives in the
 * routes; everything here is pure so it can be unit-tested without egress.
 *
 * Student visibility rule (migration 0040): the MOCK result is shown to the
 * student; the MAIN VSAT raw result is admin-only — the student only ever sees a
 * VPS score, which is set later (at the Cleared / Not-Cleared stage), never here.
 */

/** A Wheebox response is a loose JSON object; pull a launch URL out of it defensively. */
export function extractLaunchUrl(resp: unknown): string | null {
  if (!resp || typeof resp !== "object") return null;
  const o = resp as Record<string, unknown>;
  // Known/likely keys across Wheebox endpoints, then any https string value.
  for (const k of ["url", "testLink", "link", "testUrl", "loginUrl", "launchUrl", "redirectUrl"]) {
    const v = o[k];
    if (typeof v === "string" && /^https?:\/\//i.test(v)) return v;
  }
  // Some responses nest under data / result.
  for (const k of ["data", "result", "response"]) {
    const nested = extractLaunchUrl(o[k]);
    if (nested) return nested;
  }
  for (const v of Object.values(o)) {
    if (typeof v === "string" && /^https?:\/\/\S+$/i.test(v)) return v;
  }
  return null;
}

/** A client-request token to pair with authenticate() → verifyTokenUrl(), if the link needs a login. */
export function extractAuthToken(resp: unknown): string | null {
  if (!resp || typeof resp !== "object") return null;
  const o = resp as Record<string, unknown>;
  for (const k of ["clientRequestToken", "token", "authToken", "requestToken"]) {
    const v = o[k];
    if (typeof v === "string" && v.length > 0 && v.length < 512) return v;
  }
  return null;
}

/** True when a register/assign response looks successful (or the candidate already existed). */
export function isWheeboxOk(resp: unknown): boolean {
  if (!resp || typeof resp !== "object") return false;
  const o = resp as Record<string, unknown>;
  const status = String(o.status ?? o.Status ?? "").toLowerCase();
  const msg = String(o.message ?? o.msg ?? o.error ?? "").toLowerCase();
  if (status === "error" || status === "fail" || status === "failure") {
    // "already registered / exists" is a soft-OK for an idempotent register.
    return /already|exist|duplicate|registered/.test(msg);
  }
  if (/already|exist|duplicate/.test(msg)) return true;
  if (status === "success" || status === "ok" || status === "true" || status === "200") return true;
  // No explicit status but also no error marker → treat as ok (defensive).
  return !("status" in o) || status === "";
}

export type ParsedResult = {
  overall: string | null;
  obtainedMarks: number | null;
  maxMarks: number | null;
  percentile: number | null;
  sections: Record<string, unknown>;
  reportLink: string | null;
  /** Questions attempted / in the test (OVERALL totalQuestionAttempted / totalQuestion). Absent when not sent. */
  questionsAttempted?: number;
  questionsTotal?: number;
  /** Questions attempted per section (correct + incorrect). Absent when Wheebox sent no per-section counts. */
  sectionAttempts?: Record<string, number>;
};

const num = (v: unknown): number | null => {
  if (typeof v === "number" && Number.isFinite(v)) return v;
  if (typeof v === "string" && v.trim() !== "" && Number.isFinite(Number(v))) return Number(v);
  return null;
};

const pick = (o: Record<string, unknown>, keys: string[]): unknown => {
  const lower: Record<string, unknown> = {};
  for (const [k, v] of Object.entries(o)) lower[k.toLowerCase()] = v;
  for (const k of keys) { const v = lower[k.toLowerCase()]; if (v !== undefined && v !== null && v !== "") return v; }
  return undefined;
};

/** Case-insensitive lookup of a nested object block (e.g. OVERALL / SECTIONWISE). */
function block(root: Record<string, unknown>, names: string[]): unknown {
  const lower: Record<string, unknown> = {};
  for (const [k, v] of Object.entries(root)) lower[k.toLowerCase()] = v;
  for (const n of names) { const v = lower[n.toLowerCase()]; if (v !== undefined) return v; }
  return undefined;
}

/**
 * Normalise a Wheebox result payload into our ledger shape. The result callback
 * (Wheebox API doc §6) delivers an `OVERALL` object and a `SECTIONWISE` block with
 * Wheebox's own key names (maximumMark / obtainMark / markObtainInSection …); the
 * pull API returns similar shapes. We alias all of them and keep the full payload
 * as `raw` at the call site. Percentile is usually absent — VPS is computed from
 * our own cohort rank, not from Wheebox.
 */
export function parseWheeboxResult(payload: unknown): ParsedResult {
  const root0 = (payload && typeof payload === "object" ? (payload as Record<string, unknown>) : {}) as Record<string, unknown>;
  // Wheebox wraps the result in a `result` array: [{ OVERALL, SECTIONWISE, reportLink }].
  // Descend into the first element so OVERALL/SECTIONWISE resolve, instead of treating the
  // whole array as the "overall" value (which stringified to "[object Object]").
  const rootResult = root0["result"];
  const root = (Array.isArray(rootResult) && rootResult[0] && typeof rootResult[0] === "object"
    ? (rootResult[0] as Record<string, unknown>)
    : root0);
  const ovRaw = block(root, ["OVERALL", "overall", "overallResult", "overall_result", "data"]);
  const overallObj = (ovRaw && typeof ovRaw === "object" && !Array.isArray(ovRaw) ? ovRaw : root) as Record<string, unknown>;

  // Verdict must be a scalar (pass/fail/grade) — never an object/array.
  const overall = ((): string | null => {
    const v = pick(overallObj, ["result", "overallResult", "passFail", "pass_fail", "grade"]);
    return v === undefined || v === null || v === "" || typeof v === "object" ? null : String(v);
  })();
  const reportLink = ((): string | null => {
    const v = pick(root, ["reportLink", "report_link", "report", "reportUrl", "report_url"]);
    return typeof v === "string" && v.startsWith("http") ? v : null;
  })();
  const obtainedMarks = num(pick(overallObj, ["obtainMark", "obtainMarks", "obtainedMarks", "obtained_marks", "marks", "score", "obtained", "totalMarksObtained"]));
  const maxMarks = num(pick(overallObj, ["maximumMark", "maximumMarks", "maxMarks", "max_marks", "totalMarks", "total_marks", "outOf"]));
  const percentile = num(pick(overallObj, ["percentile", "percentage", "percent"]));
  const questionsAttempted = num(pick(overallObj, ["totalQuestionAttempted", "questionsAttempted"]));
  const questionsTotal = num(pick(overallObj, ["totalQuestion", "totalQuestions"]));

  // SECTIONWISE: either an array of section objects, or the odd
  // ["sectionName", <name>, "values", {…}] form. Collect every object element.
  const sections: Record<string, unknown> = {};
  const sectionAttempts: Record<string, number> = {};
  const secRaw = block(root, ["SECTIONWISE", "sectionwise", "sectionWise", "sections", "section", "sectional"]);
  if (Array.isArray(secRaw)) {
    for (const s of secRaw) {
      if (s && typeof s === "object" && !Array.isArray(s)) {
        const so = s as Record<string, unknown>;
        const name = String(pick(so, ["sectionName", "name", "section", "title", "streamInSection"]) ?? "");
        if (name) {
          sections[name] = pick(so, ["markObtainInSection", "marks", "score", "obtainedMarks", "percentile"]) ?? so;
          // attempted in this section = correct + incorrect (or questions − left blank). Not
          // "totalQuestionAttempt", which may be the whole-test count.
          const right = num(pick(so, ["correctAttemptInSection"])), wrong = num(pick(so, ["incorrectAttemptInSection"]));
          const inSec = num(pick(so, ["totalQuestionInSection"])), blank = num(pick(so, ["leftBlankInSection"]));
          const att = right !== null && wrong !== null ? right + wrong : inSec !== null && blank !== null ? inSec - blank : null;
          if (att !== null && att >= 0) sectionAttempts[name] = att;
        }
      }
    }
  } else if (secRaw && typeof secRaw === "object") {
    Object.assign(sections, secRaw as Record<string, unknown>);
  }

  return {
    overall, obtainedMarks, maxMarks, percentile, sections, reportLink,
    ...(questionsAttempted !== null ? { questionsAttempted } : {}),
    ...(questionsTotal !== null ? { questionsTotal } : {}),
    ...(Object.keys(sectionAttempts).length ? { sectionAttempts } : {}),
  };
}

/** True when a parsed result carries real data (a score, a verdict, or sections) — i.e. the
 *  candidate has a result to store. Guards against writing an empty/error response as a result. */
export function hasResultData(p: ParsedResult): boolean {
  // Requires an actual score/verdict/sections. A report-link-only response (candidate exists but
  // Wheebox has no marks — an unsubmitted/unscored attempt) is NOT a result; it stays "in progress".
  return p.obtainedMarks !== null || p.maxMarks !== null || p.percentile !== null
    || (p.overall !== null && p.overall !== "") || Object.keys(p.sections).length > 0;
}

/** The compact, student-safe shape we store in application_manager.mock_result. */
export function studentMockResult(p: ParsedResult): Record<string, unknown> {
  const out: Record<string, unknown> = {};
  if (p.obtainedMarks !== null) out["Score"] = p.maxMarks !== null ? `${p.obtainedMarks} / ${p.maxMarks}` : p.obtainedMarks;
  if (p.percentile !== null) out["Percentile"] = p.percentile;
  if (p.overall) out["Result"] = p.overall;
  // Only include sections when they carry scalar values (avoid nested objects rendering as junk).
  if (Object.keys(p.sections).length) {
    const flat: Record<string, unknown> = {};
    for (const [k, v] of Object.entries(p.sections)) if (v !== null && typeof v !== "object") flat[k] = v;
    if (Object.keys(flat).length) out["Sections"] = flat;
  }
  if (p.questionsAttempted != null && p.questionsTotal != null) out["Questions attempted"] = `${p.questionsAttempted} / ${p.questionsTotal}`;
  // "_"-keys are read by the dashboard's mock card only; mockResultForStudent never lists them.
  if (p.sectionAttempts && Object.keys(p.sectionAttempts).length) out["_attempts"] = { ...p.sectionAttempts };
  // Note: p.reportLink is deliberately NOT surfaced — Wheebox's fromMail report URL is an
  // email-only link that errors ("invalid request") when opened directly.
  return out;
}

// ── pulled results (admin "pull result" routes) ─────────────────────────────────────────────────

/** One attempt in a Wheebox result: { OVERALL, SECTIONWISE, reportLink? } — the same shape the result callback sends. */
export type WheeboxAttempt = Record<string, unknown>;

const isObj = (v: unknown): v is Record<string, unknown> => !!v && typeof v === "object" && !Array.isArray(v);

const isErrorAnswer = (o: Record<string, unknown>): boolean =>
  ["error", "fail", "failure"].includes(String(o.status ?? o.Status ?? "").toLowerCase());

/** An attempt's end time, "YYYY-MM-DD HH:MM:SS" in IST ("" when Wheebox sent none). */
const attemptEnd = (a: WheeboxAttempt): string => {
  const v = isObj(a.OVERALL) ? a.OVERALL.test_end_time : null;
  return typeof v === "string" ? v.trim() : "";
};

/**
 * The submitted attempts in a result-API answer, oldest first.
 * The API answers { status: "success", result: [ … ] } with one element per attempt; a student with no attempt still
 * gets one element that only carries their details, which is not an attempt. `istDay` ("YYYY-MM-DD") keeps the
 * attempts that ended on that day — two VSAT dates can share one Wheebox test (23 and 24 Dec 2026 both used 172202),
 * so an attempt is matched to a date by its day. An attempt always has an OVERALL block with real result data;
 * an error answer, an HTTP failure or junk has no attempts.
 */
export function resultAttempts(resp: unknown, istDay?: string | null): WheeboxAttempt[] {
  if (!isObj(resp) || isErrorAnswer(resp)) return [];
  const list: unknown[] = Array.isArray(resp.result) ? resp.result : [resp];
  return list
    .filter((x): x is WheeboxAttempt => isObj(x) && isObj(x.OVERALL) && hasResultData(parseWheeboxResult(x)))
    .filter((a) => !istDay || attemptEnd(a).startsWith(istDay))
    .sort((a, b) => attemptEnd(a).localeCompare(attemptEnd(b)));
}

/**
 * The two rows to write for one pulled attempt: the admin-only ledger row and the application update — the same
 * fields the callback writes. The stored payload is the attempt itself (OVERALL at the root), so everything that
 * reads the ledger treats a pulled result exactly like a pushed one. Mock → student-visible mock fields;
 * main VSAT → admin-only exam fields (never vps_score).
 */
export function pulledWrite(app: { application_id: string; lead_id: string | null }, testId: string, isMock: boolean, attempt: WheeboxAttempt):
  { parsed: ParsedResult; ledger: Record<string, unknown>; appUpdate: Record<string, unknown> } {
  const parsed = parseWheeboxResult(attempt);
  const ledger = {
    application_id: app.application_id, lead_id: app.lead_id, wheebox_test_id: testId, is_mock: isMock,
    overall_result: parsed.overall, obtained_marks: parsed.obtainedMarks, max_marks: parsed.maxMarks,
    percentile: parsed.percentile, sections: parsed.sections, raw: attempt,
  };
  const appUpdate = isMock
    ? { mock_given: true, mock_result: studentMockResult(parsed), mock_percentile: parsed.percentile, mock_sections: parsed.sections }
    : { exam_given: true, exam_overall: parsed.overall, exam_obtained_marks: parsed.obtainedMarks, exam_max_marks: parsed.maxMarks,
        exam_percentile: parsed.percentile, exam_sections: parsed.sections };
  return { parsed, ledger, appUpdate };
}

/** Why a pull stored nothing, for the admin: Wheebox refused the call, answered with an error, or there is no attempt yet. */
export function pullFailure(resp: unknown): string {
  if (!isObj(resp)) return "wheebox error";
  if (typeof resp.httpStatus === "number") return `wheebox http ${resp.httpStatus}`;
  if (!isErrorAnswer(resp)) return "no result yet";
  const msg = isObj(resp.error) ? resp.error.errorMessage : (resp.message ?? resp.msg ?? resp.error);
  return typeof msg === "string" && msg.trim() ? `wheebox: ${msg.trim().slice(0, 80)}` : "wheebox error";
}

/** The tests we know: every VSAT date's Wheebox test, and the mock test (vsat_exam_dates / vsat_exam_settings). */
export type KnownTests = {
  exams: { testId: string | null; testName: string | null; domainName: string | null }[];
  mock: { testId: string | null; testName: string | null; domainName: string | null } | null;
};

/**
 * Is a pushed Wheebox result the MAIN VSAT or the MOCK? Decided by the TEST, not by the callback URL
 * (on 30 Nov 2026 the live account pushed a main-VSAT result, test 169872, to our /mock URL).
 *   1. Test id given → an exam date's test → "exam"; else the mock test → "mock".
 *   2. No test id → the same by test name (+ domain, when both sides have one).
 *   3. Exam wins a tie (a main result must never become student-visible).
 *   4. Not a test we know → null: the caller keeps it in the admin ledger only and touches no student.
 */
export function resultKind(got: { testId: string | null; testName: string | null; domainName: string | null }, known: KnownTests): "exam" | "mock" | null {
  const norm = (s: string | null | undefined) => (s ?? "").trim().toLowerCase();
  const id = norm(got.testId);
  if (id) {
    if (known.exams.some((e) => norm(e.testId) === id)) return "exam";
    if (known.mock && norm(known.mock.testId) === id) return "mock";
    return null;
  }
  const name = norm(got.testName);
  if (!name) return null;
  const sameDomain = (d: string | null) => !norm(d) || !norm(got.domainName) || norm(d) === norm(got.domainName);
  if (known.exams.some((e) => norm(e.testName) === name && sameDomain(e.domainName))) return "exam";
  if (known.mock && norm(known.mock.testName) === name && sameDomain(known.mock.domainName)) return "mock";
  return null;
}
