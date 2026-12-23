import { describe, expect, it } from "vitest";
import {
  CALL_LOG_PAGE, EMPTY_FILTERS, callLogError, callLogParams, callStatusLabel, callStatusTone, callTime, checkCallLogFilters, isDay,
  istDay, mergeRows, resultLabel, safeRecordingUrl, talkTime, talkTotal, type CallLogFilters, type CallLogRow,
} from "./call-log";

const CALLER = "5bb9d15c-6e8e-40ca-985b-e3db52e97ff2";
const f = (over: Partial<CallLogFilters> = {}): CallLogFilters => ({ ...EMPTY_FILTERS, ...over });
const row = (id: string): CallLogRow => ({
  id, at: "2026-12-22T09:00:00+00:00", lead_id: null, student: null, phone: null, caller_id: null, caller: null,
  direction: "outbound", status: "completed", talk_sec: 10, recording_url: null, result: null, reason: null, note: null, result_at: null,
});

describe("callStatusLabel / callStatusTone", () => {
  it("names the statuses the way the owner asked", () => {
    expect(callStatusLabel("completed")).toBe("Answered");
    expect(callStatusLabel("answered")).toBe("Answered");
    expect(callStatusLabel("missed")).toBe("Not answered");
    expect(callStatusLabel("initiated")).toBe("No report yet");
  });
  it("shows any other status as it is, and a dash for none", () => {
    expect(callStatusLabel("failed")).toBe("Failed");
    expect(callStatusLabel("")).toBe("—");
    expect(callStatusLabel(null)).toBe("—");
    expect(callStatusLabel(undefined)).toBe("—");
  });
  it("gives each status a tone", () => {
    expect(callStatusTone("completed")).toBe("ok");
    expect(callStatusTone("answered")).toBe("ok");
    expect(callStatusTone("missed")).toBe("no");
    expect(callStatusTone("initiated")).toBe("wait");
    expect(callStatusTone("ringing")).toBe("wait");
    expect(callStatusTone(null)).toBe("wait");
  });
});

describe("talkTime / talkTotal", () => {
  it("formats one call", () => {
    expect(talkTime(45)).toBe("45 s");
    expect(talkTime(60)).toBe("1 min 00 s");
    expect(talkTime(125)).toBe("2 min 05 s");
    expect(talkTime(3780)).toBe("1 h 03 min");
    expect(talkTime(41.9)).toBe("41 s");
  });
  it("shows a dash for nothing, zero, negative or a non-number", () => {
    expect(talkTime(null)).toBe("—");
    expect(talkTime(undefined)).toBe("—");
    expect(talkTime(0)).toBe("—");
    expect(talkTime(-5)).toBe("—");
    expect(talkTime(Number.NaN)).toBe("—");
    expect(talkTime("90" as unknown as number)).toBe("—");
  });
  it("formats the total, always with a value", () => {
    expect(talkTotal(0)).toBe("0 min");
    expect(talkTotal(null)).toBe("0 min");
    expect(talkTotal(59)).toBe("0 min");
    expect(talkTotal(2280)).toBe("38 min");
    expect(talkTotal(43500)).toBe("12 h 05 min");
    expect(talkTotal(-1)).toBe("0 min");
  });
});

describe("resultLabel", () => {
  it("says Not saved when the caller saved nothing", () => {
    expect(resultLabel(null)).toBe("Not saved");
    expect(resultLabel(undefined)).toBe("Not saved");
    expect(resultLabel("")).toBe("Not saved");
  });
  it("uses the Next Lead labels, with the reason for not interested", () => {
    expect(resultLabel("connected")).toBe("Connected");
    expect(resultLabel("dnd")).toBe("Do not call (DND)");
    expect(resultLabel("not_interested", "fees")).toBe("Not interested · Fees");
    expect(resultLabel("connected", null)).toBe("Connected");
  });
  it("shows an unknown result or reason as it is", () => {
    expect(resultLabel("something_new")).toBe("something_new");
    expect(resultLabel("not_interested", "weather")).toBe("Not interested · weather");
  });
});

describe("safeRecordingUrl", () => {
  it("accepts only our own recording route with a safe file name", () => {
    expect(safeRecordingUrl("/api/calling/recording/157018440105699392452463833_1111113.mp3")).toBe("/api/calling/recording/157018440105699392452463833_1111113.mp3");
    expect(safeRecordingUrl("/api/calling/recording/ok-1_2.mp3")).toBe("/api/calling/recording/ok-1_2.mp3");
  });
  it("refuses everything else", () => {
    for (const bad of [
      null, undefined, "", "https://evil.example/a.mp3", "//evil.example/a.mp3", "javascript:alert(1)",
      "/api/calling/recording/", "/api/calling/recording/../../secret", "/api/calling/recording/a.mp3?x=1",
      "/api/calling/recording/a b.mp3", "/api/other/recording/a.mp3", `/api/calling/recording/${"a".repeat(129)}`,
      42 as unknown as string,
    ]) expect(safeRecordingUrl(bad)).toBeNull();
  });
});

