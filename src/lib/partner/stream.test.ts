import { describe, expect, it } from "vitest";
import { partnerStream } from "./stream";

describe("partnerStream (Elevate stream → profile stream)", () => {
  it("keeps the three science streams, any case and spacing", () => {
    expect(partnerStream("PCM")).toEqual({ stream: "PCM", streamOther: null });
    expect(partnerStream(" pcmb ")).toEqual({ stream: "PCMB", streamOther: null });
    expect(partnerStream("Pcb")).toEqual({ stream: "PCB", streamOther: null });
  });
  it("Other / Others → Others (stream_other is required by the profile)", () => {
    expect(partnerStream("Other")).toEqual({ stream: "Others", streamOther: "Other" });
    expect(partnerStream("others")).toEqual({ stream: "Others", streamOther: "Other" });
  });
  it("anything else (Commerce, Arts …) → Others, original kept", () => {
    expect(partnerStream("Commerce")).toEqual({ stream: "Others", streamOther: "Commerce" });
    expect(partnerStream("  Arts / Humanities ")).toEqual({ stream: "Others", streamOther: "Arts / Humanities" });
  });
  it("empty or not text → nothing (the profile stream stays empty)", () => {
    for (const v of [undefined, null, "", "   ", 12, {}]) expect(partnerStream(v)).toBeNull();
  });
  it("very long text is cut to 60 characters", () => {
    expect(partnerStream("x".repeat(80))?.streamOther).toHaveLength(60);
  });
});
