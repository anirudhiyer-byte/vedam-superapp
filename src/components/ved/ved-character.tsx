"use client";

/**
 * Ved, the character (owner's decision D8): the robot from the approved animation, in the black Vedam T-shirt with
 * the Vedam mark. One inline SVG, animated with CSS only (no library, no video). Motion stops for visitors who ask
 * for reduced motion; the pose of each scene stays.
 *
 * He acts out what is happening (the rules are in src/lib/ved/character.ts, this file only draws the scene):
 *
 *   hello      the chat opens: he waves
 *   idle       floats and blinks; after a moment he has a coffee (Vedam mug), then codes on his laptop, then coffee…
 *   listening  the student is typing: head tilts, eyes follow the typing
 *   search     a question was asked: laptop out, typing fast, eyes scan, a search card, the antenna turns into an idea light
 *   happy      he found the answer: idea light, a smile, a hop, he points at the answer card
 *   sorry      no answer / an error: head tilts, a shrug, a drop of sweat
 *   angry      abuse: red eyes, angry brows, a frown, the antenna goes red, steam, he shakes
 *   giggle     he was touched: a wiggle and a laugh        dizzy   he was poked many times
 *
 *   crop         full (head + body) or head (the small picture in the header and next to messages; face only)
 *   interactive  a tap / click / Enter makes him react (full crop only)
 *   season       what he wears and drinks (owner's request, 24 Dec 2026; the list is seasonWear in lib/ved/season.ts):
 *                winter   a knitted sweater with the Vedam mark, a muffler whose ends fly in the wind, mittens
 *                summer   sunglasses (tinted: his eyes still show, so his acting is not hidden) and, instead of the
 *                         coffee, a cold juice with a straw. When he tips the glass the juice stays level
 *                monsoon  an umbrella in his left hand, leaning into the rain; water drips from its lower edge.
 *                         That hand is busy, so he waves, types and shrugs with his right hand only. He is drawn a
 *                         little smaller, so the umbrella fits in the same box and never covers the header
 *                autumn   a fallen leaf on his head
 *                The wind in every scene blows the way the sky's wind blows (season-css.ts): the muffler flies to
 *                the right like the snow; the umbrella leans to the right, towards the rain.
 */
import { useEffect, useId, useRef, useState } from "react";
import { type IdleAct, type Reaction, idleActAt, idleActsSeen, registerPoke, sceneFor } from "@/lib/ved/character";
import { seasonWear, type VedSeason } from "@/lib/ved/season";
import type { VedMood } from "@/lib/ved/ui";

const SHELL_STROKE = "#E0D5F2";
const MUG_STROKE = "#C9BBE8";
const WOOL = "#EADFC8";
const WOOL_EDGE = "#C9B892";
const UMBRELLA_DARK = "#3A2A6A";

