import { describe, expect, it } from "vitest";
import { readFileSync } from "node:fs";
import { join } from "node:path";
import { NEAR_FROM, NO_WEAR, SEASON_LOOK, SEASON_PIECE_RULES, VED_SEASONS, allowSeasonPreview, inkCss, seasonAt, seasonFromParam, seasonPieces, seasonWear, type SeasonInk, type VedSeason } from "./season";

/** A moment given as India time (IST = UTC + 5:30). Month is 1 to 12. */
const ist = (y: number, month: number, d: number, h = 12, min = 0, s = 0) => Date.UTC(y, month - 1, d, h, min, s) - 330 * 60_000;

describe("seasonAt · the season in India on a date", () => {
  it("every month has its season: winter Dec–Feb, summer Mar–May, monsoon Jun–Sep, autumn Oct–Nov", () => {
    const want: VedSeason[] = ["winter", "winter", "summer", "summer", "summer", "monsoon", "monsoon", "monsoon", "monsoon", "autumn", "autumn", "winter"];
    for (let m = 1; m <= 12; m++) {
      expect(seasonAt(ist(2027, m, 1, 0, 0, 0)), `first second of month ${m}`).toBe(want[m - 1]);
      expect(seasonAt(ist(2027, m, 15)), `middle of month ${m}`).toBe(want[m - 1]);
    }
  });
  it("the day this was built (24 Dec 2026) is winter", () => {
    expect(seasonAt(ist(2026, 12, 24, 12, 40))).toBe("winter");
  });
  it("changes at midnight in India, not at midnight UTC and not by the visitor's own clock", () => {
    expect(seasonAt(ist(2026, 11, 30, 23, 59, 59))).toBe("autumn");
    expect(seasonAt(ist(2026, 12, 1, 0, 0, 0))).toBe("winter");
    // 30 Nov 2026, 20:00 UTC is already 1 Dec, 01:30 in India
    expect(seasonAt(Date.UTC(2026, 10, 30, 20, 0, 0))).toBe("winter");
    // 28 Feb 2027, 18:29:59 UTC is still 28 Feb, 23:59:59 in India; one second later it is March
    expect(seasonAt(Date.UTC(2027, 1, 28, 18, 29, 59))).toBe("winter");
    expect(seasonAt(Date.UTC(2027, 1, 28, 18, 30, 0))).toBe("summer");
    expect(seasonAt(ist(2027, 5, 31, 23, 59, 59))).toBe("summer");
    expect(seasonAt(ist(2027, 6, 1, 0, 0, 0))).toBe("monsoon");
    expect(seasonAt(ist(2027, 9, 30, 23, 59, 59))).toBe("monsoon");
    expect(seasonAt(ist(2027, 10, 1, 0, 0, 0))).toBe("autumn");
  });
  it("a leap day is still winter", () => {
    expect(seasonAt(ist(2028, 2, 29))).toBe("winter");
  });
  it("not a real time → null (the page then shows the plain background)", () => {
    for (const bad of [Number.NaN, Number.POSITIVE_INFINITY, Number.NEGATIVE_INFINITY, 9e15, -9e15]) expect(seasonAt(bad)).toBeNull();
    expect(seasonAt("2026-12-24" as unknown as number)).toBeNull();
    expect(seasonAt(undefined as unknown as number)).toBeNull();
    expect(seasonAt(null as unknown as number)).toBeNull();
  });
});

describe("the test switch (?season=…)", () => {
  it("is allowed everywhere except production", () => {
    expect(allowSeasonPreview("production")).toBe(false);
    expect(allowSeasonPreview("preview")).toBe(true);
    expect(allowSeasonPreview("development")).toBe(true);
    expect(allowSeasonPreview(undefined)).toBe(true);
  });
  it("takes exactly the four season names", () => {
    for (const s of VED_SEASONS) expect(seasonFromParam(s, true)).toBe(s);
  });
  it("is ignored on production, whatever the address says", () => {
    for (const s of VED_SEASONS) expect(seasonFromParam(s, false)).toBeNull();
  });
  it("anything else → null: other words, other spelling, lists, object keys, nothing", () => {
    for (const bad of ["", "spring", "Winter", "WINTER", " winter", "winter ", "winter,summer", "constructor", "__proto__", "toString", "0", "<script>"]) expect(seasonFromParam(bad, true), bad).toBeNull();
    for (const bad of [undefined, null, 0, 1, true, ["winter"], { season: "winter" }]) expect(seasonFromParam(bad, true)).toBeNull();
  });
});

