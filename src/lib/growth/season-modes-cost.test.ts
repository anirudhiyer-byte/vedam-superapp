import { describe, expect, it } from "vitest";
// CPL / CPP per side on the Season Dashboard's Online vs Offline butterfly (Ranita Ma'am, 18 Dec 2026). No CPE.
import { MODE_COST, modeCost, type StageCounts } from "./season-modes";
import { fmtInr } from "./season-spend";

const counts = (on: Partial<StageCounts>, off: Partial<StageCounts>) => ({
  online: { leads: 0, paid: 0, enrolled: 0, ...on },
  offline: { leads: 0, paid: 0, enrolled: 0, ...off },
});

describe("modeCost (CPL / CPP of each side)", () => {
  it("divides each side's spend by its own count only", () => {
    const c = counts({ leads: 337, paid: 18 }, { leads: 234, paid: 73 });
    const s = { online: 269984.39, offline: 37000 };
    expect(modeCost(s, c, "leads")).toEqual({ online: 269984.39 / 337, offline: 37000 / 234 });
    expect(modeCost(s, c, "paid")).toEqual({ online: 269984.39 / 18, offline: 37000 / 73 });
    expect(fmtInr(modeCost(s, c, "paid").online)).toBe("₹14,999");
    expect(fmtInr(modeCost(s, c, "leads").offline)).toBe("₹158");
  });

  it("a side with 0 students is null (shown as —), the other side still works", () => {
    const r = modeCost({ online: 50000, offline: 9000 }, counts({ paid: 10 }, { paid: 0 }), "paid");
    expect(r).toEqual({ online: 5000, offline: null });
    expect(fmtInr(r.offline)).toBe("—");
  });

  it("spend 0 with students is ₹0 (offline spend not filled in yet), not —", () => {
    const r = modeCost({ online: 1000, offline: 0 }, counts({ leads: 10 }, { leads: 5 }), "leads");
    expect(r.offline).toBe(0);
    expect(fmtInr(r.offline)).toBe("₹0");
  });

  it("small amounts keep paise, large ones round to the rupee (same format as the cards)", () => {
    const r = modeCost({ online: 100, offline: 300000 }, counts({ leads: 3 }, { leads: 7 }), "leads");
    expect(fmtInr(r.online)).toBe("₹33.33");
    expect(fmtInr(r.offline)).toBe("₹42,857");
  });

  it("a bad number never turns into a cost", () => {
    expect(modeCost({ online: Number.NaN, offline: -5 }, counts({ leads: 1 }, { leads: 1 }), "leads")).toEqual({ online: null, offline: null });
    expect(modeCost({ online: 10, offline: 10 }, counts({ leads: 1.5 }, { leads: -1 }), "leads")).toEqual({ online: null, offline: null });
  });

  it("only Leads (CPL) and Paid (CPP) have a cost line; Enrolled has none", () => {
    expect(MODE_COST).toEqual({ leads: { tag: "CPL", full: "Cost per lead" }, paid: { tag: "CPP", full: "Cost per paid application" } });
    expect("enrolled" in MODE_COST).toBe(false);
  });
});
