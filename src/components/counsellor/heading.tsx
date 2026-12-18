import { STAGE_TITLE_GRADIENT } from "@/components/referral/stage-heading";

/**
 * Talk to your Counsellor · page heading. "Have a question?" stays white; "We will call you back." carries the Vedam
 * brand gradient (orange #F97D03 → light violet #C9A4FF), the same one as the Referral page heading, so both read alike.
 *
 * - box-decoration-clone: when the phrase wraps, each line gets the whole gradient.
 * - forced colours (Windows high contrast) drop background images, so there the phrase falls back to the system text colour.
 * The words are unchanged plain text, so screen readers and search read the same heading.
 */
export function CounsellorHeading() {
  return (
    <h1 className="max-w-[16ch] text-[36px] font-bold leading-[1.08] tracking-[-0.02em] text-white [text-wrap:balance] sm:text-[48px]">
      Have a question?{" "}
      <span className={`${STAGE_TITLE_GRADIENT} box-decoration-clone bg-clip-text text-transparent forced-colors:bg-none forced-colors:text-[CanvasText]`}>
        We will call you back.
      </span>
    </h1>
  );
}
