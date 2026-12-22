/**
 * Ved chatbot · small text helpers shared by the abusive-word filter and the intent check.
 * Pure functions, unit-tested in abuse.test.ts / intent.test.ts. Decision record: docs/decisions/0003-ved-chatbot.md
 */

/** Longest student message (same limit as ved_messages in migration 0268). */
export const VED_TEXT_MAX = 500;

/** Letters that people swap for look-alike signs ("sh1t", "@ss", "fu(k" is not handled on purpose). */
const LOOK_ALIKE: Record<string, string> = { "@": "a", "4": "a", "0": "o", "1": "i", "3": "e", "5": "s", $: "s", "7": "t" };

const HAS_LETTER = /\p{L}/u;

/**
 * Words of a message, lower case, in order. O(n) in the message length.
 * Keeps letters of every script (Devanagari with its marks), digits, and the two signs used as letters (@ $).
 * `lookAlikes: true` turns look-alike signs into letters, but only inside a word that already has a letter,
 * so a plain number such as "455" stays a number.
 */
export function words(text: string, opts: { lookAlikes?: boolean } = {}): string[] {
  const out: string[] = [];
  const lowered = text.normalize("NFKC").toLowerCase();
  for (const m of lowered.matchAll(/[\p{L}\p{M}\p{N}@$]+/gu)) {
    let w = m[0];
    if (!HAS_LETTER.test(w)) w = w.replace(/[@$]/g, "");
    else if (opts.lookAlikes) w = w.replace(/[@$0134579]/g, (c) => LOOK_ALIKE[c] ?? c);
    else w = w.replace(/[@$]/g, "");
    if (w) out.push(w);
  }
  return out;
}

/** "fuuuck" → "fuck", "hiii" → "hi": every run of the same character becomes one. */
export const squeeze = (w: string): string => w.replace(/(.)\1+/gu, "$1");

/** True when the text has Devanagari letters. */
export const hasDevanagari = (text: string): boolean => /[\u0900-\u097F]/.test(text);
