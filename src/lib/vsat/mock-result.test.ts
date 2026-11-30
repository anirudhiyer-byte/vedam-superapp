import { describe, expect, it } from "vitest";
import { mockResultForStudent, mockSummary, formatMark, MOCK_PERCENT_LABEL } from "./mock-result";

// The stored shape from production on 30 Nov (staff mock, test 167696).
const stored = { Score: "11 / 200", Sections: { Algebra: "6.0", Calculus: "-2.0" }, Percentile: 5.5 };

describe("mockResultForStudent", () => {
  it("shows Wheebox's percentage as \"Percentage\" with a % sign, not \"Percentile\"", () => {
    expect(MOCK_PERCENT_LABEL).toBe("Percentage");
    expect(mockResultForStudent(stored)).toEqual([
      ["Score", "11 / 200"],
      ["Sections", { Algebra: "6.0", Calculus: "-2.0" }],
      ["Percentage", "5.5%"],
    ]);
  });
  it("hides it when the label is set to null, keeping score and sections", () => {
    expect(mockResultForStudent(stored, null)).toEqual([
      ["Score", "11 / 200"],
      ["Sections", { Algebra: "6.0", Calculus: "-2.0" }],
    ]);
  });
  it("shows the value once even if both old and new keys are stored", () => {
    expect(mockResultForStudent({ Percentile: 5.5, Percentage: "5.5" })).toEqual([["Percentage", "5.5%"]]);
  });
  it("leaves a non-numeric value as it is, and handles an empty result", () => {
    expect(mockResultForStudent({ Percentile: "NA" })).toEqual([["Percentage", "NA"]]);
    expect(mockResultForStudent(null)).toEqual([]);
    expect(mockResultForStudent({})).toEqual([]);
  });
  it("other keys are untouched", () => {
    expect(mockResultForStudent({ Result: "Pass", Score: 42 })).toEqual([["Result", "Pass"], ["Score", 42]]);
  });
});

describe("internal keys", () => {
  it("never lists \"_\" keys (e.g. per-section attempts) as rows", () => {
    expect(mockResultForStudent({ Score: "11 / 200", _attempts: { Algebra: 3 } })).toEqual([["Score", "11 / 200"]]);
  });
});

describe("mockSummary", () => {
  // Newer stored shape: questions attempted + per-section attempts.
  const full = {
    Score: "11 / 200", Percentile: 5.5, "Questions attempted": "9 / 50",
    Sections: { Algebra: "6.0", Probability: "4.0", Trigonometry: "3.0", Calculus: "-2.0", Logarithms: "0.0", "Number Theory": "0.0" },
    _attempts: { Algebra: 3, Probability: 2, Trigonometry: 1, Calculus: 3, Logarithms: 0, "Number Theory": 0 },
  };
  it("reads score, percentage, questions and sections attempted", () => {
    const m = mockSummary(full);
    expect(m.score).toEqual({ got: 11, of: 200 });
    expect(m.percent).toBe(5.5);
    expect(m.questions).toEqual({ got: 9, of: 50 });
    expect(m.sectionsAttempted).toBe(4);
    expect(m.sections.filter((s) => s.attempted === false).map((s) => s.name)).toEqual(["Logarithms", "Number Theory"]);
  });
  it("strongest = best attempted section, focus = weakest attempted section", () => {
    const m = mockSummary(full);
    expect(m.strongest).toEqual({ name: "Algebra", mark: 6 });
    expect(m.focus).toEqual({ name: "Calculus", mark: -2 });
  });
  it("counts an attempted section that netted 0 as attempted (attempts, not marks, decide)", () => {
    const m = mockSummary({ Sections: { A: "0.0", B: "2.0" }, _attempts: { A: 2, B: 1 } });
    expect(m.sectionsAttempted).toBe(2);
    expect(m.focus).toEqual({ name: "A", mark: 0 });
  });
  it("older results without counts: no questions / sections-attempted figures, non-zero marks stand in for attempts", () => {
    const m = mockSummary({ Score: "11 / 200", Percentile: 5.5, Sections: { Algebra: "6.0", Calculus: "-2.0", Logarithms: "0.0" } });
    expect(m.questions).toBeNull();
    expect(m.sectionsAttempted).toBeNull();
    expect(m.sections.every((s) => s.attempted === null)).toBe(true);
    expect(m.strongest).toEqual({ name: "Algebra", mark: 6 });
    expect(m.focus).toEqual({ name: "Calculus", mark: -2 });
  });
  it("one attempted section: strongest only, no focus; all negative: focus only", () => {
    expect(mockSummary({ Sections: { A: "3.0", B: "0.0" } })).toMatchObject({ strongest: { name: "A", mark: 3 }, focus: null });
    expect(mockSummary({ Sections: { A: "-1.0", B: "-3.0" } })).toMatchObject({ strongest: null, focus: { name: "B", mark: -3 } });
  });
  it("hides the percentage when the label is null, and handles an empty result", () => {
    expect(mockSummary(full, null).percent).toBeNull();
    expect(mockSummary(null)).toEqual({ score: null, percent: null, questions: null, sections: [], sectionsAttempted: null, strongest: null, focus: null });
  });
});

describe("formatMark", () => {
  it("drops .0, uses a true minus, keeps decimals and non-numbers", () => {
    expect(formatMark("6.0")).toBe("6");
    expect(formatMark("-2.0")).toBe("−2");
    expect(formatMark(4.5)).toBe("4.5");
    expect(formatMark("NA")).toBe("NA");
  });
});
