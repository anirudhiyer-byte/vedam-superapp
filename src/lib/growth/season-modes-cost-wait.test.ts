import { describe, expect, it } from "vitest";
// The CPL / CPP line waits for BOTH the spend and the counts (staging check, 18 Dec 2026): on a campaign change the new
// spend arrived before the new counts and the line flashed new spend ÷ old counts (₹1,238 before ₹608).
import { costText, modeCost } from "./season-modes";

const counts = (onLeads: number, offLeads: number) => ({
  online: { leads: onLeads, paid: 0, enrolled: 0 },
  offline: { leads: offLeads, paid: 0, enrolled: 0 },
});

describe("costText (the text of the CPL / CPP line)", () => {
  it("shows … while waiting, even when a cost could already be worked out", () => {
    // VSAT-10 spend with VSAT-9's old leads: the wrong ₹1,238 must never show
    const mixed = modeCost({ online: 328050, offline: 0 }, counts(265, 0), "leads");
    expect(mixed.online).toBeCloseTo(1237.92, 2);
    expect(costText(mixed, true)).toEqual({ online: "…", offline: "…" });
  });

  it("shows the cost once both have loaded", () => {
    expect(costText(modeCost({ online: 328050, offline: 265000 }, counts(540, 0), "leads"), false)).toEqual({ online: "₹608", offline: "—" });
  });

  it("shows — on both sides when the spend could not be loaded", () => {
    expect(costText(null, false)).toEqual({ online: "—", offline: "—" });
  });

  it("waiting wins over a missing spend too (no — flash while loading)", () => {
    expect(costText(null, true)).toEqual({ online: "…", offline: "…" });
  });
});
