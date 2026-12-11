/**
 * Old domains that now land in Vedam One (used by next.config.mjs → redirects()).
 * - apply.vedam.org was the NoPaperForms / Meritto application form. Every path on it now goes to one.vedam.org/apply.
 * - Matched by host only, so staging / preview / one.vedam.org never match. The rule fires only after the domain's DNS
 *   points to this Vercel project and the domain is added to it.
 * - The query string (utm_source / utm_medium / utm_campaign on ads, influencer and consultant links) is passed through
 *   by Next.js, so /apply still records the lead's source.
 * - 307 (permanent: false) so browsers don't cache it and it can be undone at once; switch to 308 once settled.
 * Tested in src/lib/legacy-redirects.test.ts.
 */

/** @type {{ host: string; destination: string }[]} */
export const LEGACY_HOSTS = [{ host: "apply.vedam.org", destination: "https://one.vedam.org/apply" }];

/** @returns {{ source: string; has: { type: "host"; value: string }[]; destination: string; permanent: boolean }[]} */
export const legacyRedirectRoutes = () =>
  LEGACY_HOSTS.map(({ host, destination }) => ({
    source: "/:path*",
    has: [{ type: "host", value: host }],
    destination,
    permanent: false,
  }));
