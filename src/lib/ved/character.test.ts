import { describe, expect, it } from "vitest";
import { DIZZY_MS, DIZZY_POKES, GIGGLE_MS, IDLE_CYCLE_MS, POKE_WINDOW_MS, idleActAt, registerPoke, sceneFor, stageMood, stageSize } from "./character";
import type { VedMood } from "./ui";

describe("stageMood · what is happening in the chat window", () => {
  const base = { mood: "idle" as VedMood, busy: false, pausedMinutes: 0, typing: false };
  it("waiting for the answer → thinking, whatever else is true", () => {
    expect(stageMood({ ...base, busy: true })).toBe("thinking");
    expect(stageMood({ mood: "angry", busy: true, pausedMinutes: 9, typing: true })).toBe("thinking");
  });
  it("paused after abuse → angry for the whole pause, even while typing", () => {
    expect(stageMood({ ...base, pausedMinutes: 10 })).toBe("angry");
    expect(stageMood({ ...base, mood: "happy", pausedMinutes: 1, typing: true })).toBe("angry");
  });
  it("the student is typing → listening", () => {
    expect(stageMood({ ...base, typing: true })).toBe("listening");
    expect(stageMood({ ...base, mood: "happy", typing: true })).toBe("listening");
    expect(stageMood({ ...base, mood: "angry", typing: true })).toBe("listening"); // one abusive message, no pause: he listens again
  });
  it("otherwise the mood of the last answer", () => {
    for (const mood of ["idle", "hello", "happy", "sorry", "angry"] as VedMood[]) expect(stageMood({ ...base, mood })).toBe(mood);
  });
});

describe("sceneFor · what is drawn", () => {
  const base = { mood: "idle" as VedMood, reaction: null, idleAct: "rest" as const };
  it("asked something → he searches on his laptop", () => {
    expect(sceneFor({ ...base, mood: "thinking" })).toBe("search");
  });
  it("idle: rests, or does an idle act", () => {
    expect(sceneFor(base)).toBe("idle");
    expect(sceneFor({ ...base, idleAct: "code" })).toBe("code");
    expect(sceneFor({ ...base, idleAct: "coffee" })).toBe("coffee");
  });
  it("idle acts never show in another mood", () => {
    for (const mood of ["hello", "listening", "happy", "sorry"] as VedMood[]) expect(sceneFor({ ...base, mood, idleAct: "coffee" })).toBe(mood);
  });
  it("a touch wins for a moment", () => {
    expect(sceneFor({ ...base, reaction: "giggle" })).toBe("giggle");
    expect(sceneFor({ ...base, mood: "thinking", reaction: "dizzy" })).toBe("dizzy");
    expect(sceneFor({ ...base, mood: "happy", reaction: "giggle", idleAct: "code" })).toBe("giggle");
  });
  it("angry stays angry: a touch does not cheer him up", () => {
    expect(sceneFor({ ...base, mood: "angry" })).toBe("angry");
    expect(sceneFor({ ...base, mood: "angry", reaction: "giggle" })).toBe("angry");
    expect(sceneFor({ ...base, mood: "angry", reaction: "dizzy", idleAct: "coffee" })).toBe("angry");
  });
});

describe("idleActAt · rest, code, rest, coffee, again", () => {
  it("follows the plan and repeats", () => {
    expect([0, 6999, 7000, 11999, 12000, 18999, 19000, 23999].map(idleActAt)).toEqual(["rest", "rest", "code", "code", "rest", "rest", "coffee", "coffee"]);
    expect(idleActAt(IDLE_CYCLE_MS)).toBe("rest");
    expect(idleActAt(IDLE_CYCLE_MS + 8000)).toBe("code");
    expect(idleActAt(5 * IDLE_CYCLE_MS + 20000)).toBe("coffee");
  });
  it("starts with a rest and never breaks on a bad clock", () => {
    for (const t of [-1, Number.NaN, Number.POSITIVE_INFINITY]) expect(idleActAt(t)).toBe("rest");
  });
});

describe("registerPoke · touched", () => {
  it("one touch → a giggle", () => {
    expect(registerPoke([], 1000)).toEqual({ times: [1000], reaction: "giggle", lastsMs: GIGGLE_MS });
  });
  it(`${DIZZY_POKES} quick touches → dizzy, then the count starts again`, () => {
    let times: number[] = [];
    const seen: string[] = [];
    for (let i = 0; i < DIZZY_POKES; i++) { const r = registerPoke(times, 1000 + i * 300); times = r.times; seen.push(r.reaction); }
    expect(seen).toEqual([...Array(DIZZY_POKES - 1).fill("giggle"), "dizzy"]);
    expect(times).toEqual([]);
    expect(registerPoke(times, 3000)).toMatchObject({ reaction: "giggle" });
    expect(registerPoke([1000, 1300, 1600], 1900).lastsMs).toBe(DIZZY_MS);
  });
  it("slow touches never add up", () => {
    let times: number[] = [];
    for (let i = 0; i < 12; i++) { const r = registerPoke(times, i * (POKE_WINDOW_MS + 1)); times = r.times; expect(r.reaction).toBe("giggle"); expect(times).toHaveLength(1); }
  });
  it("the list stays short and ignores times from the future", () => {
    expect(registerPoke([9000, 9500], 1000).times).toEqual([1000]);
    expect(registerPoke(Array.from({ length: 500 }, (_, i) => i), 100000).times).toEqual([100000]);
  });
});

describe("stageSize · Ved must not push the messages out of a small panel", () => {
  it("bigger window → bigger Ved; a very small panel hides the strip", () => {
    expect(stageSize(910)).toEqual({ strip: 110, welcome: 132 });
    expect(stageSize(700)).toEqual({ strip: 84, welcome: 120 });
    expect(stageSize(560)).toEqual({ strip: 60, welcome: 92 });
    expect(stageSize(425).strip).toBe(0);
  });
  it("the strip never takes more than about a quarter of the window", () => {
    for (let h = 300; h <= 1400; h += 20) expect(stageSize(h).strip * 1.38 + 8).toBeLessThanOrEqual(h * 0.26);
  });
  it("a bad height is treated as no room", () => {
    for (const h of [Number.NaN, -5, Number.POSITIVE_INFINITY]) expect(stageSize(h).welcome).toBeGreaterThan(0);
    expect(stageSize(Number.NaN).strip).toBe(0);
  });
});
