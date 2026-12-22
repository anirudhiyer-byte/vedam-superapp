"use client";

/**
 * Ved, the character (owner's decision D8): the robot from the approved animation, in the black Vedam T-shirt with
 * the Vedam mark. One inline SVG, animated with CSS only (no library, no video): a slow float, a blink, the antenna
 * light, and a mood. Motion stops for visitors who ask for reduced motion.
 *
 *   mood  idle      floats and blinks
 *         thinking  the antenna turns into a warm "idea" light and pulses, eyes look up
 *         happy     smiling eyes and a small hop
 *         sorry     head tilts a little
 *   crop  full (head + body) or head (for the small picture in the header and next to messages)
 */
import { useId } from "react";
import type { VedMood } from "@/lib/ved/ui";

export function VedCharacter({ mood = "idle", crop = "full", size = 96, title = "Ved" }: { mood?: VedMood; crop?: "full" | "head"; size?: number; title?: string }) {
  const id = useId().replace(/[^a-zA-Z0-9]/g, "");
  const u = (n: string) => `url(#${id}${n})`;
  const viewBox = crop === "head" ? "178 132 284 244" : "170 132 300 396";
  const height = crop === "head" ? Math.round((size * 244) / 284) : Math.round((size * 396) / 300);

  return (
    <svg className={`ved-char ved-${mood}`} width={size} height={height} viewBox={viewBox} role="img" aria-label={title} xmlns="http://www.w3.org/2000/svg">
      <style>{CSS}</style>
      <defs>
        <linearGradient id={`${id}shell`} x1="0" y1="0" x2="0" y2="1"><stop offset="0" stopColor="#FFFFFF" /><stop offset=".6" stopColor="#F7F3FD" /><stop offset="1" stopColor="#E6DCF7" /></linearGradient>
        <linearGradient id={`${id}visor`} x1="0" y1="0" x2="1" y2="1"><stop offset="0" stopColor="#34197A" /><stop offset=".5" stopColor="#1D1856" /><stop offset="1" stopColor="#0C0931" /></linearGradient>
        <linearGradient id={`${id}eye`} x1="0" y1="0" x2="0" y2="1"><stop offset="0" stopColor="#FFC978" /><stop offset="1" stopColor="#F97D03" /></linearGradient>
        <linearGradient id={`${id}ear`} x1="0" y1="0" x2="0" y2="1"><stop offset="0" stopColor="#FF9A2E" /><stop offset="1" stopColor="#F26A00" /></linearGradient>
        <linearGradient id={`${id}tee`} x1="0" y1="0" x2="1" y2="1"><stop offset="0" stopColor="#2E2E33" /><stop offset=".5" stopColor="#1E1E1E" /><stop offset="1" stopColor="#141416" /></linearGradient>
        <radialGradient id={`${id}tip`} cx=".35" cy=".3" r=".8"><stop offset="0" stopColor="#C79BFF" /><stop offset="1" stopColor="#8A18FF" /></radialGradient>
        <radialGradient id={`${id}idea`} cx=".35" cy=".3" r=".8"><stop offset="0" stopColor="#FFE9A8" /><stop offset="1" stopColor="#FFA417" /></radialGradient>
        <clipPath id={`${id}cv`}><rect x="234" y="226" width="172" height="108" rx="46" /></clipPath>
        <clipPath id={`${id}cb`}><rect x="250" y="366" width="140" height="132" rx="60" /></clipPath>
      </defs>

      <g className="ved-float">
        {crop === "full" && (
          <g>
            <ellipse cx="320" cy="496" rx="42" ry="9" fill="#2B135C" />
            <rect x="250" y="366" width="140" height="132" rx="60" fill={u("shell")} stroke="#E0D5F2" strokeWidth="1.5" />
            {/* the Vedam T-shirt: black tee, violet collar, the Vedam mark on the chest */}
            <g clipPath={u("cb")}>
              <path d="M244 360 H396 V462 Q320 480 244 462 Z" fill={u("tee")} />
              <ellipse cx="320" cy="363" rx="33" ry="17" fill="#F1EAFB" />
              <path d="M287.5 366 Q320 394 352.5 366" fill="none" stroke="#8A18FF" strokeWidth="5.5" strokeLinecap="round" />
              <image href="/ved/mark.png" x="304.3" y="392" width="31.4" height="49.1" />
            </g>
            <line x1="256" y1="394" x2="236" y2="442" stroke="#2B135C" strokeWidth="14" strokeLinecap="round" />
            <circle cx="234" cy="446" r="17" fill={u("shell")} stroke="#E0D5F2" strokeWidth="1.5" />
            <line x1="384" y1="394" x2="404" y2="442" stroke="#2B135C" strokeWidth="14" strokeLinecap="round" />
            <circle cx="406" cy="446" r="17" fill={u("shell")} stroke="#E0D5F2" strokeWidth="1.5" />
            <rect x="302" y="346" width="36" height="24" rx="8" fill="#2B135C" />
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
          <rect x="210" y="200" width="220" height="160" rx="68" fill={u("shell")} stroke="#E0D5F2" strokeWidth="1.5" />
          <rect x="234" y="226" width="172" height="108" rx="46" fill={u("visor")} />
          <g clipPath={u("cv")}>
            <path d="M250 214 L300 214 L262 346 L212 346Z" fill="#fff" opacity=".06" />
            <ellipse cx="320" cy="346" rx="92" ry="30" fill="#9B6BFF" opacity=".22" />
          </g>
          <ellipse cx="262" cy="304" rx="13" ry="8" fill="#FF4E8A" opacity=".55" />
          <ellipse cx="378" cy="304" rx="13" ry="8" fill="#FF4E8A" opacity=".55" />
          <g className="ved-eyes">
            {[285, 355].map((x) => (
              <g key={x} transform={`translate(${x},276)`}>
                <g className="ved-open">
                  <rect x="-13" y="-19" width="26" height="38" rx="13" fill="#F97D03" opacity=".3" />
                  <rect x="-11" y="-17" width="22" height="34" rx="11" fill={u("eye")} />
                  <circle cx="-3.5" cy="-8" r="3.6" fill="#fff" opacity=".85" />
                </g>
                <path className="ved-smile" d="M-14 7 Q0 -13 14 7" fill="none" stroke="#FFB45A" strokeWidth="7.5" strokeLinecap="round" />
              </g>
            ))}
          </g>
        </g>
      </g>
    </svg>
  );
}

/** Scoped by the ved- prefix. transform-box makes each part turn around its own centre. */
const CSS = `
.ved-char{display:block;overflow:visible}
.ved-char .ved-float{animation:ved-float 3.6s ease-in-out infinite}
.ved-char .ved-head,.ved-char .ved-open,.ved-char .ved-glow,.ved-char .ved-eyes{transform-box:fill-box;transform-origin:center}
.ved-char .ved-open{animation:ved-blink 4.4s ease-in-out infinite}
.ved-char .ved-glow{animation:ved-pulse 2.6s ease-in-out infinite}
.ved-char .ved-smile,.ved-char .ved-idea{opacity:0;transition:opacity .25s ease}
.ved-char .ved-open,.ved-char .ved-tip{transition:opacity .25s ease}
.ved-char .ved-head,.ved-char .ved-eyes{transition:transform .35s cubic-bezier(.2,.8,.2,1)}
.ved-happy .ved-smile{opacity:1}
.ved-happy .ved-open{opacity:0}
.ved-happy .ved-float{animation:ved-hop .7s cubic-bezier(.2,.8,.2,1) 1,ved-float 3.6s ease-in-out .7s infinite}
.ved-thinking .ved-idea{opacity:1}
.ved-thinking .ved-tip{opacity:0}
.ved-thinking .ved-glow{fill:#FFA417;animation-duration:.9s}
.ved-thinking .ved-eyes{transform:translateY(-5px)}
.ved-sorry .ved-head{transform:rotate(-5deg)}
@keyframes ved-float{0%,100%{transform:translateY(0)}50%{transform:translateY(-6px)}}
@keyframes ved-hop{0%{transform:translateY(0)}40%{transform:translateY(-14px)}100%{transform:translateY(0)}}
@keyframes ved-blink{0%,92%,100%{transform:scaleY(1)}95%{transform:scaleY(.1)}}
@keyframes ved-pulse{0%,100%{transform:scale(1);opacity:.28}50%{transform:scale(1.35);opacity:.12}}
@media (prefers-reduced-motion:reduce){.ved-char .ved-float,.ved-char .ved-open,.ved-char .ved-glow{animation:none}}
`;
