import { describe, expect, it } from "vitest";
import { couponErrorText, parseQuoteReferral, referralAppliedText } from "./checkout-view";

const R = { code: "REFABCD234", amount: 800, expiresAt: "2026-12-17T07:00:00Z", referrerName: "Riya Sharma", applied: true };

describe("parseQuoteReferral", () => {
  it("keeps a good value", () => expect(parseQuoteReferral(R)).toEqual(R));
  it("odd shapes are no referral", () => {
    for (const v of [null, "x", 5, {}, { ...R, code: "SUMMER500" }, { ...R, amount: 0 }, { ...R, amount: "x" }]) expect(parseQuoteReferral(v)).toBeNull();
  });
  it("bad date → no countdown; blank / long name cleaned; applied only when exactly true", () => {
    const p = parseQuoteReferral({ ...R, expiresAt: "soon", referrerName: "  ", applied: "yes" });
    expect(p).toEqual({ ...R, expiresAt: null, referrerName: null, applied: false });
    expect(parseQuoteReferral({ ...R, referrerName: "A".repeat(80) })!.referrerName).toHaveLength(60);
  });
});

describe("texts", () => {
  it("applied / not better, with the referrer's first name or 'your friend'", () => {
    expect(referralAppliedText(parseQuoteReferral(R)!)).toBe("Referral code from Riya applied — ₹800 off");
    expect(referralAppliedText({ ...parseQuoteReferral(R)!, referrerName: null, applied: false }))
      .toBe("Referral code from your friend is valid, but your current discount is already higher.");
  });
  it("every reason has words; unknown → Invalid code.", () => {
    for (const r of ["not_found", "expired", "inactive", "exhausted", "not_started", "not_yours", "self", "already_paid", "closed", "rate_limited"]) {
      expect(couponErrorText(r)).not.toBe("");
    }
    expect(couponErrorText("not_yours")).toMatch(/someone else/);
    expect(couponErrorText("weird")).toBe("Invalid code.");
    expect(couponErrorText(null)).toBe("Invalid code.");
  });
});
