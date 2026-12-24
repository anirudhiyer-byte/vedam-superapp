/**
 * Ved chatbot · the season behind the chat (owner's request, 24 Dec 2026). Pure functions: no React and no clock of
 * their own. The page gives the time, the component (components/ved/ved-season.tsx) only draws what these return.
 *
 * The season follows the date in India (IST), not the visitor's clock and not real weather: every visitor sees the
 * same background, there is no network call and no location is needed.
 *
 * Data structure: a 12-entry lookup (month → season) → O(1).
 * The pieces in the air (snow, rain, leaves, sunlit dust) are a fixed list per season, built once when this file
 * loads: O(N), N ≤ 40. Their place, depth and speed come from a formula, not from Math.random, so the server and the
 * browser draw the same HTML (no hydration mismatch) and a screenshot is the same every time.
 * The CSS that moves them is built in season-css.ts. What Ved wears in each season: seasonWear, at the end.
 *
 * Made to look real, not like a cartoon (owner's direction, 24 Dec 2026). The rules every scene follows:
 *   depth    a piece that is nearer is bigger, crosses the screen faster and is softer; far ones are small, slow, faint
 *   wind     one wind per scene: everything drifts the same way, and gusts move all of it together
 *   gravity  rain falls fast and straight, snow slowly, leaves swing or tumble; all at a steady speed (air drag)
 */
export const VED_SEASONS = ["winter", "summer", "monsoon", "autumn"] as const;
export type VedSeason = (typeof VED_SEASONS)[number];

/** January … December. The four seasons of India: winter Dec–Feb, summer Mar–May, monsoon Jun–Sep, autumn Oct–Nov. */
const SEASON_BY_MONTH: readonly VedSeason[] = [
  "winter", "winter",
  "summer", "summer", "summer",
  "monsoon", "monsoon", "monsoon", "monsoon",
  "autumn", "autumn",
  "winter",
];

const IST_OFFSET_MS = 330 * 60_000;

/** The season in India at this moment (milliseconds since 1970, as Date.now() gives). Not a real time → null. */
export function seasonAt(nowMs: number): VedSeason | null {
  if (typeof nowMs !== "number" || !Number.isFinite(nowMs)) return null;
  const month = new Date(nowMs + IST_OFFSET_MS).getUTCMonth();
  return Number.isNaN(month) ? null : SEASON_BY_MONTH[month];
}

/**
 * TEST SWITCH: /ved?season=monsoon shows that season without waiting for the month. Allowed outside production only
 * (same rule as the PeerPath sample data, lib/peerpath/admin-demo.ts); on production the address is ignored.
 */
export const allowSeasonPreview = (vercelEnv: string | undefined) => vercelEnv !== "production";

/** The season named in the address, only when previews are allowed and the value is exactly one of the four. */
export function seasonFromParam(value: unknown, allowed: boolean): VedSeason | null {
  if (!allowed || typeof value !== "string") return null;
  return (VED_SEASONS as readonly string[]).includes(value) ? (value as VedSeason) : null;
}

/** A colour with its strength: [red, green, blue, strength]. Strength 1 = solid, 0 = invisible. */
export type SeasonInk = readonly [number, number, number, number];

/**
 * The colours of each sky. They live here, not in the component's CSS, so a test can prove that the welcome line stays
 * readable (it is the only text drawn straight on the sky; chat bubbles have their own solid background):
 *   sky  top → middle → bottom
 *   ink  the named things on that sky that are DARKER than the sky. A raindrop or a leaf can pass right behind a
 *        letter, so the text must be readable on the piece as well.
 * The tests ask for a contrast of 4.5:1 or more: on every sky colour, on every ink, and (season-css.test.ts) on every
 * single colour that appears in a season's CSS. Change a colour → run the tests.
 */
