/**
 * Referral · reward menu on the referrer's page: parsing and the view helpers.
 * Break-it focus: the answer is read strictly (odd rows dropped, odd numbers 0), a reward is
 * "earned" only when the database says so, and an amount is never shown twice.
 */
import { describe, expect, it } from "vitest";
import { nextReward, paidLine, parseRewardMenu, rewardParts, rewardRows, streamItems, streamRow, type RewardMenu } from "./reward-menu";

/** the menu as staging has it today */
const RAW = {
  ok: true,
  counted_paid: 1,
  slabs: [
    { kind: "each_paid", threshold: null, label: "₹500 Amazon voucher", value: 500, earned: 1 },
    { kind: "paid_milestone", threshold: 3, label: "Claude Pro subscription (1 month)", value: 2000, earned: 0 },
    { kind: "paid_milestone", threshold: 5, label: "OnePlus Nord Buds", value: 5000, earned: 0 },
    { kind: "paid_milestone", threshold: 10, label: "JBL Flip Bluetooth speaker", value: 10000, earned: 0 },
    { kind: "paid_milestone", threshold: 20, label: "Samsung Galaxy Watch 7", value: 20000, earned: 0 },
    { kind: "each_enrolled", threshold: null, label: "Apple iPad A16 or ₹30,000 Amazon gift card", value: 30000, earned: 0 },
  ],
};
const MENU = parseRewardMenu(RAW)!;
const menu = (over: Partial<typeof RAW>): RewardMenu => parseRewardMenu({ ...RAW, ...over })!;

describe("parseRewardMenu", () => {
  it("reads the database answer", () => {
    expect(MENU.countedPaid).toBe(1);
    expect(MENU.slabs).toHaveLength(6);
    expect(MENU.slabs[0]).toEqual({ kind: "each_paid", threshold: null, label: "₹500 Amazon voucher", value: 500, earned: 1 });
    expect(MENU.slabs[1]).toEqual({ kind: "paid_milestone", threshold: 3, label: "Claude Pro subscription (1 month)", value: 2000, earned: 0 });
  });
  it("is null for anything that is not an ok answer with a slab list", () => {
    for (const bad of [null, undefined, "x", 5, [], {}, { ok: false, code: "NOT_LOGGED_IN" }, { ok: true }, { ok: true, slabs: "x" }, { ok: "true", slabs: [] }]) {
      expect(parseRewardMenu(bad)).toBeNull();
    }
  });
  it("an empty menu is a valid answer (program off, or the user may not refer)", () => {
    expect(parseRewardMenu({ ok: true, counted_paid: 0, slabs: [] })).toEqual({ countedPaid: 0, slabs: [] });
  });
  it("drops odd rows and keeps the good ones", () => {
    const m = parseRewardMenu({
      ok: true, counted_paid: 2,
      slabs: [
        null, "x", [], { kind: "bonus", label: "Nope", value: 1 }, { kind: "each_paid", label: "   ", value: 1 }, { kind: "each_paid", value: 1 },
        { kind: "paid_milestone", threshold: 0, label: "No count" }, { kind: "paid_milestone", threshold: "abc", label: "Bad count" },
        { kind: "paid_milestone", threshold: -3, label: "Negative" }, { kind: "paid_milestone", threshold: 5000, label: "Too big" },
        { kind: "paid_milestone", threshold: "4", label: " Good one ", value: "1500.00", earned: "2" },
      ],
    })!;
    expect(m.slabs).toEqual([{ kind: "paid_milestone", threshold: 4, label: "Good one", value: 1500, earned: 2 }]);
  });
  it("odd numbers become 0, never NaN or a negative", () => {
    const m = parseRewardMenu({ ok: true, counted_paid: -4, slabs: [{ kind: "each_paid", label: "A", value: "1e9", earned: 1.5 }, { kind: "each_enrolled", label: "B", value: -1, earned: null }, { kind: "each_paid", label: "C", value: 99_999_999_999 }] })!;
    expect(m.countedPaid).toBe(0);
    expect(m.slabs.map((s) => [s.value, s.earned])).toEqual([[0, 0], [0, 0], [0, 0]]);
  });
  it("a threshold on a non-milestone is ignored; a very long label is cut", () => {
    const m = parseRewardMenu({ ok: true, slabs: [{ kind: "each_paid", threshold: 9, label: "x".repeat(500), value: 5 }] })!;
    expect(m.slabs[0].threshold).toBeNull();
    expect(m.slabs[0].label).toHaveLength(120);
  });
  it("keeps reading order even if the rows arrive mixed: each paid, milestones by count, each enrolled", () => {
    const m = parseRewardMenu({ ok: true, slabs: [RAW.slabs[5], RAW.slabs[3], RAW.slabs[0], RAW.slabs[1]] })!;
    expect(m.slabs.map((s) => s.threshold ?? s.kind)).toEqual(["each_paid", 3, 10, "each_enrolled"]);
  });
  it("photo (0248): keeps a server-made path, drops anything else, and adds no key when there is none", () => {
    const P = "slabs/63116b7a-bc8c-4f8c-9a97-51801d4746aa.webp";
    const m = parseRewardMenu({ ok: true, slabs: [
      { kind: "each_paid", label: "A", value: 1, image: P },
      { kind: "paid_milestone", threshold: 3, label: "B", value: 1, image: "javascript:alert(1)" },
      { kind: "paid_milestone", threshold: 5, label: "C", value: 1, image: "https://evil.example/x.png" },
      { kind: "paid_milestone", threshold: 7, label: "D", value: 1, image: "../slabs/x.png" },
      { kind: "each_enrolled", label: "E", value: 1 },
    ] })!;
    expect(m.slabs[0].image).toBe(P);
    for (const s of m.slabs.slice(1)) expect("image" in s).toBe(false);
    const rows = rewardRows(m);
    expect(rows[0].image).toBe(P);
    expect(rows.slice(1).every((r) => !("image" in r))).toBe(true);
  });
  it("reads at most 30 rows", () => {
    const many = Array.from({ length: 80 }, (_, i) => ({ kind: "paid_milestone", threshold: i + 1, label: `M${i}`, value: 1 }));
    expect(parseRewardMenu({ ok: true, slabs: many })!.slabs).toHaveLength(30);
  });
});

