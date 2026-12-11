import { describe, expect, it } from "vitest";
import { SAFE_HOME, isOwnSite, linkWasInEmail, parseTarget } from "./click-guard";

describe("click-guard: where the email click tracker may redirect (H4)", () => {
  it("allows our own https sites, including subdomains", () => {
    expect(isOwnSite("https://one.vedam.org/apply")).toBe(true);
    expect(isOwnSite("https://vedam.org/")).toBe(true);
    expect(isOwnSite("https://referral.vedam.org/x?y=1")).toBe(true);
  });

  it("refuses look-alike, http and credential-bearing hosts", () => {
    expect(isOwnSite("https://vedam.org.evil.example/login")).toBe(false);
    expect(isOwnSite("https://evilvedam.org/")).toBe(false);
    expect(isOwnSite("http://one.vedam.org/")).toBe(false);
    expect(isOwnSite("https://one.vedam.org@evil.example/")).toBe(false);
    expect(isOwnSite("https://user:pw@one.vedam.org/")).toBe(false);
    expect(isOwnSite("not a url")).toBe(false);
  });

  it("accepts an outside link only when it was an exact href in the saved email", () => {
    const html = '<p>Join: <a href="https://meet.google.com/abc-defg-hij">Meet</a></p>';
    expect(linkWasInEmail(html, "https://meet.google.com/abc-defg-hij")).toBe(true);
    expect(linkWasInEmail(html, "https://evil.example/login")).toBe(false);
    expect(linkWasInEmail(html, "https://meet.google.com/abc")).toBe(false); // prefix is not enough
    expect(linkWasInEmail(null, "https://meet.google.com/abc-defg-hij")).toBe(false);
    expect(linkWasInEmail(html, "")).toBe(false);
  });

  it("parses only plain http(s) targets", () => {
    expect(parseTarget(encodeURIComponent("https://a.example/x?y=1&z=2"))).toBe("https://a.example/x?y=1&z=2");
    expect(parseTarget("javascript%3Aalert(1)")).toBeNull();
    expect(parseTarget("data:text/html,hi")).toBeNull();
    expect(parseTarget("%E0%A4%A")).toBeNull(); // broken encoding
    expect(parseTarget(null)).toBeNull();
    expect(SAFE_HOME).toBe("https://one.vedam.org");
  });
});
