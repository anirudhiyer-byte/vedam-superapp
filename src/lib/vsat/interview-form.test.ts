import { describe, expect, it } from "vitest";
import {
  CAMPUS_OPTIONS, CHEATING_OPTIONS, INTERVIEW_ANSWER_FIELDS, NUMBER_QUESTIONS, PART_QUESTIONS, REMARK_MAX, TEXT_QUESTIONS, buildInterviewRequest, emptyInterviewForm,
  JEE_RESULT_KEYS, JEE_ZERO_HINT, interviewAnswerItems, interviewCampusKey,
  type InterviewFormState,
} from "./interview-form";

/** A form with every question answered (as the Google Form requires). */
function filled(): InterviewFormState {
  const f = emptyInterviewForm();
  f.parts = { communication: 4, logic: 3, passion: 5, achievements: 2, why_program: 3 };
  f.remarks = { communication: " Fluent ", logic: "Good guess", passion: "GitHub projects", achievements: "State chess", why_program: "Read about Vedam" };
  f.cheating = "no"; f.coding_talent = "yes"; f.cert_asked = "no"; f.drop_year = "yes";
  f.numbers = {
    jee_pct: { value: "92.45", na: false }, jee_maths_pct: { value: "", na: true }, expected_jee_pct: { value: "", na: true },
    class12_pct: { value: "88", na: false }, class11_pct: { value: "85.5", na: false }, class10_pct: { value: "100", na: false },
  };
  f.text = { previous_jee: "N/A", other_exams: "BITSAT 250", financial_reason: "Father is a salaried engineer", why_accept: "I build things" };
  f.financial = "medium";
  return f;
}

describe("the interview form = sir's Google Form", () => {
  it("has the form's five marked parts in order, each with a remark question", () => {
    expect(PART_QUESTIONS.map((q) => q.key)).toEqual(["communication", "logic", "passion", "achievements", "why_program"]);
    for (const q of PART_QUESTIONS) expect(q.remarkTitle).toMatch(/Remarks$/);
    expect(CHEATING_OPTIONS.map((o) => o.label)).toEqual(["No", "Yes, and hence Reject Straight Away"]);
    expect(NUMBER_QUESTIONS.map((q) => q.key)).toEqual(["jee_pct", "jee_maths_pct", "expected_jee_pct", "class12_pct", "class11_pct", "class10_pct"]);
    expect(TEXT_QUESTIONS.why_accept.title).toBe("Why should Vedam accept your application and what could the batch learn from you?");
  });
});

