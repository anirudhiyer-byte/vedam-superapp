/**
 * Ved chatbot · the CSS of the season sky (drawn by components/ved/ved-season.tsx). Pure text, no React, so it can be
 * tested: only transform and opacity move, nothing moves for reduced motion, every colour keeps the welcome line
 * readable. Every name starts with ved-sky (the character's own names start with ved- but never with ved-sky).
 *
 * MADE TO LOOK REAL (owner's direction, 24 Dec 2026). What each scene is built from, back to front:
 *   the sky itself (a natural gradient: deeper above, hazy near the ground) · soft clouds, fog or sun glare
 *   (blurred, no outlines) · the pieces in the air, far ones small / slow / faint and near ones big / fast / out of
 *   focus · the ground (snow, mist, fallen leaves).
 * The physics: one wind per scene. Snow, leaves, clouds, fog and Ved's muffler all go the same way, and a gust moves
 * the whole air at once (.ved-sky-air). Clouds and fog flow steadily in one direction, they never swing back.
 * Things fall at a steady speed (air drag), each along the same slanted line the wind gives it. Rain is all parallel
 * and the angle of the whole shower changes with the gusts. A leaf swings like a pendulum (fast in the middle, slow
 * at the ends, tilted into the slide) or tumbles over and over. Warm dust rises in the summer sun.
 *
 * A piece is one element: the element itself crosses the sky (a snowflake's swing is part of its path) and, for a
 * leaf, its ::before (the part you see) swings or turns over. Each piece gets its numbers from the list in season.ts:
 *   --ved-w size · --ved-b breadth · --ved-o strength · --ved-y start height · --ved-f seconds per crossing ·
 *   --ved-t seconds per run · --ved-d where in its run it starts · --ved-s swing
 * Distances are in vh (the window's height): the sky is a little shorter than the window, so a piece is out of sight
 * for the last part of its way, which is fine.
 *
 * WHY ONE RUN OF AN ANIMATION HOLDS MANY CROSSINGS (measured on the chat page, 24 Dec 2026)
 * React listens for "animationiteration" on the whole page, so the browser wakes the page's main thread (a style
 * recalculation) every time any CSS animation starts a new round. The first version gave every raindrop its own
 * animation of about one second: 34 drops → 57 wake-ups a second, almost one per frame. Now a piece falls many times
 * inside one long run: at the bottom it jumps back to the top with step-end, so it is never drawn on the way back.
 * The same for swinging, for splashes, and for clouds (one slow crossing per run).
 * Before / after numbers: docs/decisions/0003-ved-chatbot.md.
 */
import { SEASON_LOOK, SEASON_PIECE_RULES, inkCss, type SeasonInk, type VedSeason } from "./season";

const pct = (v: number) => `${Math.round(v * 1e4) / 1e4}%`;

/**
 * `falls` crossings in one run of the animation: at `top`, move to `bottom`, jump back to `top`, and again.
 * The jump is a step (step-end on the bottom frame): the piece stays at the bottom until the next crossing starts.
 */
export function fallKeyframes(name: string, falls: number, top: string, bottom: string): string {
  return pathKeyframes(name, falls, [top, bottom]);
}

/**
 * The same, through way-points: `path` = where the piece is at equal steps of one crossing (first = start, last =
 * end). A snowflake's small swing from side to side is part of its path, so a flake needs one animation, not two.
 */
export function pathKeyframes(name: string, falls: number, path: readonly string[]): string {
  const n = Number.isInteger(falls) && falls > 0 ? falls : 1;
  const points = path.length >= 2 ? path : [path[0] ?? "none", path[0] ?? "none"];
  const step = 100 / n;
  const last = points.length - 1;
  let frames = "";
  for (let i = 0; i < n; i++) {
    for (let j = 0; j < last; j++) frames += `${pct((i + j / last) * step)}{transform:${points[j]}}`;
    frames += `${pct((i + 1) * step - 0.001)}{transform:${points[last]};animation-timing-function:step-end}`;
  }
  return `@keyframes ${name}{${frames}100%{transform:${points[0]}}}`;
}

