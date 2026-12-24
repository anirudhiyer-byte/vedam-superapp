import { describe, expect, it } from "vitest";
import { readFileSync } from "node:fs";
import { join } from "node:path";
import { SEASON_LOOK, SEASON_PIECE_RULES, VED_SEASONS, inkCss, seasonPieces, type SeasonInk, type VedSeason } from "./season";
import { LEAF_RUN_FALLS, LEAF_SWING_MOVES, LEAF_TUMBLE_MOVES, SNOW_PATH, SPLASH_POPS, fallKeyframes, pathKeyframes, popKeyframes, seasonCss, swingKeyframes } from "./season-css";

/** The frames of every @keyframes block in a piece of CSS: name → [[offset in %, declarations], …]. */
function keyframesOf(css: string): Map<string, [number, string][]> {
  const out = new Map<string, [number, string][]>();
  for (const m of css.matchAll(/@keyframes ([\w-]+)\{((?:[^{}]*\{[^{}]*\})+)\}/g)) {
    const frames: [number, string][] = [];
    for (const f of m[2].matchAll(/([^{}]+)\{([^{}]*)\}/g)) for (const sel of f[1].split(",")) frames.push([sel.trim() === "from" ? 0 : sel.trim() === "to" ? 100 : Number.parseFloat(sel), f[2]]);
    out.set(m[1], frames);
  }
  return out;
}
const frames = (s: VedSeason, name: string) => keyframesOf(seasonCss(s)).get(name) ?? [];

/** WCAG 2 contrast between two solid colours ([r, g, b], 0 to 255). */
const luminance = ([r, g, b]: readonly number[]) => {
  const f = (v: number) => { const c = v / 255; return c <= 0.03928 ? c / 12.92 : ((c + 0.055) / 1.055) ** 2.4; };
  return 0.2126 * f(r) + 0.7152 * f(g) + 0.0722 * f(b);
};
const contrast = (a: readonly number[], b: readonly number[]) => { const [hi, lo] = [luminance(a), luminance(b)].sort((x, y) => y - x); return (hi + 0.05) / (lo + 0.05); };
/** A CSS colour (#rgb, #rrggbb, rgb(), rgba()) as [r, g, b, strength]. */
function colour(css: string): [number, number, number, number] {
  if (css.startsWith("#")) {
    const h = css.length === 4 ? [...css.slice(1)].map((c) => c + c).join("") : css.slice(1);
    return [0, 2, 4].map((i) => Number.parseInt(h.slice(i, i + 2), 16)).concat(1) as [number, number, number, number];
  }
  const n = css.slice(css.indexOf("(") + 1, -1).split(",").map(Number);
  return [n[0], n[1], n[2], n.length > 3 ? n[3] : 1];
}
const over = ([r, g, b, a]: readonly number[], base: readonly number[]) => [r, g, b].map((v, i) => v * a + base[i] * (1 - a));

describe("fallKeyframes · many crossings in one run", () => {
  it("two crossings, written out", () => {
    expect(fallKeyframes("n", 2, "A", "B")).toBe("@keyframes n{0%{transform:A}49.999%{transform:B;animation-timing-function:step-end}50%{transform:A}99.999%{transform:B;animation-timing-function:step-end}100%{transform:A}}");
  });
  it("n crossings: starts at the top n times, reaches the bottom n times, ends at the top (so the next run joins on)", () => {
    for (const n of [1, 6, 40]) {
      const f = keyframesOf(fallKeyframes("x", n, "translate3d(0,0,0)", "translate3d(1vh,108vh,0)")).get("x")!;
      expect(f.length).toBe(2 * n + 1);
      expect(f.filter(([, d]) => d === "transform:translate3d(0,0,0)").length).toBe(n + 1);
      expect(f.filter(([, d]) => d.startsWith("transform:translate3d(1vh,108vh,0)")).length).toBe(n);
      expect(f[0][0]).toBe(0);
      expect(f.at(-1)![0]).toBe(100);
      for (let i = 1; i < f.length; i++) expect(f[i][0], `frame ${i}`).toBeGreaterThan(f[i - 1][0]);
    }
  });
  it("the way back to the top is a jump, never a slide: every bottom frame holds with step-end", () => {
    const f = keyframesOf(fallKeyframes("x", 8, "T", "B")).get("x")!;
    for (const [, d] of f) expect(d === "transform:T" || d === "transform:B;animation-timing-function:step-end").toBe(true);
    for (let i = 1; i < f.length; i += 2) expect(f[i + 1][0] - f[i][0]).toBeCloseTo(0.001, 6);
  });
  it("a count that is not a whole number above zero → one crossing", () => {
    for (const bad of [0, -3, 2.5, Number.NaN, Number.POSITIVE_INFINITY]) expect(fallKeyframes("x", bad, "A", "B")).toBe(fallKeyframes("x", 1, "A", "B"));
  });
});

