import { describe, expect, it } from "vitest";
import { pickEventForZoomId, zoomDigits, zoomEventKind, type ZoomEventRef } from "./zoom-webhook";

describe("zoomEventKind", () => {
  it("knows the three meeting events", () => {
    expect(zoomEventKind("meeting.participant_joined")).toEqual({ action: "joined", zType: "meeting" });
    expect(zoomEventKind("meeting.participant_left")).toEqual({ action: "left", zType: "meeting" });
    expect(zoomEventKind("meeting.ended")).toEqual({ action: "ended", zType: "meeting" });
  });

  it("knows the same three events for a webinar", () => {
    expect(zoomEventKind("webinar.participant_joined")).toEqual({ action: "joined", zType: "webinar" });
    expect(zoomEventKind("webinar.participant_left")).toEqual({ action: "left", zType: "webinar" });
    expect(zoomEventKind("webinar.ended")).toEqual({ action: "ended", zType: "webinar" });
  });

  it("gives null for anything else", () => {
    for (const v of ["webinar.started", "meeting.started", "endpoint.url_validation", "WEBINAR.ENDED", " webinar.ended", "", "constructor", "toString", null, undefined, 42, {}, ["webinar.ended"]]) {
      expect(zoomEventKind(v)).toBeNull();
    }
  });
});

describe("zoomDigits", () => {
  it("keeps only the digits of an id written the way Zoom shows it", () => {
    expect(zoomDigits("812 3456 7890")).toBe("81234567890");
    expect(zoomDigits("812-3456-7890")).toBe("81234567890");
    expect(zoomDigits("  81234567890 ")).toBe("81234567890");
    expect(zoomDigits(81234567890)).toBe("81234567890");
  });

  it("gives an empty string for empty, missing or wrong-type values", () => {
    for (const v of ["", "   ", "abc", null, undefined, {}, [], true, NaN]) expect(zoomDigits(v)).toBe("");
  });
});

describe("pickEventForZoomId", () => {
  const now = Date.parse("2026-12-19T11:00:00Z");
  const ev = (id: string, zoom_meeting_id: string | null, starts_at: string | null, zoom_id: string | null = null): ZoomEventRef => ({ id, zoom_meeting_id, zoom_id, starts_at });

  it("matches an id saved with spaces to the digits Zoom sends", () => {
    const events = [ev("a", "899 1111 2222", "2026-11-05T11:30:00Z"), ev("b", "812 3456 7890", "2026-12-19T10:30:00Z")];
    expect(pickEventForZoomId(events, "81234567890", now)).toBe("b");
    expect(pickEventForZoomId(events, 81234567890, now)).toBe("b");
  });

  it("still matches an id saved as plain digits", () => {
    expect(pickEventForZoomId([ev("a", "81234567890", "2026-12-19T10:30:00Z")], "81234567890", now)).toBe("a");
  });

  it("uses zoom_id when zoom_meeting_id is empty (same order as the admin sync)", () => {
    expect(pickEventForZoomId([ev("a", null, "2026-12-19T10:30:00Z", "812 3456 7890")], "81234567890", now)).toBe("a");
    expect(pickEventForZoomId([ev("a", "", "2026-12-19T10:30:00Z", "81234567890")], "81234567890", now)).toBe("a");
  });

  it("does not match a different id, a longer id or a shorter id", () => {
    const events = [ev("a", "812 3456 7890", "2026-12-19T10:30:00Z")];
    expect(pickEventForZoomId(events, "81234567891", now)).toBeNull();
    expect(pickEventForZoomId(events, "8123456789", now)).toBeNull();
    expect(pickEventForZoomId(events, "812345678901", now)).toBeNull();
  });

  it("gives null for an empty id, even when an event has no id saved", () => {
    const events = [ev("a", null, "2026-12-19T10:30:00Z"), ev("b", "", "2026-12-19T10:30:00Z"), ev("c", "abc", "2026-12-19T10:30:00Z")];
    for (const v of ["", "abc", null, undefined, {}]) expect(pickEventForZoomId(events, v, now)).toBeNull();
    expect(pickEventForZoomId([], "81234567890", now)).toBeNull();
  });

  it("when one Zoom id is reused, picks the event that starts closest to now", () => {
    const events = [ev("old", "812 3456 7890", "2026-11-05T11:30:00Z"), ev("today", "81234567890", "2026-12-19T10:30:00Z"), ev("next", "812-3456-7890", "2027-01-09T10:30:00Z")];
    expect(pickEventForZoomId(events, "81234567890", now)).toBe("today");
    expect(pickEventForZoomId(events, "81234567890", Date.parse("2027-01-09T10:00:00Z"))).toBe("next");
  });

  it("an event with no start time loses to one with a start time, but still matches alone", () => {
    expect(pickEventForZoomId([ev("nodate", "81234567890", null), ev("dated", "81234567890", "2026-01-01T00:00:00Z")], "81234567890", now)).toBe("dated");
    expect(pickEventForZoomId([ev("nodate", "81234567890", null)], "81234567890", now)).toBe("nodate");
    expect(pickEventForZoomId([ev("bad", "81234567890", "not a date")], "81234567890", now)).toBe("bad");
  });
});
