"use client";

/**
 * Referral page · the two one-time celebrations: a wavy-edged violet seal with an orange tick (Vedam brand colours).
 * Plain SVG + CSS (globals.css, "Referral page · brand seal"); no animation library. The shape is an original wavy seal
 * (src/lib/referral/seal-path.ts). The resting look IS the last frame, so "reduce motion" or a later visit simply shows
 * the seal as the animation ends.
 *
 *   SentTick    the success message's icon after an invite is created. Plays every time the message appears.
 *   EarnedTick  the badge on an earned reward's photo. Plays only when the database says this account has not been shown
 *               that reward yet (`fresh`, from `unseen` in referral_my_reward_menu, 0253) and only once the badge is on
 *               screen; then it calls onSeen, which marks the rewards as shown for the account (referral_mark_rewards_seen).
 *               Until it comes on screen a fresh badge waits hidden, so it pops in instead of flashing first.
 *
 * Motion: the seal pops with a spring, turning upright; its edge starts as a circle and the waves grow, flow and settle
 * (SVG <animate>, started with beginElement() so it runs from the moment it plays); the tick draws and pops; a soft sheen
 * passes over the seal; wavy ripples (and, on rewards, orange rhomboids + violet dots) burst out and fade.
 */
import { useEffect, useId, useRef, useState } from "react";
import { SEAL_MORPH, SEAL_REST, SEAL_TICK } from "@/lib/referral/seal-path";

/** How long the burst stays in the page (the longest piece ends at ~1.35 s). */
export const PLAY_MS = 1600;

/** 10 confetti pieces: orange rhomboids (the brand's shape) and violet dots, spread round the seal. */
export const CONFETTI = Array.from({ length: 10 }, (_, i) => ({
  angle: `${i * 36 + (i % 2 ? 8 : -6)}deg`,
  reach: `${82 + ((i * 37) % 5) * 7}px`,
  spin: `${(i % 2 ? 1 : -1) * (220 + ((i * 53) % 4) * 60)}deg`,
  delay: `${(0.3 + (i % 3) * 0.035).toFixed(3)}s`,
  kind: i % 2 === 0 ? ("rhombus" as const) : ("dot" as const),
  r: i % 4 === 1 ? 3.6 : 2.8,
}));

export function reducedMotion(): boolean {
  try { return typeof window !== "undefined" && window.matchMedia("(prefers-reduced-motion: reduce)").matches; } catch { return false; }
}

type SealProps = { size: number; play: boolean; wait?: boolean; ringed?: boolean; burst?: boolean; ripples?: number; className?: string };