export const SEASON_LOOK = {
  winter: { sky: ["#BFD0E8", "#D2DEEF", "#E9EFF7"], ink: { snowEdge: [104, 134, 186, 0.4], cloud: [168, 184, 208, 0.7] } },
  summer: { sky: ["#A9D4F7", "#CFE8FB", "#F4F3EA"], ink: { cloudShade: [176, 196, 222, 0.9] } },
  monsoon: { sky: ["#BAC7DA", "#CDD7E4", "#E3E8EF"], ink: { rain: [90, 118, 170, 0.48], cloud: [151, 166, 186, 1], cloudFar: [170, 183, 201, 1] } },
  autumn: { sky: ["#D5DEEA", "#F2E3D0", "#FBEBDA"], ink: { leaf0: [228, 138, 58, 1], leaf1: [221, 168, 60, 1], leaf2: [229, 140, 98, 1], glow: [255, 196, 120, 0.45] } },
} as const satisfies Record<VedSeason, { sky: readonly [string, string, string]; ink: Readonly<Record<string, SeasonInk>> }>;

/** An ink as a CSS colour. */
export const inkCss = ([r, g, b, a]: SeasonInk) => `rgba(${r},${g},${b},${a})`;

/**
 * One piece in the air: a snowflake, a raindrop, a leaf, or (summer) a speck of dust in the sunlight.
 *   x        where it starts, in % of the width
 *   y        where it starts, in % of the height (only summer dust starts inside the sky; everything else from above)
 *   depth    0 = far away … 1 = close to the glass. Size, speed and strength all follow from it (see the rules)
 *   size     px (snow, leaf, dust: width and height · rain: length of the streak)
 *   breadth  px wide (rain: 1 to 2.6 · the others: the same as size)
 *   fallS    seconds to cross the sky once
 *   runS     seconds for one run of its animation = fallS × the season's fallsPerRun (why: see season-css.ts)
 *   delayS   0 or negative: how far into its run it already is when the page opens, so the sky is not empty at first
 *            and the pieces do not all start a new run at the same moment
 *   swayPx   how far it swings to each side on the way (0 for rain)
 *   opacity  0 to 1: far pieces are fainter
 *   near     true for the closest pieces: they are drawn out of focus (soft), like in a photo
 *   tone     0, 1 or 2: which of the season's colours (leaves)
 *   shape    0, 1 or 2: which outline (leaves)
 *   kind     leaves: 0 = swings from side to side on the way down, 1 = tumbles over and over ·
 *            snow and dust: which side it swings to first
 */
export type SeasonPiece = {
  x: number; y: number; depth: number; size: number; breadth: number; fallS: number; runS: number; delayS: number;
  swayPx: number; opacity: number; near: boolean; tone: 0 | 1 | 2; shape: 0 | 1 | 2; kind: 0 | 1;
};

/**
 * The limits for a season's pieces, each as [far away, close]:
 *   size, breadth (rain only), fallS (far = slow, close = fast), opacity. sway = how many sizes it swings to a side.
 *   fallsPerRun = how many crossings one run of a piece's animation holds (rain is fast, so it gets many).
 *   skew = how strongly the pieces crowd into the distance (1 = evenly spread from far to near; higher = more far ones).
 */
export type SeasonPieceRule = {
  count: number; size: [number, number]; breadth?: [number, number]; fallS: [number, number]; opacity: [number, number];
  sway: number; fallsPerRun: number; skew: number; startsInside?: boolean;
};

export const SEASON_PIECE_RULES: Record<VedSeason, SeasonPieceRule> = {
  winter: { count: 40, size: [2.6, 14], fallS: [16, 6.5], opacity: [0.78, 0.96], sway: 1.1, fallsPerRun: 8, skew: 1.25 },
  summer: { count: 12, size: [3, 7], fallS: [46, 26], opacity: [0.55, 0.9], sway: 3, fallsPerRun: 1, skew: 1.4, startsInside: true },
  monsoon: { count: 40, size: [12, 58], breadth: [1, 2.6], fallS: [1.45, 0.58], opacity: [0.5, 1], sway: 0, fallsPerRun: 40, skew: 1.7 },
  autumn: { count: 16, size: [10, 28], fallS: [13, 6.5], opacity: [0.85, 1], sway: 1.3, fallsPerRun: 6, skew: 1.3 },
};

