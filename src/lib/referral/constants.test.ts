import { describe, expect, it } from "vitest";
import { siteBase } from "./constants";

describe("siteBase (where the friend's link points)", () => {
  it("production: NEXT_PUBLIC_SITE_URL, else one.vedam.org, no trailing slash", () => {
    expect(siteBase({ VERCEL_ENV: "production", NEXT_PUBLIC_SITE_URL: "https://one.vedam.org/", VERCEL_BRANCH_URL: "x-git-main.vercel.app" })).toBe("https://one.vedam.org");
    expect(siteBase({})).toBe("https://one.vedam.org");
  });
  it("preview (staging / feature branch): its own branch URL", () => {
    expect(siteBase({ VERCEL_ENV: "preview", NEXT_PUBLIC_SITE_URL: "https://one.vedam.org", VERCEL_BRANCH_URL: "vedam-superapp-git-staging-anirudh-iyer-s-projects.vercel.app" }))
      .toBe("https://vedam-superapp-git-staging-anirudh-iyer-s-projects.vercel.app");
  });
  it("preview with a missing or odd branch URL falls back (never builds a link to a foreign host)", () => {
    for (const b of ["", "evil.com", "a.vercel.app.evil.com", "https://x.vercel.app", "x.vercel.app/path", "-x.vercel.app"]) {
      expect(siteBase({ VERCEL_ENV: "preview", VERCEL_BRANCH_URL: b, NEXT_PUBLIC_SITE_URL: "https://one.vedam.org" })).toBe("https://one.vedam.org");
    }
  });
});