/**
 * `moves` moves in one run: `at(i)` is the transform when move i starts. The run must end where it began
 * (at(moves) looks the same as at(0)), so it repeats without a jump.
 * `ease(i)` (optional) = how move i speeds up or slows down, e.g. a pendulum: ease-in towards the middle, ease-out away.
 */
export function swingKeyframes(name: string, moves: number, at: (i: number) => string, ease?: (i: number) => string): string {
  const n = Number.isInteger(moves) && moves > 0 ? moves : 1;
  let frames = "";
  for (let i = 0; i <= n; i++) frames += `${pct((i * 100) / n)}{transform:${at(i)}${ease && i < n ? `;animation-timing-function:${ease(i)}` : ""}}`;
  return `@keyframes ${name}{${frames}}`;
}

/**
 * `pops` short events in one run (a splash, a drip): hidden, then `show` for `share` of the gap between two events,
 * ending at `end`, then hidden again until the next one. A step, so nothing is drawn while it waits.
 */
export function popKeyframes(name: string, pops: number, start: string, end: string, strength: number, share = 0.1): string {
  const n = Number.isInteger(pops) && pops > 0 ? pops : 1;
  const step = 100 / n;
  let frames = "";
  for (let i = 0; i < n; i++) {
    const t = i * step;
    frames += `${pct(t)}{transform:${start};opacity:0}${pct(t + step * share * 0.25)}{opacity:${strength}}${pct(t + step * share)}{transform:${end};opacity:0;animation-timing-function:step-end}`;
  }
  return `@keyframes ${name}{${frames}100%{transform:${start};opacity:0}}`;
}

/**
 * Snow: the way-points of one crossing, as five custom properties (--p0 … --p4) on each flake. The flake drifts
 * 16vh to the right over 122vh down (the wind), and swings its own --ved-s to one side and then the other on the
 * way. Every second flake (.ved-sky-m1) swings the opposite way first, so the snowfall does not move like a wave.
 */
export const SNOW_PATH = ["var(--p0)", "var(--p1)", "var(--p2)", "var(--p3)", "var(--p4)"] as const;
/** A leaf that swings: 4 moves make one full swing (left end, middle, right end, middle). 32 moves = 8 swings a run. */
export const LEAF_SWING_MOVES = 32;
/** A leaf that tumbles: each move is half a flip and an eighth of a turn. 16 moves = 8 flips, 2 turns. */
export const LEAF_TUMBLE_MOVES = 16;
/** One run of a leaf's swinging or tumbling lasts this many crossings. */
export const LEAF_RUN_FALLS = 3.2;
/** Rain splashes: this many per run of one splash. */
export const SPLASH_POPS = 8;

const L = SEASON_LOOK;
const sky = ([top, middle, bottom]: readonly [string, string, string]) => `linear-gradient(180deg,${top} 0%,${middle} 50%,${bottom} 100%)`;
const faded = ([r, g, b]: SeasonInk, a = 0) => inkCss([r, g, b, a]);
/** A soft round patch of one colour: solid in the middle, gone at the edge. Clouds, fog and glare are made of these. */
const puff = (colour: string, clear: string, w: number, h: number, x: number, y: number, core = 45) => `radial-gradient(ellipse ${w}% ${h}% at ${x}% ${y}%,${colour} 0 ${core}%,${clear} 100%)`;
const WHITE0 = "rgba(255,255,255,0)";

/**
 * The air: holds the pieces. A gust pushes all of it at once, then lets go (an uneven push, like real wind).
 * It starts left of the sky, because the wind carries the pieces to the right on their way down.
 * `crossing` = the name of the keyframes that take one piece across the sky.
 */
const air = (crossing: string) => `
.ved-sky-air{position:absolute;top:0;bottom:0;left:-22vh;right:-24px;animation:ved-sky-gust 46s ease-in-out infinite}
.ved-sky-piece{position:absolute;top:-70px;width:var(--ved-b);height:var(--ved-w);opacity:var(--ved-o);animation:${crossing} var(--ved-t) linear var(--ved-d) infinite}
.ved-sky-piece::before{content:"";display:block;width:100%;height:100%}
@keyframes ved-sky-gust{0%{transform:translateX(0)}18%{transform:translateX(12px)}31%{transform:translateX(-3px)}52%{transform:translateX(18px)}66%{transform:translateX(4px)}83%{transform:translateX(-7px)}100%{transform:translateX(0)}}`;