describe("pathKeyframes · a crossing through way-points", () => {
  it("two crossings through three points, written out; the last point holds (step-end) until the next crossing", () => {
    expect(pathKeyframes("n", 2, ["A", "M", "B"])).toBe("@keyframes n{0%{transform:A}25%{transform:M}49.999%{transform:B;animation-timing-function:step-end}50%{transform:A}75%{transform:M}99.999%{transform:B;animation-timing-function:step-end}100%{transform:A}}");
  });
  it("with two points it is a plain crossing", () => {
    expect(pathKeyframes("n", 3, ["A", "B"])).toBe(fallKeyframes("n", 3, "A", "B"));
  });
  it("fewer than two points → it stays where it is; a bad count → one crossing", () => {
    expect(pathKeyframes("n", 1, ["A"])).toBe(pathKeyframes("n", 1, ["A", "A"]));
    expect(pathKeyframes("n", 1, [])).toBe(pathKeyframes("n", 1, ["none", "none"]));
    expect(pathKeyframes("n", 0, ["A", "B"])).toBe(pathKeyframes("n", 1, ["A", "B"]));
  });
});

describe("swingKeyframes and popKeyframes", () => {
  it("two moves, written out; with a pace for each move when one is given", () => {
    expect(swingKeyframes("n", 2, (i) => `P${i}`)).toBe("@keyframes n{0%{transform:P0}50%{transform:P1}100%{transform:P2}}");
    expect(swingKeyframes("n", 2, (i) => `P${i}`, (i) => (i === 0 ? "ease-in" : "ease-out"))).toBe("@keyframes n{0%{transform:P0;animation-timing-function:ease-in}50%{transform:P1;animation-timing-function:ease-out}100%{transform:P2}}");
  });
  it("two pops, written out: hidden, shown for a tenth of the gap, hidden again (a step, nothing drawn while waiting)", () => {
    expect(popKeyframes("n", 2, "S", "E", 0.8)).toBe("@keyframes n{0%{transform:S;opacity:0}1.25%{opacity:0.8}5%{transform:E;opacity:0;animation-timing-function:step-end}50%{transform:S;opacity:0}51.25%{opacity:0.8}55%{transform:E;opacity:0;animation-timing-function:step-end}100%{transform:S;opacity:0}}");
  });
  it("counts that are not whole numbers above zero → one move, one pop", () => {
    for (const bad of [0, -1, 1.5, Number.NaN]) {
      expect(swingKeyframes("x", bad, (i) => `P${i}`)).toBe(swingKeyframes("x", 1, (i) => `P${i}`));
      expect(popKeyframes("x", bad, "S", "E", 1)).toBe(popKeyframes("x", 1, "S", "E", 1));
    }
  });
});

