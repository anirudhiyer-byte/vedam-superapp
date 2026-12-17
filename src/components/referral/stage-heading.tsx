/**
 * Referral page · the heading on the dark violet stage. "Refer a friend." stays white; "Unlock real rewards." carries the
 * Vedam brand gradient (orange #F97D03 → light violet #C9A4FF). Electric Violet #8A18FF itself is too dark on this stage
 * (2.7:1), so the gradient ends in a light violet: every colour in it reads at 5.9:1 or better on #2B135C.
 *
 * - box-decoration-clone: when the phrase wraps on a phone, each line gets the whole gradient (not half of it each).
 * - forced colours (Windows high contrast) drop background images, which would leave transparent text invisible, so
 *   there the phrase falls back to the system text colour.
 * The words are unchanged plain text, so screen readers and search read the same heading.
 */
export const STAGE_TITLE_GRADIENT = "bg-[linear-gradient(90deg,#F97D03_0%,#FF9A3C_35%,#C9A4FF_100%)]";

export function StageHeading() {
  return (
    <h1 className="mt-2 font-display text-[28px] font-bold leading-[1.15] tracking-[-0.02em] [text-wrap:balance] sm:text-[40px]">
      Refer a friend.{" "}
      <span className={`${STAGE_TITLE_GRADIENT} box-decoration-clone bg-clip-text text-transparent forced-colors:bg-none forced-colors:text-[CanvasText]`}>
        Unlock real rewards.
      </span>
    </h1>
  );
}
