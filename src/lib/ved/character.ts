/**
 * Ved chatbot · what the character is doing right now. Pure functions (no React, no clock of their own), so the
 * rules can be tested: the component only draws the scene these return.
 *
 *   mood   comes from the chat: the last server answer (ui.ts) + what is happening in the window (stageMood)
 *   scene  what is drawn: a mood, an idle act (coding, coffee) or a reaction to being touched
 *
 * Data structure: plain lookups and a short list of recent touch times (at most DIZZY_POKES entries) → O(1).
 */
import type { VedMood } from "./ui";

export type VedScene = "idle" | "code" | "coffee" | "hello" | "listening" | "search" | "happy" | "sorry" | "angry" | "giggle" | "dizzy";
export type IdleAct = "rest" | "code" | "coffee";
export type Reaction = "giggle" | "dizzy";

/** How long Ved waves when the chat opens, and how long a reaction to an answer stays before he relaxes. */
export const HELLO_MS = 2800;
export const SETTLE_MS = 6000;

/**
 * While nothing happens Ved rests a moment, has a coffee, rests, codes for a bit, rests, has a coffee, and so on.
 *
 * `turn` = how many idle acts he has already done. When something interrupts him (a keystroke, a question) the next
 * quiet moment goes on with the OTHER act instead of starting from the top.
 * Why (measured on the chat page, 22 Dec 2026): the first plan was rest 7s, code, rest 7s, coffee, and every interruption
 * started it again. Coffee came after 19 quiet seconds at the earliest, and a student who touched a key every 16 seconds
 * saw him code three times in 48 seconds and never have a coffee.
 */
export const IDLE_FIRST_REST_MS = 2500;
export const IDLE_ACT_MS = 5000;
export const IDLE_REST_MS = 4000;
/** An act counts as done once it has been on screen this long; a shorter glimpse does not use up his turn. */
export const IDLE_SEEN_MS = 1500;
const IDLE_ORDER: readonly Exclude<IdleAct, "rest">[] = ["coffee", "code"];
const IDLE_SLOT_MS = IDLE_ACT_MS + IDLE_REST_MS;
const quiet = (elapsedMs: number) => (Number.isFinite(elapsedMs) ? elapsedMs - IDLE_FIRST_REST_MS : -1);

export function idleActAt(elapsedMs: number, turn = 0): IdleAct {
  const t = quiet(elapsedMs);
  if (t < 0 || t % IDLE_SLOT_MS >= IDLE_ACT_MS) return "rest";
  const done = Number.isInteger(turn) && turn > 0 ? turn : 0;
  return IDLE_ORDER[(Math.floor(t / IDLE_SLOT_MS) + done) % IDLE_ORDER.length];
}

/** How many idle acts were on screen long enough to count, after `elapsedMs` of quiet. Add it to `turn` when the quiet ends. */
export function idleActsSeen(elapsedMs: number): number {
  const t = quiet(elapsedMs) - IDLE_SEEN_MS;
  return t < 0 ? 0 : Math.floor(t / IDLE_SLOT_MS) + 1;
}

/** One touch makes him giggle; DIZZY_POKES touches inside POKE_WINDOW_MS make him dizzy. */
export const POKE_WINDOW_MS = 2500;
export const DIZZY_POKES = 4;
export const GIGGLE_MS = 1400;
export const DIZZY_MS = 2400;

export function registerPoke(times: readonly number[], now: number): { times: number[]; reaction: Reaction; lastsMs: number } {
  const recent = [...times.filter((t) => now - t >= 0 && now - t < POKE_WINDOW_MS), now].slice(-DIZZY_POKES);
  const dizzy = recent.length >= DIZZY_POKES;
  // after a dizzy spell the count starts again, so he is not dizzy for ever
  return { times: dizzy ? [] : recent, reaction: dizzy ? "dizzy" : "giggle", lastsMs: dizzy ? DIZZY_MS : GIGGLE_MS };
}

/**
 * The mood to show, from what is happening in the chat window. First match wins:
 *   waiting for the answer → thinking (he is searching) · chat paused after abuse → angry ·
 *   the student is typing → listening · otherwise the mood of the last answer.
 */
export function stageMood(s: { mood: VedMood; busy: boolean; pausedMinutes: number; typing: boolean }): VedMood {
  if (s.busy) return "thinking";
  if (s.pausedMinutes > 0) return "angry";
  if (s.typing) return "listening";
  return s.mood;
}

/** The scene to draw. An angry Ved is not cheered up by a touch; otherwise a touch wins for a moment. */
export function sceneFor(s: { mood: VedMood; reaction: Reaction | null; idleAct: IdleAct }): VedScene {
  if (s.mood === "angry") return "angry";
  if (s.reaction) return s.reaction;
  if (s.mood === "thinking") return "search";
  if (s.mood === "idle") return s.idleAct === "rest" ? "idle" : s.idleAct;
  return s.mood;
}

/**
 * How wide Ved is drawn (his height is about 1.4 × the width), from the height of the chat window: the chat is a
 * small panel when it is embedded on a site, and he must not push the messages out.
 *   strip    the place above the messages where he stays once the chat has started; 0 = no room, hide it
 *            (the small head in the header still reacts)
 *   welcome  on the first screen
 */
export function stageSize(viewHeight: number): { strip: number; welcome: number } {
  const h = Number.isFinite(viewHeight) ? viewHeight : 0;
  if (h >= 820) return { strip: 110, welcome: 132 };
  if (h >= 600) return { strip: 84, welcome: 120 };
  if (h >= 440) return { strip: 60, welcome: 92 };
  return { strip: 0, welcome: 92 };
}