export function VedCharacter({ mood = "idle", crop = "full", size = 96, title = "Ved", interactive = false, season = null }: { mood?: VedMood; crop?: "full" | "head"; size?: number; title?: string; interactive?: boolean; season?: VedSeason | null }) {
  const id = useId().replace(/[^a-zA-Z0-9]/g, "");
  const u = (n: string) => `url(#${id}${n})`;
  const full = crop === "full";
  const wear = seasonWear(season);
  // with the umbrella the picture shows more (same shape of box): he is drawn at 81% so it all fits
  const viewBox = full ? (wear.umbrella ? "134 27 372 513" : "170 126 300 414") : "178 132 284 244";
  const height = full ? Math.round((size * 414) / 300) : Math.round((size * 244) / 284);

  // idle acts: only the full character, only while idle, never for reduced motion.
  // turn = how many acts he has done: after an interruption he goes on with the other act (coffee, code, coffee…).
  const [act, setAct] = useState<IdleAct>("rest");
  const turn = useRef(0);
  useEffect(() => {
    if (!full || mood !== "idle" || window.matchMedia("(prefers-reduced-motion: reduce)").matches) return;
    const start = Date.now();
    const t = setInterval(() => setAct(idleActAt(Date.now() - start, turn.current)), 500);
    return () => { clearInterval(t); turn.current += idleActsSeen(Date.now() - start); setAct("rest"); };
  }, [full, mood]);

  // touched
  const [reaction, setReaction] = useState<Reaction | null>(null);
  const pokes = useRef<number[]>([]);
  const calm = useRef<ReturnType<typeof setTimeout> | null>(null);
  useEffect(() => () => { if (calm.current) clearTimeout(calm.current); }, []);
  function poke() {
    const r = registerPoke(pokes.current, Date.now());
    pokes.current = r.times;
    setReaction(r.reaction);
    if (calm.current) clearTimeout(calm.current);
    calm.current = setTimeout(() => setReaction(null), r.lastsMs);
  }

  const scene = sceneFor({ mood, reaction, idleAct: full ? act : "rest" });
  const canPoke = interactive && full;

  const svg = (
    <svg className={`ved-char ved-s-${scene}${season ? ` ved-w-${season}` : ""}`} width={size} height={height} viewBox={viewBox} xmlns="http://www.w3.org/2000/svg"
      {...(canPoke ? { "aria-hidden": true } : { role: "img", "aria-label": title })}>
      <style>{CSS}</style>
      <defs>
        <linearGradient id={`${id}shell`} x1="0" y1="0" x2="0" y2="1"><stop offset="0" stopColor="#FFFFFF" /><stop offset=".6" stopColor="#F7F3FD" /><stop offset="1" stopColor="#E6DCF7" /></linearGradient>
        <linearGradient id={`${id}visor`} x1="0" y1="0" x2="1" y2="1"><stop offset="0" stopColor="#34197A" /><stop offset=".5" stopColor="#1D1856" /><stop offset="1" stopColor="#0C0931" /></linearGradient>
        <linearGradient id={`${id}eye`} x1="0" y1="0" x2="0" y2="1"><stop offset="0" stopColor="#FFC978" /><stop offset="1" stopColor="#F97D03" /></linearGradient>
        <linearGradient id={`${id}ear`} x1="0" y1="0" x2="0" y2="1"><stop offset="0" stopColor="#FF9A2E" /><stop offset="1" stopColor="#F26A00" /></linearGradient>
        <linearGradient id={`${id}tee`} x1="0" y1="0" x2="1" y2="1"><stop offset="0" stopColor="#2E2E33" /><stop offset=".5" stopColor="#1E1E1E" /><stop offset="1" stopColor="#141416" /></linearGradient>
        <linearGradient id={`${id}lap`} x1="0" y1="0" x2="1" y2="1"><stop offset="0" stopColor="#4A2AA8" /><stop offset="1" stopColor="#1D1856" /></linearGradient>
        <radialGradient id={`${id}tip`} cx=".35" cy=".3" r=".8"><stop offset="0" stopColor="#C79BFF" /><stop offset="1" stopColor="#8A18FF" /></radialGradient>
        <radialGradient id={`${id}idea`} cx=".35" cy=".3" r=".8"><stop offset="0" stopColor="#FFE9A8" /><stop offset="1" stopColor="#FFA417" /></radialGradient>
        <clipPath id={`${id}cv`}><rect x="234" y="226" width="172" height="108" rx="46" /></clipPath>
        <clipPath id={`${id}cb`}><rect x="250" y="366" width="140" height="132" rx="60" /></clipPath>
        {wear.sweater && (
          <>
            <linearGradient id={`${id}wool`} x1="0" y1="0" x2="1" y2="1"><stop offset="0" stopColor="#F7F0E0" /><stop offset="1" stopColor="#E2D4B8" /></linearGradient>
            <pattern id={`${id}knit`} width="9" height="8" patternUnits="userSpaceOnUse"><path d="M0 1 L4.5 7 L9 1" fill="none" stroke="#B9A57E" strokeOpacity=".6" strokeWidth="1.5" strokeLinecap="round" /></pattern>
          </>
        )}
        {wear.muffler && <linearGradient id={`${id}scarf`} x1="0" y1="0" x2="0" y2="1"><stop offset="0" stopColor="#A04BFF" /><stop offset="1" stopColor="#6A1FD0" /></linearGradient>}
        {wear.sunglasses && (
          <>
            <linearGradient id={`${id}lens`} x1="0" y1="0" x2="1" y2="1"><stop offset="0" stopColor="#9BE7FF" stopOpacity=".62" /><stop offset=".55" stopColor="#4F7BFF" stopOpacity=".46" /><stop offset="1" stopColor="#8A5CFF" stopOpacity=".42" /></linearGradient>
            <clipPath id={`${id}lenses`}><rect x="254" y="252" width="62" height="46" rx="17" /><rect x="324" y="252" width="62" height="46" rx="17" /></clipPath>
          </>
        )}
        {wear.drink === "juice" && (
          <>
            <linearGradient id={`${id}juice`} x1="0" y1="0" x2="0" y2="1"><stop offset="0" stopColor="#FFC24D" /><stop offset="1" stopColor="#F97D03" /></linearGradient>
            <clipPath id={`${id}glass`}><path d="M54.5 -5 L95.5 -5 L91.5 66 Q91 69.5 87.5 69.5 L62.5 69.5 Q59 69.5 58.5 66 Z" /></clipPath>
          </>
        )}
        {wear.umbrella && <linearGradient id={`${id}canopy`} x1="0" y1="0" x2="1" y2="1"><stop offset="0" stopColor="#FFA23A" /><stop offset="1" stopColor="#F26A00" /></linearGradient>}
        {wear.headLeaf && <linearGradient id={`${id}leaf`} x1="0" y1="0" x2="1" y2="1"><stop offset="0" stopColor="#F2A24A" /><stop offset="1" stopColor="#D9642F" /></linearGradient>}
      </defs>

      <g className="ved-float">
        {full && (
          <g>
            {/* Monsoon: the umbrella. Its own space starts at the grip (his left hand, arm turned 50°) and is turned
                18.4° so the shaft runs up to a point right above his head: the canopy leans to the right, into the
                rain. The low (right) end of the rim stays just outside his ear, so the water that runs off misses him. */}
            {wear.umbrella && (
              <>
                <g transform="translate(202 411) rotate(18.4)"><g className="ved-umb">
                  <line x1="0" y1="12" x2="0" y2="-372" stroke={UMBRELLA_DARK} strokeWidth="5" strokeLinecap="round" />
                  <path d="M0 12 q0 17 -12 17 q-11 0 -11 -11" fill="none" stroke={UMBRELLA_DARK} strokeWidth="6.5" strokeLinecap="round" />
                  <line x1="0" y1="-374" x2="0" y2="-393" stroke={UMBRELLA_DARK} strokeWidth="5" strokeLinecap="round" />
                  <path d="M-160 -300 C-160 -350 -90 -378 0 -378 C90 -378 160 -350 160 -300 Q133.5 -313 107 -300 Q80 -313 53 -300 Q26.5 -313 0 -300 Q-26.5 -313 -53 -300 Q-80 -313 -107 -300 Q-133.5 -313 -160 -300Z" fill={u("canopy")} />
                  <path d="M0 -378 Q-78 -356 -107 -300 Q-80 -313 -53 -300 Q-38 -350 0 -378Z M0 -378 Q4 -340 0 -300 Q26.5 -313 53 -300 Q38 -350 0 -378Z M0 -378 Q78 -356 107 -300 Q133.5 -313 160 -300 C160 -350 90 -378 0 -378Z" fill="#D95C00" opacity=".55" />
                  <path d="M0 -378 Q-78 -356 -107 -300 M0 -378 Q-38 -350 -53 -300 M0 -378 L0 -300 M0 -378 Q38 -350 53 -300 M0 -378 Q78 -356 107 -300" fill="none" stroke="#B94E00" strokeWidth="1.4" opacity=".7" />
                  <path d="M-126 -318 C-104 -352 -56 -369 -14 -372" fill="none" stroke="#fff" strokeOpacity=".38" strokeWidth="7" strokeLinecap="round" />
                  {[-160, -107, -53, 0, 53, 107, 160].map((x) => <circle key={x} cx={x} cy="-300" r="2.6" fill={UMBRELLA_DARK} />)}
                </g></g>
                {/* water runs to the low end of the rim and falls from there, faster and faster (gravity) */}
                <g transform="translate(450 180)"><ellipse className="ved-drip ved-drip-a" rx="2.8" ry="4.4" fill="#9DBBE6" /></g>
                <g transform="translate(450 180)"><ellipse className="ved-drip ved-drip-b" rx="2.4" ry="3.8" fill="#9DBBE6" /></g>
                <g transform="translate(146 79)"><ellipse className="ved-drip ved-drip-c" rx="2.2" ry="3.6" fill="#9DBBE6" /></g>
              </>
            )}
            {/* things that appear beside him */}
            <g transform="translate(86 172) rotate(-5)"><g className="ved-prop ved-codewin">
              <rect width="100" height="68" rx="11" fill="#1D1856" />
              <circle cx="13" cy="12" r="3.2" fill="#FF6B81" /><circle cx="24" cy="12" r="3.2" fill="#FFB35C" /><circle cx="35" cy="12" r="3.2" fill="#2BD99F" />
              <rect className="ved-cl" x="12" y="24" width="34" height="6" rx="3" fill="#F97D03" />
              <rect className="ved-cl ved-d1" x="52" y="24" width="32" height="6" rx="3" fill="#C79BFF" />
              <rect className="ved-cl ved-d2" x="12" y="37" width="22" height="6" rx="3" fill="#00CFE5" />
              <rect className="ved-cl ved-d3" x="40" y="37" width="44" height="6" rx="3" fill="#F5F3FF" />
              <rect className="ved-cl ved-d1" x="12" y="50" width="46" height="6" rx="3" fill="#C79BFF" />
            </g></g>
            <g transform="translate(80 166) rotate(-5)"><g className="ved-prop ved-searchcard">
              <rect width="110" height="80" rx="13" fill="#fff" stroke={SHELL_STROKE} strokeWidth="1.5" />
              <rect x="12" y="12" width="86" height="19" rx="9.5" fill="#F1EAFB" />
              <g className="ved-lens"><circle cx="24" cy="21" r="5.6" fill="none" stroke="#8A18FF" strokeWidth="3" /><line x1="28.2" y1="25.2" x2="32.4" y2="29.4" stroke="#8A18FF" strokeWidth="3" strokeLinecap="round" /></g>
              <rect className="ved-sr" x="12" y="42" width="70" height="6" rx="3" fill="#CDBDEB" />
              <rect className="ved-sr ved-d1" x="12" y="54" width="86" height="6" rx="3" fill="#DDD1F2" />
              <rect className="ved-sr ved-d2" x="12" y="66" width="52" height="6" rx="3" fill="#DDD1F2" />
            </g></g>
            <g transform={wear.umbrella ? "translate(468 214) rotate(5)" : "translate(452 168) rotate(5)"}><g className="ved-prop ved-answercard">
              <rect width="100" height="70" rx="13" fill="#fff" stroke={SHELL_STROKE} strokeWidth="1.5" />
              <circle cx="21" cy="21" r="9.5" fill="#2BD99F" /><path d="M16.4 21.4l3.3 3.3 6-6.6" fill="none" stroke="#fff" strokeWidth="2.7" strokeLinecap="round" strokeLinejoin="round" />
              <rect x="38" y="17" width="48" height="7" rx="3.5" fill="#CDBDEB" />
              <rect x="14" y="39" width="72" height="6" rx="3" fill="#8A18FF" />
              <rect x="14" y="52" width="46" height="6" rx="3" fill="#F97D03" />
            </g></g>

            {/* body */}
            <ellipse cx="320" cy="496" rx="42" ry="9" fill="#2B135C" />
            <rect x="250" y="366" width="140" height="132" rx="60" fill={u("shell")} stroke={SHELL_STROKE} strokeWidth="1.5" />
            {/* the Vedam T-shirt: black tee, violet collar, the Vedam mark on the chest */}
            {wear.sweater ? (
              // Winter: a cream knitted sweater (rows of V stitches, a ribbed hem). Cream, because the Vedam mark is
              // orange and violet: both show clearly on it.
              <g clipPath={u("cb")}>
                <path d="M244 360 H396 V476 Q320 494 244 476 Z" fill={u("wool")} />
                <path d="M244 360 H396 V476 Q320 494 244 476 Z" fill={u("knit")} />
                <path d="M244 458 Q320 476 396 458 V478 Q320 496 244 478 Z" fill="#DCCDAE" />
                {[262, 276, 290, 304, 320, 336, 350, 364, 378].map((x) => <line key={x} x1={x} y1="462" x2={x} y2="492" stroke={WOOL_EDGE} strokeWidth="1.6" />)}
                <image href="/ved/mark.png" x="304.3" y="396" width="31.4" height="49.1" />
              </g>
            ) : (
              <g clipPath={u("cb")}>
                <path d="M244 360 H396 V462 Q320 480 244 462 Z" fill={u("tee")} />
                <ellipse cx="320" cy="363" rx="33" ry="17" fill="#F1EAFB" />
                <path d="M287.5 366 Q320 394 352.5 366" fill="none" stroke="#8A18FF" strokeWidth="5.5" strokeLinecap="round" />
                <image href="/ved/mark.png" x="304.3" y="392" width="31.4" height="49.1" />
              </g>
            )}
            {/* arms: each turns around its shoulder (the group's own 0,0) */}
            <g transform="translate(256 394)"><g className="ved-arm ved-arm-l">
              {wear.sweater && <line x1="0" y1="0" x2="-20" y2="48" stroke={WOOL_EDGE} strokeWidth="16.5" strokeLinecap="round" />}
              <line x1="0" y1="0" x2="-20" y2="48" stroke={wear.sweater ? WOOL : "#2B135C"} strokeWidth="14" strokeLinecap="round" />
              {wear.sweater && <line x1="-13.5" y1="32.5" x2="-17.5" y2="42" stroke="#DCCDAE" strokeWidth="17" />}
              <circle cx="-22" cy="52" r="17" fill={wear.mittens ? u("ear") : u("shell")} stroke={wear.mittens ? "#D95C00" : SHELL_STROKE} strokeWidth="1.5" />
              {wear.mittens && <circle cx="-8" cy="45" r="6.5" fill={u("ear")} stroke="#D95C00" strokeWidth="1.2" />}
            </g></g>
            <g transform="translate(384 394)"><g className="ved-arm ved-arm-r">
              {/* The mug is drawn turned back by the angle he holds it at (25°), so it stands upright in his hand.
                  He holds it BY THE HANDLE: the handle is a loop on the side of the mug that faces him, bigger than his
                  fist, and his hand is drawn on top of its outer part. So the loop shows above and below the fist and
                  runs on to the mug. In the mug's own space his hand is at (42, 38), radius 17. */}
              {wear.drink === "juice" ? (
                // Summer: a cold juice in a tall glass, held by the glass itself (his hand is drawn on top of its side).
                // The juice sits in its own group that starts at the middle of its surface: when the arm tips the glass
                // to his mouth, that group turns the other way by the same angle, so the surface stays level.
                <g className="ved-mug"><g transform="rotate(25)">
                  <path d="M52.5 -8 L97.5 -8 L93 66.5 Q92.5 72 87.5 72 L62.5 72 Q57.5 72 57 66.5 Z" fill="#fff" fillOpacity=".5" stroke={MUG_STROKE} strokeWidth="1.8" />
                  <g clipPath={u("glass")}>
                    <g transform="translate(75 10)"><g className="ved-liquid">
                      <rect x="-70" y="0" width="140" height="110" fill={u("juice")} />
                      <rect x="-70" y="0" width="140" height="4.5" fill="#FFE2A6" />
                    </g></g>
                    <rect x="60" y="12" width="13" height="13" rx="3.2" fill="#fff" opacity=".72" transform="rotate(14 66 18)" />
                    <rect x="77" y="17" width="12" height="12" rx="3" fill="#fff" opacity=".6" transform="rotate(-20 83 23)" />
                    <rect x="66" y="29" width="11" height="11" rx="3" fill="#fff" opacity=".45" transform="rotate(32 71 34)" />
                  </g>
                  <line x1="86" y1="62" x2="63" y2="-32" stroke="#fff" strokeWidth="4.4" strokeLinecap="round" />
                  <line x1="86" y1="62" x2="63" y2="-32" stroke="#8A18FF" strokeWidth="4.4" strokeDasharray="5 8" />
                  <circle cx="97" cy="-9" r="10.5" fill="#FFE46B" stroke="#F0B400" strokeWidth="1.8" />
                  <path d="M97 -19.5 V1.5 M86.5 -9 H107.5 M89.6 -16.4 L104.4 -1.6 M104.4 -16.4 L89.6 -1.6" stroke="#F0B400" strokeWidth="1.1" opacity=".8" />
                  {[[64, 44, 1.7], [88, 38, 1.4], [70, 58, 1.5], [84, 54, 1.2], [61, 26, 1.2]].map(([x, y, r]) => <circle key={`${x}-${y}`} cx={x} cy={y} r={r} fill="#fff" opacity=".85" />)}
                </g></g>
              ) : (
                <g className="ved-mug"><g transform="rotate(25)">
                  <path className="ved-steam" d="M88 1 q-6 -8 0 -15 q6 -7 0 -14" fill="none" stroke="#CFC6E6" strokeWidth="3.4" strokeLinecap="round" />
                  <path className="ved-steam ved-d2" d="M104 1 q-6 -8 0 -15 q6 -7 0 -14" fill="none" stroke="#CFC6E6" strokeWidth="3.4" strokeLinecap="round" />
                  <path d="M72 16 C46 16 30 21 30 37 C30 53 46 58 72 58" fill="none" stroke={MUG_STROKE} strokeWidth="11" />
                  <path d="M72 16 C46 16 30 21 30 37 C30 53 46 58 72 58" fill="none" stroke="#fff" strokeWidth="7.4" />
                  <rect x="70" y="6" width="50" height="60" rx="10" fill="#fff" stroke={MUG_STROKE} strokeWidth="1.8" />
                  <ellipse cx="95" cy="11.8" rx="19.5" ry="5.6" fill="#5A341A" />
                  <image href="/ved/mark.png" x="88" y="27" width="14" height="21.9" />
                </g></g>
              )}
              {wear.sweater && <line x1="0" y1="0" x2="20" y2="48" stroke={WOOL_EDGE} strokeWidth="16.5" strokeLinecap="round" />}
              <line x1="0" y1="0" x2="20" y2="48" stroke={wear.sweater ? WOOL : "#2B135C"} strokeWidth="14" strokeLinecap="round" />
              {wear.sweater && <line x1="13.5" y1="32.5" x2="17.5" y2="42" stroke="#DCCDAE" strokeWidth="17" />}
              <circle cx="22" cy="52" r="17" fill={wear.mittens ? u("ear") : u("shell")} stroke={wear.mittens ? "#D95C00" : SHELL_STROKE} strokeWidth="1.5" />
              {wear.mittens && <circle cx="8" cy="45" r="6.5" fill={u("ear")} stroke="#D95C00" strokeWidth="1.2" />}
            </g></g>
            <rect x="302" y="346" width="36" height="24" rx="8" fill="#2B135C" />
            {/* laptop, seen from the back */}
            <g className="ved-laptop">
              <ellipse cx="320" cy="424" rx="48" ry="9" fill="#9B6BFF" opacity=".28" />
              <rect x="270" y="426" width="100" height="62" rx="9" fill={u("lap")} stroke="#5B3BC0" strokeWidth="1.5" />
              <path d="M306 448l-9 9 9 9M334 448l9 9-9 9M325 445l-10 24" fill="none" stroke="#FF8AD1" strokeWidth="3.6" strokeLinecap="round" strokeLinejoin="round" />
              <rect x="258" y="487" width="124" height="8" rx="4" fill="#DCD0F3" />
            </g>
            {/* sorry: a drop of sweat · angry: steam from both sides and an anger mark */}
            <g transform="translate(436 222)"><path className="ved-sweat" d="M0 -11 Q9 3 0 9 Q-9 3 0 -11Z" fill="#7CC4FF" /></g>
            <g transform="translate(186 262)"><g className="ved-puff ved-puff-l"><circle r="9" fill="#E3DCF2" /><circle cx="-9" cy="-5" r="6" fill="#E3DCF2" /></g></g>
            <g transform="translate(454 262)"><g className="ved-puff ved-puff-r"><circle r="9" fill="#E3DCF2" /><circle cx="9" cy="-5" r="6" fill="#E3DCF2" /></g></g>
            <g transform="translate(424 186)"><path className="ved-vein" d="M-9 -3 Q-3 -3 -3 -9 M3 -9 Q3 -3 9 -3 M9 3 Q3 3 3 9 M-3 9 Q-3 3 -9 3" fill="none" stroke="#FF3B3B" strokeWidth="3.8" strokeLinecap="round" /></g>
          </g>
        )}

        <g className="ved-head">
          <line x1="320" y1="204" x2="320" y2="170" stroke="#2B135C" strokeWidth="6" strokeLinecap="round" />
          <circle className="ved-glow" cx="320" cy="158" r="19" fill="#8A18FF" opacity=".28" />
          <circle className="ved-tip" cx="320" cy="158" r="12" fill={u("tip")} />
          <circle className="ved-idea" cx="320" cy="158" r="12" fill={u("idea")} />
          <circle cx="316" cy="154" r="3.4" fill="#fff" opacity=".7" />
          <rect x="194" y="254" width="24" height="54" rx="11" fill={u("ear")} />
          <rect x="422" y="254" width="24" height="54" rx="11" fill={u("ear")} />
          <rect x="210" y="200" width="220" height="160" rx="68" fill={u("shell")} stroke={SHELL_STROKE} strokeWidth="1.5" />
          <rect x="234" y="226" width="172" height="108" rx="46" fill={u("visor")} />
          <g clipPath={u("cv")}>
            <path d="M250 214 L300 214 L262 346 L212 346Z" fill="#fff" opacity=".06" />
            <ellipse cx="320" cy="346" rx="92" ry="30" fill="#9B6BFF" opacity=".22" />
          </g>
          <ellipse className="ved-cheek" cx="262" cy="304" rx="13" ry="8" fill="#FF4E8A" />
          <ellipse className="ved-cheek" cx="378" cy="304" rx="13" ry="8" fill="#FF4E8A" />
          <g className="ved-eyes">
            {[285, 355].map((x, i) => (
              <g key={x} transform={`translate(${x},276)`}>
                <g className="ved-open">
                  <rect x="-13" y="-19" width="26" height="38" rx="13" fill="#F97D03" opacity=".3" />
                  <rect className="ved-iris" x="-11" y="-17" width="22" height="34" rx="11" fill={u("eye")} />
                  <circle cx="-3.5" cy="-8" r="3.6" fill="#fff" opacity=".85" />
                </g>
                <path className="ved-smile" d="M-14 7 Q0 -13 14 7" fill="none" stroke="#FFB45A" strokeWidth="7.5" strokeLinecap="round" />
                <path className="ved-dz" d={i === 0 ? "M-11 -11 L7 0 L-11 11" : "M11 -11 L-7 0 L11 11"} fill="none" stroke="#FFB45A" strokeWidth="7" strokeLinecap="round" strokeLinejoin="round" />
              </g>
            ))}
          </g>
          <g className="ved-brows">
            <line x1="264" y1="246" x2="302" y2="260" stroke="#FF6B6B" strokeWidth="7.5" strokeLinecap="round" />
            <line x1="376" y1="246" x2="338" y2="260" stroke="#FF6B6B" strokeWidth="7.5" strokeLinecap="round" />
          </g>
          <path className="ved-m ved-m-smile" d="M311 309 Q320 317 329 309" fill="none" stroke="#FFB45A" strokeWidth="4.5" strokeLinecap="round" />
          <ellipse className="ved-m ved-m-o" cx="320" cy="312" rx="5" ry="6.2" fill="none" stroke="#FFB45A" strokeWidth="4" />
          <path className="ved-m ved-m-frown" d="M310 317 Q320 306 330 317" fill="none" stroke="#FF8A8A" strokeWidth="4.5" strokeLinecap="round" />
          <path className="ved-m ved-m-grin" d="M307 306 Q320 326 333 306Z" fill="#FFB45A" stroke="#FFB45A" strokeWidth="3" strokeLinejoin="round" />
          {/* Summer: sunglasses. The lenses are tinted glass, not black: his eyes show through, so every look still reads.
              Now and then the sun catches them (a glint crosses both lenses). */}
          {wear.sunglasses && (
            <g>
              <path d="M256 268 L214 262 M384 268 L426 262" stroke="#EDE9F7" strokeWidth="4" strokeLinecap="round" />
              <rect x="254" y="252" width="62" height="46" rx="17" fill={u("lens")} stroke="#F4F1FA" strokeWidth="3.4" />
              <rect x="324" y="252" width="62" height="46" rx="17" fill={u("lens")} stroke="#F4F1FA" strokeWidth="3.4" />
              <path d="M316 268 Q320 262 324 268" fill="none" stroke="#F4F1FA" strokeWidth="3.4" strokeLinecap="round" />
              <path d="M263 263 l15 -5 M333 263 l15 -5" stroke="#fff" strokeWidth="3" strokeLinecap="round" opacity=".7" />
              <g clipPath={u("lenses")}><path className="ved-glint" d="M222 240 h16 l-22 70 h-16Z" fill="#fff" opacity=".55" /></g>
            </g>
          )}
          {/* Autumn: a leaf has landed on his head; the breeze rocks it */}
          {wear.headLeaf && (
            <g transform="translate(258 207) rotate(-22)"><g className="ved-headleaf">
              <path d="M0 2 L-3 -6 L-14 -3 L-10 -12 L-20 -18 L-9 -19 L-11 -30 L-3 -24 L0 -34 L3 -24 L11 -30 L9 -19 L20 -18 L10 -12 L14 -3 L3 -6Z" fill={u("leaf")} stroke="#C9552A" strokeWidth="1" strokeLinejoin="round" />
              <path d="M0 2 V-28 M0 -8 L-12 -16 M0 -8 L12 -16 M0 2 L1.5 9" fill="none" stroke="#FFE1BA" strokeWidth="1.3" strokeLinecap="round" opacity=".85" />
            </g></g>
          )}
        </g>
        {/* Winter: the muffler, wound round his neck up to the chin. Its two ends hang from the knot and fly to the
            right, the way the wind blows the snow; the lower half of the long end follows a little late. */}
        {wear.muffler && (
          <g>
            {full && (
              <g transform="translate(352 380)">
                <g className="ved-tail ved-tail-b"><path d="M-4 0 L13 1 L17 44 L-1 46Z" fill="#5A16B8" /><path d="M0 46 v7 M5 46 v7 M10 45.5 v7 M15 45 v7" stroke="#5A16B8" strokeWidth="2.2" strokeLinecap="round" /></g>
                <g className="ved-tail ved-tail-a">
                  <path d="M-9 -2 L10 0 L13 36 L-7 37Z" fill={u("scarf")} />
                  <g transform="translate(3 36)"><g className="ved-tailtip">
                    <path d="M-10 0 L10 -1 L14 34 L-7 36Z" fill="#7527E0" />
                    <path d="M-8.6 22 L13 20.6 M-8 28 L13.6 26.6" stroke="#F97D03" strokeWidth="2.6" />
                    <path d="M-6 36 v8 M-1 36 v8 M4 35.6 v8 M9 35.2 v8 M13 34.6 v8" stroke="#7527E0" strokeWidth="2.2" strokeLinecap="round" />
                  </g></g>
                </g>
              </g>
            )}
            <path d="M258 352 Q320 338 382 352 Q391 366 380 382 Q320 398 260 382 Q249 366 258 352Z" fill={u("scarf")} />
            <path d="M263 361 Q320 348 377 361" fill="none" stroke="#C59BFF" strokeWidth="3" strokeLinecap="round" opacity=".7" />
            <path d="M262 373 Q320 387 378 373" fill="none" stroke="#4E12A8" strokeWidth="3" strokeLinecap="round" opacity=".5" />
            {full && <rect x="340" y="368" width="25" height="22" rx="8" fill="#7E2DEB" stroke="#5A16B8" strokeWidth="1.2" transform="rotate(12 352 379)" />}
          </g>
        )}
      </g>
    </svg>
  );

  if (!canPoke) return svg;
  return (
    <button type="button" onClick={poke} aria-label={`Say hi to ${title}`}
      className="touch-manipulation select-none rounded-[28px] bg-transparent p-0 outline-none [-webkit-tap-highlight-color:transparent] focus-visible:outline focus-visible:outline-2 focus-visible:outline-offset-4 focus-visible:outline-[#8A18FF]">
      {svg}
    </button>
  );
}