describe("rewardParts", () => {
  it("takes the amount off the front of the label", () => {
    expect(rewardParts("₹500 Amazon voucher", 500)).toEqual({ value: "₹500", name: "Amazon voucher" });
  });
  it("takes the amount out of the middle of the label", () => {
    expect(rewardParts("Apple iPad A16 or ₹30,000 Amazon gift card", 30000)).toEqual({ value: "₹30,000", name: "Apple iPad A16 or Amazon gift card" });
  });
  it("adds the amount when the label has none", () => {
    expect(rewardParts("OnePlus Nord Buds", 5000)).toEqual({ value: "₹5,000", name: "OnePlus Nord Buds" });
  });
  it("knows the ways an admin may type the amount", () => {
    expect(rewardParts("₹ 30000 gift card", 30000).name).toBe("gift card");
    expect(rewardParts("₹1,00,000 scholarship", 100000)).toEqual({ value: "₹1,00,000", name: "scholarship" });
    expect(rewardParts("₹100,000 scholarship", 100000).name).toBe("scholarship");
  });
  it("leaves a different amount in the label alone", () => {
    expect(rewardParts("₹5000 voucher", 500)).toEqual({ value: "₹500", name: "₹5000 voucher" });
    expect(rewardParts("₹500,000 fund", 500).name).toBe("₹500,000 fund");
  });
  it("no value: the label as written; a label that is only the amount stays whole", () => {
    expect(rewardParts("Mystery gift", 0)).toEqual({ value: null, name: "Mystery gift" });
    expect(rewardParts("₹500", 500)).toEqual({ value: null, name: "₹500" });
  });
  it("a label with regex characters is safe", () => {
    expect(rewardParts("Buds (2-pack) [new] $5 .*", 5000)).toEqual({ value: "₹5,000", name: "Buds (2-pack) [new] $5 .*" });
  });
});

