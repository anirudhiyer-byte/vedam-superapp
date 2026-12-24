import { describe, expect, it } from "vitest";
import { readFileSync } from "node:fs";
import { join } from "node:path";
import { seasonCss } from "./season-css";

/**
 * What Ved wears (source check of components/ved/ved-character.tsx). The drawing is SVG, so these tests check the
 * numbers that make it physically right: his hand is on the umbrella, the umbrella is over his head and leans into
 * the rain, the water misses him, the juice stays level, the muffler flies with the wind.
 */
const source = readFileSync(join(process.cwd(), "src/components/ved/ved-character.tsx"), "utf8");
const css = source.slice(source.indexOf("const CSS = `"));
const keyframes = (name: string) => new RegExp(`@keyframes ${name}\\{((?:[^{}]*\\{[^{}]*\\})+)\\}`).exec(css)?.[1] ?? "";
const turns = (name: string) => [...keyframes(name).matchAll(/rotate\((-?[\d.]+)deg\)/g)].map((m) => Number(m[1]));
const rad = (deg: number) => (deg * Math.PI) / 180;
/** A point turned by `deg` (clockwise on screen, as in SVG) and then moved. */
const place = ([x, y]: [number, number], deg: number, [ox, oy]: [number, number]): [number, number] => [ox + x * Math.cos(rad(deg)) - y * Math.sin(rad(deg)), oy + x * Math.sin(rad(deg)) + y * Math.cos(rad(deg))];

describe("the season reaches the drawing", () => {
  it("takes a season, asks seasonWear what that means, and marks the picture with it", () => {
    expect(source).toContain("season = null }");
    expect(source).toContain("const wear = seasonWear(season);");
    expect(source).toContain("${season ? ` ved-w-${season}` : \"\"}");
  });
  it("each thing is drawn only when he wears it", () => {
    for (const thing of ["wear.umbrella && (", "wear.sweater ? (", "wear.sunglasses && (", "wear.headLeaf && (", "wear.muffler && (", 'wear.drink === "juice" ? (']) expect(source, thing).toContain(thing);
    for (const thing of ["wear.mittens ?", "wear.mittens &&"]) expect(source, thing).toContain(thing);
  });
  it("still stops for reduced motion (one rule covers everything in the picture)", () => {
    expect(css).toContain("@media (prefers-reduced-motion:reduce){.ved-char *{animation:none!important;transition:none!important}}");
  });
});