/** The seal itself. play = run the celebration once; wait = hidden until it plays (a fresh reward not on screen yet). */
export function Seal({ size, play, wait = false, ringed = false, burst = false, ripples = 1, className }: SealProps) {
  const uid = `rs${useId().replace(/[^a-zA-Z0-9]/g, "")}`;
  const morph = useRef<SVGAnimateElement>(null);
  useEffect(() => {
    if (!play) return;
    try { morph.current?.beginElement(); } catch { /* no SMIL: the edge simply stays at rest */ }
  }, [play]);

  const cls = `rs-seal${play ? " rs-play" : wait ? " rs-wait" : ""}${className ? ` ${className}` : ""}`;
  return (
    <span className={cls} style={{ width: size, height: size }}>
      <svg viewBox="0 0 100 100" aria-hidden="true" focusable="false">
        <defs>
          <radialGradient id={`${uid}g`} cx="38%" cy="32%" r="75%">
            <stop offset="0" stopColor="#A44DFF" /><stop offset=".55" stopColor="#8A18FF" /><stop offset="1" stopColor="#7210E6" />
          </radialGradient>
          <filter id={`${uid}f`} x="-50%" y="-50%" width="200%" height="200%"><feGaussianBlur stdDeviation="6" /></filter>
          {play && (
            <>
              <linearGradient id={`${uid}s`} x1="0" x2="1">
                <stop offset="0" stopColor="#fff" stopOpacity="0" /><stop offset=".5" stopColor="#fff" stopOpacity=".55" /><stop offset="1" stopColor="#fff" stopOpacity="0" />
              </linearGradient>
              <clipPath id={`${uid}c`}><path d={SEAL_REST} /></clipPath>
            </>
          )}
        </defs>
        {play && (
          <g className="rs-fx">
            {Array.from({ length: ripples }, (_, k) => (
              <path key={k} className="rs-rip" d={SEAL_REST} style={{ animationDelay: `${(0.22 + k * 0.16).toFixed(2)}s` }} />
            ))}
            {burst && CONFETTI.map((c) => (
              <g key={c.angle} className="rs-cf"
                style={{ ["--rs-a" as string]: c.angle, ["--rs-r" as string]: c.reach, ["--rs-spin" as string]: c.spin, animationDelay: c.delay }}>
                <g className="rs-cfi" style={{ animationDelay: c.delay }}>
                  {c.kind === "rhombus"
                    ? <rect x="-6" y="-3.6" width="12" height="7.2" rx="1" transform="skewX(-22)" fill="#F97D03" />
                    : <circle r={c.r} fill="#8A18FF" />}
                </g>
              </g>
            ))}
          </g>
        )}
        <g className="rs-body">
          <path className="rs-glow" d={SEAL_REST} fill="#8A18FF" filter={`url(#${uid}f)`} />
          <path d={SEAL_REST} fill={`url(#${uid}g)`} {...(ringed ? { stroke: "#fff", strokeWidth: 8, paintOrder: "stroke" } : {})}>
            {play && (
              <animate ref={morph} attributeName="d" dur=".9s" begin="indefinite" fill="freeze" calcMode="spline"
                keyTimes="0;.32;.55;.78;1" keySplines=".3 0 .2 1;.4 0 .2 1;.4 0 .2 1;.4 0 .2 1" values={SEAL_MORPH} />
            )}
          </path>
          {play && <g clipPath={`url(#${uid}c)`}><rect className="rs-sheen" x="-30" y="-20" width="34" height="140" fill={`url(#${uid}s)`} /></g>}
        </g>
        <path className="rs-tick" d={SEAL_TICK} />
      </svg>
    </span>
  );
}

/** The success message's icon: plays every time the message appears (it only appears after the user acts). */
export function SentTick({ className }: { className?: string }) {
  const [play, setPlay] = useState(() => !reducedMotion());
  useEffect(() => {
    if (!play) return;
    const t = setTimeout(() => setPlay(false), PLAY_MS);
    return () => clearTimeout(t);
  }, [play]);
  return <Seal size={18} play={play} ripples={1} className={className} />;
}

/**
 * The earned badge. fresh = this account has not been shown this reward yet. onSeen runs at most once per mount,
 * when the badge first comes into view (also with reduce motion: the reward WAS shown, just without movement).
 */
export function EarnedTick({ fresh, onSeen }: { fresh: boolean; onSeen?: () => void }) {
  const host = useRef<HTMLSpanElement>(null);
  const done = useRef(false);
  const seen = useRef(onSeen);
  const [play, setPlay] = useState(false);
  const [wait, setWait] = useState(fresh);

  useEffect(() => { seen.current = onSeen; }, [onSeen]); // runs before the effect below (same commit, in order)

  useEffect(() => {
    if (!fresh || done.current || !host.current) { setWait(false); return; }
    const start = () => {
      if (done.current) return;
      done.current = true;
      seen.current?.();
      setWait(false);
      if (!reducedMotion()) setPlay(true);
    };
    if (typeof IntersectionObserver === "undefined") { start(); return; }
    const io = new IntersectionObserver((list) => {
      if (list.some((e) => e.isIntersecting)) { io.disconnect(); start(); }
    }, { threshold: 0.3 });
    io.observe(host.current);
    return () => io.disconnect();
  }, [fresh]);

  useEffect(() => {
    if (!play) return;
    const t = setTimeout(() => setPlay(false), PLAY_MS);
    return () => clearTimeout(t);
  }, [play]);

  return (
    <span ref={host} className="grid">
      <Seal size={22} play={play} wait={wait && !play} ringed burst ripples={2} />
    </span>
  );
}
