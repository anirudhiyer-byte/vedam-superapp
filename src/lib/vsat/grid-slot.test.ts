import { describe, expect, it } from "vitest";
import { SLOT_LABEL, SLOT_VALUES, slotOptions } from "./grid";

describe("slotOptions (0274)", () => {
  it("always lists Slot selected then No slot, with the database's counts", () => {
    expect(slotOptions({ selected: 50, none: 7 })).toEqual([
      { value: "selected", label: "Slot selected", count: 50 },
      { value: "none", label: "No slot", count: 7 },
    ]);
  });
  it("a value the answer does not have counts 0 (the database leaves out empty groups)", () => {
    expect(slotOptions({ none: 3 }).map((o) => o.count)).toEqual([0, 3]);
    expect(slotOptions({}).map((o) => o.count)).toEqual([0, 0]);
  });
  it("counts are null before the first load", () => {
    expect(slotOptions(undefined).map((o) => o.count)).toEqual([null, null]);
  });
  it("sends only the two values the database accepts", () => {
    expect([...SLOT_VALUES]).toEqual(["selected", "none"]);
    expect(Object.keys(SLOT_LABEL).sort()).toEqual(["none", "selected"]);
  });
});
