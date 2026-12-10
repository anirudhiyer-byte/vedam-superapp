import { describe, expect, it } from "vitest";
import {
  OVERRIDE_NUMBER_ERROR, OVERRIDE_REASON_ERROR, OVERRIDE_REASON_LONG_ERROR, OVERRIDE_REASON_MAX,
  overrideDiffers, overrideFields, parseGivenPct, savedText,
} from "./counselling-override";

describe("parseGivenPct", () => {
  it("whole numbers from 0 to 100 only", () => {
    for (const [v, n] of [["0", 0], ["60", 60], [" 100 ", 100], ["101", null], ["52.5", null], ["-5", null], ["", null], ["abc", null], ["1e2", null]] as const) {
      expect(parseGivenPct(v), v).toBe(n);
    }
  });
});

describe("overrideFields", () => {
  it("empty → no extra fields (the system's % is saved, as before)", () => {
    expect(overrideFields(20, "  ", "")).toEqual({ ok: true, fields: {} });
  });
  it("the system's % typed again → no reason needed", () => {
    expect(overrideFields(20, "20", "")).toEqual({ ok: true, fields: { actual_pct: 20 } });
  });
  it("a different % needs a reason of 3 to 500 characters (trimmed)", () => {
    expect(overrideFields(20, "60", "")).toEqual({ ok: false, error: OVERRIDE_REASON_ERROR });
    expect(overrideFields(20, "60", "  ok ")).toEqual({ ok: false, error: OVERRIDE_REASON_ERROR });
    expect(overrideFields(20, "60", "x".repeat(OVERRIDE_REASON_MAX + 1))).toEqual({ ok: false, error: OVERRIDE_REASON_LONG_ERROR });
    expect(overrideFields(20, "60", "  JEE was typed as 0  ")).toEqual({ ok: true, fields: { actual_pct: 60, actual_reason: "JEE was typed as 0" } });
  });
  it("a bad number is refused before anything else", () => {
    for (const v of ["52.5", "101", "-1", "abc"]) expect(overrideFields(20, v, "a reason")).toEqual({ ok: false, error: OVERRIDE_NUMBER_ERROR });
  });
});

describe("overrideDiffers", () => {
  it("only a valid % that differs from the system's shows the reason box", () => {
    expect(overrideDiffers(20, "")).toBe(false);
    expect(overrideDiffers(20, "20")).toBe(false);
    expect(overrideDiffers(20, "2")).toBe(true);
    expect(overrideDiffers(20, "200")).toBe(false);
  });
});

describe("savedText", () => {
  it("shows the system % only when it was overridden", () => {
    expect(savedText({ actual_pct: 60, calculated_pct: 20, overridden: true })).toBe("Saved ✓ Scholarship 60% (system 20%) → Counselled ✓");
    expect(savedText({ actual_pct: 20, calculated_pct: 20, overridden: false })).toBe("Saved ✓ Scholarship 20% → Counselled ✓");
  });
});
