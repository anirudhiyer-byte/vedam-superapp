import { describe, expect, it } from "vitest";
import { respectsOptOut } from "./optout-policy";

describe("optout-policy: an unsubscribe stops marketing mail only (H1)", () => {
  it("never blocks VSAT process emails", () => {
    for (const k of ["vsat_interview_invite", "vsat_interview_rescheduled", "vsat_offer_released", "vsat_confirmation", "vsat_first_half", "VSAT_payment_confirmed"]) {
      expect(respectsOptOut(k)).toBe(false);
    }
  });

  it("never blocks receipts, passes, certificates, confirmations or the person's own query", () => {
    for (const k of ["payment_receipt", "confirmation", "passes", "certificate", "certificates", "winner_certificates", "applicant_query", "test"]) {
      expect(respectsOptOut(k)).toBe(false);
    }
  });

  it("respects the opt-out for campaigns, journeys and any unknown kind", () => {
    for (const k of ["campaign", "journey", "newsletter", "", null, undefined]) {
      expect(respectsOptOut(k)).toBe(true);
    }
  });
});
