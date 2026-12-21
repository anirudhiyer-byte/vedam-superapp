/** Referral · shared constants (safe for client and server). */

/** The referrer's page: invite form + "My referrals". */
export const REFERRALS_PATH = "/apply/dashboard/referrals";

/** Where the invite form posts. */
export const INVITE_API = "/api/referral/invite";

/**
 * The site the friend's link points to (no trailing slash). A preview deployment (staging and feature branches)
 * points to its own branch URL, so a test message never sends someone to production with a staging-only token;
 * production uses NEXT_PUBLIC_SITE_URL (one.vedam.org). VERCEL_ENV / VERCEL_BRANCH_URL are set by Vercel itself.
 */
export function siteBase(env: Record<string, string | undefined> = process.env): string {
  const branch = (env.VERCEL_BRANCH_URL ?? "").trim().toLowerCase();
  if (env.VERCEL_ENV === "preview" && /^[a-z0-9][a-z0-9.-]{0,200}\.vercel\.app$/.test(branch)) return `https://${branch}`;
  return (env.NEXT_PUBLIC_SITE_URL || "https://one.vedam.org").replace(/\/+$/, "");
}
