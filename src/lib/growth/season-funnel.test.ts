import { describe, expect, it } from "vitest";
import { FUNNEL_STEPS, funnelWidths, parseFunnel, stepPct } from "./season-funnel";

const NUMS = [932, 151, 74, 47, 34, 15, 13, 3, 0];
const answer = (nums: (number | null)[] = NUMS) => ({
  steps: FUNNEL_STEPS.map((s, i): { step: string; n: number | null } => ({ step: s.key, n: i < nums.length ? nums[i] : null })),
  from: "2026-11-01", to: "2026-12-11", locked: false, campaign: null,
});

describe("parseFunnel (the answer of growth_season_funnel)", () => {
  it("reads the ten steps in order with the owner's labels", () => {
    const f = parseFunnel(answer())!;
    expect(f.map((s) => s.label)).toEqual([
      "Leads", "Paid Applications for VSAT", "VSAT Slot selected", "VSAT - Attempted by students", "Selected for PI",
      "Appeared for PI", "Selected for Counselling", "Appeared for Counselling", "Total Seat Blocked", "Total Seat Blocked after Refund",
    ]);
    expect(f.map((s) => s.n)).toEqual([...NUMS, null]);
  });

  it("does not depend on the order the database sends the steps in", () => {
    const a = answer();
    a.steps.reverse();
    expect(parseFunnel(a)).toEqual(parseFunnel(answer()));
  });

  it("accepts an empty window (all zeros)", () => {
    expect(parseFunnel(answer([0, 0, 0, 0, 0, 0, 0, 0, 0]))!.every((s) => s.n === 0 || s.n === null)).toBe(true);
  });

  it("accepts more paid students than leads (paid by payment date, leads by registration date)", () => {
    expect(parseFunnel(answer([10, 25, 20, 10, 5, 4, 3, 2, 1]))).not.toBeNull();
  });

  it("refuses an answer that is not an object", () => {
    for (const bad of [null, undefined, "x", 5, [], true]) expect(parseFunnel(bad)).toBeNull();
  });

  it("refuses a missing, extra, repeated or renamed step", () => {
    const missing = answer(); missing.steps.pop();
    expect(parseFunnel(missing)).toBeNull();
    const extra = answer(); extra.steps.push({ step: "arpu", n: 1 });
    expect(parseFunnel(extra)).toBeNull();
    const twice = answer(); twice.steps[3] = { step: "slot", n: 47 };
    expect(parseFunnel(twice)).toBeNull();
  });

  it("refuses a count that is not a whole number of 0 or more, and a null anywhere but the refund step", () => {
    for (const v of [-1, 1.5, "5", NaN, Infinity, null]) {
      const a = answer(); a.steps[4] = { step: "pi_selected", n: v as number };
      expect(parseFunnel(a)).toBeNull();
    }
  });

  it("refuses a step below Paid that is larger than the step above it", () => {
    expect(parseFunnel(answer([932, 151, 74, 80, 34, 15, 13, 3, 0]))).toBeNull();
    expect(parseFunnel(answer([932, 151, 74, 47, 34, 15, 13, 3, 4]))).toBeNull();
  });

  it("accepts a refund count when the database sends one, and checks it like the others", () => {
    expect(parseFunnel(answer([...NUMS, 0]))![9].n).toBe(0);
    expect(parseFunnel(answer([932, 151, 74, 47, 34, 15, 13, 3, 2, 3]))).toBeNull();
  });
});

describe("stepPct", () => {
  it("is part ÷ whole × 100", () => {
    expect(stepPct(74, 151)).toBeCloseTo(49.0066, 3);
    expect(stepPct(0, 3)).toBe(0);
  });
  it("can be above 100 (Leads → Paid)", () => {
    expect(stepPct(25, 10)).toBe(250);
  });
  it("is null for a 0 whole, a missing value or a bad number", () => {
    expect(stepPct(3, 0)).toBeNull();
    expect(stepPct(null, 5)).toBeNull();
    expect(stepPct(5, null)).toBeNull();
    expect(stepPct(-1, 5)).toBeNull();
    expect(stepPct(1.5, 5)).toBeNull();
  });
});

describe("funnelWidths", () => {
  it("the widest step is 100 and the rest follow a square-root scale", () => {
    const w = funnelWidths([400, 100, 25]);
    expect(w).toEqual([100, 50, 25]);
  });
  it("keeps a small step visible and never wider than a bigger one", () => {
    const w = funnelWidths([...NUMS, null]) as number[];
    expect(w[7]).toBeGreaterThanOrEqual(6);
    for (let i = 2; i < 8; i++) expect(w[i]).toBeLessThanOrEqual(w[i - 1]);
  });
  it("0 → 0, missing → null, all zeros → zeros", () => {
    expect(funnelWidths([10, 0, null])).toEqual([100, 0, null]);
    expect(funnelWidths([0, 0, null])).toEqual([0, 0, null]);
  });
});
