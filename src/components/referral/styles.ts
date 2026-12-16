/** Referral · class names shared by the cards on the referrer's page. */

export const CARD = "rounded-[20px] border border-[#ebe6f3] bg-white p-5 shadow-[0_1px_2px_rgba(27,16,48,0.04),0_16px_36px_-22px_rgba(43,19,92,0.32)] sm:p-7";
export const H2 = "font-display text-[21px] font-bold leading-tight tracking-[-0.01em]";
export const MUTED = "text-[#5f5778]";
export const LINE = "border-[#ece8f4]";

export type PillTone = "wait" | "good" | "muted" | "accent";
export const PILL: Record<PillTone, string> = {
  wait: "bg-[#fff3e6] text-[#8f5400]",
  good: "bg-[#e9f8f0] text-[#136339]",
  muted: "bg-[#f1eef6] text-[#5f5778]",
  accent: "bg-[#f3ecfe] text-[#7312e0]",
};
export const pill = (tone: PillTone): string => `shrink-0 whitespace-nowrap rounded-full px-[11px] py-[5px] text-[12.5px] font-bold ${PILL[tone]}`;