describe("seasonCss · the sky of each season", () => {
  it("every season has CSS, built once (the same text every time) and only for that season", () => {
    for (const s of VED_SEASONS) {
      expect(seasonCss(s)).toBe(seasonCss(s));
      expect(seasonCss(s).length).toBeGreaterThan(500);
      for (const other of VED_SEASONS) if (other !== s) expect(seasonCss(s), `${s} must not carry ${other}`).not.toContain(`.ved-sky-${other}`);
    }
    expect(seasonCss("spring" as VedSeason)).toBe("");
  });
  it("stays small: under 9,000 characters a season", () => {
    for (const s of VED_SEASONS) expect(seasonCss(s).length, s).toBeLessThan(9000);
  });
  it("the sky colours and every named darker colour come from the colour table", () => {
    for (const s of VED_SEASONS) {
      const [top, middle, bottom] = SEASON_LOOK[s].sky;
      expect(seasonCss(s)).toContain(`.ved-sky-${s}{background:linear-gradient(180deg,${top} 0%,${middle} 50%,${bottom} 100%)`);
      for (const [name, ink] of Object.entries(SEASON_LOOK[s].ink) as [string, SeasonInk][]) expect(seasonCss(s), `${s}.${name}`).toContain(inkCss(ink));
    }
  });
  it("EVERY colour a sky uses keeps the welcome line readable: 4.5:1 or more when it is drawn over any colour of that sky", () => {
    const chat = readFileSync(join(process.cwd(), "src/components/ved/ved-chat.tsx"), "utf8");
    const text = colour(/<p className="[^"]*text-\[(#[0-9A-Fa-f]{6})\][^"]*">\{WELCOME\}<\/p>/.exec(chat)![1]);
    for (const s of VED_SEASONS) {
      const used = [...new Set(seasonCss(s).match(/#[0-9A-Fa-f]{6}\b|#[0-9A-Fa-f]{3}\b|rgba?\([^)]*\)/g) ?? [])];
      expect(used.length, s).toBeGreaterThan(4);
      for (const c of used) for (const base of SEASON_LOOK[s].sky) expect(contrast(text, over(colour(c), colour(base))), `${s}: ${c} over ${base}`).toBeGreaterThanOrEqual(4.5);
    }
    // the check can fail: a storm-dark cloud or a black raindrop would be caught
    expect(contrast(text, over(colour("rgba(60,70,90,1)"), colour(SEASON_LOOK.monsoon.sky[0])))).toBeLessThan(4.5);
    expect(colour("#fff")).toEqual([255, 255, 255, 1]);
    expect(colour("rgba(90,118,170,0.48)")).toEqual([90, 118, 170, 0.48]);
  });
  it("only transform and opacity ever move (work the browser can do off the main thread)", () => {
    for (const s of VED_SEASONS) {
      const all = keyframesOf(seasonCss(s));
      expect(all.size, s).toBeGreaterThan(2);
      for (const [name, f] of all) for (const [, declarations] of f) {
        const props = declarations.split(";").filter(Boolean).map((d) => d.split(":")[0].trim());
        expect(props.filter((p) => p !== "transform" && p !== "opacity" && p !== "animation-timing-function"), `${s} ${name}`).toEqual([]);
      }
    }
  });
  it("every animation that is used has its keyframes, and no keyframes are left unused", () => {
    for (const s of VED_SEASONS) {
      const css = seasonCss(s);
      const defined = [...keyframesOf(css).keys()].sort();
      const used = [...new Set([...css.matchAll(/animation:(ved-sky-[\w-]+)/g)].map((m) => m[1]))].sort();
      expect(used, s).toEqual(defined);
    }
  });
  it("nothing moves for visitors who ask for reduced motion, and the pieces in the air are not shown", () => {
    for (const s of VED_SEASONS) expect(seasonCss(s), s).toContain("@media (prefers-reduced-motion:reduce){.ved-sky *,.ved-sky *::before,.ved-sky *::after{animation:none!important}.ved-sky-piece,.ved-sky-splash{display:none}}");
  });
  it("soft, not drawn with outlines: clouds, fog and near pieces are blurred; nothing has a hard border except a splash ring", () => {
    for (const s of VED_SEASONS) expect(seasonCss(s), s).toMatch(/filter:blur\(/);
    for (const s of ["winter", "summer", "autumn"] as const) expect(seasonCss(s), s).not.toMatch(/border:\d/);
    expect(seasonCss("monsoon").match(/border:\d/g)).toHaveLength(1);
  });
});

describe("the physics of each sky", () => {
  it("no animation with a fixed length starts a new round more often than every 9 s (each new round wakes the page)", () => {
    const fixedLengths = (s: VedSeason) => [...seasonCss(s).matchAll(/animation:ved-sky-[\w-]+ ([\d.]+)s/g)].map((m) => Number(m[1])).sort((a, b) => a - b);
    expect(fixedLengths("winter")).toEqual([46, 140, 260]); // gusts, fog, cloud deck
    expect(fixedLengths("summer")).toEqual([9, 46]); // the sun's shimmer, gusts
    expect(fixedLengths("monsoon")).toEqual([38, 200, 320]); // the changing lean of the rain, two cloud decks
    expect(fixedLengths("autumn")).toEqual([46, 340]); // gusts, high cloud
    // summer clouds cross once in 300 s and 420 s
    expect(seasonCss("summer")).toMatch(/--ved-ct:300s/);
    expect(seasonCss("summer")).toMatch(/--ved-ct:420s/);
  });
  it("a snowflake, a raindrop and a speck of dust need ONE animation each (measured: the page pays for every running animation each time it wakes)", () => {
    for (const s of ["winter", "summer", "monsoon"] as const) expect(seasonCss(s), s).not.toMatch(/::before\{[^}]*animation:/);
    // only a leaf has a second one: it has to turn over
    expect(seasonCss("autumn").match(/::before\{[^}]*animation:/g)).toHaveLength(2);
  });
  it("the swing or tumble of a leaf also runs 20 s or more", () => {
    for (const p of seasonPieces("autumn")) expect(p.fallS * LEAF_RUN_FALLS).toBeGreaterThanOrEqual(20);
    expect(seasonCss("autumn")).toContain(`animation:ved-sky-flutter calc(var(--ved-f) * ${LEAF_RUN_FALLS}) linear var(--ved-d) infinite`);
    expect(seasonCss("autumn")).toContain(`animation:ved-sky-tumble calc(var(--ved-f) * ${LEAF_RUN_FALLS}) linear var(--ved-d) infinite`);
  });
  it("each crossing animation holds as many crossings as its rule says", () => {
    for (const s of ["monsoon", "autumn"] as const) expect(frames(s, "ved-sky-fall").length, s).toBe(2 * SEASON_PIECE_RULES[s].fallsPerRun + 1);
    // a snow crossing has five way-points, so five frames, plus the one frame that closes the run
    expect(frames("winter", "ved-sky-fall").length).toBe(SNOW_PATH.length * SEASON_PIECE_RULES.winter.fallsPerRun + 1);
    expect(keyframesOf(seasonCss("summer")).has("ved-sky-fall")).toBe(false);
    expect(frames("monsoon", "ved-sky-splash").length).toBe(3 * SPLASH_POPS + 1);
  });
  it("things fall at a steady speed (air drag): every crossing is linear", () => {
    for (const s of VED_SEASONS) expect(seasonCss(s), s).toMatch(/\.ved-sky-piece\{[^}]*animation:ved-sky-(fall|rise) var\(--ved-t\) linear var\(--ved-d\) infinite\}/);
  });
  it("winter and autumn: one wind, to the right. Pieces drift right as they fall, and cloud and fog flow right", () => {
    for (const s of ["winter", "autumn"] as const) {
      // autumn: the end of a crossing is written in the keyframes · winter: it is the flake's last way-point (--p4)
      const bottom = s === "winter" ? /--p4:(translate3d\([^)]*\))/.exec(seasonCss(s))![1] : frames(s, "ved-sky-fall")[1][1];
      const [, dx, dy] = /translate3d\((\d+)vh,(\d+)vh,0\)/.exec(bottom)!.map(Number);
      expect(dx, s).toBeGreaterThan(0);
      // a slant of 5° to 12° from straight down: a breeze, not a storm
      const slant = (Math.atan(dx / dy) * 180) / Math.PI;
      expect(slant, s).toBeGreaterThan(5);
      expect(slant, s).toBeLessThan(12);
      expect(seasonCss(s)).toContain("@keyframes ved-sky-flow{from{transform:translate3d(-100vw,0,0)}to{transform:translate3d(0,0,0)}}");
      // the air starts left of the sky, so the left edge does not run out of pieces
      expect(seasonCss(s)).toMatch(/\.ved-sky-air\{[^}]*left:-22vh/);
    }
  });
  it("clouds, fog and high cloud flow steadily one way; they never swing back", () => {
    for (const s of VED_SEASONS) {
      expect(seasonCss(s), s).not.toMatch(/ved-sky-(flow|cross)[^;}]*alternate/);
      for (const m of seasonCss(s).matchAll(/animation:ved-sky-(?:flow|cross) [^;}]*/g)) expect(m[0], s).toContain("linear");
    }
    expect(seasonCss("summer")).toContain("@keyframes ved-sky-cross{from{transform:translate3d(-45vw,0,0)}to{transform:translate3d(105vw,0,0)}}");
  });
  it("a gust moves all the air at once, unevenly, and lets go again", () => {
    for (const s of ["winter", "summer", "autumn"] as const) {
      const gust = frames(s, "ved-sky-gust").map(([, d]) => Number(/translateX\((-?\d+)(?:px)?\)/.exec(d)![1]));
      expect(gust[0]).toBe(0);
      expect(gust.at(-1)).toBe(0);
      expect(new Set(gust).size).toBeGreaterThanOrEqual(5);
      expect(Math.max(...gust)).toBeLessThanOrEqual(24);
    }
  });
  it("monsoon: the rain is one sheet. Every drop falls straight down inside it (all parallel), the sheet leans 7° to 12° to the left and the lean changes with the gusts; the clouds go left too", () => {
    for (const [, d] of frames("monsoon", "ved-sky-fall")) expect(d === "transform:none" || d === "transform:translateY(140vh);animation-timing-function:step-end").toBe(true);
    const lean = frames("monsoon", "ved-sky-slant").map(([, d]) => Number(/^transform:rotate\(([\d.]+)deg\)$/.exec(d)![1]));
    expect(Math.min(...lean)).toBeGreaterThanOrEqual(7);
    expect(Math.max(...lean)).toBeLessThanOrEqual(12);
    expect(new Set(lean).size).toBeGreaterThanOrEqual(5);
    expect(lean[0]).toBe(lean.at(-1));
    expect(seasonCss("monsoon")).toContain("@keyframes ved-sky-flow{from{transform:translate3d(0,0,0)}to{transform:translate3d(-100vw,0,0)}}");
    // the sheet is wider and taller than the sky, so its corners stay covered when it leans
    expect(seasonCss("monsoon")).toMatch(/\.ved-sky-air\{position:absolute;left:-22%;width:144%;top:-14%;height:128%/);
  });
  it("a swinging leaf moves like a pendulum: fast through the middle, slow at the ends, tilted into the slide, lowest in the middle", () => {
    const f = frames("autumn", "ved-sky-flutter");
    expect(f.length).toBe(LEAF_SWING_MOVES + 1);
    expect(LEAF_SWING_MOVES % 4).toBe(0);
    f.slice(0, -1).forEach(([, d], i) => {
      const end = i % 2 === 0;
      expect(d, `move ${i}`).toContain(end ? "animation-timing-function:ease-in" : "animation-timing-function:ease-out"); // speeds up towards the middle, slows towards an end
      expect(d).toContain(end ? "rotate(0deg)" : i % 4 === 1 ? "rotate(26deg)" : "rotate(-26deg)"); // level at the ends, tilted mid-slide, the other way on the way back
      expect(d).toContain(end ? "var(--ved-up)" : "var(--ved-dn)"); // a little higher at the ends
    });
    expect(f.at(-1)![1]).toBe(f[0][1].split(";")[0]); // the run ends where it began
  });
  it("a tumbling leaf turns over and over: whole flips and whole turns in a run, so it repeats without a jump", () => {
    const f = frames("autumn", "ved-sky-tumble");
    expect(f.length).toBe(LEAF_TUMBLE_MOVES + 1);
    const read = (d: string) => /^transform:translateX\((.+?)\) rotateX\((\d+)deg\) rotate\((\d+)deg\)$/.exec(d)!;
    expect(read(f[0][1])[1]).toBe(read(f.at(-1)![1])[1]);
    expect(Number(read(f.at(-1)![1])[2]) % 360).toBe(0);
    expect(Number(read(f.at(-1)![1])[3]) % 360).toBe(0);
  });
  it("a snowflake swings to one side and then the other on its way down, by its own amount; its path follows the wind", () => {
    const css = seasonCss("winter");
    /** The value of one custom property in one rule of the CSS. */
    const point = (name: string, rule = ".ved-sky-winter .ved-sky-piece") => {
      const body = new RegExp(`${rule.replace(/\./g, "\\.")}\\{([^}]*)\\}`).exec(css)![1];
      return body.split(";").find((d) => d.startsWith(`${name}:`))!.slice(name.length + 1);
    };
    expect(point("--p0")).toBe("translate3d(0,0,0)");
    expect(point("--p1")).toBe("translate3d(calc(4vh + var(--ved-s)),30.5vh,0)");
    expect(point("--p2")).toBe("translate3d(8vh,61vh,0)");
    expect(point("--p3")).toBe("translate3d(calc(12vh - var(--ved-s)),91.5vh,0)");
    expect(point("--p4")).toBe("translate3d(16vh,122vh,0)");
    // without the swing the five points lie on one straight line: the wind's slant
    for (const [x, y] of [[4, 30.5], [8, 61], [12, 91.5], [16, 122]]) expect(x / y).toBeCloseTo(16 / 122, 6);
    // every second flake swings the other way first, so the snowfall does not move like one wave
    expect(point("--p1", ".ved-sky-winter .ved-sky-m1")).toBe("translate3d(calc(4vh - var(--ved-s)),30.5vh,0)");
    expect(point("--p3", ".ved-sky-winter .ved-sky-m1")).toBe("translate3d(calc(12vh + var(--ved-s)),91.5vh,0)");
    expect(new Set(seasonPieces("winter").map((p) => p.kind)).size).toBe(2);
    for (const [, d] of frames("winter", "ved-sky-fall")) expect(d).toMatch(/^transform:var\(--p[0-4]\)(;animation-timing-function:step-end)?$/);
  });
  it("summer: warm air lifts the dust (up, and a little with the wind), wobbling, fading in and out so it never pops", () => {
    const f = frames("summer", "ved-sky-rise");
    expect(f.map(([at]) => at)).toEqual([0, 25, 50, 75, 100]);
    expect(f[0][1]).toBe("transform:translate3d(0,0,0);opacity:0");
    expect(f[1][1]).toBe("transform:translate3d(calc(2.25vh + var(--ved-q)),-11.5vh,0);opacity:var(--ved-o)");
    expect(f[3][1]).toBe("transform:translate3d(calc(6.75vh - var(--ved-q)),-34.5vh,0);opacity:var(--ved-o)");
    expect(f[4][1]).toBe("transform:translate3d(9vh,-46vh,0);opacity:0");
    expect(seasonCss("summer")).toMatch(/\.ved-sky-summer \.ved-sky-piece\{top:var\(--ved-y\)\}/);
    expect(seasonCss("summer")).toContain(".ved-sky-summer .ved-sky-m1{--ved-q:calc(var(--ved-s) * -1)}");
  });
  it("summer: the sun is a soft glare, not a disc with rays; it does not turn", () => {
    expect(seasonCss("summer")).not.toMatch(/conic-gradient|rotate\(/);
    expect(seasonCss("summer")).toContain(".ved-sky-halo{");
    expect(seasonCss("summer")).toContain(".ved-sky-bloom{");
  });
});

describe("the drawing and the CSS fit together (source check of components/ved/ved-season.tsx)", () => {
  const source = readFileSync(join(process.cwd(), "src/components/ved/ved-season.tsx"), "utf8");
  const block = (season: VedSeason) => new RegExp(`\\{season === "${season}" && \\(([\\s\\S]*?)\\n      \\)\\}`).exec(source)?.[1] ?? "";
  it("every class a season draws has a rule in that season's CSS", () => {
    for (const s of VED_SEASONS) {
      const classes = [...new Set(block(s).match(/ved-sky-[a-z][a-z0-9-]*[a-z0-9]/g) ?? [])].filter((c) => !/^ved-sky-[th]$/.test(c));
      expect(classes.length, s).toBeGreaterThanOrEqual(2);
      for (const c of classes) expect(seasonCss(s), `${s} .${c}`).toMatch(new RegExp(`\\.${c}[{,:.\\s]`));
      expect(block(s), s).toContain("{air}");
      for (const c of ["ved-sky-air", "ved-sky-piece"]) expect(seasonCss(s), `${s} .${c}`).toContain(`.${c}{`);
    }
  });
  it("every number a piece is given is used by the CSS, and the CSS asks for no number that is not given", () => {
    const given = [...new Set([...source.matchAll(/"(--ved-[a-z]+)":/g)].map((m) => m[1]))].sort();
    expect(given).toEqual(["--ved-b", "--ved-d", "--ved-f", "--ved-o", "--ved-r", "--ved-s", "--ved-t", "--ved-w", "--ved-y"]);
    const asked = new Set<string>();
    for (const s of VED_SEASONS) for (const m of seasonCss(s).matchAll(/var\((--ved-[a-z]+)\)/g)) asked.add(m[1]);
    // set by the CSS itself: cloud size / height / pace / start, the leaf's colour and its three swing distances, the dust's wobble
    const own = ["--ved-cw", "--ved-ctop", "--ved-ct", "--ved-cd", "--ved-leaf", "--ved-n", "--ved-up", "--ved-dn", "--ved-q"];
    for (const name of asked) if (!own.includes(name)) expect(given, name).toContain(name);
    for (const name of given) expect([...asked], name).toContain(name);
    for (const name of own) expect(VED_SEASONS.some((s) => seasonCss(s).includes(`${name}:`)), name).toBe(true);
  });
});
