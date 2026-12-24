import { describe, it, expect } from "vitest";
import { extractLaunchUrl, extractAuthToken, isWheeboxOk, parseWheeboxResult, studentMockResult, resultKind, resultAttempts, pulledWrite, pullFailure, type KnownTests } from "./exam";

describe("extractLaunchUrl", () => {
  it("finds a direct url field", () => {
    expect(extractLaunchUrl({ url: "https://uat.wheebox.com/x" })).toBe("https://uat.wheebox.com/x");
  });
  it("finds a testLink alias", () => {
    expect(extractLaunchUrl({ status: "success", testLink: "https://a.b/t" })).toBe("https://a.b/t");
  });
  it("digs into nested data/result", () => {
    expect(extractLaunchUrl({ data: { loginUrl: "https://a.b/login" } })).toBe("https://a.b/login");
  });
  it("falls back to any https string value", () => {
    expect(extractLaunchUrl({ foo: "https://a.b/z" })).toBe("https://a.b/z");
  });
  it("returns null when no url present", () => {
    expect(extractLaunchUrl({ status: "success", token: "abc" })).toBeNull();
    expect(extractLaunchUrl("nope")).toBeNull();
  });
});

describe("extractAuthToken", () => {
  it("reads clientRequestToken", () => {
    expect(extractAuthToken({ clientRequestToken: "tok123" })).toBe("tok123");
  });
  it("returns null when absent", () => {
    expect(extractAuthToken({ url: "https://a.b" })).toBeNull();
  });
});

describe("isWheeboxOk", () => {
  it("accepts explicit success", () => {
    expect(isWheeboxOk({ status: "success" })).toBe(true);
  });
  it("treats 'already registered' error as a soft-OK (idempotent register)", () => {
    expect(isWheeboxOk({ status: "error", message: "Candidate already exists" })).toBe(true);
  });
  it("rejects a real error", () => {
    expect(isWheeboxOk({ status: "error", message: "Invalid access token" })).toBe(false);
  });
  it("accepts a bare object with no status marker", () => {
    expect(isWheeboxOk({ testNo: 169872 })).toBe(true);
  });
});

describe("parseWheeboxResult", () => {
  it("parses a flat overall + sectionwise array", () => {
    const p = parseWheeboxResult({
      obtainedMarks: 42, maxMarks: 60, percentile: 88.5, result: "Pass",
      sectionwise: [{ name: "Maths", marks: 20 }, { name: "CS", marks: 22 }],
    });
    expect(p.obtainedMarks).toBe(42);
    expect(p.maxMarks).toBe(60);
    expect(p.percentile).toBe(88.5);
    expect(p.overall).toBe("Pass");
    expect(p.sections).toEqual({ Maths: 20, CS: 22 });
  });
  it("parses numbers given as strings and a nested overall block", () => {
    const p = parseWheeboxResult({ overall: { obtained_marks: "30", total_marks: "50", percentile: "70" } });
    expect(p.obtainedMarks).toBe(30);
    expect(p.maxMarks).toBe(50);
    expect(p.percentile).toBe(70);
  });
  it("is safe on junk", () => {
    const p = parseWheeboxResult("boom");
    expect(p).toEqual({ overall: null, obtainedMarks: null, maxMarks: null, percentile: null, sections: {}, reportLink: null });
  });
  it("parses the real Wheebox OVERALL callback shape (maximumMark / obtainMark)", () => {
    const p = parseWheeboxResult({
      OVERALL: { result: "Pass", emailId: "VSAT-123", testName: "VSAT 1", maximumMark: "40", obtainMark: "28" },
    });
    expect(p.overall).toBe("Pass");
    expect(p.obtainedMarks).toBe(28);
    expect(p.maxMarks).toBe(40);
    expect(p.percentile).toBeNull(); // Wheebox OVERALL carries no percentile — VPS is our own
  });
  it("parses the real Wheebox SECTIONWISE object array (markObtainInSection)", () => {
    const p = parseWheeboxResult({
      SECTIONWISE: [
        { sectionName: "Maths", markObtainInSection: "9", maximumMarkInSection: "40" },
        { sectionName: "CS", markObtainInSection: "12", maximumMarkInSection: "40" },
      ],
    });
    expect(p.sections).toEqual({ Maths: "9", CS: "12" });
  });
});

