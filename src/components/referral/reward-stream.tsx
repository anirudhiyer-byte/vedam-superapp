import { streamRow, type StreamItem } from "@/lib/referral/reward-menu";

/**
 * Referral · the reward stream: rows of reward chips that drift slowly across the dark stage,
 * behind the invite form. Decoration only (aria-hidden, no pointer events): the same rewards are
 * listed as real text in "Your rewards". Presentation only: no data access.
 *
 * How it moves: each row holds the same chips 4 times and slides by exactly one copy (25%), so the
 * loop has no seam. Only `transform` is animated (no layout work), the edges fade out through a
 * mask, and people who ask for reduced motion get a still row. On a phone only the first row is
 * drawn, to keep the form close to the top. Nothing is drawn over the stream (see my-referrals.tsx).
 * The block keeps its height while the menu loads or when there is none, so the page never jumps.
 */

const CSS = `
@keyframes vrs-l{from{transform:translateX(0)}to{transform:translateX(-25%)}}
@keyframes vrs-r{from{transform:translateX(-25%)}to{transform:translateX(0)}}
.vrs-fade{-webkit-mask-image:linear-gradient(90deg,transparent 0,#000 14%,#000 86%,transparent 100%);mask-image:linear-gradient(90deg,transparent 0,#000 14%,#000 86%,transparent 100%)}
.vrs-track{display:flex;width:max-content;animation-timing-function:linear;animation-iteration-count:infinite;will-change:transform}
@media (prefers-reduced-motion:reduce){.vrs-track{animation:none!important}}
`;

const COPIES = 4;
/** seconds one chip takes to pass a point: slow enough to read, never distracting */
const SECONDS_PER_CHIP = 15;
const ROWS = [
  { name: "vrs-l", delay: -8, cls: "" },
  { name: "vrs-r", delay: -30, cls: "hidden opacity-70 sm:block" },
  { name: "vrs-l", delay: -55, cls: "hidden opacity-70 sm:block" },
] as const;

export function RewardStream({ items }: { items: StreamItem[] }) {
  return (
    <div aria-hidden="true" className="vrs-fade pointer-events-none mt-11 flex h-11 select-none flex-col gap-5 overflow-hidden sm:h-[172px]">
      {items.length > 0 && (
        <>
          <style>{CSS}</style>
          {ROWS.map((row, r) => {
            const chips = streamRow(items, r);
            return (
              <div key={r} className={row.cls}>
                <div className="vrs-track" style={{ animationName: row.name, animationDuration: `${chips.length * SECONDS_PER_CHIP}s`, animationDelay: `${row.delay}s` }}>
                  {Array.from({ length: COPIES }, (_, c) => chips.map((chip, i) => (
                    <span key={`${c}-${i}`} className="mr-3 inline-flex h-11 shrink-0 items-center gap-2 whitespace-nowrap rounded-full border border-white/20 bg-white/[0.07] px-[18px]">
                      {chip.value && <span className="font-display text-[15px] font-bold text-white">{chip.value}</span>}
                      <span className="text-[14px] text-[#d8cdf0]">{chip.name}</span>
                    </span>
                  )))}
                </div>
              </div>
            );
          })}
        </>
      )}
    </div>
  );
}
