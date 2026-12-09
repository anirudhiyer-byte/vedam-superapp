import { describe, expect, it } from "vitest";
import { examSectionRows, sectionMarksText, toExamDetail } from "./exam-detail";

describe("sectionMarksText (0212)", () => {
  it("shows marks out of the section maximum, as whole numbers when they are", () => {
    expect(sectionMarksText("19.0", "40.0")).toBe("19 / 40");
    expect(sectionMarksText(12, "40")).toBe("12 / 40");
    expect(sectionMarksText("7.5", 10)).toBe("7.5 / 10");
    expect(sectionMarksText("0.0", "5.0")).toBe("0 / 5");
  });
  it("shows only the marks when the maximum is unknown, and — when there are no marks", () => {
    expect(sectionMarksText("19", null)).toBe("19");
    expect(sectionMarksText("19", "n/a")).toBe("19");
    expect(sectionMarksText(null, "40")).toBe("—");
    expect(sectionMarksText("", "40")).toBe("—");
    expect(sectionMarksText({ x: 1 }, "40")).toBe("—");
  });
});

describe("toExamDetail (0212)", () => {
  it("keeps a well-formed answer", () => {
    expect(toExamDetail({ time_taken: "01:12:30", sections: [{ name: "Maths", marks: "19.0", max: "40.0" }] }))
      .toEqual({ time_taken: "01:12:30", sections: [{ name: "Maths", marks: "19.0", max: "40.0" }] });
  });
  it("turns anything unexpected into null or an empty list, never throws", () => {
    expect(toExamDetail(null)).toBeNull();
    expect(toExamDetail("x")).toBeNull();
    expect(toExamDetail([])).toBeNull();
    expect(toExamDetail({ time_taken: "", sections: "no" })).toEqual({ time_taken: null, sections: [] });
    expect(toExamDetail({ time_taken: 5, sections: [null, { marks: 1 }, { name: "CS", marks: 2, max: 5 }] }))
      .toEqual({ time_taken: null, sections: [{ name: "CS", marks: 2, max: 5 }] });
  });
});

describe("examSectionRows (0212)", () => {
  it("uses the detail: the exam's order, with maximums", () => {
    const d = toExamDetail({ time_taken: null, sections: [
      { name: "Logical Reasoning", marks: "17.0", max: "20.0" }, { name: "Maths", marks: "19.0", max: "40.0" },
      { name: "Computer Science", marks: 12, max: "40.0" }] });
    expect(examSectionRows(d, { Maths: "1" })).toEqual([["Logical Reasoning", "17 / 20"], ["Maths", "19 / 40"], ["Computer Science", "12 / 40"]]);
  });
  it("falls back to the saved marks (no maximums) when the detail is missing or empty", () => {
    expect(examSectionRows(null, { Maths: "19.0", CS: 12 })).toEqual([["Maths", "19"], ["CS", "12"]]);
    expect(examSectionRows({ time_taken: null, sections: [] }, { Maths: 7 })).toEqual([["Maths", "7"]]);
  });
  it("shows nothing when there are no sections at all, and each name only once", () => {
    expect(examSectionRows(null, null)).toEqual([]);
    expect(examSectionRows(null, [])).toEqual([]);
    expect(examSectionRows({ time_taken: null, sections: [{ name: "A", marks: 1, max: 2 }, { name: "A ", marks: 3, max: 4 }, { name: " ", marks: 1, max: 1 }] }, null))
      .toEqual([["A", "1 / 2"]]);
  });
});
