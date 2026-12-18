/**
 * Where to put a small fixed-position note next to the button that opened it, so the whole note stays on screen.
 *
 * Rules (margin = space kept from every screen edge, gap = space between button and note):
 *  - Width is capped at maxWidth and at the screen width minus both margins.
 *  - Left starts at the button's left edge and is shifted so the note stays within [margin, screen width - margin].
 *  - It opens below the button. If it would cross the bottom margin and there is more room above, it opens above.
 *  - If it fits neither way, top is clamped so it starts at the margin (the note scrolls inside itself; see maxHeight).
 *
 * Pure arithmetic, O(1). All values are CSS pixels relative to the viewport (getBoundingClientRect / innerWidth).
 */
export type Rect = { left: number; top: number; bottom: number };
export type Size = { width: number; height: number };
export type Viewport = { width: number; height: number };
export type NotePlace = { left: number; top: number; maxWidth: number; maxHeight: number; placement: "below" | "above" };

export function placeNote(anchor: Rect, note: Size, viewport: Viewport, opts: { margin?: number; gap?: number; maxWidth?: number } = {}): NotePlace {
  const margin = opts.margin ?? 8;
  const gap = opts.gap ?? 6;
  const maxWidth = Math.max(0, Math.min(opts.maxWidth ?? 260, viewport.width - 2 * margin));
  const width = Math.min(note.width, maxWidth);
  const maxHeight = Math.max(0, viewport.height - 2 * margin);
  const height = Math.min(note.height, maxHeight);

  const left = clamp(anchor.left, margin, viewport.width - margin - width);

  const belowTop = anchor.bottom + gap;
  const aboveTop = anchor.top - gap - height;
  const fitsBelow = belowTop + height <= viewport.height - margin;
  const fitsAbove = aboveTop >= margin;
  if (fitsBelow) return { left, top: belowTop, maxWidth, maxHeight, placement: "below" };
  if (fitsAbove) return { left, top: aboveTop, maxWidth, maxHeight, placement: "above" };
  // Fits neither way: keep it on screen on the side with more room.
  const roomBelow = viewport.height - margin - anchor.bottom;
  const roomAbove = anchor.top - margin;
  const placement = roomAbove > roomBelow ? "above" : "below";
  const top = clamp(placement === "below" ? belowTop : aboveTop, margin, viewport.height - margin - height);
  return { left, top, maxWidth, maxHeight, placement };
}

/** min wins over max when the range is empty (a note wider than the screen starts at the left margin). */
function clamp(v: number, min: number, max: number): number {
  return Math.max(min, Math.min(v, max));
}
