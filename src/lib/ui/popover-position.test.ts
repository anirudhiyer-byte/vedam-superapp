import { describe, expect, it } from "vitest";
import { placeNote } from "./popover-position";

const desk = { width: 1280, height: 720 };
const phone = { width: 375, height: 667 };
const note = { width: 260, height: 60 };
const btn = (left: number, top: number, h = 24) => ({ left, top, bottom: top + h });

describe("placeNote: keeps the spend note on screen with an 8px margin", () => {
  it("normal case: opens below the button, starting at its left edge", () => {
    expect(placeNote(btn(100, 100), note, desk)).toEqual({ left: 100, top: 130, maxWidth: 260, maxHeight: 704, placement: "below" });
  });

  it("left edge: a button at x=2 is pushed to the 8px margin", () => {
    expect(placeNote(btn(2, 100), note, desk).left).toBe(8);
    expect(placeNote(btn(-40, 100), note, phone).left).toBe(8);
  });

  it("right edge: shifts left so the note ends 8px from the right", () => {
    const p = placeNote(btn(1250, 100), note, desk);
    expect(p.left).toBe(1280 - 8 - 260);
    expect(p.left + note.width).toBeLessThanOrEqual(desk.width - 8);
    // phone: button near the right edge
    expect(placeNote(btn(340, 100), note, phone).left).toBe(375 - 8 - 260);
  });

  it("bottom edge: opens upward when there is no room below", () => {
    const p = placeNote(btn(100, 680), note, desk);
    expect(p.placement).toBe("above");
    expect(p.top).toBe(680 - 6 - 60);
    expect(p.top).toBeGreaterThanOrEqual(8);
  });

  it("bottom edge exactly at the margin still opens below; one pixel more opens above", () => {
    // below: top = bottom + 6; fits while top + 60 <= 712  ->  bottom <= 646
    expect(placeNote({ left: 100, top: 622, bottom: 646 }, note, desk).placement).toBe("below");
    expect(placeNote({ left: 100, top: 623, bottom: 647 }, note, desk).placement).toBe("above");
  });

  it("tiny screen: note wider than the screen gets capped and starts at the margin", () => {
    const p = placeNote(btn(150, 50), { width: 400, height: 60 }, { width: 200, height: 400 });
    expect(p.maxWidth).toBe(184);
    expect(p.left).toBe(8);
  });

  it("fits neither above nor below: stays inside the screen on the roomier side", () => {
    const p = placeNote(btn(100, 60), { width: 200, height: 90 }, { width: 400, height: 160 });
    expect(p.top).toBeGreaterThanOrEqual(8);
    expect(p.top + 90).toBeLessThanOrEqual(160 - 8);
  });
});
