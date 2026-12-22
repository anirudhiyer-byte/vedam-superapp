/**
 * Security headers for the admin pages and the Ved chat page (used by next.config.mjs → headers()).
 * Admin pages:
 * - X-Frame-Options SAMEORIGIN + CSP frame-ancestors 'self': no other site may put an admin page in a frame
 *   (clickjacking). Same-site frames keep working.
 * - X-Content-Type-Options nosniff: the browser must not guess file types.
 * Ved chat page (/ved, owner's OK 22 Dec 2026): it is MEANT to sit in a frame on vedam.org, and it has an OTP card,
 *   so only vedam.org (and this app itself, for the staging test page) may frame it. No X-Frame-Options there:
 *   that header cannot name another site, it would block vedam.org too.
 * Nothing global: other routes (public site, /growth, APIs) are unchanged. Tested in src/lib/security-headers.test.ts.
 */

/** @type {{ key: string; value: string }[]} */
export const ADMIN_SECURITY_HEADERS = [
  { key: "X-Frame-Options", value: "SAMEORIGIN" },
  { key: "Content-Security-Policy", value: "frame-ancestors 'self'" },
  { key: "X-Content-Type-Options", value: "nosniff" },
];

/** Sites that may show the Ved chat page in a frame. */
export const VED_FRAME_ANCESTORS = ["'self'", "https://www.vedam.org", "https://vedam.org"];

/** @type {{ key: string; value: string }[]} */
export const VED_SECURITY_HEADERS = [
  { key: "Content-Security-Policy", value: `frame-ancestors ${VED_FRAME_ANCESTORS.join(" ")}` },
  { key: "X-Content-Type-Options", value: "nosniff" },
];

/** @returns {{ source: string; headers: { key: string; value: string }[] }[]} */
export const securityHeaderRoutes = () => [
  { source: "/admin/:path*", headers: ADMIN_SECURITY_HEADERS },
  { source: "/ved", headers: VED_SECURITY_HEADERS },
];
