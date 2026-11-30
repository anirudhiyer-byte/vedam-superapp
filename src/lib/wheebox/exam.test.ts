import { describe, it, expect } from "vitest";
import { extractLaunchUrl, extractAuthToken, isWheeboxOk, parseWheeboxResult, studentMockResult, resultKind, type KnownTests } from "./exam";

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