describe("streamItems / streamRow", () => {
  it("every active reward, then the friend's offer", () => {
    const items = streamItems(MENU, 800);
    expect(items).toHaveLength(7);
    expect(items[0]).toEqual({ value: "₹500", name: "Amazon voucher" });
    expect(items[6]).toEqual({ value: "₹800 off", name: "for your friend" });
  });
  it("no friend chip without a discount; nothing at all without a menu", () => {
    expect(streamItems(MENU, 0)).toHaveLength(6);
    expect(streamItems(null, 800)).toEqual([]);
    expect(streamItems({ countedPaid: 0, slabs: [] }, 800)).toEqual([]);
  });
  it("each row starts at a different reward and has every reward", () => {
    const items = streamItems(MENU, 800);
    const [a, b, c] = [0, 1, 2].map((r) => streamRow(items, r));
    expect(a[0]).toBe(items[0]); expect(b[0]).toBe(items[3]); expect(c[0]).toBe(items[6]);
    for (const row of [a, b, c]) { expect(row.length).toBeGreaterThanOrEqual(8); expect(new Set(row).size).toBe(7); }
  });
  it("a short menu is repeated so the row still fills the screen; an empty one stays empty", () => {
    const one = [{ value: "₹500", name: "Voucher" }];
    expect(streamRow(one, 2)).toHaveLength(8);
    expect(streamRow([], 0)).toEqual([]);
    const many = Array.from({ length: 12 }, (_, i) => ({ value: null, name: `R${i}` }));
    expect(streamRow(many, 1)).toHaveLength(12);
  });
  it("never shows the same reward twice side by side, also where the drawn copies of a row meet", () => {
    // RewardStream draws each row 4 times back to back; check the joined track, not one copy.
    for (let n = 2; n <= 12; n++) {
      const items = Array.from({ length: n }, (_, i) => ({ value: null, name: `R${i}` }));
      for (const r of [0, 1, 2]) {
        const row = streamRow(items, r);
        expect(row.length % n).toBe(0);
        expect(row.length).toBeGreaterThanOrEqual(8);
        const track = [...row, ...row, ...row, ...row];
        for (let i = 1; i < track.length; i++) expect(track[i]).not.toBe(track[i - 1]);
      }
    }
  });
  it("the staging menu (6 rewards + the friend's offer): 14 chips a row, each reward twice", () => {
    const items = streamItems(MENU, 800);
    const row = streamRow(items, 2);
    expect(row).toHaveLength(14);
    expect(row[0]).toEqual({ value: "₹800 off", name: "for your friend" });
    expect(row[13]).not.toBe(row[0]);
  });
});

describe("nextReward", () => {
  it("is the first milestone not reached yet", () => {
    expect(nextReward(MENU)).toEqual({ value: "₹2,000", name: "Claude Pro subscription (1 month)", threshold: 3, have: 1, toGo: 2, pct: 33 });
    expect(nextReward(menu({ counted_paid: 0 }))).toMatchObject({ threshold: 3, have: 0, toGo: 3, pct: 0 });
    expect(nextReward(menu({ counted_paid: 3 }))).toMatchObject({ threshold: 5, have: 3, toGo: 2, pct: 60 });
    expect(nextReward(menu({ counted_paid: 19 }))).toMatchObject({ threshold: 20, toGo: 1, pct: 95 });
  });
  it("is null when every milestone is passed, when there are none, or without a menu", () => {
    expect(nextReward(menu({ counted_paid: 20 }))).toBeNull();
    expect(nextReward(menu({ counted_paid: 500 }))).toBeNull();
    expect(nextReward(parseRewardMenu({ ok: true, counted_paid: 1, slabs: [RAW.slabs[0], RAW.slabs[5]] }))).toBeNull();
    expect(nextReward(null)).toBeNull();
  });
});

