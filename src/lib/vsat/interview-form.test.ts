import { describe, expect, it } from "vitest";
import { CAMPUS_OPTIONS, INTERVIEW_ANSWER_FIELDS, JEE_RESULT_KEYS, interviewAnswerItems, interviewCampusKey, isJeeZero } from "./interview-form";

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

describe("interviewCampusKey (0210): the same rule as the database's vsat__campus_key", () => {
  it("knows the dashboard values and older texts", () => {
    expect(interviewCampusKey("Ajeenkya DY Patil University — Pune")).toBe("pune");
    expect(interviewCampusKey("Sushant University — Gurugram")).toBe("gurugram");
    expect(interviewCampusKey("Gurugram (Sushant University)")).toBe("gurugram");
    expect(interviewCampusKey("PUNE")).toBe("pune");
  });
  it("treats empty, missing and \"No preference\" as no campus (the form then asks)", () => {
    expect(interviewCampusKey(null)).toBeNull();
    expect(interviewCampusKey(undefined)).toBeNull();
    expect(interviewCampusKey("")).toBeNull();
    expect(interviewCampusKey("No preference")).toBeNull();
  });
  it("does not accept spellings the database does not accept", () => {
    expect(interviewCampusKey("Gurgaon")).toBeNull();
  });
  it("offers exactly the two campuses the database saves", () => {
    expect(CAMPUS_OPTIONS.map((o) => o.value)).toEqual(["pune", "gurugram"]);
  });
});

describe("isJeeZero (0215): 0 is not a JEE result", () => {
  it("only JEE and JEE Maths, only exactly 0", () => {
    expect(JEE_RESULT_KEYS).toEqual(["jee_pct", "jee_maths_pct"]);
    expect(isJeeZero("jee_pct", 0)).toBe(true);
    expect(isJeeZero("jee_maths_pct", 0)).toBe(true);
    expect(isJeeZero("jee_pct", 0.01)).toBe(false);
    expect(isJeeZero("expected_jee_pct", 0)).toBe(false);
    expect(isJeeZero("class12_pct", 0)).toBe(false);
  });
});
