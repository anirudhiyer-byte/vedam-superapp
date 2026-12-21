/**
 * Referral · Phase 4 · which coupon the VSAT checkout uses (server only; shared by vsat-quote and vsat-create-order
 * so the price shown and the price charged always come from the same rule).
 *
 *   a typed code  → the existing catalog (coupon_type 'vsat') first; if it isn't there and looks like a referral
 *                   code, the referral lookup (rate-limited per user: codes can't be guessed through checkout)
 *   no typed code → the invite link this browser opened (httpOnly cookie, token only), if any
 *
 * The referral lookup (0238) decides who may use the code. computeVsatFee still applies best-discount-wins.
 */
import type { SupabaseClient } from "@supabase/supabase-js";
import { fetchValidCoupon, type CouponInput } from "@/lib/payments/vsat-fee";
import { fetchReferralCoupon, isRefCode, refTokenFromCookie, type ReferralInfo } from "@/lib/referral/link";
import { rateHit } from "@/lib/referral/server";

/** Pasted referral codes per user per hour (a real friend needs one or two). */
export const REF_CODE_TRIES_PER_HOUR = 30;

/** Reasons after which the remembered link can never work again for this browser: drop the cookie. */
const DEAD = new Set(["expired", "inactive", "exhausted", "closed", "not_yours", "self", "already_paid", "not_found"]);

export type CheckoutCoupon = {
  coupon: CouponInput | null;      // what computeVsatFee gets
  error: string | null;            // why a TYPED code can't be used (null when nothing was typed or it works)
  referral: ReferralInfo | null;   // set when the coupon is a referral code (prefill + countdown)
  clearCookie: boolean;            // the remembered link is dead
};

type Deps = {
  fetchValid?: typeof fetchValidCoupon;
  fetchReferral?: typeof fetchReferralCoupon;
  limit?: (key: string) => Promise<"ok" | "limited" | "error">;
};

export async function resolveCheckoutCoupon(
  svc: SupabaseClient,
  userId: string,
  typed: string | null | undefined,
  cookieHeader: string | null | undefined,
  deps: Deps = {},
): Promise<CheckoutCoupon> {
  const fetchValid = deps.fetchValid ?? fetchValidCoupon;
  const fetchReferral = deps.fetchReferral ?? fetchReferralCoupon;
  const limit = deps.limit ?? ((key: string) => rateHit(svc, key, REF_CODE_TRIES_PER_HOUR, 3600));
  const code = (typed ?? "").trim();

  if (code) {
    if (code.length > 64) return { coupon: null, error: "not_found", referral: null, clearCookie: false };
    const look = await fetchValid(svc, code);
    if (look.ok) return { coupon: look.coupon, error: null, referral: null, clearCookie: false };
    if (look.reason !== "not_found" || !isRefCode(code)) return { coupon: null, error: look.reason, referral: null, clearCookie: false };
    const hit = await limit(`ref_code:${userId}`);
    if (hit !== "ok") return { coupon: null, error: hit === "limited" ? "rate_limited" : "error", referral: null, clearCookie: false };
    const ref = await fetchReferral(svc, userId, { code });
    return ref.ok
      ? { coupon: ref.coupon, error: null, referral: ref.referral, clearCookie: false }
      : { coupon: null, error: ref.reason, referral: null, clearCookie: false };
  }

  const token = refTokenFromCookie(cookieHeader);
  if (!token) return { coupon: null, error: null, referral: null, clearCookie: false };
  const ref = await fetchReferral(svc, userId, { token });
  if (ref.ok) return { coupon: ref.coupon, error: null, referral: ref.referral, clearCookie: false };
  return { coupon: null, error: null, referral: null, clearCookie: DEAD.has(ref.reason) };
}
