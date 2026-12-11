/**
 * Where may the email click tracker (/api/track/click) send someone?
 * Only to (a) our own sites, or (b) a link that really was in that email.
 * Anything else goes home, so one.vedam.org can't be used as an open redirect.
 */
export const SAFE_HOME = "https://one.vedam.org";

/** vedam.org and every subdomain (one.vedam.org, www.vedam.org, referral.vedam.org …), https only. */
export function isOwnSite(dest: string): boolean {
  try {
    const u = new URL(dest);
    if (u.protocol !== "https:" || u.username || u.password) return false;
    const h = u.hostname.toLowerCase();
    return h === "vedam.org" || h.endsWith(".vedam.org");
  } catch {
    return false;
  }
}

/** True when `dest` appears as an exact href in the saved email (the tracker rewrote href="dest"). */
export function linkWasInEmail(html: string | null | undefined, dest: string): boolean {
  if (!html || !dest) return false;
  return html.includes(`href="${dest}"`);
}

/** Decode the `u` parameter; anything that is not a plain http(s) URL becomes null. */
export function parseTarget(raw: string | null): string | null {
  if (!raw) return null;
  let dest: string;
  try { dest = decodeURIComponent(raw); } catch { return null; }
  return /^https?:\/\//i.test(dest) ? dest : null;
}
