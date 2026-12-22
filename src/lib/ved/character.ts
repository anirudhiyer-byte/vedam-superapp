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

/** While nothing happens Ved rests, codes for a bit, rests, has a coffee, and starts again. */
const IDLE_PLAN: readonly { until: number; act: IdleAct }[] = [
  { until: 7000, act: "rest" },
  { until: 12000, act: "code" },
  { until: 19000, act: "rest" },
  { until: 24000, act: "coffee" },
];
export const IDLE_CYCLE_MS = 24000;

export function idleActAt(elapsedMs: number): IdleAct {
  if (!Number.isFinite(elapsedMs) || elapsedMs < 0) return "rest";
  const t = elapsedMs % IDLE_CYCLE_MS;
  return (IDLE_PLAN.find((p) => t < p.until) ?? IDLE_PLAN[0]).act;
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