describe("studentMockResult", () => {
  it("builds a compact student-facing shape", () => {
    const out = studentMockResult({ overall: "Pass", obtainedMarks: 42, maxMarks: 60, percentile: 88.5, sections: { Maths: 20 }, reportLink: null });
    expect(out).toEqual({ Score: "42 / 60", Percentile: 88.5, Result: "Pass", Sections: { Maths: 20 } });
  });
  it("omits missing fields", () => {
    expect(studentMockResult({ overall: null, obtainedMarks: null, maxMarks: null, percentile: null, sections: {}, reportLink: null })).toEqual({});
  });
  it("does not surface a report-link-only result (unreliable email link)", () => {
    const out = studentMockResult({ overall: null, obtainedMarks: null, maxMarks: null, percentile: null, sections: {}, reportLink: "https://wheebox.com/report/1" });
    expect(out).toEqual({});
  });
});

describe("parseWheeboxResult array-wrapped payload", () => {
  it("unwraps result[] and never yields [object Object], and extracts the report link", () => {
    const p = parseWheeboxResult({ result: [{ OVERALL: { name: "A", email: "VDM-1" }, reportLink: "https://wheebox.com/r/1", SECTIONWISE: [] }], status: "success" });
    expect(p.overall).toBeNull();
    expect(p.reportLink).toBe("https://wheebox.com/r/1");
  });
});

describe("resultKind (mock vs main VSAT, from the test — not the callback URL)", () => {
  const known: KnownTests = {
    exams: [
      { testId: "169872", testName: "VSAT", domainName: "April 2026" },
      { testId: "170001", testName: null, domainName: null },
    ],
    mock: { testId: "167696", testName: "Mock Nov 2025", domainName: "Mock 2025" },
  };
  it("a VSAT date's test id is the main exam", () => {
    expect(resultKind({ testId: "169872", testName: "VSAT", domainName: "April 2026" }, known)).toBe("exam");
    expect(resultKind({ testId: " 170001 ", testName: null, domainName: null }, known)).toBe("exam");
  });
  it("the mock test id is the mock", () => {
    expect(resultKind({ testId: "167696", testName: "Mock Nov 2025", domainName: "Mock 2025" }, known)).toBe("mock");
  });
  it("an id we don't know is unknown, even if the name matches", () => {
    expect(resultKind({ testId: "999", testName: "VSAT", domainName: "April 2026" }, known)).toBeNull();
  });
  it("no id: decided by test name (+ domain when both have one), case-insensitive", () => {
    expect(resultKind({ testId: null, testName: "vsat", domainName: "april 2026" }, known)).toBe("exam");
    expect(resultKind({ testId: null, testName: "VSAT", domainName: "Other" }, known)).toBeNull();
    expect(resultKind({ testId: null, testName: "Mock Nov 2025", domainName: null }, known)).toBe("mock");
    expect(resultKind({ testId: null, testName: null, domainName: null }, known)).toBeNull();
  });
  it("exam wins when the same test is set as both", () => {
    const both: KnownTests = { exams: [{ testId: "1", testName: null, domainName: null }], mock: { testId: "1", testName: null, domainName: null } };
    expect(resultKind({ testId: "1", testName: null, domainName: null }, both)).toBe("exam");
  });
  it("works with no mock configured", () => {
    expect(resultKind({ testId: "167696", testName: null, domainName: null }, { exams: [], mock: null })).toBeNull();
  });
});

