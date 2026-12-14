/** Referral · shared constants (safe for client and server). */

/** The referrer's page: invite form + "My referrals". */
export const REFERRALS_PATH = "/apply/dashboard/referrals";

/** Where the invite form posts. */
export const INVITE_API = "/api/referral/invite";

/** The site the friend's link points to (no trailing slash). */
export const siteBase = (env: Record<string, string | undefined> = process.env): string =>
  (env.NEXT_PUBLIC_SITE_URL || "https://one.vedam.org").replace(/\/+$/, "");
