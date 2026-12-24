import { describe, expect, it } from "vitest";
import { DIZZY_MS, DIZZY_POKES, GIGGLE_MS, IDLE_ACT_MS, IDLE_FIRST_REST_MS, IDLE_REST_MS, IDLE_SEEN_MS, POKE_WINDOW_MS, idleActAt, idleActsSeen, registerPoke, sceneFor, stageMood, stageSize, type IdleAct } from "./character";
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

describe("idleActAt · a moment of rest, coffee, rest, code, rest, coffee…", () => {
  const SLOT = IDLE_ACT_MS + IDLE_REST_MS;
  it("coffee comes first, soon: he is not left standing for long", () => {
    expect(idleActAt(0)).toBe("rest");
    expect(idleActAt(IDLE_FIRST_REST_MS - 1)).toBe("rest");
    expect(idleActAt(IDLE_FIRST_REST_MS)).toBe("coffee");
    expect(IDLE_FIRST_REST_MS).toBeLessThanOrEqual(3000);
  });
  it("follows the plan and keeps alternating", () => {
    const at = (ms: number) => idleActAt(IDLE_FIRST_REST_MS + ms);
    expect([0, IDLE_ACT_MS - 1, IDLE_ACT_MS, SLOT - 1, SLOT, SLOT + IDLE_ACT_MS - 1, SLOT + IDLE_ACT_MS, 2 * SLOT, 3 * SLOT, 40 * SLOT, 41 * SLOT].map(at))
      .toEqual(["coffee", "coffee", "rest", "rest", "code", "code", "rest", "coffee", "code", "coffee", "code"]);
  });
  it("turn: after an interruption he goes on with the other act", () => {
    expect(idleActAt(IDLE_FIRST_REST_MS, 0)).toBe("coffee");
    expect(idleActAt(IDLE_FIRST_REST_MS, 1)).toBe("code");
    expect(idleActAt(IDLE_FIRST_REST_MS, 2)).toBe("coffee");
    expect(idleActAt(IDLE_FIRST_REST_MS + SLOT, 1)).toBe("coffee");
  });
  it("a bad clock or a bad turn never breaks it", () => {
    for (const t of [-1, Number.NaN, Number.POSITIVE_INFINITY, Number.NEGATIVE_INFINITY]) expect(idleActAt(t)).toBe("rest");
    for (const turn of [-3, 1.5, Number.NaN, Number.POSITIVE_INFINITY]) expect(idleActAt(IDLE_FIRST_REST_MS, turn)).toBe("coffee");
  });
});

describe("idleActsSeen · which acts count as done", () => {
  const SLOT = IDLE_ACT_MS + IDLE_REST_MS;
  it("an act counts once it was on screen long enough; a glimpse does not use up his turn", () => {
    expect(idleActsSeen(0)).toBe(0);
    expect(idleActsSeen(IDLE_FIRST_REST_MS + IDLE_SEEN_MS - 1)).toBe(0);
    expect(idleActsSeen(IDLE_FIRST_REST_MS + IDLE_SEEN_MS)).toBe(1);
    expect(idleActsSeen(IDLE_FIRST_REST_MS + SLOT + IDLE_SEEN_MS - 1)).toBe(1);
    expect(idleActsSeen(IDLE_FIRST_REST_MS + SLOT + IDLE_SEEN_MS)).toBe(2);
    for (const t of [-1, Number.NaN, Number.POSITIVE_INFINITY]) expect(idleActsSeen(t)).toBe(0);
  });
});

describe("idle acts as a student really sees them (the same bookkeeping as the component)", () => {
  /** Quiet periods of the given lengths, one after the other; returns what he was seen doing, in order. */
  function watchQuietPeriods(lengthsMs: number[]): IdleAct[] {
    const seen: IdleAct[] = [];
    let turn = 0;
    for (const len of lengthsMs) {
      let last: IdleAct = "rest";
      let since = 0;
      for (let t = 0; t <= len; t += 250) {
        const act = idleActAt(t, turn);
        if (act !== last) { last = act; since = t; }
        if (act !== "rest" && t - since === IDLE_SEEN_MS) seen.push(act);
      }
      turn += idleActsSeen(len);
    }
    return seen;
  }
  it("page left open: coffee within 6 seconds, then code, then coffee", () => {
    expect(watchQuietPeriods([32000])).toEqual(["coffee", "code", "coffee", "code"]);
    expect(watchQuietPeriods([6000])).toEqual(["coffee"]);
  });
  it("found on staging: a keystroke every 10 to 16 seconds must not starve the coffee", () => {
    // the first plan gave code, code, code here and never coffee
    expect(watchQuietPeriods([10000, 10000, 10000])).toEqual(["coffee", "code", "coffee"]);
    const seen = watchQuietPeriods([16000, 16000, 16000]);
    expect(seen.filter((a) => a === "coffee").length).toBeGreaterThanOrEqual(2);
    expect(seen.filter((a) => a === "code").length).toBeGreaterThanOrEqual(2);
  });
  it("very short quiet moments: nothing starts, and his turn is not used up", () => {
    expect(watchQuietPeriods([2000, 2000, 2000, 2000])).toEqual([]);
    // two glimpses of coffee (0.5 s each) do not count, so the next real quiet moment still starts with coffee;
    // code starts 11.5 s into a quiet moment (2.5 rest + 5 coffee + 4 rest)
    expect(watchQuietPeriods([3000, 3000, 9000])).toEqual(["coffee"]);
    expect(watchQuietPeriods([3000, 3000, 13500])).toEqual(["coffee", "code"]);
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
