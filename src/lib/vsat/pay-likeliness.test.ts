import { describe, expect, it } from "vitest";
import { COUNSELLOR_FEEDBACK, FEEDBACK_LABEL, FEEDBACK_TITLE, feedbackMissing } from "./counselling-form";
import { errorText } from "./pipeline";

describe("Likeliness to pay on production's counsellor form (0227)", () => {
  it("the question, its three answers and the stored values", () => {
    expect(FEEDBACK_TITLE).toBe("Likeliness to pay");
    expect([...COUNSELLOR_FEEDBACK]).toEqual(["likely", "may_or_may_not", "unlikely"]);
    expect(COUNSELLOR_FEEDBACK.map((v) => FEEDBACK_LABEL[v])).toEqual(["High", "Medium", "Low"]);
  });
  it("is required: blank is refused, every listed answer passes", () => {
    expect(feedbackMissing("")).toMatch(/likeliness to pay/i);
    expect(feedbackMissing("   ")).not.toBeNull();
    for (const v of COUNSELLOR_FEEDBACK) expect(feedbackMissing(v)).toBeNull();
  });
  it("the database's refusals read as plain English", () => {
    expect(errorText("FEEDBACK_REQUIRED")).toMatch(/likeliness to pay/i);
    expect(errorText("BAD_VALUE: feedback")).toBe('Please check "Likeliness to pay".');
  });
});