describe("buildInterviewRequest", () => {
  it("a complete form → the request for vsat_submit_interview (N/A numbers left out, text trimmed)", () => {
    const r = buildInterviewRequest("APP-1", filled());
    expect(r).toEqual({
      ok: true,
      p: {
        application_id: "APP-1",
        communication: 4, logic: 3, passion: 5, achievements: 2, why_program: 3,
        cheating_seen: false, coding_talent: true, cert_asked: false, drop_year: true,
        remarks: { communication: "Fluent", logic: "Good guess", passion: "GitHub projects", achievements: "State chess", why_program: "Read about Vedam" },
        previous_jee: "N/A", jee_pct: 92.45, other_exams: "BITSAT 250", class12_pct: 88, class11_pct: 85.5, class10_pct: 100,
        financial_capability: "medium", financial_reason: "Father is a salaried engineer", why_accept: "I build things",
      },
    });
  });
  it("never sends a verdict: the verdict comes from Interview Evaluation", () => {
    const r = buildInterviewRequest("APP-1", filled());
    expect(r.ok && "interviewer_verdict" in r.p).toBe(false);
  });
  it("cheating Yes → cheating_seen true", () => {
    const f = filled(); f.cheating = "yes";
    const r = buildInterviewRequest("APP-1", f);
    expect(r.ok && r.p.cheating_seen).toBe(true);
  });
  it("an empty form → every question listed, in the form's order", () => {
    const r = buildInterviewRequest("APP-1", emptyInterviewForm());
    expect(r.ok).toBe(false);
    if (r.ok) return;
    expect(r.errors).toEqual([
      "Communication & Behavioral Skills: pick 1 to 5",
      "Behavioural & Communication — Remarks: please write a remark",
      "Guesstimate & Logical Reasoning: pick 1 to 5",
      "Cheating while solving questions: pick an answer",
      "Logical & Reasoning — Remarks: please write a remark",
      "Passion & Motivation for Computer Science: pick 1 to 5",
      "Possible coding talent: pick yes or no",
      "Passion & Motivation for CS — Remarks: please write a remark",
      "Achievements & Extracurricular Activities: pick 1 to 5",
      "National-level certificate: pick yes or no",
      "Achievement & Extracurricular — Remarks: please write a remark",
      "Why This Program?: pick 1 to 5",
      "Why This Program — Remarks: please write a remark",
      "Drop year: pick yes or no",
      "If a drop year was taken, what was the previous year's JEE Mains percentile?: please answer (write N/A if it does not apply)",
      "JEE Mains Percentile: enter a number or tick N/A",
      "JEE Mains Maths Percentile: enter a number or tick N/A",
      "JEE Mains Percentile (Expected): enter a number or tick N/A",
      "Any Other Exam Score (if any): please answer (write N/A if it does not apply)",
      "Class 12th Percentage: enter a number or tick N/A",
      "Class 11th Percentage: enter a number or tick N/A",
      "Class 10th Percentage: enter a number or tick N/A",
      "Financial Capability: pick High, Medium or Low",
      "Why? (Financial explanation): please answer",
      "Why should Vedam accept your application and what could the batch learn from you?: please answer",
    ]);
  });
  it("numbers: 0 to 100 with up to 2 decimals", () => {
    for (const [value, ok] of [["0", true], ["100", true], ["99.99", true], ["100.01", false], ["101", false], ["-1", false],
      ["9.999", false], ["abc", false], ["1e2", false], [" 75 ", true]] as const) {
      const f = filled(); f.numbers.class12_pct = { value, na: false };
      const r = buildInterviewRequest("APP-1", f);
      expect(r.ok, value).toBe(ok);
      if (!r.ok) expect(r.errors).toEqual(["Class 12th Percentage: a number from 0 to 100"]);
    }
  });
  it("JEE and JEE Maths: 0 is refused with the N/A hint (0215); other numbers may be 0", () => {
    const f = filled(); f.numbers.jee_pct = { value: "0", na: false }; f.numbers.jee_maths_pct = { value: "0.00", na: false };
    f.numbers.expected_jee_pct = { value: "0", na: false };
    const r = buildInterviewRequest("APP-1", f);
    expect(r.ok).toBe(false);
    if (!r.ok) expect(r.errors).toEqual([
      `JEE Mains Percentile: ${JEE_ZERO_HINT}`,
      `JEE Mains Maths Percentile: ${JEE_ZERO_HINT}`,
    ]);
    const g = filled(); g.numbers.jee_pct = { value: "", na: true }; g.numbers.jee_maths_pct = { value: "0.01", na: false };
    const s = buildInterviewRequest("APP-1", g);
    expect(s.ok).toBe(true);
    if (s.ok) { expect(s.p.jee_pct).toBeUndefined(); expect(s.p.jee_maths_pct).toBe(0.01); }
    expect(JEE_RESULT_KEYS).toEqual(["jee_pct", "jee_maths_pct"]);
  });
  it("marks must be whole numbers from 1 to 5", () => {
    for (const v of [0, 6, 2.5]) {
      const f = filled(); f.parts.logic = v;
      const r = buildInterviewRequest("APP-1", f);
      expect(r.ok).toBe(false);
      if (!r.ok) expect(r.errors).toEqual(["Guesstimate & Logical Reasoning: pick 1 to 5"]);
    }
  });
  it("blank remarks and over-long answers are refused", () => {
    const f = filled(); f.remarks.passion = "   "; f.remarks.logic = "x".repeat(REMARK_MAX + 1); f.text.why_accept = "y".repeat(TEXT_QUESTIONS.why_accept.max + 1);
    const r = buildInterviewRequest("APP-1", f);
    expect(r.ok).toBe(false);
    if (!r.ok) expect(r.errors).toEqual([
      `Logical & Reasoning — Remarks: ${REMARK_MAX} characters at most`,
      "Passion & Motivation for CS — Remarks: please write a remark",
      `Why should Vedam accept your application and what could the batch learn from you?: ${TEXT_QUESTIONS.why_accept.max} characters at most`,
    ]);
  });
});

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
