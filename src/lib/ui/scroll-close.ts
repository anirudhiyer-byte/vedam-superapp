/**
 * Fixed-position dropdowns close when the page (or any scrolling container) scrolls, because they
 * would float away from their button. They listen in the capture phase, so they also hear a scroll
 * inside their own list. This tells the two apart: true only when the scroll came from outside
 * every element given (the list, the button).
 *
 * Cost: one contains() check per element per scroll event, O(depth of the page tree).
 */
export function scrolledOutside(target: EventTarget | null, ...inside: Array<{ contains(n: Node | null): boolean } | null | undefined>): boolean {
  if (!target) return true;
  return !inside.some((el) => !!el && el.contains(target as Node));
}
