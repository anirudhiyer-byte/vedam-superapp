/**
 * Referral · the wavy seal shape (seal-path.ts). Pure geometry checks.
 * Focus: the resting edge really has 12 waves of the set height, amp 0 is a true circle, and every morph step has the
 * same number of points (the browser can only morph paths with matching commands).
 */
import { describe, expect, it } from "vitest";
import { SEAL_AMP, SEAL_MORPH, SEAL_MORPH_STEPS, SEAL_POINTS, SEAL_RADIUS, SEAL_REST, SEAL_TICK, sealPath } from "./seal-path";

const points = (d: string) => {
  expect(d).toMatch(/^M[\d.]+,[\d.]+( L[\d.]+,[\d.]+)+Z$/);
  return d.slice(1, -1).split(" L").map((p) => p.split(",").map(Number) as [number, number]);
};
const radius = ([x, y]: [number, number]) => Math.hypot(x - 50, y - 50);

describe("sealPath", () => {
  it("one closed path of 120 points, starting at 12 o'clock", () => {
    const p = points(SEAL_REST);
    expect(p).toHaveLength(SEAL_POINTS);
    expect(p[0][0]).toBeCloseTo(50, 1);
    expect(p[0][1]).toBeLessThan(50);
  });
  it("amp 0 is a plain circle of radius 40", () => {
    for (const q of points(sealPath(0))) expect(radius(q)).toBeCloseTo(SEAL_RADIUS, 0);
  });
  it("the resting edge stays within R·(1 ± amp) and reaches both ends", () => {
    const r = points(SEAL_REST).map(radius);
    expect(Math.max(...r)).toBeCloseTo(SEAL_RADIUS * (1 + SEAL_AMP), 0);
    expect(Math.min(...r)).toBeCloseTo(SEAL_RADIUS * (1 - SEAL_AMP), 0);
  });
  it("has 12 waves (12 outer peaks round the edge)", () => {
    const r = points(SEAL_REST).map(radius);
    const peaks = r.filter((v, i) => v > r[(i - 1 + r.length) % r.length] && v >= r[(i + 1) % r.length]).length;
    expect(peaks).toBe(12); // the design: 12 waves (not read from the constant, so changing it fails here)
  });
  it("stays inside the 0–100 box with room for the white ring", () => {
    for (const [x, y] of points(SEAL_REST)) { expect(x).toBeGreaterThan(4); expect(x).toBeLessThan(96); expect(y).toBeGreaterThan(4); expect(y).toBeLessThan(96); }
  });
});

describe("the morph", () => {
  it("starts as a circle, ends exactly at rest, and every step has the same 120 points", () => {
    expect(SEAL_MORPH_STEPS[0]).toBe(sealPath(0, 1.2));
    expect(SEAL_MORPH_STEPS.at(-1)).toBe(SEAL_REST);
    for (const d of SEAL_MORPH_STEPS) expect(points(d)).toHaveLength(SEAL_POINTS);
    expect(SEAL_MORPH.split(";")).toEqual([...SEAL_MORPH_STEPS]);
  });
  it("the waves grow past their resting height on the way (the 'growing' look)", () => {
    const amp = (d: string) => Math.max(...points(d).map(radius)) / SEAL_RADIUS - 1;
    expect(amp(SEAL_MORPH_STEPS[1])).toBeGreaterThan(SEAL_AMP);
  });
});

it("the tick sits inside the seal", () => {
  for (const [x, y] of SEAL_TICK.slice(1).split(" L").map((p) => p.split(" ").map(Number))) {
    expect(Math.hypot(x - 50, y - 50)).toBeLessThan(SEAL_RADIUS * (1 - SEAL_AMP));
  }
});