describe("monsoon · the umbrella", () => {
  const origin = /wear\.umbrella && \(\s*<>\s*<g transform="translate\((\d+) (\d+)\) rotate\(([\d.]+)\)">/.exec(source)!;
  const grip: [number, number] = [Number(origin[1]), Number(origin[2])];
  const lean = Number(origin[3]);
  const armTurn = Number(/\.ved-char\.ved-w-monsoon \.ved-arm-l\{transform:rotate\((\d+)deg\);animation:none\}/.exec(css)![1]);

  it("his left hand is on the handle: the hand, with the arm turned for the umbrella, is where the umbrella starts", () => {
    // left shoulder at (256, 394); at rest the hand is 22 left and 52 below it
    const hand = place([-22, 52], armTurn, [256, 394]);
    expect(Math.hypot(hand[0] - grip[0], hand[1] - grip[1])).toBeLessThan(2);
  });
  it("that hand stays there in every scene (he types, waves and shrugs with the other one)", () => {
    // three class names beat the two of any scene rule (.ved-s-code .ved-arm-l …), so no scene can move this arm
    expect(css).toContain(".ved-char.ved-w-monsoon .ved-arm-l{transform:rotate(50deg);animation:none}");
    expect(css).not.toMatch(/\.ved-s-[a-z]+ \.ved-arm-l\{[^}]*!important/);
  });
  it("the top of the umbrella is right above the middle of his head, well clear of his antenna", () => {
    const top = place([0, -378], lean, grip);
    expect(Math.abs(top[0] - 320)).toBeLessThan(8); // his head is centred on x = 320
    expect(top[1]).toBeLessThan(120); // the antenna's glow reaches up to about y = 132
    const rimAboveHead = place([23, -300], lean, grip);
    expect(rimAboveHead[1]).toBeLessThan(139);
  });
  it("it leans to the right, into the rain: the right end of the rim is the low one (the rain in the sky leans the same way)", () => {
    const [left, right] = [place([-160, -300], lean, grip), place([160, -300], lean, grip)];
    expect(right[1]).toBeGreaterThan(left[1] + 60);
    expect(lean).toBeGreaterThan(10);
    expect(lean).toBeLessThan(25);
    // in the sky the rain sheet is turned clockwise too: drops come from the upper right
    expect(seasonCss("monsoon")).toMatch(/@keyframes ved-sky-slant\{0%\{transform:rotate\(9deg\)\}/);
  });
  it("water runs to the low end and falls from there, just outside his ear, so it misses him", () => {
    const low = place([160, -300], lean, grip);
    expect(low[0]).toBeGreaterThan(446); // his right ear ends at x = 446
    const drips = [...source.matchAll(/<g transform="translate\((\d+) (\d+)\)"><ellipse className="ved-drip ved-drip-([abc])"/g)].map((m) => ({ x: Number(m[1]), y: Number(m[2]), name: m[3] }));
    expect(drips.map((d) => d.name)).toEqual(["a", "b", "c"]);
    for (const d of drips.filter((x) => x.name !== "c")) expect(Math.hypot(d.x - low[0], d.y - low[1]), `drip ${d.name}`).toBeLessThan(6);
    for (const d of drips) expect(d.x > 446 || d.x < 194, `drip ${d.name} must fall outside his head and ears (x 194 to 446)`).toBe(true);
  });
  it("a drip falls faster and faster (gravity), and is not drawn while it waits or on the way back", () => {
    const drip = keyframes("ved-raindrip");
    expect(drip.match(/animation-timing-function:cubic-bezier\(\.55,0,1,\.45\)/g)).toHaveLength(3); // three drips a run, each one speeds up
    expect(drip.match(/translateY\(300px\) scale\(1\);opacity:\.55;animation-timing-function:step-end/g)).toHaveLength(3);
    expect(drip).toMatch(/^0%\{transform:translateY\(0\) scale\(\.2\);opacity:0\}/);
    expect(css).toContain(".ved-char .ved-drip{transform-box:fill-box;transform-origin:center;opacity:0}");
  });
  it("the picture shows more, in a box of the same shape, so the umbrella never covers the header", () => {
    const boxes = /wear\.umbrella \? "(\d+) (\d+) (\d+) (\d+)" : "(\d+) (\d+) (\d+) (\d+)"/.exec(source)!.slice(1).map(Number);
    const [x, y, w, h, , , w0, h0] = boxes;
    expect(Math.abs(w / h - w0 / h0)).toBeLessThan(0.002);
    const corners = [place([-160, -300], lean, grip), place([0, -393], lean, grip), place([160, -300], lean, grip)];
    for (const [cx, cy] of corners) {
      expect(cx).toBeGreaterThan(x);
      expect(cx).toBeLessThan(x + w);
      expect(cy).toBeGreaterThan(y);
    }
    expect(y + h).toBe(540); // his feet stay where they were
  });
  it("the answer card moves out from under the low end of the umbrella", () => {
    expect(source).toContain('wear.umbrella ? "translate(468 214) rotate(5)" : "translate(452 168) rotate(5)"');
  });
});

describe("summer · the cold drink and the sunglasses", () => {
  it("the juice stays level: when his arm tips the glass, the juice turns back by exactly the same angle, at the same moments", () => {
    const read = (name: string) => [...keyframes(name).matchAll(/([\d%,]+)\{transform:rotate\((-?[\d.]+)deg\)\}/g)].map((m) => [m[1], Number(m[2])] as const);
    const [sip, level] = [read("ved-sip"), read("ved-level")];
    expect(sip.length).toBe(3);
    expect(level.map(([at]) => at)).toEqual(sip.map(([at]) => at));
    const held = sip[0][1]; // the angle at which he holds the glass upright
    sip.forEach(([, arm], i) => expect(level[i][1], `stop ${i}`).toBe(held - arm === 0 ? 0 : held - arm));
    const pace = (rule: string) => /animation:ved-(?:sip|level) (\d+s ease-in-out) 1/.exec(rule)?.[1];
    expect(pace(/\.ved-s-coffee \.ved-liquid\{[^}]*\}/.exec(css)![0])).toBe(pace(/\.ved-s-coffee \.ved-arm-r\{[^}]*\}/.exec(css)![0]));
  });
  it("the juice turns round the middle of its own surface, inside the glass", () => {
    expect(source).toContain('<g clipPath={u("glass")}>');
    expect(source).toMatch(/<g transform="translate\(75 10\)"><g className="ved-liquid">\s*<rect x="-70" y="0"/);
    expect(css).toMatch(/\.ved-char \.ved-tail,[^{]*\.ved-char \.ved-liquid,[^{]*\{transform-origin:0 0\}/);
  });
  it("the lenses are tinted, not black: his eyes (and so his acting) show through", () => {
    const stops = [...(/<linearGradient id=\{`\$\{id\}lens`\}[^>]*>(.*?)<\/linearGradient>/.exec(source)?.[1] ?? "").matchAll(/stopOpacity="(\.\d+)"/g)].map((m) => Number(m[1]));
    expect(stops.length).toBe(3);
    for (const strength of stops) expect(strength).toBeLessThanOrEqual(0.65);
    // drawn after the eyes, in the head, so they sit on top of them
    expect(source.lastIndexOf("wear.sunglasses && (")).toBeGreaterThan(source.indexOf('className="ved-eyes"'));
  });
});

describe("winter · the muffler", () => {
  it("its ends fly to the right, the way the wind blows the snow, and never hang still or swing left", () => {
    for (const name of ["ved-flap-a", "ved-flap-b", "ved-flap-tip"]) {
      const angles = turns(name);
      expect(angles.length, name).toBeGreaterThanOrEqual(7);
      for (const a of angles) expect(a, name).toBeLessThan(0); // a hanging end turned by a negative angle swings to the right
      expect(angles[0]).toBe(angles.at(-1)); // the run joins on to itself
      expect(new Set(angles).size, `${name}: uneven, like gusts`).toBeGreaterThanOrEqual(5);
    }
    expect(seasonCss("winter")).toMatch(/translate3d\(16vh,122vh,0\)/); // the snow drifts right
  });
  it("the lower half of the long end follows a little late (it is hung from the upper half)", () => {
    expect(source).toMatch(/<g className="ved-tail ved-tail-a">[\s\S]*?<g transform="translate\(3 36\)"><g className="ved-tailtip">/);
    const [upper, tip] = [keyframes("ved-flap-a"), keyframes("ved-flap-tip")];
    const at = (k: string) => [...k.matchAll(/(\d+)%\{/g)].map((m) => Number(m[1]));
    // same number of gusts, each reaching the lower half a few percent later
    expect(at(tip).length).toBe(at(upper).length);
    at(upper).slice(1, -1).forEach((t, i) => expect(at(tip)[i + 1] - t, `gust ${i + 1}`).toBeGreaterThan(0));
  });
  it("even with no motion the ends lean with the wind", () => {
    expect(css).toContain(".ved-char .ved-tail-a{transform:rotate(-10deg);");
    expect(css).toContain(".ved-char .ved-tail-b{transform:rotate(-6deg);");
  });
  it("the sweater is cream so the orange and violet Vedam mark shows on it, and the mark is still on his chest", () => {
    const sweater = source.slice(source.indexOf("{wear.sweater ? ("), source.indexOf(") : (", source.indexOf("{wear.sweater ? (")));
    expect(sweater).toContain('<image href="/ved/mark.png"');
    expect(sweater).toContain('fill={u("wool")}');
    expect(sweater).toContain('fill={u("knit")}');
  });
});

describe("what he wears does not disturb his acting", () => {
  it("no two animations share a name: the umbrella's drip is not the sweat drop of the sorry scene", () => {
    const names = [...css.matchAll(/@keyframes ([\w-]+)\{/g)].map((m) => m[1]);
    expect(names.length).toBeGreaterThan(25);
    expect(names.filter((n, i) => names.indexOf(n) !== i)).toEqual([]);
    expect(css).toContain(".ved-s-sorry .ved-sweat{opacity:1;animation:ved-drip 1.7s ease-in infinite}");
    expect(keyframes("ved-drip")).toBe("0%{transform:translateY(-6px);opacity:0}25%{opacity:1}100%{transform:translateY(22px);opacity:0}");
  });
  it("every animation that is used exists", () => {
    const defined = new Set([...css.matchAll(/@keyframes ([\w-]+)\{/g)].map((m) => m[1]));
    const used = new Set([...css.matchAll(/animation:(ved-[a-z-]+)/g)].map((m) => m[1]).concat([...css.matchAll(/,(ved-[a-z-]+) [\d.]+s/g)].map((m) => m[1])));
    for (const name of used) expect(defined.has(name), name).toBe(true);
  });
});

describe("long runs here too: nothing he wears starts a new round more often than every 9 s", () => {
  it("muffler, umbrella, drips, glint and leaf", () => {
    const lengths = [...css.matchAll(/\.ved-char \.ved-(?:tail-[ab]|tailtip|umb|drip-[abc]|glint|headleaf)\{[^}]*animation:ved-[\w-]+ (\d+)s/g)].map((m) => Number(m[1]));
    expect(lengths.length).toBe(9);
    for (const seconds of lengths) expect(seconds).toBeGreaterThanOrEqual(9);
  });
});
