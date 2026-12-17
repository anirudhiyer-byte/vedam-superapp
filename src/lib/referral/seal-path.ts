/**
 * Referral · the wavy-edged "seal" shape used by the one-time celebrations (celebrate.tsx).
 * An original shape: a circle whose radius follows r(t) = R · (1 + A · cos(N·t + phase)), sampled at evenly spaced
 * points into one closed SVG path in a 0–100 viewBox. Pure; the strings are built once when the module loads.
 */

export const SEAL_WAVES = 12;
export const SEAL_RADIUS = 40;
export const SEAL_POINTS = 120;
/** the resting wave height (fraction of the radius) */
export const SEAL_AMP = 0.06;

/** One closed path. amp 0 is a plain circle; phase shifts the waves around the edge. */
export function sealPath(amp: number, phase = 0, waves = SEAL_WAVES, radius = SEAL_RADIUS, points = SEAL_POINTS): string {
  const out: string[] = [];
  for (let i = 0; i < points; i++) {
    const t = (2 * Math.PI * i) / points - Math.PI / 2; // start at 12 o'clock
    const r = radius * (1 + amp * Math.cos(waves * t + phase));
    out.push(`${(50 + r * Math.cos(t)).toFixed(1)},${(50 + r * Math.sin(t)).toFixed(1)}`);
  }
  return `M${out.join(" L")}Z`;
}

/** The resting seal (also the last frame of the animation). */
export const SEAL_REST = sealPath(SEAL_AMP);

/**
 * The edge while the seal pops: from a plain circle, the waves grow past their resting height, flow (phase) and settle.
 * Every step has the same number of points, so the browser can morph between them (SVG <animate attributeName="d">).
 */
export const SEAL_MORPH_STEPS: readonly string[] = [
  sealPath(0, 1.2), sealPath(0.1, 0.8), sealPath(0.04, 0.35), sealPath(0.075, 0.1), SEAL_REST,
];
export const SEAL_MORPH = SEAL_MORPH_STEPS.join(";");

/** The tick, drawn on top of the seal (same 0–100 viewBox). */
export const SEAL_TICK = "M31 51 L44.5 64 L70 37";
