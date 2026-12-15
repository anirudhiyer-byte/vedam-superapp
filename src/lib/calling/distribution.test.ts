import { describe, expect, it } from "vitest";
import {
  ALERT_WHY, CAPACITY_MAX, CAPACITY_MIN, adminError, alertWhy, callbackWarning, importSummary, parseCapacity, rateLabel,
  shiftError,
} from "./distribution";

describe("parseCapacity matches calling_caller_set (0245)", () => {
  it("blank = the default (null)", () => {
    expect(parseCapacity("")).toEqual({ ok: true, value: null });
    expect(parseCapacity("   ")).toEqual({ ok: true, value: null });
  });
  it("accepts whole numbers 1..2000", () => {
    expect(CAPACITY_MIN).toBe(1);
    expect(CAPACITY_MAX).toBe(2000);
    expect(parseCapacity("1")).toEqual({ ok: true, value: 1 });
    expect(parseCapacity(" 150 ")).toEqual({ ok: true, value: 150 });
    expect(parseCapacity("2000")).toEqual({ ok: true, value: 2000 });
  });
  it("refuses 0, too big, decimals, signs and text", () => {
    for (const v of ["0", "2001", "12.5", "-3", "+3", "1e3", "abc", "10000"]) expect(parseCapacity(v)).toEqual({ ok: false });
  });
});

describe("messages", () => {
  it("shift errors", () => {
    expect(shiftError("off")).toBe("Shifts are switched off.");
    expect(shiftError("inactive")).toMatch(/paused/);
    expect(shiftError("outside_hours")).toBe("Outside calling hours.");
    expect(shiftError("outside_hours", "2026-12-16T03:30:00Z")).toBe("Outside calling hours. Opens 16 Dec, 9:00 am.");
    expect(shiftError("weird")).toBe("Something went wrong. Try again.");
  });
  it("admin errors", () => {
    expect(adminError("not_a_caller")).toBe("That person is not a caller.");
    expect(adminError("same_caller")).toBe("Pick two different callers.");
    expect(adminError(undefined)).toBe("Something went wrong. Try again.");
  });
  it("callback warning counts", () => {
    expect(callbackWarning(1, 1)).toMatch(/^1 lead will move; 1 has a callback promised/);
    expect(callbackWarning(5, 2)).toMatch(/^5 leads will move; 2 have callbacks promised/);
  });
  it("import summary", () => {
    expect(importSummary({ inserted: 12, linked: 3, skipped: 2, assigned: 0 })).toBe("Imported 12 · linked to Vedam One 3 · skipped 2");
    expect(importSummary({ inserted: 3, linked: 1, skipped: 2, assigned: 3 })).toBe("Imported 3 · linked to Vedam One 1 · skipped 2 · assigned 3");
    expect(importSummary({})).toBe("Imported 0 · linked to Vedam One 0 · skipped 0");
  });
  it("alert reasons cover the job's whys", () => {
    expect(Object.keys(ALERT_WHY).sort()).toEqual(["grace", "no_owner", "owner_inactive", "sla", "sla_no_target"]);
    expect(alertWhy("sla_no_target")).toBe("Not called in time · no free caller");
    expect(alertWhy(null)).toBe("Alert");
  });
  it("connect rate label", () => {
    expect(rateLabel(62.5)).toBe("62.5%");
    expect(rateLabel("40")).toBe("40%");
    expect(rateLabel(null)).toBe("—");
    expect(rateLabel("x")).toBe("—");
  });
});
