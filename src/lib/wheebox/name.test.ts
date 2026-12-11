import { describe, expect, it } from "vitest";
import { wheeboxName } from "./name";

// What the launch route sent before this change, for comparison.
const before = (n: string) => {
  const name = n.trim();
  const sp = name.indexOf(" ");
  return sp > 0 ? { firstName: name.slice(0, sp), lastName: name.slice(sp + 1) } : { firstName: name };
};

describe("wheeboxName", () => {
  it("letters-and-spaces names are sent exactly as before", () => {
    for (const n of ["Archit Gupta", "Rahul Kumar Singh", "Priya", "  Testing Gupta  ", "ANANYA sharma"]) {
      expect(wheeboxName(n)).toEqual(before(n));
    }
  });
  it("drops digits (Wheebox rejected \"Testing 21\")", () => {
    expect(wheeboxName("Testing 21")).toEqual({ firstName: "Testing" });
    expect(wheeboxName("Rahul2 Kumar")).toEqual({ firstName: "Rahul", lastName: "Kumar" });
  });
  it("drops symbols and accents, keeps the words", () => {
    expect(wheeboxName("Maria D'Souza")).toEqual({ firstName: "Maria", lastName: "DSouza" });
    expect(wheeboxName("R.K. Sharma")).toEqual({ firstName: "RK", lastName: "Sharma" });
    expect(wheeboxName("José Ávila")).toEqual({ firstName: "Jose", lastName: "Avila" });
    expect(wheeboxName("Anu-Priya  Rao")).toEqual({ firstName: "Anu", lastName: "Priya Rao" });
  });
  it("falls back to \"Candidate\" when nothing usable is left", () => {
    expect(wheeboxName("")).toEqual({ firstName: "Candidate" });
    expect(wheeboxName(null)).toEqual({ firstName: "Candidate" });
    expect(wheeboxName("1234")).toEqual({ firstName: "Candidate" });
    expect(wheeboxName("राहुल")).toEqual({ firstName: "Candidate" });
  });
});