const FALLING = ["winter", "monsoon", "autumn"] as const;
const median = (xs: number[]) => [...xs].sort((x, y) => x - y)[Math.floor(xs.length / 2)];

describe("seasonPieces · snow, rain, leaves and sunlit dust", () => {
  it("is the same list every time (server and browser must draw the same HTML)", () => {
    for (const s of VED_SEASONS) {
      expect(seasonPieces(s)).toBe(seasonPieces(s));
      expect(JSON.stringify(seasonPieces(s))).toBe(JSON.stringify(seasonPieces(s)));
    }
  });
  it("40 snowflakes, 40 raindrops, 16 leaves, 12 specks of dust; never more than 40 (the page stays light)", () => {
    expect(seasonPieces("winter").length).toBe(40);
    expect(seasonPieces("monsoon").length).toBe(40);
    expect(seasonPieces("autumn").length).toBe(16);
    expect(seasonPieces("summer").length).toBe(12);
    for (const s of VED_SEASONS) expect(seasonPieces(s).length).toBe(SEASON_PIECE_RULES[s].count);
    for (const s of VED_SEASONS) expect(seasonPieces(s).length).toBeLessThanOrEqual(40);
  });
  it("every number of every piece is inside the limits of its season's rule", () => {
    for (const s of VED_SEASONS) {
      const l = SEASON_PIECE_RULES[s];
      const inside = (v: number, [a, b]: [number, number]) => v >= Math.min(a, b) - 0.01 && v <= Math.max(a, b) + 0.01;
      for (const p of seasonPieces(s)) {
        expect(p.x >= 0 && p.x <= 100, `${s} x`).toBe(true);
        expect(l.startsInside ? p.y >= 20 && p.y <= 100 : p.y === 0, `${s} y`).toBe(true);
        expect(p.depth >= 0 && p.depth <= 1, `${s} depth`).toBe(true);
        expect(inside(p.size, l.size), `${s} size ${p.size}`).toBe(true);
        expect(inside(p.fallS, l.fallS), `${s} fallS ${p.fallS}`).toBe(true);
        expect(inside(p.opacity, l.opacity), `${s} opacity ${p.opacity}`).toBe(true);
        expect(l.breadth ? inside(p.breadth, l.breadth) : p.breadth === p.size, `${s} breadth`).toBe(true);
        expect(p.swayPx).toBeGreaterThanOrEqual(0);
        expect(p.swayPx).toBeLessThanOrEqual(p.size * l.sway * 1.31);
        // one run of the animation = fallsPerRun crossings; it is already part-way through its run when the page opens
        expect(p.runS).toBeCloseTo(p.fallS * l.fallsPerRun, 1);
        expect(p.delayS).toBeLessThanOrEqual(0);
        expect(p.delayS).toBeGreaterThanOrEqual(-p.runS);
        expect(p.near).toBe(p.depth >= NEAR_FROM);
        for (const v of [p.x, p.y, p.depth, p.size, p.breadth, p.fallS, p.runS, p.delayS, p.swayPx, p.opacity]) expect(Number.isFinite(v)).toBe(true);
      }
    }
  });
  it("the rules are sane: a piece is never taller than the 70px it starts above the sky; rain does not swing", () => {
    for (const s of VED_SEASONS) {
      const l = SEASON_PIECE_RULES[s];
      expect(Math.max(...l.size)).toBeLessThanOrEqual(64);
      expect(Math.min(...l.size)).toBeGreaterThanOrEqual(2);
      expect(Number.isInteger(l.fallsPerRun) && l.fallsPerRun >= 1).toBe(true);
      expect(l.skew).toBeGreaterThanOrEqual(1);
    }
    expect(SEASON_PIECE_RULES.monsoon.sway).toBe(0);
    for (const p of seasonPieces("monsoon")) expect(p.swayPx).toBe(0);
  });

  // ── the physics the owner asked for (24 Dec 2026): these are what makes it look real ──
  it("depth decides everything: a nearer piece is bigger, crosses the screen faster and is stronger", () => {
    for (const s of VED_SEASONS) {
      const byDepth = [...seasonPieces(s)].sort((p, q) => p.depth - q.depth);
      for (let i = 1; i < byDepth.length; i++) {
        const [far, near] = [byDepth[i - 1], byDepth[i]];
        expect(near.size, `${s} size`).toBeGreaterThanOrEqual(far.size);
        expect(near.fallS, `${s} fallS`).toBeLessThanOrEqual(far.fallS);
        expect(near.opacity, `${s} opacity`).toBeGreaterThanOrEqual(far.opacity);
        expect(near.breadth, `${s} breadth`).toBeGreaterThanOrEqual(far.breadth);
      }
      // and not by a hair: the nearest is clearly bigger and faster than the farthest
      expect(byDepth.at(-1)!.size / byDepth[0].size, s).toBeGreaterThan(1.8);
      expect(byDepth[0].fallS / byDepth.at(-1)!.fallS, s).toBeGreaterThan(1.3);
    }
  });
  it("most pieces are far away and a few are close (soft, out of focus), like a real snowfall or shower", () => {
    for (const s of FALLING) {
      const pieces = seasonPieces(s);
      const near = pieces.filter((p) => p.near).length;
      expect(near, `${s} near`).toBeGreaterThanOrEqual(2);
      expect(near, `${s} near`).toBeLessThan(pieces.length / 2);
      expect(median(pieces.map((p) => p.depth)), `${s} median depth`).toBeLessThan(0.5);
    }
  });
  it("rain is far faster than snow or leaves; snow and leaves fall at about the same pace", () => {
    const pace = (s: VedSeason) => median(seasonPieces(s).map((p) => p.fallS));
    expect(pace("winter") / pace("monsoon")).toBeGreaterThan(6);
    expect(pace("autumn") / pace("monsoon")).toBeGreaterThan(6);
    expect(pace("winter") / pace("autumn")).toBeGreaterThan(0.6);
    expect(pace("winter") / pace("autumn")).toBeLessThan(1.7);
    // dust hangs in the air: much slower than anything that falls
    expect(pace("summer")).toBeGreaterThan(pace("winter") * 2);
  });
  it("a raindrop is a thin streak: 1 to 2.6 px wide, many times longer than wide, longer when nearer", () => {
    for (const p of seasonPieces("monsoon")) {
      expect(p.breadth).toBeGreaterThanOrEqual(1);
      expect(p.breadth).toBeLessThanOrEqual(2.6);
      expect(p.size / p.breadth).toBeGreaterThan(8);
    }
  });
  it("leaves come in all three outlines and colours, some swing and some tumble", () => {
    const leaves = seasonPieces("autumn");
    for (const key of ["shape", "tone"] as const) expect(new Set(leaves.map((p) => p[key])).size, key).toBe(3);
    expect(new Set(leaves.map((p) => p.kind)).size).toBe(2);
    expect(new Set(leaves.map((p) => `${p.shape}${p.tone}${p.kind}`)).size).toBeGreaterThanOrEqual(8);
  });
  it("the pieces are spread over the whole width, not bunched up", () => {
    for (const s of FALLING) {
      const xs = seasonPieces(s).map((p) => p.x);
      expect(new Set(xs).size, `${s}: no two pieces start at the same place`).toBe(xs.length);
      for (let q = 0; q < 4; q++) expect(xs.filter((x) => x >= q * 25 && x < (q + 1) * 25).length, `${s}: quarter ${q + 1}`).toBeGreaterThanOrEqual(2);
    }
  });
  it("no piece starts a new round of its animation more often than every 20 s, and they do not all start together", () => {
    // measured 24 Dec 2026: one-second rounds for 34 raindrops woke the page's main thread 57 times a second (season-css.ts)
    for (const s of VED_SEASONS) {
      const pieces = seasonPieces(s);
      for (const p of pieces) expect(p.runS, s).toBeGreaterThanOrEqual(20);
      expect(pieces.reduce((sum, p) => sum + 1 / p.runS, 0), `${s}: new rounds per second, all pieces together`).toBeLessThan(1.2);
      const starts = pieces.map((p) => Math.round(((-p.delayS / p.runS) % 1) * 100));
      expect(new Set(starts).size, `${s}: places in the run`).toBeGreaterThan(pieces.length * 0.7);
    }
  });
  it("an unknown season has no pieces", () => {
    expect(seasonPieces("spring" as VedSeason)).toEqual([]);
  });
});

