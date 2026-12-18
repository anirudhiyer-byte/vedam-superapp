import { describe, expect, it } from "vitest";
import { PERF_SPEND_INFO, SPEND_INFO } from "./spend-rule";

// The (i) note next to each spend figure says only what applies to that page (docs/metrics/spend-rules.md).
describe("SPEND_INFO: one note per screen", () => {
  it("ads and Vedantu do not talk about influencer posts", () => {
    expect(SPEND_INFO.ads).toBe("Cost of the ads in this list, counted till today.");
    expect(SPEND_INFO.vedantu).toBe("Spend of the videos in this list (Video Spend + CPA × Payments), counted till today.");
    expect(SPEND_INFO.ads).not.toMatch(/influencer/i);
    expect(SPEND_INFO.vedantu).not.toMatch(/influencer/i);
  });
  it("Influencer Performance keeps the Live-only note", () => {
    expect(SPEND_INFO.influencers).toBe(PERF_SPEND_INFO);
    expect(SPEND_INFO.influencers).toMatch(/only when Live/);
  });
  it("Influencer Listing says Planned posts are not counted", () => {
    expect(SPEND_INFO.influencerListing).toBe("Total of the Live posts in this list dated today or earlier. Planned posts are not counted.");
  });
  it("every note says the spend stops at today", () => {
    for (const t of Object.values(SPEND_INFO)) expect(t).toMatch(/today/);
  });
});
