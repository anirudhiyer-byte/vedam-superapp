/** Old-domain redirects (next.config.mjs → legacy-redirects.mjs): apply.vedam.org → one.vedam.org/apply, nothing else. */
import { describe, expect, it } from "vitest";
import { legacyRedirectRoutes } from "../../legacy-redirects.mjs";

describe("legacy domain redirects", () => {
  it("one rule: every path on apply.vedam.org goes to one.vedam.org/apply", () => {
    expect(legacyRedirectRoutes()).toEqual([
      { source: "/:path*", has: [{ type: "host", value: "apply.vedam.org" }], destination: "https://one.vedam.org/apply", permanent: false },
    ]);
  });
  it("every rule is limited to a host, so one.vedam.org, staging and previews are never redirected", () => {
    for (const r of legacyRedirectRoutes()) {
      expect(r.has.length).toBeGreaterThan(0);
      expect(r.has.every((h) => h.type === "host" && !/one\.vedam\.org|vercel\.app/.test(h.value))).toBe(true);
    }
  });
  it("the destination keeps no path or query of its own, so Next.js passes the UTM query through", () => {
    for (const r of legacyRedirectRoutes()) {
      expect(r.destination).not.toMatch(/[?:]path|\?/);
    }
  });
  it("temporary (307) for now, so browsers don't cache it", () => {
    expect(legacyRedirectRoutes().every((r) => r.permanent === false)).toBe(true);
  });
});
