/**
 * Talk to your Counsellor · page heading (heading.tsx). Server render.
 * Checks: same words as before, only the second phrase carries the brand gradient, wrapped lines get the whole
 * gradient, high-contrast mode keeps the text visible, and every gradient colour reads on this page's dark background.
 */
import * as React from "react";
import { renderToStaticMarkup } from "react-dom/server";
import { describe, expect, it } from "vitest";

(globalThis as unknown as { React: typeof React }).React = React;
const { CounsellorHeading } = await import("./heading");
const { STAGE_TITLE_GRADIENT } = await import("@/components/referral/stage-heading");
const h = renderToStaticMarkup(React.createElement(CounsellorHeading));
const text = h.replace(/<[^>]+>/g, "").replace(/\s+/g, " ").trim();

const lum = (hex: string) => {
  const c = [1, 3, 5].map((i) => parseInt(hex.slice(i, i + 2), 16) / 255).map((x) => (x <= 0.04045 ? x / 12.92 : ((x + 0.055) / 1.055) ** 2.4));
  return 0.2126 * c[0] + 0.7152 * c[1] + 0.0722 * c[2];
};
const ratio = (a: string, b: string) => (Math.max(lum(a), lum(b)) + 0.05) / (Math.min(lum(a), lum(b)) + 0.05);

describe("CounsellorHeading", () => {
  it("is one h1 with the same words as before", () => {
    expect(h.match(/<h1/g)).toHaveLength(1);
    expect(text).toBe("Have a question? We will call you back.");
  });
  it("only 'We will call you back.' carries the gradient; 'Have a question?' stays white", () => {
    expect(h).toMatch(/>Have a question\? <span class="[^"]*bg-clip-text text-transparent[^"]*">We will call you back\.<\/span><\/h1>$/);
    expect(h.split("<span")[0]).not.toMatch(/gradient|text-transparent/);
    expect(h.split("<span")[0]).toContain("text-white");
  });
  it("uses the same brand gradient as the Referral heading", () => {
    expect(h).toContain(STAGE_TITLE_GRADIENT);
  });
  it("each wrapped line gets the whole gradient, and high-contrast mode shows plain text", () => {
    expect(h).toContain("box-decoration-clone");
    expect(h).toContain("forced-colors:bg-none");
    expect(h).toContain("forced-colors:text-[CanvasText]");
  });
  it("every gradient stop reads at 4.5:1 or better on the page (black, and the violet glow #290E58)", () => {
    const stops = [...STAGE_TITLE_GRADIENT.matchAll(/#([0-9A-F]{6})/gi)].map((m) => `#${m[1]}`);
    for (const c of stops) {
      expect(ratio(c, "#000000"), c).toBeGreaterThanOrEqual(4.5);
      expect(ratio(c, "#290E58"), c).toBeGreaterThanOrEqual(4.5);
    }
  });
});
