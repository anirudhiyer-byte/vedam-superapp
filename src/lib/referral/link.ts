/**
 * Referral · Phase 4 · the friend's link (/r/<token>) and the referral code at checkout. Pure helpers, no I/O
 * except the two thin RPC wrappers at the bottom (server only, service role).
 *
 * The browser only ever holds the invite TOKEN, in an httpOnly cookie set by /r/<token>; the coupon code reaches
 * the browser only after referral_coupon_for (0238) has checked that the logged-in user is the invited friend.
 * Who may use a code is decided in the database, never here.
 */
import type { SupabaseClient } from "@supabase/supabase-js";
import type { CouponInput } from "@/lib/payments/vsat-fee";

/** The cookie that remembers which invite link this browser opened (the token only). */
export const REF_COOKIE = "vedam_ref";

/** discount_source written on the application when the referral code wins (Phase 5 finds the invite by the code). */
export const REFERRAL_SOURCE = "referral_invite";

/** Where /r/<token> sends the friend: the VSAT page, tagged for Growth reports. */
export const REF_LANDING = "/apply?utm_source=referral&utm_medium=friend_invite&utm_campaign=vsat_referral";

export const isRefToken = (s: unknown): s is string => typeof s === "string" && /^[0-9a-f]{32}$/i.test(s);
export const isRefCode = (s: unknown): s is string => typeof s === "string" && /^REF[A-Z2-9]{7}$/.test(s.trim().toUpperCase());

/** Link previews and crawlers (WhatsApp, Telegram, Slack, Google…) must not count as the friend opening the link. */
export function isBot(userAgent: string | null | undefined): boolean {
  const ua = (userAgent ?? "").toLowerCase();
  if (!ua) return true;
  return /bot|crawl|spider|preview|whatsapp|facebookexternalhit|facebookcatalog|telegram|slack|discord|skype|linkedin|embedly|vkshare|pinterest|curl|wget|python-requests|httpclient|headless/.test(ua);
}

/** The invite token from a raw Cookie header (null if absent or not in token shape). */
export function refTokenFromCookie(cookieHeader: string | null | undefined): string | null {
  for (const part of (cookieHeader ?? "").split(";")) {
    const i = part.indexOf("=");
    if (i < 0) continue;
    if (part.slice(0, i).trim() !== REF_COOKIE) continue;
    let v = part.slice(i + 1).trim();
    try { v = decodeURIComponent(v); } catch { /* keep raw */ }
    return isRefToken(v) ? v.toLowerCase() : null;
  }
  return null;
}

/** Set-Cookie value for the token: httpOnly, same-site lax, secure, ends when the invite ends (at most 30 days). */
export function refCookie(token: string, expiresAt: string | null, now = Date.now()): string {
  const end = expiresAt ? new Date(expiresAt).getTime() : NaN;
  const maxAge = Number.isFinite(end) ? Math.max(0, Math.min(Math.floor((end - now) / 1000), 30 * 24 * 3600)) : 0;
  return `${REF_COOKIE}=${token.toLowerCase()}; Path=/; Max-Age=${maxAge}; HttpOnly; Secure; SameSite=Lax`;
}

/** Clears the cookie (used when the remembered invite is no longer usable). */
export const clearRefCookie = `${REF_COOKIE}=; Path=/; Max-Age=0; HttpOnly; Secure; SameSite=Lax`;

export type LinkOpen = { ok: true; expiresAt: string | null } | { ok: false; code: string };

/** /r/<token> opened: the invite's state only (0238 referral_link_open). Any failure → not usable. */
export async function openLink(svc: SupabaseClient, token: string, bot: boolean): Promise<LinkOpen> {
  try {
    const { data, error } = await svc.rpc("referral_link_open", { p: { token, bot } });
    const r = (data ?? {}) as { ok?: boolean; code?: string; expires_at?: string };
    if (error || r.ok !== true) return { ok: false, code: error ? "ERROR" : String(r.code ?? "ERROR") };
    return { ok: true, expiresAt: typeof r.expires_at === "string" ? r.expires_at : null };
  } catch {
    return { ok: false, code: "ERROR" };
  }
}

export type ReferralInfo = { code: string; amount: number; expiresAt: string | null; referrerName: string | null };
export type ReferralLookup =
  | { ok: true; coupon: CouponInput; referral: ReferralInfo }
  | { ok: false; reason: string };

/** Database codes → the coupon reasons the checkout already speaks, plus the referral-only ones. */
const REASON: Record<string, string> = {
  NOT_FOUND: "not_found", BAD_REQUEST: "not_found", EXPIRED: "expired", CANCELLED: "inactive", USED: "exhausted",
  NOT_YOURS: "not_yours", SELF: "self", ALREADY_PAID: "already_paid", CLOSED: "closed",
};

/** May this logged-in user use this referral code / link? (0238 referral_coupon_for; binds the invite on success.) */
export async function fetchReferralCoupon(
  svc: SupabaseClient, userId: string, by: { code: string } | { token: string },
): Promise<ReferralLookup> {
  const p = "code" in by ? { user_id: userId, code: by.code.trim().toUpperCase() } : { user_id: userId, token: by.token };
  try {
    const { data, error } = await svc.rpc("referral_coupon_for", { p });
    if (error) return { ok: false, reason: "error" };
    const r = (data ?? {}) as { ok?: boolean; code?: string; coupon_code?: unknown; amount?: unknown; discount_type?: unknown; expires_at?: unknown; referrer_name?: unknown };
    if (r.ok !== true) return { ok: false, reason: REASON[String(r.code)] ?? "not_found" };
    const amount = Number(r.amount);
    if (typeof r.coupon_code !== "string" || !Number.isFinite(amount) || amount <= 0 || (r.discount_type !== "flat" && r.discount_type !== "percent")) {
      return { ok: false, reason: "error" };
    }
    return {
      ok: true,
      coupon: { code: r.coupon_code, amount, discount_type: r.discount_type, source: REFERRAL_SOURCE },
      referral: {
        code: r.coupon_code,
        amount,
        expiresAt: typeof r.expires_at === "string" ? r.expires_at : null,
        referrerName: typeof r.referrer_name === "string" && r.referrer_name ? r.referrer_name : null,
      },
    };
  } catch {
    return { ok: false, reason: "error" };
  }
}