describe("rewardRows", () => {
  it("draws staging's menu for a referrer with one paid friend", () => {
    expect(rewardRows(MENU).map((r) => [r.when, r.value, r.name, r.state, r.tag])).toEqual([
      ["Every paid friend", "₹500", "Amazon voucher", "earned", "1 earned"],
      ["3 paid friends", "₹2,000", "Claude Pro subscription (1 month)", "next", "Next · 2 to go"],
      ["5 paid friends", "₹5,000", "OnePlus Nord Buds", "locked", null],
      ["10 paid friends", "₹10,000", "JBL Flip Bluetooth speaker", "locked", null],
      ["20 paid friends", "₹20,000", "Samsung Galaxy Watch 7", "locked", null],
      ["Every enrolled friend", "₹30,000", "Apple iPad A16 or Amazon gift card", "open", "Top reward"],
    ]);
  });
  it("a milestone is earned only when the database says so, never from the count alone", () => {
    const slabs = RAW.slabs.map((s) => ({ ...s }));
    const passedNoReward = rewardRows(parseRewardMenu({ ok: true, counted_paid: 4, slabs })!)[1]; // threshold 3, earned 0 (cancelled / added later)
    expect([passedNoReward.state, passedNoReward.tag]).toEqual(["open", null]);
    slabs[1].earned = 1;
    const earned = rewardRows(parseRewardMenu({ ok: true, counted_paid: 4, slabs })!);
    expect([earned[1].state, earned[1].tag]).toEqual(["earned", "Earned"]);
    expect([earned[2].state, earned[2].tag]).toEqual(["next", "Next · 1 to go"]);
  });
  it("counts repeat rewards and says 1 paid friend in the singular", () => {
    const rows = rewardRows(parseRewardMenu({ ok: true, counted_paid: 7, slabs: [{ ...RAW.slabs[0], earned: 7 }, { kind: "paid_milestone", threshold: 1, label: "Sticker pack", value: 0, earned: 1 }] })!);
    expect(rows[0].tag).toBe("7 earned");
    expect([rows[1].when, rows[1].value, rows[1].tag]).toEqual(["1 paid friend", null, "Earned"]);
  });
  it("marks a top reward only when one reward clearly has the highest value", () => {
    expect(rewardRows(MENU).filter((r) => r.top)).toHaveLength(1);
    const tie = parseRewardMenu({ ok: true, slabs: [{ kind: "each_paid", label: "A", value: 500 }, { kind: "each_enrolled", label: "B", value: 500 }] })!;
    expect(rewardRows(tie).some((r) => r.top || r.tag === "Top reward")).toBe(false);
    const noValues = parseRewardMenu({ ok: true, slabs: [{ kind: "each_paid", label: "A" }, { kind: "each_enrolled", label: "B" }] })!;
    expect(rewardRows(noValues).some((r) => r.top)).toBe(false);
  });
  it("an earned top reward shows the count, and rows have distinct keys", () => {
    const rows = rewardRows(parseRewardMenu({ ok: true, counted_paid: 1, slabs: [RAW.slabs[0], { ...RAW.slabs[5], earned: 2 }] })!);
    expect([rows[1].state, rows[1].tag, rows[1].top]).toEqual(["earned", "2 earned", true]);
    expect(new Set(rewardRows(MENU).map((r) => r.key)).size).toBe(6);
  });
  it("no menu, no rows", () => {
    expect(rewardRows(null)).toEqual([]);
  });
});

describe("paidLine", () => {
  it("reads naturally for 0, 1 and many", () => {
    expect(paidLine(0)).toBe("No paid friends yet");
    expect(paidLine(1)).toBe("1 friend has paid so far");
    expect(paidLine(4)).toBe("4 friends have paid so far");
    expect(paidLine(1234)).toBe("1,234 friends have paid so far");
  });
});
