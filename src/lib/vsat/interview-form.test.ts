import { describe, expect, it } from "vitest";
import { INTERVIEW_ANSWER_FIELDS, interviewAnswerItems } from "./interview-form";

describe("interviewAnswerItems (drawer: the other answers of a submitted interview)", () => {
  const full = {
    coding_talent: true, cert_asked: false, drop_year: false, previous_jee: "N/A",
    jee_pct: 91.5, jee_maths_pct: null, expected_jee_pct: 95, other_exams: "CUET",
    class12_pct: 0, class11_pct: null, class10_pct: 87.6, financial_reason: "  Father: Shopkeeper  ",
  };

  it("lists all 12 answers, in the form's order, with short labels", () => {
    expect(interviewAnswerItems(full).map(([label]) => label)).toEqual([
      "Possible coding talent", "National-level certificate asked for", "Drop year", "Previous JEE (if drop year)",
      "JEE percentile", "JEE Maths percentile", "Expected JEE percentile", "Other exams",
      "Class 12 %", "Class 11 %", "Class 10 %", "Why (financial capability)",
    ]);
    expect(INTERVIEW_ANSWER_FIELDS).toHaveLength(12);
  });

  it("shows yes / no as Yes / No, numbers as saved (0 stays 0), text trimmed, empty as —", () => {
    expect(Object.fromEntries(interviewAnswerItems(full))).toEqual({
      "Possible coding talent": "Yes", "National-level certificate asked for": "No", "Drop year": "No",
      "Previous JEE (if drop year)": "N/A", "JEE percentile": "91.5", "JEE Maths percentile": "—",
      "Expected JEE percentile": "95", "Other exams": "CUET", "Class 12 %": "0", "Class 11 %": "—",
      "Class 10 %": "87.6", "Why (financial capability)": "Father: Shopkeeper",
    });
  });

  it("still lists every label when the row has none of these answers (old interviews)", () => {
    const items = interviewAnswerItems({});
    expect(items).toHaveLength(12);
    expect(items.every(([, v]) => v === "—")).toBe(true);
  });

  it("never prints odd values: blank text, NaN, objects", () => {
    const items = Object.fromEntries(interviewAnswerItems({ other_exams: "   ", jee_pct: Number.NaN, previous_jee: { x: 1 } }));
    expect(items["Other exams"]).toBe("—");
    expect(items["JEE percentile"]).toBe("—");
    expect(items["Previous JEE (if drop year)"]).toBe("—");
  });
});
