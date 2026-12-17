/**
 * Referral page · the stage heading (stage-heading.tsx). Server render.
 * Checks: the words are unchanged plain text, only the second phrase carries the brand gradient, each wrapped line gets
 * the full gradient, high-contrast mode keeps the text visible, and every gradient colour reads on the stage.
 */
import * as React from "react";
import { renderToStaticMarkup } from "react-dom/server";
import { describe, expect, it } from "vitest";

(globalThis as unknown as { React: typeof React }).React = React;
const { StageHeading, STAGE_TITLE_GRADIENT } = await import("./stage-heading");
const h = renderToStaticMarkup(React.createElement(StageHeading));
const text = h.replace(/<[^>]+>/g, "").replace(/\s+/g, " ").trim();

/** WCAG contrast ratio of two #rrggbb colours */
const lum = (hex: string) => {
  const c = [1, 3, 5].map((i) => parseInt(hex.slice(i, i + 2), 16) / 255).map((x) => (x <= 0.04045 ? x / 12.92 : ((x + 0.055) / 1.055) ** 2.4));
  return 0.2126 * c[0] + 0.7152 * c[1] + 0.0722 * c[2];
};
const ratio = (a: string, b: string) => (Math.max(lum(a), lum(b)) + 0.05) / (Math.min(lum(a), lum(b)) + 0.05);

describe("StageHeading", () => {
  it("is one h1 with the same words as before", () => {
    expect(h.match(/<h1/g)).toHaveLength(1);
    expect(text).toBe("Refer a friend. Unlock real rewards.");
  });
  it("only 'Unlock real rewards.' carries the gradient; 'Refer a friend.' stays the stage's white", () => {
    expect(h).toMatch(/>Refer a friend\. <span class="[^"]*bg-clip-text text-transparent[^"]*">Unlock real rewards\.<\/span><\/h1>$/);
    expect(h.split("<span")[0]).not.toMatch(/gradient|text-transparent/);
  });
  it("each wrapped line gets the whole gradient, and high-contrast mode shows plain text", () => {
    expect(h).toContain("box-decoration-clone");
    expect(h).toContain("forced-colors:bg-none");
    expect(h).toContain("forced-colors:text-[CanvasText]");
  });
  it("runs Vedam Orange → light violet, and every stop reads on the stage (#2B135C) at 4.5:1 or better", () => {
    const stops = [...STAGE_TITLE_GRADIENT.matchAll(/#([0-9A-F]{6})/gi)].map((m) => `#${m[1]}`);
    expect(stops[0].toUpperCase()).toBe("#F97D03");
    expect(stops.at(-1)!.toUpperCase()).toBe("#C9A4FF");
    for (const c of stops) expect(ratio(c, "#2B135C"), c).toBeGreaterThanOrEqual(4.5);
  });
});
