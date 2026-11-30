import { describe, it, expect } from "vitest";
import { extractLaunchUrl, extractAuthToken, isWheeboxOk, parseWheeboxResult, studentMockResult, wheeboxReplySummary } from "./exam";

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

describe("wheeboxReplySummary (admin-only copy of a failed pull's reply)", () => {
  it("keeps a plain error reply readable on one line", () => {
    expect(wheeboxReplySummary({ status: "error", message: "No record\n found" })).toBe('{"status":"error","message":"No record\\n found"}');
  });
  it("hides token / secret / key / password values", () => {
    const s = wheeboxReplySummary({ status: "ok", clientRequestToken: "abc123", accessToken: "x", privateKey: "k", password: "p", nested: { apiKey: "z" } });
    expect(s).not.toMatch(/abc123|"x"|"k"|"p"|"z"/);
    expect(s).toContain("[hidden]");
  });
  it("cuts long replies and says when it is empty", () => {
    expect(wheeboxReplySummary("a".repeat(500), 10)).toBe("aaaaaaaaaa…");
    expect(wheeboxReplySummary({})).toBe("(empty reply)");
    expect(wheeboxReplySummary(null)).toBe("(empty reply)");
    expect(wheeboxReplySummary("")).toBe("(empty reply)");
  });
});
