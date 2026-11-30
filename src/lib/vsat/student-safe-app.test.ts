import { describe, expect, it } from "vitest";
import { SCORE_PRIVATE, studentSafeApp } from "./student-safe-app";

describe("studentSafeApp", () => {
  const row = {
    application_id: "APP-1", application_stage_1: "slot_selected", exam_given: true, vps_score: 7.5, mock_result: { Score: "11 / 200" },
    exam_overall: "Pass", exam_sections: { Maths: 20 }, exam_obtained_marks: 120, exam_max_marks: 200, exam_percentile: 60,
    vsat_score_lr_1: 30, vsat_score_maths_1: 40, vsat_score_cs_1: 50, vsat_percentile_1: 88, vsat_score_lr_2: 1, vsat_percentile_2: 2,
  };
  it("drops every raw-mark column", () => {
    const safe = studentSafeApp(row)!;
    for (const k of SCORE_PRIVATE) expect(k in safe).toBe(false);
  });
  it("keeps what the dashboard needs (stage, exam_given, VPS, mock result)", () => {
    expect(studentSafeApp(row)).toEqual({ application_id: "APP-1", application_stage_1: "slot_selected", exam_given: true, vps_score: 7.5, mock_result: { Score: "11 / 200" } });
  });
  it("does not change the input row, and passes null through", () => {
    studentSafeApp(row);
    expect(row.exam_obtained_marks).toBe(120);
    expect(studentSafeApp(null)).toBeNull();
    expect(studentSafeApp(undefined)).toBeNull();
  });
});

describe("studentSafeApp — interview scores and staff notes", () => {
  it("drops the interview panel averages and staff remarks, keeps the interview verdict", () => {
    const row = { interview_result_1: "selected", interview_weighted_avg_1: 7.8, interview_weighted_avg_2: 6.1, remarks: "called twice, keen", engagement_remark: "hot lead" };
    expect(studentSafeApp(row)).toEqual({ interview_result_1: "selected" });
  });
});
