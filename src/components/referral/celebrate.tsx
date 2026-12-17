"use client";

/**
 * Referral page · the two one-time celebrations, in plain CSS (globals.css, "Referral page · one-time celebrations").
 * No animation library: the page's own SVG icons are drawn on, and the resting style is the last frame, so with
 * "reduce motion" (or on any later visit) the icon simply sits there exactly as it ends.
 *
 *   SentTick    the success message's tick after an invite is created. Plays every time the message appears.
 *   EarnedTick  the green badge on an earned reward's photo. Plays only when the database says this account has not
 *               been shown that reward yet (`fresh`, from `unseen` in referral_my_reward_menu, 0253) and only once the
 *               badge is on screen; at that moment it calls onSeen, which marks the rewards as shown for the account
 *               (referral_mark_rewards_seen). A new phone or cleared storage does not replay it.
 */
import { useEffect, useRef, useState, type AnimationEvent, type ReactNode } from "react";

/** The success message's tick: the circle draws from 12 o'clock, then the tick (0.67 s). */
export function SentTick({ children, className }: { children: ReactNode; className?: string }) {
  return <span className={`ref-sent inline-grid shrink-0${className ? ` ${className}` : ""}`}>{children}</span>;
}

/** 8 dots around the badge: alternate sizes, four brand colours, every 45° starting at 22.5°. */
export const DOTS = Array.from({ length: 8 }, (_, i) => ({
  angle: `${i * 45 + 22.5}deg`,
  size: i % 2 ? "3px" : "4px",
  color: ["#f97d03", "#8a18ff", "#00b8cc", "#1f9d57"][i % 4],
}));

export function reducedMotion(): boolean {
  try { return typeof window !== "undefined" && window.matchMedia("(prefers-reduced-motion: reduce)").matches; } catch { return false; }
}

/**
 * The earned badge. fresh = this account has not been shown this reward yet. onSeen runs at most once per mount,
 * when the badge first comes into view (also with reduce motion: the reward WAS shown, just without movement).
 */
export function EarnedTick({ fresh, onSeen, children }: { fresh: boolean; onSeen?: () => void; children: ReactNode }) {
  const host = useRef<HTMLSpanElement>(null);
  const done = useRef(false);
  const seen = useRef(onSeen);
  const [play, setPlay] = useState(false);

  useEffect(() => { seen.current = onSeen; }, [onSeen]); // runs before the effect below (same commit, in order)

  useEffect(() => {
    if (!fresh || done.current || !host.current) return;
    const start = () => {
      if (done.current) return;
      done.current = true;
      seen.current?.();
      if (!reducedMotion()) setPlay(true);
    };
    if (typeof IntersectionObserver === "undefined") { start(); return; }
    const io = new IntersectionObserver((list) => {
      if (list.some((e) => e.isIntersecting)) { io.disconnect(); start(); }
    }, { threshold: 0.6 });
    io.observe(host.current);
    return () => io.disconnect();
  }, [fresh]);

  // the ring is the last part to finish (1 s): then the burst leaves the page and the badge is back to its plain style
  const end = (e: AnimationEvent<HTMLSpanElement>) => { if (e.animationName === "ref-ring") setPlay(false); };

  return (
    <span ref={host} className={`relative grid${play ? " ref-earn-play" : ""}`}>
      {play && (
        <span aria-hidden="true" className="ref-earn-burst">
          <span className="ref-earn-ring" onAnimationEnd={end} />
          {DOTS.map((d) => (
            <span key={d.angle} className="ref-earn-dot" style={{ ["--ref-angle" as string]: d.angle }}>
              <span style={{ ["--ref-size" as string]: d.size, ["--ref-color" as string]: d.color }} />
            </span>
          ))}
        </span>
      )}
      <span className="ref-earn-badge relative grid">{children}</span>
    </span>
  );
}