describe("questions and per-section attempts (live account payload shape)", () => {
  // Shape of a real push from the live account (25/26 Nov 2026), trimmed, two sections.
  const payload = {
    OVERALL: { "Test Id": "167696", obtainMark: "11.0", maximumMark: "200.0", percentage: "5.5", totalQuestion: "50", totalQuestionAttempted: 9 },
    SECTIONWISE: [
      { sectionName: "Algebra", markObtainInSection: "6.0", correctAttemptInSection: "2", incorrectAttemptInSection: "1", totalQuestionInSection: "4", leftBlankInSection: "1", totalQuestionAttempt: "9" },
      { sectionName: "Logarithms", markObtainInSection: "0.0", correctAttemptInSection: "0", incorrectAttemptInSection: "0", totalQuestionInSection: "3", leftBlankInSection: "3", totalQuestionAttempt: "9" },
    ],
  };
  it("parses questions attempted / total and attempts per section from correct + incorrect", () => {
    const p = parseWheeboxResult(payload);
    expect(p.questionsAttempted).toBe(9);
    expect(p.questionsTotal).toBe(50);
    expect(p.sectionAttempts).toEqual({ Algebra: 3, Logarithms: 0 });
  });
  it("falls back to questions − left blank when correct / incorrect are missing", () => {
    const p = parseWheeboxResult({ SECTIONWISE: [{ sectionName: "CS", markObtainInSection: "1", totalQuestionInSection: "5", leftBlankInSection: "2" }] });
    expect(p.sectionAttempts).toEqual({ CS: 3 });
  });
  it("stores them for the student: 'Questions attempted' + internal _attempts", () => {
    const out = studentMockResult(parseWheeboxResult(payload));
    expect(out["Questions attempted"]).toBe("9 / 50");
    expect(out["_attempts"]).toEqual({ Algebra: 3, Logarithms: 0 });
    expect(out["Score"]).toBe("11 / 200");
  });
  it("leaves the fields out when Wheebox sends no counts", () => {
    const p = parseWheeboxResult({ OVERALL: { obtainMark: "3", maximumMark: "5" }, SECTIONWISE: [{ sectionName: "A", markObtainInSection: "3" }] });
    expect("questionsAttempted" in p || "sectionAttempts" in p).toBe(false);
    expect(Object.keys(studentMockResult(p))).toEqual(["Score", "Sections"]);
  });
});

/**
 * Pulled results. The result API answers { status: "success", result: [ … ] } with one element per attempt, in the
 * same shape the result callback sends (shape seen on the live account, 24 Dec 2026; values here are made up).
 */
