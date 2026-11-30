import { describe, expect, it } from "vitest";
import { mockResultForStudent, MOCK_PERCENT_LABEL } from "./mock-result";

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
