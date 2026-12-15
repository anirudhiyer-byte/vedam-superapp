import { describe, expect, it } from "vitest";
import { ADMIN_ONLY_GROWTH, growthMenuFor, panelLayout } from "./access";

const MENU = [
  { g: "Overview", items: [{ id: "season" }, { id: "campaigns" }] },
  { g: "Marketing channels", items: [{ id: "calling" }, { id: "ads" }, { id: "infl" }] },
  { g: "Only calling", items: [{ id: "calling" }] },
];

describe("growthMenuFor", () => {
  it("admins see every item, unchanged", () => {
    expect(growthMenuFor(MENU, true)).toBe(MENU);
  });

  it("Growth members do not see Calling; other items stay in order", () => {
    const m = growthMenuFor(MENU, false);
    expect(m.map((g) => g.g)).toEqual(["Overview", "Marketing channels"]);
    expect(m[1].items.map((i) => i.id)).toEqual(["ads", "infl"]);
    expect(m.flatMap((g) => g.items).some((i) => ADMIN_ONLY_GROWTH.has(i.id))).toBe(false);
  });

  it("Growth members do not see the Referral Channel (admin only); admins do", () => {
    const menu = [{ g: "Marketing channels", items: [{ id: "cons" }, { id: "referral" }] }];
    expect(growthMenuFor(menu, false)[0].items.map((i) => i.id)).toEqual(["cons"]);
    expect(growthMenuFor(menu, true)[0].items.map((i) => i.id)).toEqual(["cons", "referral"]);
  });

  it("does not change the menu it was given", () => {
    growthMenuFor(MENU, false);
    expect(MENU[1].items).toHaveLength(3);
  });
});

describe("panelLayout", () => {
  it("admin: both sides, switch shown, starts on VSAT", () => {
    expect(panelLayout({ staff: true, growth: true, vsatPanels: 0 })).toEqual({ hasVsat: true, hasGrowth: true, showSwitch: true, start: "vsat" });
  });

  it("interviewer + Growth (Pawan, Gunreet): both sides, starts on VSAT", () => {
    expect(panelLayout({ staff: false, growth: true, vsatPanels: 1 })).toEqual({ hasVsat: true, hasGrowth: true, showSwitch: true, start: "vsat" });
  });

  it("Growth only (Harshita): no switch, starts on Growth", () => {
    expect(panelLayout({ staff: false, growth: true, vsatPanels: 0 })).toEqual({ hasVsat: false, hasGrowth: true, showSwitch: false, start: "growth" });
  });

  it("interviewer only (Divyansh, Aishani): no switch, VSAT only", () => {
    expect(panelLayout({ staff: false, growth: false, vsatPanels: 1 })).toEqual({ hasVsat: true, hasGrowth: false, showSwitch: false, start: "vsat" });
  });
});
