/**
 * Referral · Phase 4 · what the VSAT payment card says about a referral code. Client-safe, pure, unit-tested.
 * The values come from /api/payments/vsat-quote and are parsed strictly: an odd shape is treated as "no referral".
 */

export type QuoteReferral = { code: string; amount: number; expiresAt: string | null; referrerName: string | null; applied: boolean };

export function parseQuoteReferral(v: unknown): QuoteReferral | null {
  if (!v || typeof v !== "object") return null;
  const r = v as Record<string, unknown>;
  const amount = Number(r.amount);
  if (typeof r.code !== "string" || !/^REF[A-Z2-9]{7}$/.test(r.code) || !Number.isFinite(amount) || amount <= 0) return null;
  const exp = typeof r.expiresAt === "string" && Number.isFinite(new Date(r.expiresAt).getTime()) ? r.expiresAt : null;
  const name = typeof r.referrerName === "string" && r.referrerName.trim() ? r.referrerName.trim().slice(0, 60) : null;
  return { code: r.code, amount, expiresAt: exp, referrerName: name, applied: r.applied === true };
}

/** Line under the code box once a referral code is in use. */
export function referralAppliedText(r: QuoteReferral): string {
  const who = r.referrerName ? `from ${r.referrerName.split(/\s+/)[0]}` : "from your friend";
  return r.applied
    ? `Referral code ${who} applied — ₹${Math.round(r.amount).toLocaleString("en-IN")} off`
    : `Referral code ${who} is valid, but your current discount is already higher.`;
}

/** Why a typed code can't be used (existing coupon reasons + the referral ones). */
export function couponErrorText(reason: string | null | undefined): string {
  const map: Record<string, string> = {
    not_found: "Invalid code.",
    expired: "This code has expired.",
    inactive: "This code isn't active.",
    exhausted: "This code has been fully used.",
    not_started: "This code isn't active yet.",
    not_yours: "This referral code was sent to someone else. Log in with the number or e-mail it was sent to.",
    self: "You can't use your own referral code.",
    already_paid: "You've already paid.",
    closed: "Referral offers are paused right now.",
    rate_limited: "Too many tries. Please wait a while and try again.",
  };
  return map[reason ?? ""] ?? "Invalid code.";
}