describe("seasonWear · what Ved wears and drinks", () => {
  it("winter: sweater, muffler, mittens · summer: sunglasses and a cold juice · monsoon: umbrella · autumn: a leaf on his head", () => {
    expect(seasonWear("winter")).toEqual({ ...NO_WEAR, sweater: true, muffler: true, mittens: true });
    expect(seasonWear("summer")).toEqual({ ...NO_WEAR, sunglasses: true, drink: "juice" });
    expect(seasonWear("monsoon")).toEqual({ ...NO_WEAR, umbrella: true });
    expect(seasonWear("autumn")).toEqual({ ...NO_WEAR, headLeaf: true });
  });
  it("no season, or one we do not know → his usual T-shirt and coffee, nothing extra", () => {
    expect(NO_WEAR).toEqual({ sweater: false, muffler: false, mittens: false, sunglasses: false, umbrella: false, headLeaf: false, drink: "coffee" });
    for (const none of [null, undefined, "spring", "", "constructor", "__proto__", "toString"]) expect(seasonWear(none as VedSeason | null)).toBe(NO_WEAR);
  });
  it("every season dresses him differently, and each thing belongs to one season only", () => {
    expect(new Set(VED_SEASONS.map((s) => JSON.stringify(seasonWear(s)))).size).toBe(4);
    for (const thing of ["sweater", "muffler", "mittens", "sunglasses", "umbrella", "headLeaf"] as const) expect(VED_SEASONS.filter((s) => seasonWear(s)[thing]).length, thing).toBe(1);
    expect(VED_SEASONS.filter((s) => seasonWear(s).drink === "juice")).toEqual(["summer"]);
  });
});

