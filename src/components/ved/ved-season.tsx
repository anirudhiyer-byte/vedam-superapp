/**
 * The season behind the chat (owner's request, 24 Dec 2026): snowfall in winter, a clear hot sky in summer, rain in
 * the monsoon, falling leaves in autumn. This file only draws. Decided elsewhere, in pure tested code:
 *   which season it is, where each snowflake / raindrop / leaf goes, the colours   src/lib/ved/season.ts
 *   the CSS (how it looks and moves, and the physics behind it)                   src/lib/ved/season-css.ts
 *
 * Decoration only: hidden from screen readers, never takes a click or a tap, sits behind Ved and the messages and
 * does not scroll with them. Chat bubbles are solid, so the only text drawn straight on the sky is the welcome line;
 * the tests prove it stays readable on every colour a sky uses.
 *
 * CSS only, like the character: no library, no image, no video, no JavaScript per frame. Only transform and opacity
 * are animated. For visitors who ask for reduced motion nothing moves and the pieces in the air are not shown; the
 * still sky (colour, sun, clouds, fog, snow and leaves on the ground) stays.
 *
 * memo: the season never changes while the page is open, so typing in the chat does not draw the sky again.
 */
import { memo, type CSSProperties } from "react";
import { seasonPieces, type VedSeason } from "@/lib/ved/season";
import { seasonCss } from "@/lib/ved/season-css";

/** Rain splashes along the ground: where (% from the left), seconds per run, where in the run it starts. */
const SPLASHES: readonly [number, number, number][] = [[7, 23, -2], [19, 27, -11], [31, 21, -6], [44, 29, -19], [56, 24, -9], [68, 22, -15], [81, 28, -4], [93, 25, -21]];
/** Leaves already on the ground: where (%), size px, turned by (deg), colour, outline. */
const LITTER: readonly [number, number, number, 0 | 1 | 2, 0 | 1 | 2][] = [[6, 15, -28, 0, 0], [17, 11, 40, 2, 2], [34, 17, 12, 1, 1], [58, 12, -52, 0, 2], [73, 16, 64, 2, 0], [90, 13, -14, 1, 1]];

export const VedSeasonBackdrop = memo(function VedSeasonBackdrop({ season }: { season: VedSeason }) {
  const leaves = season === "autumn";
  const air = (
    <div className="ved-sky-air">
      {seasonPieces(season).map((p, i) => (
        <span key={i} className={`ved-sky-piece ved-sky-t${p.tone} ved-sky-m${p.kind}${p.near ? " ved-sky-near" : ""}${leaves ? ` ved-sky-leaf ved-sky-h${p.shape}` : ""}`}
          style={{ left: `${p.x}%`, "--ved-y": `${p.y}%`, "--ved-w": `${p.size}px`, "--ved-b": `${p.breadth}px`, "--ved-o": p.opacity, "--ved-f": `${p.fallS}s`, "--ved-t": `${p.runS}s`, "--ved-d": `${p.delayS}s`, "--ved-s": `${p.swayPx}px` } as CSSProperties} />
      ))}
    </div>
  );
  return (
    <div aria-hidden className={`ved-sky ved-sky-${season} pointer-events-none absolute inset-0 -z-10 overflow-hidden`}>
      <style>{seasonCss(season)}</style>

      {season === "winter" && (
        <>
          <span className="ved-sky-deck" />
          <span className="ved-sky-fog" />
          {air}
          <span className="ved-sky-ground" />
        </>
      )}

      {season === "summer" && (
        <>
          <span className="ved-sky-halo" />
          <span className="ved-sky-bloom" />
          <span className="ved-sky-cloud ved-sky-cloud-b" />
          <span className="ved-sky-cloud ved-sky-cloud-a" />
          {air}
        </>
      )}

      {season === "monsoon" && (
        <>
          <span className="ved-sky-deck2" />
          <span className="ved-sky-deck" />
          {air}
          <span className="ved-sky-mist" />
          {SPLASHES.map(([x, t, d]) => <span key={x} className="ved-sky-splash" style={{ left: `${x}%`, "--ved-t": `${t}s`, "--ved-d": `${d}s` } as CSSProperties} />)}
        </>
      )}

      {season === "autumn" && (
        <>
          <span className="ved-sky-glow" />
          <span className="ved-sky-cirrus" />
          {air}
          {LITTER.map(([x, size, turn, tone, shape]) => <span key={x} className={`ved-sky-lie ved-sky-leaf ved-sky-t${tone} ved-sky-h${shape}`} style={{ left: `${x}%`, "--ved-w": `${size}px`, "--ved-r": `${turn}deg` } as CSSProperties} />)}
        </>
      )}
    </div>
  );
});
