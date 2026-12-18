import { describe, expect, it } from "vitest";
import { EXAM_NOT_BOOKED, panelScope, panelStages, stageOptionLabel } from "./grid";
import { PANEL_STAGES, STAGE_LABEL } from "./pipeline";

// VSAT Exam's "Not booked" in the Stage dropdown (owner's request, 18 Dec 2026): paid, no VSAT slot = stage Fee paid
describe("VSAT Exam: Not booked", () => {
  it("is the Fee paid stage", () => {
    expect(EXAM_NOT_BOOKED).toBe("application_fee_paid");
  });

  it("is first in the Exam panel's scope, above Booked; the other panels' scopes are unchanged", () => {
    expect(panelScope("exam")).toEqual(["application_fee_paid", ...PANEL_STAGES.exam]);
    expect(panelScope("exam")?.[1]).toBe("booked");
    expect(panelScope("intv")).toEqual([...PANEL_STAGES.intv]);
    expect(panelScope("couns")).toEqual([...PANEL_STAGES.couns]);
    expect(panelScope("apps")).toBeUndefined();
  });

  it("does not change the Exam panel's own stages (also the Move stage choices)", () => {
    expect(PANEL_STAGES.exam).not.toContain("application_fee_paid");
    expect(PANEL_STAGES.exam[0]).toBe("booked");
  });

  it("with no stage picked, VSAT Exam asks for its own stages only, so All / totals / export / comms stay the same", () => {
    expect(panelStages("exam", [])).toEqual([...PANEL_STAGES.exam]);
    expect(panelStages("exam", [])).not.toContain("application_fee_paid");
  });

  it("picked stages are sent as picked, Not booked alone or with others", () => {
    expect(panelStages("exam", ["application_fee_paid"])).toEqual(["application_fee_paid"]);
    expect(panelStages("exam", ["application_fee_paid", "booked"])).toEqual(["application_fee_paid", "booked"]);
  });

  it("other panels with no stage picked send no stage filter (unchanged)", () => {
    expect(panelStages("apps", [])).toBeUndefined();
    expect(panelStages("intv", [])).toBeUndefined();
    expect(panelStages("couns", [])).toBeUndefined();
    expect(panelStages("intv", ["pi_cleared"])).toEqual(["pi_cleared"]);
  });

  it("is labelled Not booked on VSAT Exam only; every other label is the usual one", () => {
    expect(stageOptionLabel("exam", "application_fee_paid")).toBe("Not booked");
    expect(stageOptionLabel("apps", "application_fee_paid")).toBe(STAGE_LABEL.application_fee_paid);
    expect(stageOptionLabel("exam", "booked")).toBe(STAGE_LABEL.booked);
  });
});