/** WCAG 2 contrast between two solid colours ([r, g, b], 0 to 255). 4.5 or more is the rule for normal-size text. */
const luminance = ([r, g, b]: readonly number[]) => {
  const f = (v: number) => { const c = v / 255; return c <= 0.03928 ? c / 12.92 : ((c + 0.055) / 1.055) ** 2.4; };
  return 0.2126 * f(r) + 0.7152 * f(g) + 0.0722 * f(b);
};
const contrast = (a: readonly number[], b: readonly number[]) => { const [hi, lo] = [luminance(a), luminance(b)].sort((x, y) => y - x); return (hi + 0.05) / (lo + 0.05); };
const rgb = (hex: string) => [1, 3, 5].map((i) => Number.parseInt(hex.slice(i, i + 2), 16));
/** An ink drawn on top of a solid colour. */
const over = ([r, g, b, a]: SeasonInk, base: readonly number[]) => [r, g, b].map((v, i) => v * a + base[i] * (1 - a));

describe("the welcome line stays readable on every sky", () => {
  // the welcome line is the only text drawn straight on the sky; its colour comes from the chat page itself
  const chat = readFileSync(join(process.cwd(), "src/components/ved/ved-chat.tsx"), "utf8");
  const welcomeColour = /<p className="[^"]*text-\[(#[0-9A-Fa-f]{6})\][^"]*">\{WELCOME\}<\/p>/.exec(chat)?.[1];
  it("finds the colour of the welcome line in the chat page", () => {
    expect(welcomeColour).toMatch(/^#[0-9A-Fa-f]{6}$/);
  });
  const text = rgb(welcomeColour ?? "#000000");

  it("checks itself: black on white is 21:1, a colour on itself is 1:1, the order does not matter", () => {
    expect(contrast([0, 0, 0], [255, 255, 255])).toBeCloseTo(21, 5);
    expect(contrast([255, 255, 255], [0, 0, 0])).toBeCloseTo(21, 5);
    expect(contrast([120, 80, 200], [120, 80, 200])).toBeCloseTo(1, 5);
    expect(over([0, 0, 0, 0.5], [255, 255, 255])).toEqual([127.5, 127.5, 127.5]);
    expect(inkCss([78, 108, 162, 0.5])).toBe("rgba(78,108,162,0.5)");
  });
  it("every sky colour is given as #RRGGBB, top, middle, bottom", () => {
    for (const s of VED_SEASONS) {
      expect(SEASON_LOOK[s].sky).toHaveLength(3);
      for (const c of SEASON_LOOK[s].sky) expect(c).toMatch(/^#[0-9A-F]{6}$/);
    }
  });
  it("on the sky itself: 7:1 or more (well above the 4.5:1 rule) at the top, the middle and the bottom", () => {
    for (const s of VED_SEASONS) for (const c of SEASON_LOOK[s].sky) expect(contrast(text, rgb(c)), `${s} ${c}`).toBeGreaterThanOrEqual(7);
  });
  it("on a raindrop, a leaf, a cloud or a glow right behind a letter: still 4.5:1 or more", () => {
    for (const s of VED_SEASONS) {
      for (const [name, ink] of Object.entries(SEASON_LOOK[s].ink) as [string, SeasonInk][]) {
        expect(ink).toHaveLength(4);
        expect(ink[3]).toBeGreaterThan(0);
        expect(ink[3]).toBeLessThanOrEqual(1);
        for (const c of SEASON_LOOK[s].sky) expect(contrast(text, over(ink, rgb(c))), `${s} ${name} on ${c}`).toBeGreaterThanOrEqual(4.5);
      }
    }
  });
  it("this check can fail: a dark raindrop or a dark sky would be caught", () => {
    expect(contrast(text, over([40, 60, 110, 0.9], rgb(SEASON_LOOK.monsoon.sky[0])))).toBeLessThan(4.5);
    expect(contrast(text, rgb("#7C8AA5"))).toBeLessThan(4.5);
  });
});

describe("the season background is decoration only (source check of components/ved/ved-season.tsx)", () => {
  const source = readFileSync(join(process.cwd(), "src/components/ved/ved-season.tsx"), "utf8");
  it("is hidden from screen readers and can never take a click or a tap", () => {
    expect(source).toMatch(/<div aria-hidden className=\{`ved-sky ved-sky-\$\{season\} pointer-events-none absolute inset-0 -z-10 overflow-hidden`\}>/);
  });
  it("draws with the tested CSS and the tested list of pieces, and has no colours or keyframes of its own", () => {
    expect(source).toContain("<style>{seasonCss(season)}</style>");
    expect(source).toContain("seasonPieces(season).map(");
    expect(source).not.toMatch(/@keyframes|#[0-9A-Fa-f]{6}\b|rgba?\(/);
  });
  it("is not drawn again on every keystroke in the chat", () => {
    expect(source).toMatch(/export const VedSeasonBackdrop = memo\(/);
  });
  it("rain splashes also run for 20 s or more before a new round", () => {
    const list = /const SPLASHES[^=]*= (\[\[[^;]+\]\]);/.exec(source)?.[1];
    const splashes = JSON.parse(list ?? "[]") as [number, number, number][];
    expect(splashes.length).toBe(8);
    for (const [x, seconds, start] of splashes) {
      expect(x >= 0 && x <= 100).toBe(true);
      expect(seconds).toBeGreaterThanOrEqual(20);
      expect(start <= 0 && start >= -seconds).toBe(true);
    }
    expect(new Set(splashes.map(([, seconds]) => seconds)).size).toBeGreaterThanOrEqual(6); // out of step with each other
  });
  it("the chat page puts it behind Ved and the messages, only when there is a season, and dresses every Ved it draws", () => {
    const chat = readFileSync(join(process.cwd(), "src/components/ved/ved-chat.tsx"), "utf8");
    expect(chat).toMatch(/<div className="relative isolate flex min-h-0 flex-1 flex-col">\s*\{season && <VedSeasonBackdrop season=\{season\} \/>\}/);
    const veds = chat.match(/<VedCharacter [^>]*\/>/g) ?? [];
    expect(veds.length).toBe(5);
    for (const ved of veds) expect(ved).toContain("season={season}");
  });
  it("the page takes the season from the server clock, and the test switch only where it is allowed", () => {
    const page = readFileSync(join(process.cwd(), "src/app/ved/page.tsx"), "utf8");
    expect(page).toContain("seasonFromParam(sp.season, allowSeasonPreview(process.env.VERCEL_ENV)) ?? seasonAt(Date.now())");
  });
});
