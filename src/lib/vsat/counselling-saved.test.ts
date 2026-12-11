import { describe, expect, it } from "vitest";
import { savedCounsellingAnswers } from "./counselling-saved";

describe("the counsellor's saved answers in the drawer (11 Dec 2026)", () => {
  it("Likeliness to pay shows High / Medium / Low; remarks as written (trimmed)", () => {
    expect(savedCounsellingAnswers({ counsellor_feedback: "likely", counsellor_remarks: "  Parents keen  " }))
      .toEqual([["Likeliness to pay", "High"], ["Counsellor remarks", "Parents keen"]]);
    expect(savedCounsellingAnswers({ counsellor_feedback: "may_or_may_not" })[0][1]).toBe("Medium");
    expect(savedCounsellingAnswers({ counsellor_feedback: "unlikely" })[0][1]).toBe("Low");
  });
  it("not given (saved before 0227, or empty) shows a dash", () => {
    expect(savedCounsellingAnswers({ counsellor_feedback: null, counsellor_remarks: null }))
      .toEqual([["Likeliness to pay", "—"], ["Counsellor remarks", "—"]]);
    expect(savedCounsellingAnswers({ counsellor_remarks: "   " })[1][1]).toBe("—");
  });
});
