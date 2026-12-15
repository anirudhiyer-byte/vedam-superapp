import { describe, expect, it } from "vitest";
import {
  QUEUE_SETTING_FIELDS, QUEUE_SETTING_KEYS, STAGE_KIND_LABEL, checkQueueSettings, parseHHMM, queueSettingsError, toDraft,
  type QueueSettingsDraft,
} from "./queue-settings";

const SAVED: QueueSettingsDraft = toDraft({
  lease_min: 20, sla_min: 10, callback_grace_min: 120, max_attempts: 6, retry_gap_min: 120,
  fresh_quota: 5, caller_capacity: 150, hours_start: "09:00", hours_end: "21:00",
});

describe("queue settings fields", () => {
  it("has the nine settings the database accepts, once each", () => {
    expect([...QUEUE_SETTING_KEYS].sort()).toEqual(
      ["caller_capacity", "callback_grace_min", "fresh_quota", "hours_end", "hours_start", "lease_min", "max_attempts", "retry_gap_min", "sla_min"].sort(),
    );
  });
  it("uses the same ranges as the calling_settings CHECKs (0241)", () => {
    const r = Object.fromEntries(QUEUE_SETTING_FIELDS.map((f) => [f.key, [f.min, f.max]]));
    expect(r).toEqual({
      lease_min: [1, 240], sla_min: [1, 240], callback_grace_min: [0, 1440], max_attempts: [1, 20], retry_gap_min: [5, 10080],
      fresh_quota: [1, 50], caller_capacity: [1, 2000], hours_start: ["06:00", "23:00"], hours_end: ["06:00", "23:00"],
    });
  });
});

describe("parseHHMM", () => {
  it("accepts 24-hour HH:MM and pads the hour", () => {
    expect(parseHHMM("09:30")).toBe("09:30");
    expect(parseHHMM(" 9:05 ")).toBe("09:05");
    expect(parseHHMM("23:59")).toBe("23:59");
  });
  it("refuses anything else", () => {
    for (const v of ["24:00", "9", "9:5", "09:60", "9.30", "", "ab:cd", "09:30:00"]) expect(parseHHMM(v)).toBeNull();
  });
});

describe("toDraft", () => {
  it("turns saved values into strings and missing ones into empty strings", () => {
    expect(SAVED.lease_min).toBe("20");
    expect(SAVED.hours_start).toBe("09:00");
    expect(toDraft(null).lease_min).toBe("");
    expect(toDraft({ updated_at: "x" }).hours_end).toBe("");
  });
});

describe("checkQueueSettings", () => {
  it("nothing changed → ok with an empty request", () => {
    expect(checkQueueSettings({ ...SAVED }, SAVED)).toEqual({ ok: true, patch: {} });
  });
  it("sends only changed fields, numbers as numbers, times padded", () => {
    expect(checkQueueSettings({ ...SAVED, lease_min: " 30 ", hours_start: "9:30" }, SAVED))
      .toEqual({ ok: true, patch: { lease_min: 30, hours_start: "09:30" } });
  });
  it("refuses decimals, negatives, blanks and words", () => {
    for (const v of ["12.5", "-5", "", "ten", "1e3"]) {
      const r = checkQueueSettings({ ...SAVED, lease_min: v }, SAVED);
      expect(r.ok).toBe(false);
      if (!r.ok) expect(r.errors.lease_min).toBe("Enter a whole number.");
    }
  });
  it("refuses values outside the range, at both ends", () => {
    const low = checkQueueSettings({ ...SAVED, lease_min: "0" }, SAVED);
    const high = checkQueueSettings({ ...SAVED, retry_gap_min: "10081" }, SAVED);
    expect(low.ok || high.ok).toBe(false);
    if (!low.ok) expect(low.errors.lease_min).toBe("Between 1 and 240.");
    if (!high.ok) expect(high.errors.retry_gap_min).toBe("Between 5 and 10080.");
  });
  it("accepts the range edges", () => {
    expect(checkQueueSettings({ ...SAVED, callback_grace_min: "0", caller_capacity: "2000" }, SAVED).ok).toBe(true);
  });
  it("refuses a bad time and a time outside 06:00–23:00", () => {
    const bad = checkQueueSettings({ ...SAVED, hours_end: "25:00" }, SAVED);
    const early = checkQueueSettings({ ...SAVED, hours_start: "05:30" }, SAVED);
    if (!bad.ok) expect(bad.errors.hours_end).toBe("Use HH:MM, e.g. 09:30."); else throw new Error("expected refusal");
    if (!early.ok) expect(early.errors.hours_start).toBe("Between 06:00 and 23:00."); else throw new Error("expected refusal");
  });
  it("refuses a start time that is not before the end time, even when only one side changed", () => {
    const r = checkQueueSettings({ ...SAVED, hours_start: "21:00" }, SAVED);
    if (!r.ok) expect(r.errors.hours_end).toBe("Must be after the start time."); else throw new Error("expected refusal");
  });
  it("reports every bad field at once", () => {
    const r = checkQueueSettings({ ...SAVED, lease_min: "x", fresh_quota: "99" }, SAVED);
    if (!r.ok) expect(Object.keys(r.errors).sort()).toEqual(["fresh_quota", "lease_min"]); else throw new Error("expected refusal");
  });
});

describe("queueSettingsError", () => {
  it("maps every save error code to words", () => {
    expect(queueSettingsError("unknown_key", "colour")).toBe('Unknown setting "colour".');
    expect(queueSettingsError("invalid_value", "lease_min")).toBe("Invalid value for lease_min.");
    expect(queueSettingsError("out_of_range")).toMatch(/out of range/);
    expect(queueSettingsError("bad_request")).toBe("Bad request.");
    expect(queueSettingsError(undefined)).toBe("Couldn't save the settings.");
  });
});

describe("STAGE_KIND_LABEL", () => {
  it("names the four rule kinds", () => {
    expect(STAGE_KIND_LABEL).toEqual({ hot: "Hot", fresh: "Fresh", wait: "Waiting", closed: "Closed" });
  });
});
