/** Security headers (next.config.mjs → security-headers.mjs): the admin pages (three headers) and the Ved chat page /ved (two, owner's OK 22 Dec 2026). */
import { describe, expect, it } from "vitest";
import { ADMIN_SECURITY_HEADERS, VED_SECURITY_HEADERS, securityHeaderRoutes } from "../../security-headers.mjs";

describe("admin security headers", () => {
  it("exactly three headers with these values", () => {
    expect(ADMIN_SECURITY_HEADERS).toEqual([
      { key: "X-Frame-Options", value: "SAMEORIGIN" },
      { key: "Content-Security-Policy", value: "frame-ancestors 'self'" },
      { key: "X-Content-Type-Options", value: "nosniff" },
    ]);
  });
  it("two rules only: /admin/:path* and /ved (no global CSP, nothing on other routes)", () => {
    const routes = securityHeaderRoutes();
    expect(routes).toEqual([
      { source: "/admin/:path*", headers: ADMIN_SECURITY_HEADERS },
      { source: "/ved", headers: VED_SECURITY_HEADERS },
    ]);
    expect(routes.some((r) => r.source === "/:path*" || r.source === "/(.*)")).toBe(false);
  });
  it("the CSP only limits who may frame the page (no script / style rules that could break pages)", () => {
    const csp = ADMIN_SECURITY_HEADERS.find((h) => h.key === "Content-Security-Policy")!.value;
    expect(csp.split(";").map((d) => d.trim().split(" ")[0])).toEqual(["frame-ancestors"]);
  });
});

describe("Ved chat page headers (/ved)", () => {
  it("only vedam.org and this app may frame it; no X-Frame-Options (it cannot name vedam.org and would block it)", () => {
    expect(VED_SECURITY_HEADERS).toEqual([
      { key: "Content-Security-Policy", value: "frame-ancestors 'self' https://www.vedam.org https://vedam.org" },
      { key: "X-Content-Type-Options", value: "nosniff" },
    ]);
    expect(VED_SECURITY_HEADERS.some((h) => h.key.toLowerCase() === "x-frame-options")).toBe(false);
  });
  it("no wildcard, http or other site in the list, and the CSP only limits framing", () => {
    const csp = VED_SECURITY_HEADERS.find((h) => h.key === "Content-Security-Policy")!.value;
    expect(csp).not.toMatch(/\*|http:\/\//);
    expect(csp.split(";").map((d) => d.trim().split(" ")[0])).toEqual(["frame-ancestors"]);
    expect(csp.split(" ").slice(1).every((v) => v === "'self'" || /^https:\/\/(www\.)?vedam\.org$/.test(v))).toBe(true);
  });
  it("the admin rule is untouched by the new one", () => {
    expect(securityHeaderRoutes()[0]).toEqual({ source: "/admin/:path*", headers: ADMIN_SECURITY_HEADERS });
  });
});