/** A wide band (cloud deck, fog, high cloud) that flows with the wind: twice the window wide, the same picture twice, moved by one window per run. */
const flow = (name: string, to: "right" | "left") => `@keyframes ${name}{from{transform:translate3d(${to === "right" ? "-100vw" : "0"},0,0)}to{transform:translate3d(${to === "right" ? "0" : "-100vw"},0,0)}}`;
const BAND = "position:absolute;left:0;width:200vw;background-size:100vw 100%;background-repeat:repeat-x";

/** Every season: nothing moves for reduced motion, and what only makes sense while moving is not shown. */
const REDUCED_MOTION = `
@media (prefers-reduced-motion:reduce){.ved-sky *,.ved-sky *::before,.ved-sky *::after{animation:none!important}.ved-sky-piece,.ved-sky-splash{display:none}}`;

const winterCloud = inkCss(L.winter.ink.cloud);
const snowEdge = inkCss(L.winter.ink.snowEdge);
const rain = inkCss(L.monsoon.ink.rain);
const stormCloud = inkCss(L.monsoon.ink.cloud);
const stormFar = inkCss(L.monsoon.ink.cloudFar);
const shade = inkCss(L.summer.ink.cloudShade);

/** The three leaf outlines (% of the leaf's box): pointed oval · five lobes · long and narrow. */
const LEAF_SHAPES = [
  "polygon(50% 0%,64% 8%,78% 22%,88% 40%,90% 58%,82% 76%,66% 90%,50% 100%,34% 90%,18% 76%,10% 58%,12% 40%,22% 22%,36% 8%)",
  "polygon(50% 0%,58% 20%,76% 10%,72% 32%,98% 34%,80% 52%,92% 72%,66% 68%,62% 88%,50% 78%,38% 88%,34% 68%,8% 72%,20% 52%,2% 34%,28% 32%,24% 10%,42% 20%)",
  "polygon(50% 0%,62% 14%,68% 34%,68% 60%,60% 84%,50% 100%,40% 84%,32% 60%,32% 34%,38% 14%)",
];
/** A leaf: its colour, a lighter side where the light falls, and a light midrib. No colour darker than the leaf itself. */
const LEAF = `
.ved-sky-leaf::before{background:linear-gradient(100deg,rgba(255,255,255,.3) 0 44%,rgba(255,246,222,.6) 46% 51%,${WHITE0} 53%),var(--ved-leaf);clip-path:${LEAF_SHAPES[0]}}
.ved-sky-leaf{--ved-leaf:${inkCss(L.autumn.ink.leaf0)};--ved-n:calc(var(--ved-s) * -1);--ved-up:calc(var(--ved-s) * -.22);--ved-dn:calc(var(--ved-s) * .22)}
.ved-sky-leaf.ved-sky-t1{--ved-leaf:${inkCss(L.autumn.ink.leaf1)}}
.ved-sky-leaf.ved-sky-t2{--ved-leaf:${inkCss(L.autumn.ink.leaf2)}}
.ved-sky-h1::before{clip-path:${LEAF_SHAPES[1]}}
.ved-sky-h2::before{clip-path:${LEAF_SHAPES[2]}}`;

