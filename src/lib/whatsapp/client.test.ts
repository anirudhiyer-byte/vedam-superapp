import { describe, expect, it } from "vitest";
import { waReceipt } from "./client";

describe("waReceipt", () => {
  it("reads TrustSignal's results[0] (the real response shape)", () => {
    const real = { message: "Request process successfully", results: [{ to: "919952907339", transaction_id: "179724179177464054691995290733999515", cost: 0.85 }], success: true };
    expect(waReceipt(real)).toEqual({ transaction_id: "179724179177464054691995290733999515", cost: 0.85 });
  });

  it("an error response, an empty or odd body gives nulls (never throws)", () => {
    const err = { errors: [{ code: "114", codeMsg: "INVALID_SENDERID", message: "invalid sender id" }], success: false };
    for (const d of [err, {}, null, undefined, "x", 5, { results: [] }, { results: "no" }, { results: [null] }]) {
      expect(waReceipt(d)).toEqual({ transaction_id: null, cost: null });
    }
  });

  it("tolerates a flat body and numeric strings; ignores junk types", () => {
    expect(waReceipt({ transaction_id: "t1", cost: 0.115 })).toEqual({ transaction_id: "t1", cost: 0.115 });
    expect(waReceipt({ results: [{ transaction_id: 12345, cost: "0.85" }] })).toEqual({ transaction_id: "12345", cost: 0.85 });
    expect(waReceipt({ results: [{ transaction_id: "", cost: "abc" }] })).toEqual({ transaction_id: null, cost: null });
    expect(waReceipt({ results: [{ transaction_id: { a: 1 }, cost: " " }] })).toEqual({ transaction_id: null, cost: null });
  });
});
