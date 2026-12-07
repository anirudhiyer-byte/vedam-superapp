import { describe, expect, it } from "vitest";
import { isProfileStep, withProfileStep } from "./profile-step";

describe("withProfileStep", () => {
  it("adds step=profile and keeps the path and next", () => {
    expect(withProfileStep("/register?next=%2Fpyq%3Fview%3Dpapers")).toBe("/register?next=%2Fpyq%3Fview%3Dpapers&step=profile");
  });
  it("works on the PYQ register screen", () => {
    expect(withProfileStep("/pyq?view=register&next=%2Fpyq%3Fpaper%3D12")).toBe("/pyq?view=register&next=%2Fpyq%3Fpaper%3D12&step=profile");
  });
  it("is idempotent", () => {
    const once = withProfileStep("/register?next=%2F");
    expect(withProfileStep(once)).toBe(once);
  });
  it("overwrites any other step value", () => {
    expect(withProfileStep("/register?step=x")).toBe("/register?step=profile");
  });
  it("keeps the hash and handles an empty input", () => {
    expect(withProfileStep("/register#top")).toBe("/register?step=profile#top");
    expect(withProfileStep("")).toBe("/?step=profile");
  });
});

describe("isProfileStep", () => {
  it("is true only for step=profile", () => {
    expect(isProfileStep(new URLSearchParams("step=profile"))).toBe(true);
    expect(isProfileStep(new URLSearchParams("step=Profile"))).toBe(false);
    expect(isProfileStep(new URLSearchParams("next=%2F"))).toBe(false);
    expect(isProfileStep(null)).toBe(false);
    expect(isProfileStep(undefined)).toBe(false);
  });
});
