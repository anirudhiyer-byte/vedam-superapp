import { describe, expect, it } from "vitest";
import { scrolledOutside } from "./scroll-close";

// The test environment has no DOM: a stand-in element knows which targets are inside it.
const el = (...kids: object[]) => ({ contains: (n: unknown) => kids.includes(n as object) });

describe("scrolledOutside", () => {
  const list = {}; const item = {}; const page = {};
  const box = el(list, item);

  it("is false for a scroll inside the dropdown list (the list must stay open)", () => {
    expect(scrolledOutside(list as EventTarget, box)).toBe(false);
    expect(scrolledOutside(item as EventTarget, box)).toBe(false);
  });

  it("is true for a scroll of the page or another container (the list closes, as before)", () => {
    expect(scrolledOutside(page as EventTarget, box)).toBe(true);
  });

  it("is true when there is no target", () => {
    expect(scrolledOutside(null, box)).toBe(true);
  });

  it("checks every element given and skips missing ones", () => {
    const btn = {};
    expect(scrolledOutside(btn as EventTarget, null, box, el(btn))).toBe(false);
    expect(scrolledOutside(page as EventTarget, undefined, null)).toBe(true);
  });
});
