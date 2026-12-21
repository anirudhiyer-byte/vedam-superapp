/**
 * Referral · "celebrate a new reward once per account" (0253): reading `unseen`, marking rows fresh, and the body sent
 * to referral_mark_rewards_seen. Break-it focus: an odd `unseen` is dropped (never invents a celebration), it can never
 * exceed what is earned, only earned rows are fresh, and the page never sends a body the database would refuse.
 */
import { describe, expect, it } from "vitest";
import { parseRewardMenu, rewardRows, seenBody, type SeenSlab } from "./reward-menu";

const slab = (over: Record<string, unknown>) => ({ kind: "each_paid", threshold: null, label: "₹500 Amazon voucher", value: 500, earned: 1, ...over });
const one = (over: Record<string, unknown>) => parseRewardMenu({ ok: true, counted_paid: 1, slabs: [slab(over)] })!.slabs[0];

describe("parseRewardMenu · unseen", () => {
  it("keeps a positive whole unseen count", () => {
    expect(one({ earned: 2, unseen: 1 }).unseen).toBe(1);
    expect(one({ earned: 2, unseen: "2" }).unseen).toBe(2);
  });
  it("no unseen key (or 0) means no unseen field at all, so the slab keeps its old shape", () => {
    expect(one({})).toEqual({ kind: "each_paid", threshold: null, label: "₹500 Amazon voucher", value: 500, earned: 1 });
    expect("unseen" in one({ unseen: 0 })).toBe(false);
  });
  it("drops odd values instead of guessing", () => {
    for (const bad of [-1, 1.5, "1.5", "x", "", null, true, [1], { n: 1 }, Number.NaN, Infinity, 1e12, "１"]) {
      expect("unseen" in one({ earned: 5, unseen: bad }), String(bad)).toBe(false);
    }
  });
  it("is never more than what is earned (a reward that is not earned cannot be celebrated)", () => {
    expect(one({ earned: 1, unseen: 9 }).unseen).toBe(1);
    expect("unseen" in one({ earned: 0, unseen: 3 })).toBe(false);
  });
});

describe("rewardRows · fresh", () => {
  const rows = (slabs: Record<string, unknown>[], counted = 1) => rewardRows(parseRewardMenu({ ok: true, counted_paid: counted, slabs })!);

  it("an earned row with unseen rewards is fresh and names its slab by kind + count", () => {
    const r = rows([slab({ earned: 2, unseen: 1 }), { kind: "paid_milestone", threshold: 1, label: "Badge", value: 0, earned: 1, unseen: 1 }]);
    expect(r[0].fresh).toEqual({ kind: "each_paid", threshold: null });
    expect(r[1].fresh).toEqual({ kind: "paid_milestone", threshold: 1 });
  });
  it("already shown, or not earned, is never fresh", () => {
    const r = rows([slab({ earned: 1 }), { kind: "paid_milestone", threshold: 3, label: "Watch", value: 3000, earned: 0, unseen: 2 }]);
    expect(r.map((x) => x.state)).toEqual(["earned", "next"]);
    expect(r.every((x) => !("fresh" in x))).toBe(true);
  });
  it("a second reward on the same 'each paid friend' slab is fresh again (the old browser key missed this)", () => {
    expect(rows([slab({ earned: 1 })])[0].fresh).toBeUndefined();
    expect(rows([slab({ earned: 2, unseen: 1 })])[0].fresh).toEqual({ kind: "each_paid", threshold: null });
  });
});

describe("seenBody", () => {
  it("each_* rewards send only the kind; a milestone sends kind + its count", () => {
    expect(seenBody({ kind: "each_paid", threshold: null })).toEqual({ kind: "each_paid" });
    expect(seenBody({ kind: "each_enrolled", threshold: null })).toEqual({ kind: "each_enrolled" });
    expect(seenBody({ kind: "paid_milestone", threshold: 3 })).toEqual({ kind: "paid_milestone", threshold: 3 });
    expect(seenBody({ kind: "paid_milestone", threshold: 1000 })).toEqual({ kind: "paid_milestone", threshold: 1000 });
  });
  it("returns null for anything the database would refuse, so nothing odd is sent", () => {
    for (const t of [null, 0, -1, 1001, 1.5, Number.NaN]) {
      expect(seenBody({ kind: "paid_milestone", threshold: t }), String(t)).toBeNull();
    }
    expect(seenBody({ kind: "other", threshold: null } as unknown as SeenSlab)).toBeNull();
  });
  it("never carries anything beyond kind and threshold", () => {
    const b = seenBody({ kind: "paid_milestone", threshold: 5, extra: "x" } as unknown as SeenSlab)!;
    expect(Object.keys(b).sort()).toEqual(["kind", "threshold"]);
  });
});