/**
 * Scoped by the ved- prefix. Only transform and opacity are animated.
 * Each scene sets a still pose (transform / opacity) and, on top, a movement (animation): with reduced motion the
 * movements are switched off and the pose is still right.
 * Arms turn around their shoulder: their group starts at the shoulder, and an SVG group turns around its own 0,0.
 * A raised arm must stay outside the head (the head is drawn on top): about 55° to 95° from rest, not more.
 * Head, eyes and props turn / scale around their own centre (transform-box: fill-box).
 */
const CSS = `
.ved-char{display:block;overflow:visible}
.ved-char .ved-float{animation:ved-float 3.6s ease-in-out infinite;transform-box:fill-box;transform-origin:50% 85%}
.ved-char .ved-head,.ved-char .ved-open,.ved-char .ved-glow,.ved-char .ved-eyes,.ved-char .ved-prop,.ved-char .ved-vein,.ved-char .ved-puff{transform-box:fill-box;transform-origin:center}
.ved-char .ved-cl{transform-box:fill-box;transform-origin:left center}
.ved-char .ved-arm{transform-origin:0 0}
.ved-char .ved-open{animation:ved-blink 4.4s ease-in-out infinite}
.ved-char .ved-glow{animation:ved-pulse 2.6s ease-in-out infinite}
.ved-char .ved-head,.ved-char .ved-eyes,.ved-char .ved-arm{transition:transform .4s cubic-bezier(.2,.8,.2,1)}
.ved-char .ved-open,.ved-char .ved-tip,.ved-char .ved-m,.ved-char .ved-cheek,.ved-char .ved-smile,.ved-char .ved-dz,.ved-char .ved-idea,.ved-char .ved-brows,.ved-char .ved-mug,.ved-char .ved-sweat,.ved-char .ved-vein{transition:opacity .25s ease}
.ved-char .ved-prop,.ved-char .ved-laptop{transition:opacity .28s ease,transform .38s cubic-bezier(.2,.8,.2,1)}
.ved-char .ved-cheek{opacity:.55}
.ved-char .ved-steam{opacity:.75}
.ved-char .ved-smile,.ved-char .ved-dz,.ved-char .ved-idea,.ved-char .ved-brows,.ved-char .ved-m-o,.ved-char .ved-m-frown,.ved-char .ved-m-grin,.ved-char .ved-mug,.ved-char .ved-sweat,.ved-char .ved-vein,.ved-char .ved-puff,.ved-char .ved-prop,.ved-char .ved-laptop{opacity:0}
.ved-char .ved-prop{transform:translateY(8px) scale(.9)}
.ved-char .ved-laptop{transform:translateY(16px)}

.ved-s-hello .ved-smile,.ved-s-happy .ved-smile,.ved-s-coffee .ved-smile,.ved-s-giggle .ved-smile{opacity:1}
.ved-s-hello .ved-open,.ved-s-happy .ved-open,.ved-s-coffee .ved-open,.ved-s-giggle .ved-open,.ved-s-dizzy .ved-open{opacity:0}
.ved-s-dizzy .ved-dz{opacity:1}
.ved-s-hello .ved-m-grin,.ved-s-happy .ved-m-grin,.ved-s-giggle .ved-m-grin{opacity:1}
.ved-s-listening .ved-m-o,.ved-s-dizzy .ved-m-o{opacity:1}
.ved-s-angry .ved-m-frown,.ved-s-sorry .ved-m-frown{opacity:1}
.ved-s-hello .ved-m-smile,.ved-s-happy .ved-m-smile,.ved-s-giggle .ved-m-smile,.ved-s-listening .ved-m-smile,.ved-s-dizzy .ved-m-smile,.ved-s-angry .ved-m-smile,.ved-s-sorry .ved-m-smile{opacity:0}

.ved-s-hello .ved-arm-r{transform:rotate(-76deg);animation:ved-wave .42s ease-in-out infinite alternate}

.ved-s-code .ved-arm-l,.ved-s-search .ved-arm-l{transform:rotate(-34deg)}
.ved-s-code .ved-arm-r,.ved-s-search .ved-arm-r{transform:rotate(34deg)}
.ved-s-code .ved-arm-l{animation:ved-type-l .46s ease-in-out infinite alternate}
.ved-s-code .ved-arm-r{animation:ved-type-r .46s ease-in-out .23s infinite alternate}
.ved-s-search .ved-arm-l{animation:ved-type-l .2s ease-in-out infinite alternate}
.ved-s-search .ved-arm-r{animation:ved-type-r .2s ease-in-out .1s infinite alternate}
.ved-s-code .ved-laptop,.ved-s-search .ved-laptop{opacity:1;transform:none}
.ved-s-code .ved-codewin,.ved-s-search .ved-searchcard,.ved-s-happy .ved-answercard{opacity:1;transform:none}
.ved-s-code .ved-eyes{transform:translateY(5px)}
.ved-s-code .ved-cl{animation:ved-typeline 1.7s ease-out infinite}
.ved-s-search .ved-eyes{transform:translateY(4px);animation:ved-scan 1.1s ease-in-out infinite alternate}
.ved-s-search .ved-lens{animation:ved-lens 1.3s ease-in-out infinite alternate}
.ved-s-search .ved-sr{animation:ved-shimmer 1s ease-in-out infinite alternate}
.ved-s-search .ved-idea,.ved-s-happy .ved-idea{opacity:1}
.ved-s-search .ved-tip,.ved-s-happy .ved-tip{opacity:0}
.ved-s-search .ved-glow,.ved-s-happy .ved-glow{fill:#FFA417;animation-duration:.9s}
.ved-char .ved-d1{animation-delay:.18s}
.ved-char .ved-d2{animation-delay:.36s}
.ved-char .ved-d3{animation-delay:.54s}

.ved-s-coffee .ved-mug{opacity:1}
.ved-s-coffee .ved-arm-r{transform:rotate(-25deg);animation:ved-sip 5s ease-in-out 1}
.ved-s-coffee .ved-steam{animation:ved-steam 1.8s ease-out infinite}

.ved-s-listening .ved-head{transform:rotate(4deg)}
.ved-s-listening .ved-eyes{transform:translateY(6px);animation:ved-follow 1.6s ease-in-out infinite alternate}
.ved-s-listening .ved-glow{animation-duration:1.3s}

.ved-s-happy .ved-float{animation:ved-hop .7s cubic-bezier(.2,.8,.2,1) 1,ved-float 3.6s ease-in-out .7s infinite}
.ved-s-happy .ved-arm-r{transform:rotate(-74deg)}

.ved-s-sorry .ved-head{transform:rotate(-6deg)}
.ved-s-sorry .ved-arm-l{transform:rotate(42deg)}
.ved-s-sorry .ved-arm-r{transform:rotate(-42deg)}
.ved-s-sorry .ved-sweat{opacity:1;animation:ved-drip 1.7s ease-in infinite}

.ved-s-angry .ved-brows,.ved-s-angry .ved-vein{opacity:1}
.ved-s-angry .ved-cheek{opacity:0}
.ved-s-angry .ved-iris{fill:#FF4B4B}
.ved-s-angry .ved-tip{fill:#FF3B3B}
.ved-s-angry .ved-glow{fill:#FF3B3B;animation-duration:.5s}
.ved-s-angry .ved-head{transform:rotate(-2deg)}
.ved-s-angry .ved-arm-l{transform:rotate(16deg)}
.ved-s-angry .ved-arm-r{transform:rotate(-16deg)}
.ved-s-angry .ved-float{animation:ved-shake 1.4s linear infinite}
.ved-s-angry .ved-vein{animation:ved-throb .55s ease-in-out infinite alternate}
.ved-s-angry .ved-puff-l{animation:ved-puff-l 1.4s ease-out infinite}
.ved-s-angry .ved-puff-r{animation:ved-puff-r 1.4s ease-out .2s infinite}

.ved-s-giggle .ved-float{animation:ved-wiggle .7s ease-in-out 2}
.ved-s-giggle .ved-cheek{opacity:.95}
.ved-s-giggle .ved-arm-l{transform:rotate(82deg)}
.ved-s-giggle .ved-arm-r{transform:rotate(-82deg)}
.ved-s-dizzy .ved-head{animation:ved-wobble .5s ease-in-out infinite alternate}
.ved-s-dizzy .ved-arm-l{transform:rotate(58deg)}
.ved-s-dizzy .ved-arm-r{transform:rotate(-58deg)}

@keyframes ved-float{0%,100%{transform:translateY(0)}50%{transform:translateY(-6px)}}
@keyframes ved-hop{0%{transform:translateY(0)}40%{transform:translateY(-14px)}100%{transform:translateY(0)}}
@keyframes ved-blink{0%,92%,100%{transform:scaleY(1)}95%{transform:scaleY(.1)}}
@keyframes ved-pulse{0%,100%{transform:scale(1);opacity:.28}50%{transform:scale(1.35);opacity:.12}}
@keyframes ved-wave{from{transform:rotate(-56deg)}to{transform:rotate(-94deg)}}
@keyframes ved-type-l{from{transform:rotate(-28deg)}to{transform:rotate(-40deg)}}
@keyframes ved-type-r{from{transform:rotate(28deg)}to{transform:rotate(40deg)}}
@keyframes ved-sip{0%,18%{transform:rotate(-25deg)}36%,54%{transform:rotate(-54deg)}72%,100%{transform:rotate(-25deg)}}
@keyframes ved-scan{from{transform:translate(-6px,4px)}to{transform:translate(6px,4px)}}
@keyframes ved-follow{from{transform:translate(-3px,6px)}to{transform:translate(3px,6px)}}
@keyframes ved-wobble{from{transform:rotate(-7deg)}to{transform:rotate(7deg)}}
@keyframes ved-wiggle{0%,100%{transform:rotate(0) translateY(0)}25%{transform:rotate(-5deg) translateY(-8px)}75%{transform:rotate(5deg) translateY(-8px)}}
@keyframes ved-shake{0%,36%,100%{transform:translateX(0)}6%,18%,30%{transform:translateX(-3px)}12%,24%{transform:translateX(3px)}}
@keyframes ved-typeline{0%{transform:scaleX(.12)}55%,100%{transform:scaleX(1)}}
@keyframes ved-lens{from{transform:translateX(0)}to{transform:translateX(56px)}}
@keyframes ved-shimmer{from{opacity:.4}to{opacity:1}}
@keyframes ved-steam{0%{transform:translateY(4px);opacity:0}30%{opacity:.9}100%{transform:translateY(-12px);opacity:0}}
@keyframes ved-drip{0%{transform:translateY(-6px);opacity:0}25%{opacity:1}100%{transform:translateY(22px);opacity:0}}
@keyframes ved-throb{from{transform:scale(.85)}to{transform:scale(1.18)}}
@keyframes ved-puff-l{0%{transform:translate(0,0) scale(.5);opacity:0}25%{opacity:.95}100%{transform:translate(-22px,-14px) scale(1.2);opacity:0}}
@keyframes ved-puff-r{0%{transform:translate(0,0) scale(.5);opacity:0}25%{opacity:.95}100%{transform:translate(22px,-14px) scale(1.2);opacity:0}}
.ved-char .ved-tail,.ved-char .ved-tailtip,.ved-char .ved-umb,.ved-char .ved-liquid,.ved-char .ved-headleaf{transform-origin:0 0}
.ved-char .ved-tail-a{transform:rotate(-10deg);animation:ved-flap-a 23s ease-in-out infinite}
.ved-char .ved-tail-b{transform:rotate(-6deg);animation:ved-flap-b 19s ease-in-out infinite}
.ved-char .ved-tailtip{transform:rotate(-8deg);animation:ved-flap-tip 23s ease-in-out infinite}
.ved-char .ved-umb{animation:ved-umb 31s ease-in-out infinite}
.ved-char.ved-w-monsoon .ved-arm-l{transform:rotate(50deg);animation:none}
.ved-char .ved-drip{transform-box:fill-box;transform-origin:center;opacity:0}
.ved-char .ved-drip-a{animation:ved-raindrip 9s linear infinite}
.ved-char .ved-drip-b{animation:ved-raindrip 13s linear -5.5s infinite}
.ved-char .ved-drip-c{animation:ved-raindrip 17s linear -3s infinite}
.ved-char .ved-glint{animation:ved-glint 11s linear infinite}
.ved-char .ved-headleaf{animation:ved-rock 17s ease-in-out infinite}
.ved-s-coffee .ved-liquid{animation:ved-level 5s ease-in-out 1}
@keyframes ved-flap-a{0%{transform:rotate(-10deg)}11%{transform:rotate(-24deg)}19%{transform:rotate(-13deg)}34%{transform:rotate(-30deg)}47%{transform:rotate(-9deg)}58%{transform:rotate(-19deg)}71%{transform:rotate(-7deg)}86%{transform:rotate(-26deg)}100%{transform:rotate(-10deg)}}
@keyframes ved-flap-b{0%{transform:rotate(-6deg)}14%{transform:rotate(-17deg)}29%{transform:rotate(-4deg)}44%{transform:rotate(-21deg)}63%{transform:rotate(-8deg)}81%{transform:rotate(-15deg)}100%{transform:rotate(-6deg)}}
@keyframes ved-flap-tip{0%{transform:rotate(-8deg)}14%{transform:rotate(-20deg)}22%{transform:rotate(-4deg)}38%{transform:rotate(-24deg)}50%{transform:rotate(-2deg)}62%{transform:rotate(-16deg)}75%{transform:rotate(-5deg)}90%{transform:rotate(-22deg)}100%{transform:rotate(-8deg)}}
@keyframes ved-umb{0%{transform:rotate(0deg)}17%{transform:rotate(1.6deg)}33%{transform:rotate(-.8deg)}52%{transform:rotate(2deg)}70%{transform:rotate(-1.2deg)}88%{transform:rotate(.9deg)}100%{transform:rotate(0deg)}}
@keyframes ved-raindrip{0%{transform:translateY(0) scale(.2);opacity:0}3%{transform:translateY(0) scale(1);opacity:.9;animation-timing-function:cubic-bezier(.55,0,1,.45)}9%{transform:translateY(300px) scale(1);opacity:.55;animation-timing-function:step-end}9.2%{transform:translateY(0) scale(.2);opacity:0}41%{transform:translateY(0) scale(.2);opacity:0}44%{transform:translateY(0) scale(1);opacity:.9;animation-timing-function:cubic-bezier(.55,0,1,.45)}50%{transform:translateY(300px) scale(1);opacity:.55;animation-timing-function:step-end}50.2%{transform:translateY(0) scale(.2);opacity:0}68%{transform:translateY(0) scale(.2);opacity:0}71%{transform:translateY(0) scale(1);opacity:.9;animation-timing-function:cubic-bezier(.55,0,1,.45)}77%{transform:translateY(300px) scale(1);opacity:.55;animation-timing-function:step-end}77.2%,100%{transform:translateY(0) scale(.2);opacity:0}}
@keyframes ved-glint{0%,86%{transform:translateX(0)}100%{transform:translateX(200px)}}
@keyframes ved-rock{0%{transform:rotate(0deg)}16%{transform:rotate(7deg)}31%{transform:rotate(-3deg)}49%{transform:rotate(9deg)}68%{transform:rotate(-5deg)}85%{transform:rotate(4deg)}100%{transform:rotate(0deg)}}
@keyframes ved-level{0%,18%{transform:rotate(0deg)}36%,54%{transform:rotate(29deg)}72%,100%{transform:rotate(0deg)}}
@media (prefers-reduced-motion:reduce){.ved-char *{animation:none!important;transition:none!important}}
`;
