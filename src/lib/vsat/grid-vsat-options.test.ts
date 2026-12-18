import { describe, expect, it } from "vitest";
import { NO_VSAT, vsatOptions } from "./grid";

// 0261: the VSAT dropdown — real VSATs, then "Not booked" (no slot yet) on VSAT Applications only
const VSATS = [
  { id: "edd1142e-ac11-45b4-8672-b71558a803d3", label: "VSAT - 1" },
  { id: "76f96dfe-3901-48ce-8a8a-b4091b579477", label: "VSAT - 2" },
];

describe("vsatOptions", () => {
  it("lists every VSAT, then Not booked with the database's 'none' count", () => {
    const o = vsatOptions(VSATS, { [VSATS[0].id]: 56, [VSATS[1].id]: 25, none: 411 }, true);
    expect(o).toEqual([
      { value: VSATS[0].id, label: "VSAT - 1", count: 56 },
      { value: VSATS[1].id, label: "VSAT - 2", count: 25 },
      { value: "none", label: "Not booked", count: 411 },
    ]);
    expect(NO_VSAT).toBe("none");
  });

  it("leaves Not booked out on the other panels", () => {
    const o = vsatOptions(VSATS, { none: 411 }, false);
    expect(o.map((x) => x.value)).toEqual(VSATS.map((v) => v.id));
  });

  it("shows 0 for a VSAT or Not booked with no rows, and null counts before the first load", () => {
    expect(vsatOptions(VSATS, {}, true).map((x) => x.count)).toEqual([0, 0, 0]);
    expect(vsatOptions(VSATS, undefined, true).map((x) => x.count)).toEqual([null, null, null]);
  });

  it("still offers Not booked when no VSAT exists yet", () => {
    expect(vsatOptions([], { none: 3 }, true)).toEqual([{ value: "none", label: "Not booked", count: 3 }]);
  });
});