const BY_SEASON: Record<VedSeason, string> = {
  // Overcast snowfall. Wind blows to the right: snow, the cloud deck and the fog all go that way.
  winter: `${air("ved-sky-fall")}
.ved-sky-winter{background:${sky(L.winter.sky)}}
.ved-sky-deck{${BAND};top:-30px;height:150px;background-image:${puff(winterCloud, faded(L.winter.ink.cloud), 20, 62, 14, 32)},${puff(winterCloud, faded(L.winter.ink.cloud), 26, 70, 42, 18)},${puff(winterCloud, faded(L.winter.ink.cloud), 18, 52, 68, 36)},${puff(winterCloud, faded(L.winter.ink.cloud), 16, 60, 88, 22)};filter:blur(10px);animation:ved-sky-flow 260s linear infinite}
.ved-sky-fog{${BAND};bottom:-20px;height:44%;max-height:280px;background-image:${puff("rgba(255,255,255,.85)", WHITE0, 30, 70, 18, 78, 30)},${puff("rgba(255,255,255,.8)", WHITE0, 34, 82, 55, 84, 30)},${puff("rgba(255,255,255,.85)", WHITE0, 24, 64, 86, 76, 30)};filter:blur(14px);animation:ved-sky-flow 140s linear infinite}
.ved-sky-ground{position:absolute;left:-8%;right:-8%;bottom:-34px;height:92px;background:${puff("#fff", WHITE0, 46, 96, 26, 100, 62)},${puff("#fff", WHITE0, 42, 80, 76, 100, 62)},${puff("#fff", WHITE0, 60, 46, 50, 100, 70)};filter:blur(2.5px)}
.ved-sky-winter .ved-sky-piece{--p0:translate3d(0,0,0);--p1:translate3d(calc(4vh + var(--ved-s)),30.5vh,0);--p2:translate3d(8vh,61vh,0);--p3:translate3d(calc(12vh - var(--ved-s)),91.5vh,0);--p4:translate3d(16vh,122vh,0)}
.ved-sky-winter .ved-sky-m1{--p1:translate3d(calc(4vh - var(--ved-s)),30.5vh,0);--p3:translate3d(calc(12vh + var(--ved-s)),91.5vh,0)}
.ved-sky-winter .ved-sky-piece::before{border-radius:50%;background:radial-gradient(circle,#fff 0 38%,rgba(255,255,255,.85) 50%,${snowEdge} 62%,${faded(L.winter.ink.snowEdge)} 76%)}
.ved-sky-winter .ved-sky-near::before{background:radial-gradient(circle,rgba(255,255,255,.95) 0 28%,rgba(255,255,255,.55) 58%,${WHITE0} 76%);filter:blur(1.4px)}
${pathKeyframes("ved-sky-fall", SEASON_PIECE_RULES.winter.fallsPerRun, SNOW_PATH)}
${flow("ved-sky-flow", "right")}
`,
  // A clear hot day. A light wind to the right carries the clouds; warm air lifts dust through the sunlight.
  summer: `${air("ved-sky-rise")}
.ved-sky-summer{background:${sky(L.summer.sky)}}
.ved-sky-halo{position:absolute;top:-270px;right:-270px;width:620px;height:620px;border-radius:50%;background:radial-gradient(circle,rgba(255,246,220,.85) 0,rgba(255,240,200,.38) 26%,rgba(255,240,200,0) 66%)}
.ved-sky-bloom{position:absolute;top:-90px;right:-90px;width:260px;height:260px;border-radius:50%;background:radial-gradient(circle,#fff 0 9%,#FFF8E1 16%,rgba(255,236,170,.7) 30%,rgba(255,228,140,0) 66%);animation:ved-sky-shimmer 9s ease-in-out infinite alternate}
.ved-sky-cloud{position:absolute;left:0;top:var(--ved-ctop);width:var(--ved-cw);height:calc(var(--ved-cw) * .42);animation:ved-sky-cross var(--ved-ct) linear var(--ved-cd) infinite}
.ved-sky-cloud::before,.ved-sky-cloud::after{content:"";position:absolute;inset:0}
.ved-sky-cloud::before{background:${puff(shade, faded(L.summer.ink.cloudShade), 26, 34, 30, 66)},${puff(shade, faded(L.summer.ink.cloudShade), 30, 40, 52, 60)},${puff(shade, faded(L.summer.ink.cloudShade), 24, 32, 72, 66)},${puff(shade, faded(L.summer.ink.cloudShade), 44, 22, 50, 80)};filter:blur(6px);transform:translateY(10%)}
.ved-sky-cloud::after{background:${puff("#fff", WHITE0, 20, 34, 24, 62, 62)},${puff("#fff", WHITE0, 18, 40, 38, 44, 62)},${puff("#fff", WHITE0, 24, 50, 54, 36, 62)},${puff("#fff", WHITE0, 18, 36, 70, 50, 62)},${puff("#fff", WHITE0, 16, 28, 82, 64, 62)},${puff("#fff", WHITE0, 46, 24, 52, 76, 66)};filter:blur(2.5px)}
.ved-sky-cloud-a{--ved-cw:clamp(150px,30vw,300px);--ved-ctop:22px;--ved-ct:300s;--ved-cd:-120s}
.ved-sky-cloud-b{--ved-cw:clamp(96px,20vw,200px);--ved-ctop:68px;--ved-ct:420s;--ved-cd:-290s;opacity:.85}
.ved-sky-summer .ved-sky-piece{top:var(--ved-y)}
.ved-sky-summer .ved-sky-piece::before{border-radius:50%;background:radial-gradient(circle,#fff 0 30%,rgba(255,244,200,.9) 45%,rgba(255,240,190,0) 75%)}
.ved-sky-summer .ved-sky-piece{--ved-q:var(--ved-s)}
.ved-sky-summer .ved-sky-m1{--ved-q:calc(var(--ved-s) * -1)}
@keyframes ved-sky-rise{0%{transform:translate3d(0,0,0);opacity:0}25%{transform:translate3d(calc(2.25vh + var(--ved-q)),-11.5vh,0);opacity:var(--ved-o)}50%{transform:translate3d(4.5vh,-23vh,0)}75%{transform:translate3d(calc(6.75vh - var(--ved-q)),-34.5vh,0);opacity:var(--ved-o)}100%{transform:translate3d(9vh,-46vh,0);opacity:0}}
@keyframes ved-sky-shimmer{from{transform:scale(1);opacity:.93}to{transform:scale(1.035);opacity:1}}
@keyframes ved-sky-cross{from{transform:translate3d(-45vw,0,0)}to{transform:translate3d(105vw,0,0)}}
`,
  // Steady rain. Wind blows to the left: the rain leans that way, the clouds move that way. The whole shower is
  // one sheet (.ved-sky-air, turned by the wind's angle), so every drop is parallel and a gust changes them all.
  monsoon: `
.ved-sky-monsoon{background:${sky(L.monsoon.sky)}}
.ved-sky-deck{${BAND};top:-34px;height:150px;background-image:${puff(stormCloud, faded(L.monsoon.ink.cloud), 24, 66, 12, 26)},${puff(stormCloud, faded(L.monsoon.ink.cloud), 30, 78, 40, 14)},${puff(stormCloud, faded(L.monsoon.ink.cloud), 22, 60, 66, 30)},${puff(stormCloud, faded(L.monsoon.ink.cloud), 20, 70, 90, 18)};filter:blur(9px);animation:ved-sky-flow 200s linear infinite}
.ved-sky-deck2{${BAND};top:-10px;height:150px;background-image:${puff(stormFar, faded(L.monsoon.ink.cloudFar), 28, 60, 26, 30)},${puff(stormFar, faded(L.monsoon.ink.cloudFar), 24, 56, 56, 40)},${puff(stormFar, faded(L.monsoon.ink.cloudFar), 26, 62, 82, 34)};filter:blur(12px);animation:ved-sky-flow 320s linear -90s infinite}
.ved-sky-air{position:absolute;left:-22%;width:144%;top:-14%;height:128%;animation:ved-sky-slant 38s ease-in-out infinite}
.ved-sky-piece{position:absolute;top:-70px;width:var(--ved-b);height:var(--ved-w);opacity:var(--ved-o);animation:ved-sky-fall var(--ved-t) linear var(--ved-d) infinite}
.ved-sky-piece::before{content:"";display:block;width:100%;height:100%;border-radius:2px;background:linear-gradient(180deg,${faded(L.monsoon.ink.rain, 0.06)},${rain})}
.ved-sky-near::before{filter:blur(.6px)}
.ved-sky-mist{position:absolute;left:0;right:0;bottom:0;height:24%;background:linear-gradient(180deg,${WHITE0},rgba(255,255,255,.6))}
.ved-sky-splash{position:absolute;bottom:4px;width:15px;height:5px;border:1px solid ${rain};border-radius:50%;opacity:0;animation:ved-sky-splash var(--ved-t) linear var(--ved-d) infinite}
${fallKeyframes("ved-sky-fall", SEASON_PIECE_RULES.monsoon.fallsPerRun, "none", "translateY(140vh)")}
${popKeyframes("ved-sky-splash", SPLASH_POPS, "scale(.25)", "scale(1.35)", 0.8)}
@keyframes ved-sky-slant{0%{transform:rotate(9deg)}22%{transform:rotate(11.5deg)}41%{transform:rotate(8deg)}63%{transform:rotate(10.5deg)}82%{transform:rotate(7.5deg)}100%{transform:rotate(9deg)}}
${flow("ved-sky-flow", "left")}
`,
  // A late autumn afternoon: low warm sun from the left, thin high cloud, leaves coming down on a light wind to the right.
  autumn: `${air("ved-sky-fall")}${LEAF}
.ved-sky-autumn{background:${sky(L.autumn.sky)}}
.ved-sky-glow{position:absolute;left:-30%;bottom:-34%;width:110%;height:86%;border-radius:50%;background:radial-gradient(ellipse 50% 50% at 50% 50%,${inkCss(L.autumn.ink.glow)} 0,${faded(L.autumn.ink.glow)} 100%)}
.ved-sky-cirrus{${BAND};top:10px;height:120px;background-image:${puff("rgba(255,255,255,.6)", WHITE0, 34, 10, 22, 28, 12)},${puff("rgba(255,255,255,.5)", WHITE0, 40, 8, 60, 58, 12)},${puff("rgba(255,255,255,.55)", WHITE0, 26, 9, 88, 24, 12)};filter:blur(6px);animation:ved-sky-flow 340s linear infinite}
.ved-sky-autumn .ved-sky-m0::before{animation:ved-sky-flutter calc(var(--ved-f) * ${LEAF_RUN_FALLS}) linear var(--ved-d) infinite}
.ved-sky-autumn .ved-sky-m1::before{animation:ved-sky-tumble calc(var(--ved-f) * ${LEAF_RUN_FALLS}) linear var(--ved-d) infinite}
.ved-sky-near::before{filter:blur(.8px)}
.ved-sky-lie{position:absolute;bottom:3px;width:var(--ved-w);height:var(--ved-w);opacity:.92}
.ved-sky-lie::before{content:"";display:block;width:100%;height:100%;transform:rotate(var(--ved-r)) scaleY(.55)}
${fallKeyframes("ved-sky-fall", SEASON_PIECE_RULES.autumn.fallsPerRun, "translate3d(0,0,0)", "translate3d(20vh,122vh,0)")}
${swingKeyframes("ved-sky-flutter", LEAF_SWING_MOVES, (i) => ["translate(var(--ved-n),var(--ved-up)) rotate(0deg)", "translate(0,var(--ved-dn)) rotate(26deg)", "translate(var(--ved-s),var(--ved-up)) rotate(0deg)", "translate(0,var(--ved-dn)) rotate(-26deg)"][i % 4], (i) => (i % 2 === 0 ? "ease-in" : "ease-out"))}
${swingKeyframes("ved-sky-tumble", LEAF_TUMBLE_MOVES, (i) => `translateX(${i % 2 === 0 ? "var(--ved-n)" : "var(--ved-s)"}) rotateX(${i * 180}deg) rotate(${i * 45}deg)`)}
${flow("ved-sky-flow", "right")}
`,
};

const built = (season: VedSeason) => (BY_SEASON[season] + REDUCED_MOTION).replace(/\n+/g, "\n").trim();
const CSS: Record<VedSeason, string> = { winter: built("winter"), summer: built("summer"), monsoon: built("monsoon"), autumn: built("autumn") };

/** The CSS for one season's sky (only that season's rules: the page shows one season). Built once. */
export const seasonCss = (season: VedSeason): string => CSS[season] ?? "";