describe("isDay / istDay", () => {
  it("accepts real days only", () => {
    expect(isDay("2026-12-22")).toBe(true);
    expect(isDay("2024-02-29")).toBe(true);
    expect(isDay("2026-02-30")).toBe(false);
    expect(isDay("2026-13-01")).toBe(false);
    expect(isDay("22-12-2026")).toBe(false);
    expect(isDay("2026-12-22T00:00")).toBe(false);
    expect(isDay("")).toBe(false);
  });
  it("gives the IST day, which is ahead of UTC late in the evening", () => {
    expect(istDay(0, new Date("2026-12-22T18:29:59Z"))).toBe("2026-12-22");
    expect(istDay(0, new Date("2026-12-22T18:30:00Z"))).toBe("2026-12-23");
    expect(istDay(6, new Date("2026-12-22T18:30:00Z"))).toBe("2026-12-17");
    expect(istDay(1, new Date("2026-01-01T00:00:00Z"))).toBe("2025-12-31");
  });
});

describe("callTime", () => {
  it("shows IST with the year", () => {
    expect(callTime("2026-12-22T08:58:35Z")).toMatch(/^22 Dec 2026, 2:28\s?pm$/i);
    expect(callTime("2026-12-31T18:45:00Z")).toMatch(/^1 Jan 2027, 12:15\s?am$/i);
  });
  it("shows a dash for nothing or a bad value", () => {
    expect(callTime(null)).toBe("—");
    expect(callTime("")).toBe("—");
    expect(callTime("not a date")).toBe("—");
  });
});

describe("checkCallLogFilters", () => {
  it("lets empty and valid filters through", () => {
    expect(checkCallLogFilters(f())).toBeNull();
    expect(checkCallLogFilters(f({ from: "2026-12-01", to: "2026-12-22", caller: CALLER, answered: "yes", search: "Asha" }))).toBeNull();
    expect(checkCallLogFilters(f({ from: "2026-12-22", to: "2026-12-22" }))).toBeNull();
  });
  it("stops bad dates, a reversed range, a bad caller and a long search", () => {
    expect(checkCallLogFilters(f({ from: "2026-02-30" }))).toBe("Enter a valid start date.");
    expect(checkCallLogFilters(f({ to: "tomorrow" }))).toBe("Enter a valid end date.");
    expect(checkCallLogFilters(f({ from: "2026-12-22", to: "2026-12-01" }))).toBe("The start date is after the end date.");
    expect(checkCallLogFilters(f({ caller: "not-a-uuid" }))).toBe("Pick a caller from the list.");
    expect(checkCallLogFilters(f({ search: "x".repeat(101) }))).toBe("Search can be at most 100 characters.");
    expect(checkCallLogFilters(f({ search: ` ${"x".repeat(100)} ` }))).toBeNull();
  });
});

describe("callLogParams", () => {
  it("sends only the page size when nothing is filtered", () => {
    expect(callLogParams(f())).toEqual({ limit: CALL_LOG_PAGE });
  });
  it("sends each filter that is set, trimmed, and the cursor", () => {
    expect(callLogParams(f({ from: "2026-12-01", to: "2026-12-22", caller: CALLER, answered: "no", search: "  98765 " }),
      { at: "2026-12-22T09:00:00.123456+00:00", id: CALLER }, 100)).toEqual({
      limit: 100, from: "2026-12-01", to: "2026-12-22", caller: CALLER, answered: "no", search: "98765",
      cursor: { at: "2026-12-22T09:00:00.123456+00:00", id: CALLER },
    });
  });
  it("never sends an empty search, an unknown answered value or extra cursor fields", () => {
    expect(callLogParams(f({ search: "   ", answered: "maybe" as "" }))).toEqual({ limit: CALL_LOG_PAGE });
    const p = callLogParams(f(), { at: "t", id: "i", extra: 1 } as unknown as { at: string; id: string });
    expect(p.cursor).toEqual({ at: "t", id: "i" });
    expect(callLogParams(f(), null)).toEqual({ limit: CALL_LOG_PAGE });
  });
});

describe("callLogError", () => {
  it("has a plain message for each code", () => {
    expect(callLogError("forbidden")).toBe("Only admins can see the call log.");
    expect(callLogError("invalid_value", "from")).toBe("The start date is not valid. Change it and try again.");
    expect(callLogError("invalid_value", "nope")).toBe("The filter is not valid. Change it and try again.");
    expect(callLogError("unknown_key", "x")).toBe("That request was not accepted. Refresh the page and try again.");
    expect(callLogError(null)).toBe("Couldn't load the call log. Try again.");
    expect(callLogError("whatever")).toBe("Couldn't load the call log. Try again.");
  });
});

describe("mergeRows", () => {
  it("adds the next page and never shows one call twice", () => {
    const a = [row("1"), row("2")];
    expect(mergeRows(a, [row("3")]).map((r) => r.id)).toEqual(["1", "2", "3"]);
    expect(mergeRows(a, [row("2"), row("3")]).map((r) => r.id)).toEqual(["1", "2", "3"]);
    expect(mergeRows([], [])).toEqual([]);
    expect(a.map((r) => r.id)).toEqual(["1", "2"]);
  });
});
