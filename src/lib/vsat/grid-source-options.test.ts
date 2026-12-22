import { describe, expect, it } from "vitest";
import { sourceOptions } from "./grid";

// 0266: the Source dropdown on VSAT Applications, built exactly as on VSAT Leads
describe("sourceOptions", () => {
  it("lists every counted source A–Z with its count, labelled with the stored value", () => {
    expect(sourceOptions([], { whatsapp: 93, Youtube: 132, schoolconnect: 21 })).toEqual([
      { value: "Youtube", label: "Youtube", count: 132 },
      { value: "schoolconnect", label: "schoolconnect", count: 21 },
      { value: "whatsapp", label: "whatsapp", count: 93 },
    ]);
  });

  it("leaves out 'none' (students with no source), as VSAT Leads does", () => {
    expect(sourceOptions([], { none: 5, Paid: 253 }).map((o) => o.value)).toEqual(["Paid"]);
  });

  it("keeps a picked source even when no student has it under the other filters (count 0)", () => {
    expect(sourceOptions(["Telegram"], { Paid: 4 })).toEqual([
      { value: "Paid", label: "Paid", count: 4 },
      { value: "Telegram", label: "Telegram", count: 0 },
    ]);
  });

  it("keeps different spellings apart, exactly as stored (same as VSAT Leads)", () => {
    expect(sourceOptions([], { YouTube: 2, Youtube: 132, youtube: 1 }).map((o) => o.value)).toEqual(["YouTube", "Youtube", "youtube"]);
  });

  it("has null counts before the first load, and no duplicates", () => {
    expect(sourceOptions(["Paid", "Paid"], undefined)).toEqual([{ value: "Paid", label: "Paid", count: null }]);
  });
});
