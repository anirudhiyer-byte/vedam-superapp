import { describe, expect, it } from "vitest";
import { examWindow, timeLeft, istParts, bookByLabel, type OpenDate } from "./exam-window";

// VSAT - 1 on production: 3 Dec 2026, 15:00 IST (09:30Z), clickable 15 min before, 2 hours long.
const d1: OpenDate = { id: "d1", label: "VSAT - 1", examDate: "2026-12-03", startAt: "2026-12-03T09:30:00Z", endAt: "2026-12-03T11:30:00Z", clickableFrom: "2026-12-03T09:15:00Z" };
const booked = { application_stage_1: "slot_selected", exam_date_id: "d1", vsat_slot_datetime_1: "2026-12-03T09:30:00Z" };
const at = (iso: string) => new Date(iso).getTime();

describe("examWindow", () => {
  it("before unlock: upcoming, locked", () => {
    const w = examWindow(booked, [d1], at("2026-12-01T00:00:00Z"));
    expect(w).toMatchObject({ slotSelected: true, upcoming: true, inWindow: false, windowClosed: false });
    expect(w.sel?.label).toBe("VSAT - 1");
  });
  it("opens at clickableFrom (15 min before) and stays open until the end", () => {
    expect(examWindow(booked, [d1], at("2026-12-03T09:14:59Z")).inWindow).toBe(false);
    expect(examWindow(booked, [d1], at("2026-12-03T09:15:00Z")).inWindow).toBe(true);
    expect(examWindow(booked, [d1], at("2026-12-03T11:30:00Z")).inWindow).toBe(true);
  });
  it("closed after the end", () => {
    expect(examWindow(booked, [d1], at("2026-12-03T11:30:01Z"))).toMatchObject({ inWindow: false, windowClosed: true, upcoming: false });
  });
  it("date not in the open list: falls back to the stored start, unlocks at start, 2-hour window", () => {
    const w = examWindow(booked, [], at("2026-12-03T09:20:00Z"));
    expect(w.sel).toBeNull();
    expect(w.inWindow).toBe(false);
    expect(examWindow(booked, [], at("2026-12-03T09:30:00Z")).inWindow).toBe(true);
    expect(examWindow(booked, [], at("2026-12-03T11:30:01Z")).windowClosed).toBe(true);
  });
  it("not booked: nothing open", () => {
    expect(examWindow({ application_stage_1: "applicant" }, [d1], at("2026-12-03T10:00:00Z"))).toMatchObject({ slotSelected: false, inWindow: false, windowClosed: false, upcoming: false });
  });
});

describe("timeLeft", () => {
  it("days, hours, minutes floored; zero once passed", () => {
    expect(timeLeft(at("2026-12-03T09:30:00Z"), at("2026-11-30T20:06:00Z"))).toEqual({ d: 2, h: 13, m: 24 });
    expect(timeLeft(at("2026-12-03T09:30:00Z"), at("2026-12-03T09:29:30Z"))).toEqual({ d: 0, h: 0, m: 0 });
    expect(timeLeft(0, 1)).toEqual({ d: 0, h: 0, m: 0 });
  });
});

describe("istParts", () => {
  it("shows the slot in IST", () => {
    expect(istParts(at("2026-12-03T09:30:00Z"))).toEqual({ mon: "DEC", day: "3", wd: "Thu", weekday: "Thursday", dayMon: "3 Dec", time: "3:00 pm" });
  });
});

describe("bookByLabel", () => {
  it("VSAT - 2: booking closes 22 Dec, 11:59:59 pm IST -> day only", () => {
    expect(bookByLabel("2026-12-22T23:59:59+05:30")).toBe("Book by 22 Dec");
    expect(bookByLabel("2026-12-22T18:29:59Z")).toBe("Book by 22 Dec");
  });
  it("any other time of day shows the time too", () => {
    expect(bookByLabel("2026-12-03T14:00:00+05:30")).toBe("Book by 3 Dec, 2:00 pm");
  });
  it("no cut-off or a bad value: nothing to show", () => {
    expect(bookByLabel(null)).toBeNull();
    expect(bookByLabel(undefined)).toBeNull();
    expect(bookByLabel("")).toBeNull();
    expect(bookByLabel("not a date")).toBeNull();
  });
});
