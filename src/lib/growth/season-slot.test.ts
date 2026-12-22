import { describe, expect, it } from "vitest";
import { parseSlotApps, slotLabel, slotLink, withPreset, SLOT_IDS_MAX, type SlotApps } from "./season-slot";

const ok = (o: Partial<SlotApps> = {}): SlotApps => ({
  from: "2026-12-03", to: "2026-12-22", campaign: "VSAT 2", locked: true,
  students: 2, applications: 2, application_ids: ["A1", "A2"], too_many: false, ...o,
});

describe("parseSlotApps", () => {
  it("reads the RPC answer", () => {
    expect(parseSlotApps({ from: "2026-12-03", to: "2026-12-22", campaign: "VSAT 2", locked: true, students: 50, applications: 50,
      application_ids: ["VED-1", "VED-2"], too_many: false })).toEqual({ from: "2026-12-03", to: "2026-12-22", campaign: "VSAT 2", locked: true,
      students: 50, applications: 50, application_ids: ["VED-1", "VED-2"], too_many: false });
  });
  it("keeps null ids when there are too many, and an empty campaign as null", () => {
    const r = parseSlotApps({ from: "a", to: "b", campaign: null, students: 6000, applications: 6000, application_ids: null, too_many: true });
    expect(r?.application_ids).toBeNull(); expect(r?.too_many).toBe(true); expect(r?.campaign).toBeNull();
  });
  it("refuses a wrong shape", () => {
    for (const bad of [null, [], "x", 1, { from: "a" }, { from: "a", to: "b", students: -1, applications: 0, application_ids: [] },
      { from: "a", to: "b", students: 1, applications: 1, application_ids: [1] },
      { from: "a", to: "b", students: 1, applications: 1, application_ids: [""] },
      { from: "a", to: "b", students: 1, applications: 1, application_ids: "A1" },
      { from: "a", to: "b", students: "1", applications: 1, application_ids: [] }]) expect(parseSlotApps(bad)).toBeNull();
  });
});

describe("slotLabel", () => {
  it("names the window and the campaign", () => {
    expect(slotLabel(ok())).toBe("Paid 3 Dec 2026 – 22 Dec 2026 (VSAT 2) · slot selected");
    expect(slotLabel(ok({ campaign: null }))).toBe("Paid 3 Dec 2026 – 22 Dec 2026 · slot selected");
  });
});

describe("slotLink", () => {
  it("opens with the ids, the label and the student count", () => {
    const l = slotLink(ok());
    expect(l.open).toBe(true);
    if (l.open) expect(l.preset).toEqual({ ids: ["A1", "A2"], label: "Paid 3 Dec 2026 – 22 Dec 2026 (VSAT 2) · slot selected", students: 2 });
  });
  it("stays closed when not loaded, nobody picked a slot, the list is empty or too long", () => {
    expect(slotLink(null).open).toBe(false);
    expect(slotLink(ok({ students: 0, applications: 0, application_ids: [] })).open).toBe(false);
    expect(slotLink(ok({ students: 3, application_ids: [] })).open).toBe(false);   // never send an empty list (= no filter)
    expect(slotLink(ok({ application_ids: null, too_many: true })).open).toBe(false);
    expect(slotLink(ok({ application_ids: Array.from({ length: SLOT_IDS_MAX + 1 }, (_, i) => `A${i}`) })).open).toBe(false);
  });
});

describe("withPreset", () => {
  const preset = { ids: ["A1", "A2"], label: "x", students: 2 };
  it("adds the ids to a request", () => {
    expect(withPreset({ stages: ["booked"] }, preset)).toEqual({ stages: ["booked"], application_ids: ["A1", "A2"] });
  });
  it("leaves a request alone with no preset or an empty one", () => {
    expect(withPreset({ a: 1 }, null)).toEqual({ a: 1 });
    expect(withPreset({ a: 1 }, { ids: [], label: "", students: 0 })).toEqual({ a: 1 });
  });
  it("a selection already in the request wins", () => {
    expect(withPreset({ application_ids: ["A2"] }, preset)).toEqual({ application_ids: ["A2"] });
  });
  it("does not change the request it was given", () => {
    const p = { a: 1 }; withPreset(p, preset); expect(p).toEqual({ a: 1 });
  });
});
