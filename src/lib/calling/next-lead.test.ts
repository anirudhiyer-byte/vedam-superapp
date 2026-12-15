import { describe, expect, it } from "vitest";
import {
  CALLBACK_LIMIT, NOT_INTERESTED_REASONS, NOTE_MAX, OUTCOMES, checkDisposition, formatIst, istLocalToIso, levelLabel,
  nextLeadError, sourceLabel, sourceLine, toIstLocal, type DispositionDraft,
} from "./next-lead";

const NOW = new Date("2026-12-15T10:00:00Z"); // 15:30 IST
const draft = (d: Partial<DispositionDraft>): DispositionDraft => ({ outcome: "", reason: "", callbackLocal: "", note: "", ...d });

describe("lists match calling_dispose (0243)", () => {
  it("has the seven outcomes the database accepts", () => {
    expect(OUTCOMES.map((o) => o.value).sort()).toEqual(
      ["callback", "connected", "dnd", "interested", "not_connected", "not_interested", "wrong_number"],
    );
  });
  it("has the five not-interested reasons", () => {
    expect(NOT_INTERESTED_REASONS.map((r) => r.value).sort()).toEqual(["fees", "jee", "location", "other", "parents"]);
  });
  it("note max 1000, callback limit 4", () => {
    expect(NOTE_MAX).toBe(1000);
    expect(CALLBACK_LIMIT).toBe(4);
  });
});

describe("IST helpers", () => {
  it("reads a datetime-local value as IST", () => {
    expect(istLocalToIso("2026-12-15T17:30")).toBe("2026-12-15T17:30:00+05:30");
    expect(new Date(istLocalToIso("2026-12-15T17:30")!).toISOString()).toBe("2026-12-15T12:00:00.000Z");
  });
  it("refuses bad or impossible dates", () => {
    expect(istLocalToIso("")).toBeNull();
    expect(istLocalToIso("2026-02-30T10:00")).toBeNull();
    expect(istLocalToIso("2026-12-15T24:00")).toBeNull();
    expect(istLocalToIso("15/12/2026 10:00")).toBeNull();
  });
  it("toIstLocal round-trips", () => {
    expect(toIstLocal(NOW)).toBe("2026-12-15T15:30");
    expect(istLocalToIso(toIstLocal(NOW))).toBe("2026-12-15T15:30:00+05:30");
    expect(toIstLocal(new Date("2026-12-31T20:00:00Z"))).toBe("2027-01-01T01:30");
  });
  it("formatIst shows IST and tolerates bad input", () => {
    expect(formatIst("2026-12-15T12:00:00Z")).toMatch(/15 Dec.*5:30\s?pm/i);
    expect(formatIst(null)).toBe("");
    expect(formatIst("nope")).toBe("");
  });
});

describe("checkDisposition", () => {
  it("needs an outcome", () => {
    const r = checkDisposition("L", draft({}), NOW);
    expect(r.ok).toBe(false);
    if (!r.ok) expect(Object.keys(r.errors)).toEqual(["outcome"]);
    expect(checkDisposition("L", draft({ outcome: "maybe" }), NOW).ok).toBe(false);
  });
  it("connected → just lead and outcome; reason and callback are not sent", () => {
    expect(checkDisposition("L", draft({ outcome: "connected", reason: "fees", callbackLocal: "2026-12-15T17:00" }), NOW))
      .toEqual({ ok: true, request: { lead_id: "L", outcome: "connected" } });
  });
  it("not interested needs a known reason", () => {
    expect(checkDisposition("L", draft({ outcome: "not_interested" }), NOW).ok).toBe(false);
    expect(checkDisposition("L", draft({ outcome: "not_interested", reason: "money" }), NOW).ok).toBe(false);
    expect(checkDisposition("L", draft({ outcome: "not_interested", reason: "fees" }), NOW))
      .toEqual({ ok: true, request: { lead_id: "L", outcome: "not_interested", reason: "fees" } });
  });
  it("callback needs a future time", () => {
    expect(checkDisposition("L", draft({ outcome: "callback" }), NOW).ok).toBe(false);
    const past = checkDisposition("L", draft({ outcome: "callback", callbackLocal: "2026-12-15T15:30" }), NOW);
    expect(past.ok).toBe(false);
    if (!past.ok) expect(past.errors.callback_at).toMatch(/past/);
    expect(checkDisposition("L", draft({ outcome: "callback", callbackLocal: "2026-12-15T17:00", note: "  after class " }), NOW))
      .toEqual({ ok: true, request: { lead_id: "L", outcome: "callback", callback_at: "2026-12-15T17:00:00+05:30", note: "after class" } });
  });
  it("interested: callback optional", () => {
    expect(checkDisposition("L", draft({ outcome: "interested" }), NOW))
      .toEqual({ ok: true, request: { lead_id: "L", outcome: "interested" } });
    expect(checkDisposition("L", draft({ outcome: "interested", callbackLocal: "2026-12-16T10:00" }), NOW))
      .toEqual({ ok: true, request: { lead_id: "L", outcome: "interested", callback_at: "2026-12-16T10:00:00+05:30" } });
  });
  it("note longer than 1000 is refused", () => {
    const r = checkDisposition("L", draft({ outcome: "connected", note: "x".repeat(1001) }), NOW);
    expect(r.ok).toBe(false);
    expect(checkDisposition("L", draft({ outcome: "connected", note: "x".repeat(1000) }), NOW).ok).toBe(true);
  });
});

describe("source display (never stored)", () => {
  it("normalises case and separators", () => {
    expect(sourceLabel("GOOGLE")).toBe("Google");
    expect(sourceLabel(" google_ads ")).toBe("Google Ads");
    expect(sourceLabel(null)).toBe("");
  });
  it("builds one line", () => {
    expect(sourceLine({ lead_source: "Website", utm_source: "GOOGLE", utm_medium: "cpc", utm_campaign: "ZZ Campaign" }))
      .toBe("Website · Google / Cpc · Zz Campaign");
    expect(sourceLine({ lead_source: "school_connect" })).toBe("School Connect");
    expect(sourceLine(null)).toBe("");
  });
});

describe("labels and errors", () => {
  it("level labels", () => {
    expect(levelLabel(0)).toBe("Callback");
    expect(levelLabel(4)).toBe("Retry");
    expect(levelLabel(null)).toBe("");
    expect(levelLabel(9)).toBe("Level 9");
  });
  it("error messages", () => {
    expect(nextLeadError("callback_limit")).toMatch(/limit/i);
    expect(nextLeadError("outside_hours", { opens_at: "2026-12-16T03:30:00Z" })).toMatch(/Opens 16 Dec/);
    expect(nextLeadError("callback_outside_hours", { hours_start: "09:00", hours_end: "21:00" })).toMatch(/09:00 and 21:00/);
    expect(nextLeadError("weird")).toMatch(/went wrong/);
  });
});