/** From this depth on a piece is "near" and drawn out of focus. */
export const NEAR_FROM = 0.65;

/** The fraction of n × step: a simple way to spread values evenly between 0 and 1 without randomness. */
const spread = (n: number, step: number) => (n * step) % 1;
const between = (t: number, [lo, hi]: [number, number]) => lo + t * (hi - lo);
const round2 = (v: number) => Math.round(v * 100) / 100;

function buildPieces(rule: SeasonPieceRule): readonly SeasonPiece[] {
  return Array.from({ length: rule.count }, (_, i) => {
    const n = i + 1;
    // most pieces are far away, a few are close: the way a real snowfall or shower looks
    const depth = round2(spread(n, 0.7548776662) ** rule.skew);
    const size = round2(between(depth ** 1.3, rule.size));
    const fallS = round2(between(depth, rule.fallS));
    const runS = round2(fallS * rule.fallsPerRun);
    return {
      x: round2(spread(n, 0.6180339887) * 100),
      y: rule.startsInside ? round2(20 + spread(n, 0.5698402910) * 80) : 0,
      depth,
      size,
      breadth: rule.breadth ? round2(between(depth, rule.breadth)) : size,
      fallS,
      runS,
      delayS: -round2(spread(n, 0.4142135624) * runS),
      swayPx: round2(size * rule.sway * (0.7 + 0.6 * spread(n, 0.3247179572))),
      opacity: round2(between(depth, rule.opacity)),
      near: depth >= NEAR_FROM,
      tone: (Math.floor(i / 3) % 3) as 0 | 1 | 2, // changes every third piece, so colour, outline (i % 3) and kind (i % 2) do not march in step
      shape: (i % 3) as 0 | 1 | 2,
      kind: (i % 2) as 0 | 1,
    };
  });
}

const PIECES: Record<VedSeason, readonly SeasonPiece[]> = {
  winter: buildPieces(SEASON_PIECE_RULES.winter),
  summer: buildPieces(SEASON_PIECE_RULES.summer),
  monsoon: buildPieces(SEASON_PIECE_RULES.monsoon),
  autumn: buildPieces(SEASON_PIECE_RULES.autumn),
};

/** The pieces of a season. Always the same list for the same season. */
export const seasonPieces = (season: VedSeason): readonly SeasonPiece[] => PIECES[season] ?? [];

/**
 * What Ved wears and drinks in each season (owner's request, 24 Dec 2026). Drawn by components/ved/ved-character.tsx.
 *   winter   a knitted sweater, a muffler whose ends fly in the wind, mittens; hot coffee
 *   summer   sunglasses (tinted, his eyes still show through, so his acting is not hidden); a cold juice with a straw
 *   monsoon  an umbrella in his left hand, leaning into the rain; he does everything else with his right hand
 *   autumn   a fallen leaf on his head (not asked for by the owner: chosen so autumn is not left bare)
 */
export type VedWear = { sweater: boolean; muffler: boolean; mittens: boolean; sunglasses: boolean; umbrella: boolean; headLeaf: boolean; drink: "coffee" | "juice" };

export const NO_WEAR: VedWear = { sweater: false, muffler: false, mittens: false, sunglasses: false, umbrella: false, headLeaf: false, drink: "coffee" };

const WEAR: Record<VedSeason, VedWear> = {
  winter: { ...NO_WEAR, sweater: true, muffler: true, mittens: true },
  summer: { ...NO_WEAR, sunglasses: true, drink: "juice" },
  monsoon: { ...NO_WEAR, umbrella: true },
  autumn: { ...NO_WEAR, headLeaf: true },
};

/** What he wears in a season; no season (or an unknown one) → his usual T-shirt and coffee. */
export const seasonWear = (season: VedSeason | null | undefined): VedWear => (season && Object.hasOwn(WEAR, season) ? WEAR[season] : NO_WEAR);