describe("pulled results: attempts in a result-API response", () => {
  const attempt = (id: string, start: string, end: string, marks: string) => ({
    OVERALL: {
      "Test Id": "172202", test_start_time: start, test_end_time: end, registration_num: "", comp_code: "1553000",
      totalQuestionAttempted: 50, domainName: "Vsat Dec", percentage: String(Number(marks) / 2), name: "student",
      correctAttempt: "44", leftBlank: "0", maximumMark: "200.0", obtainMark: marks, incorrectAttempt: "6", email: id,
      testName: "Vsat", totalQuestion: "50",
    },
    SECTIONWISE: [
      { sectionName: "English", markObtainInSection: "28.0", maximumMarkInSection: "28.0", correctAttemptInSection: "7", incorrectAttemptInSection: "0", leftBlankInSection: "0", totalQuestionInSection: "7" },
      { sectionName: "Mathematics", markObtainInSection: "80.0", maximumMarkInSection: "100.0", correctAttemptInSection: "21", incorrectAttemptInSection: "4", leftBlankInSection: "0", totalQuestionInSection: "25" },
    ],
  });
  const detailsOnly = { OVERALL: { name: "student", email: "VDM-1", comp_code: "1553000", registration_num: "" } };
  const first = attempt("VDM-1", "2026-12-23 15:06:38", "2026-12-23 15:38:39", "157.0");
  const second = attempt("VDM-1", "2026-12-23 15:43:12", "2026-12-23 15:57:47", "185.0");
  const nextDay = attempt("VDM-1", "2026-12-24 15:02:00", "2026-12-24 16:40:00", "120.0");
  const ok = (...result: unknown[]) => ({ status: "success", result });

  it("returns every submitted attempt, oldest first, whatever order Wheebox sent them in", () => {
    expect(resultAttempts(ok(second, first))).toEqual([first, second]);
  });

  it("an element that only carries the student's details is not an attempt", () => {
    expect(resultAttempts(ok(detailsOnly))).toEqual([]);
    expect(resultAttempts(ok(detailsOnly, first))).toEqual([first]);
  });

  it("with a day, keeps only the attempts that ended on that day (two VSAT dates can share one Wheebox test)", () => {
    expect(resultAttempts(ok(nextDay, second, first), "2026-12-23")).toEqual([first, second]);
    expect(resultAttempts(ok(nextDay, second, first), "2026-12-24")).toEqual([nextDay]);
    expect(resultAttempts(ok(first), "2026-12-25")).toEqual([]);
  });

  it("with a day, an attempt that has no end time is not guessed into that day", () => {
    const noTime = { OVERALL: { "Test Id": "172202", obtainMark: "10.0", maximumMark: "200.0" } };
    expect(resultAttempts(ok(noTime), "2026-12-23")).toEqual([]);
    expect(resultAttempts(ok(noTime))).toEqual([noTime]);
  });

  it("accepts a single result sent without the result[] wrapper", () => {
    expect(resultAttempts({ status: "success", ...first })).toHaveLength(1);
  });

  it("an element without an OVERALL block is not an attempt, even if it carries a verdict or marks", () => {
    expect(resultAttempts(ok({ result: "Pass" }))).toEqual([]);
    expect(resultAttempts(ok({ obtainMark: "10.0", maximumMark: "200.0" }))).toEqual([]);
    expect(resultAttempts({ status: "success", result: "No Record Found" })).toEqual([]);
  });

  it("an error answer, an HTTP failure or junk has no attempts", () => {
    expect(resultAttempts({ error: { errorMessage: "candidateLoginIdNotFound", errorCode: 526 }, status: "error" })).toEqual([]);
    expect(resultAttempts({ status: "error", raw: "<html>", httpStatus: 415 })).toEqual([]);
    expect(resultAttempts({ status: "error", result: [first] })).toEqual([]);
    for (const junk of [null, undefined, "x", 5, [], { result: "nope" }, { result: [null, "a", 3, []] }]) expect(resultAttempts(junk)).toEqual([]);
  });

  it("does not change the response it was given", () => {
    const resp = ok(second, first);
    resultAttempts(resp, "2026-12-23");
    expect(resp.result).toEqual([second, first]);
  });

  describe("pulledWrite: the rows for one attempt", () => {
    const app = { application_id: "VDM-1", lead_id: "cd63605a-9216-4487-898f-97a15cf929ef" };

    it("main VSAT: ledger row + the admin-only exam fields; the stored payload is the attempt itself (callback shape)", () => {
      const w = pulledWrite(app, "172202", false, second);
      expect(w.ledger).toEqual({
        application_id: "VDM-1", lead_id: app.lead_id, wheebox_test_id: "172202", is_mock: false,
        overall_result: null, obtained_marks: 185, max_marks: 200, percentile: 92.5,
        sections: { English: "28.0", Mathematics: "80.0" }, raw: second,
      });
      expect(w.appUpdate).toEqual({
        exam_given: true, exam_overall: null, exam_obtained_marks: 185, exam_max_marks: 200, exam_percentile: 92.5,
        exam_sections: { English: "28.0", Mathematics: "80.0" },
      });
      // what the admin tables read (0172 reads raw->OVERALL at the root)
      expect((w.ledger.raw as { OVERALL: Record<string, unknown> }).OVERALL.test_end_time).toBe("2026-12-23 15:57:47");
      expect(w.appUpdate).not.toHaveProperty("mock_result");
      expect(w.appUpdate).not.toHaveProperty("vps_score");
    });

    it("mock: ledger row + the student-visible mock fields, never the exam fields", () => {
      const w = pulledWrite(app, "167696", true, first);
      expect(w.ledger).toMatchObject({ wheebox_test_id: "167696", is_mock: true, obtained_marks: 157, max_marks: 200, raw: first });
      expect(w.appUpdate).toEqual({
        mock_given: true, mock_result: studentMockResult(parseWheeboxResult(first)), mock_percentile: 78.5,
        mock_sections: { English: "28.0", Mathematics: "80.0" },
      });
      expect(w.appUpdate).not.toHaveProperty("exam_obtained_marks");
    });
  });

  describe("pullFailure: why nothing was stored", () => {
    it("no submitted attempt", () => {
      expect(pullFailure(ok(detailsOnly))).toBe("no result yet");
      expect(pullFailure(ok())).toBe("no result yet");
    });
    it("Wheebox refused the call (HTTP status)", () => {
      expect(pullFailure({ status: "error", raw: "<html>", httpStatus: 415 })).toBe("wheebox http 415");
    });
    it("Wheebox answered with an error message", () => {
      expect(pullFailure({ error: { errorMessage: "candidateLoginIdNotFound", errorCode: 526 }, status: "error" })).toBe("wheebox: candidateLoginIdNotFound");
      expect(pullFailure({ status: "error", message: "no such domain name/test name found" })).toBe("wheebox: no such domain name/test name found");
      expect(pullFailure({ status: "error" })).toBe("wheebox error");
    });
    it("keeps a long message short and is safe on junk", () => {
      expect(pullFailure({ status: "error", message: "x".repeat(500) }).length).toBeLessThanOrEqual(90);
      for (const junk of [null, undefined, "x", 5]) expect(pullFailure(junk)).toBe("wheebox error");
    });
  });
});
