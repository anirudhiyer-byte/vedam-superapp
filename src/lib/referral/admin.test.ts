import { describe, expect, it } from "vitest";
import {
  adminError, attemptLabel, campusMobile, checkSetting, checkSlab, fmtInr, fmtInt, fmtWhen, funnelSteps, inviteStatusLabel, parseCampusPaste, pct,
  perfKpis, rate, referrerFlagNote, reviewBadges, rewardActions, settingShown, slabRule, splitCsvLine, weekLabel, type Perf,
} from "./admin";

describe("adminError", () => {
  it("turns database codes into fixed sentences, never echoing input", () => {
    expect(adminError("forbidden")).toMatch(/Only admins/);
    expect(adminError("bad_transition")).toMatch(/not allowed any more/);
    expect(adminError("duplicate_slab")).toMatch(/already exists/);
    expect(adminError("<script>")).toBe("Something went wrong. Please try again.");
    expect(adminError(null)).toBe("Something went wrong. Please try again.");
  });
});

describe("rewardActions — mirrors referral_admin_reward_set", () => {
  it("earned → approve / cancel; approved → mark sent / cancel; sent and cancelled are final", () => {
    expect(rewardActions("earned")).toEqual(["approved", "cancelled"]);
    expect(rewardActions("approved")).toEqual(["sent", "cancelled"]);
    expect(rewardActions("sent")).toEqual([]);
    expect(rewardActions("cancelled")).toEqual([]);
  });
});

describe("numbers", () => {
  it("rate is null when there is nothing to divide by", () => {
    expect(rate(1, 0)).toBeNull();
    expect(rate(1, 4)).toBe(0.25);
  });
  it("pct shows one decimal only when needed", () => {
    expect(pct(null)).toBe("—");
    expect(pct(0)).toBe("0%");
    expect(pct(0.25)).toBe("25%");
    expect(pct(0.1234)).toBe("12.3%");
    expect(pct(1 / 3)).toBe("33.3%");
    expect(pct(Number.NaN)).toBe("—");
  });
  it("formats rupees and counts the Indian way", () => {
    expect(fmtInr(150000)).toBe("₹1,50,000");
    expect(fmtInt(1234567)).toBe("12,34,567");
    expect(fmtInr(null)).toBe("—");
  });
});

const PERF: Perf = {
  ok: true, from: null, to: null,
  funnel: { invites: 10, sent: 8, opened: 6, signed_up: 4, paid: 2, enrolled: 1, expired: 3, not_sent: 1, cancelled: 0 },
  weekly: [], payments: { all_paid: 40, referral_paid: 2, weekly: [] },
  rewards: { earned: 1, approved: 1, sent: 1, cancelled: 0, cost: 1000, paid_friends: 2, enrolled_friends: 0 },
  attempts: [], lead_to_paid: { referrers: { leads: 10, paid: 5 }, others: { leads: 90, paid: 3 } },
};

describe("funnelSteps", () => {
  it("each step has its share of invites and of the step before", () => {
    const s = funnelSteps(PERF.funnel);
    expect(s.map((x) => x.key)).toEqual(["invites", "sent", "opened", "signed_up", "paid", "enrolled"]);
    expect(s[0].ofInvites).toBeNull();
    expect(s[4]).toMatchObject({ n: 2, ofInvites: 0.2, ofPrev: 0.5 });
  });
  it("an empty funnel gives no rates (no divide by zero)", () => {
    const s = funnelSteps({ invites: 0, sent: 0, opened: 0, signed_up: 0, paid: 0, enrolled: 0, expired: 0, not_sent: 0, cancelled: 0 });
    expect(s.every((x) => x.ofInvites === null && x.ofPrev === null)).toBe(true);
  });
});

describe("perfKpis — roadmap measures", () => {
  it("works out the headline rates", () => {
    const k = perfKpis(PERF);
    expect(k.inviteToPaid).toBe(0.25);          // paid ÷ sent
    expect(k.expiredShare).toBe(0.3);
    expect(k.referralShare).toBe(0.05);         // 2 ÷ 40
    expect(k.costPerPaid).toBe(500);
    expect(k.costPerEnrolled).toBeNull();       // no enrolments yet
    expect(k.leadToPaidReferrers).toBe(0.5);
    expect(k.leadToPaidOthers).toBeCloseTo(0.0333, 3);
    expect(k.leadToPaidAll).toBe(0.08);
  });
});

describe("labels", () => {
  it("statuses, slabs, attempt codes", () => {
    expect(inviteStatusLabel("cancelled", "not_sent")).toBe("Not sent");
    expect(inviteStatusLabel("signed_up")).toBe("Signed up");
    expect(slabRule({ kind: "paid_milestone", threshold: 5 })).toBe("When paid friends reach 5");
    expect(slabRule({ kind: "each_paid", threshold: null })).toBe("Each friend who pays");
    expect(attemptLabel("SELF_REFERRAL")).toMatch(/themselves/);
    expect(attemptLabel("SOMETHING_NEW")).toBe("SOMETHING_NEW");
  });
  it("weeks and times", () => {
    expect(weekLabel("2026-12-14")).toBe("14 Dec – 20 Dec 2026");
    expect(weekLabel("2026-12-28")).toBe("28 Dec – 3 Jan 2027");
    expect(weekLabel("bad")).toBe("bad");
    expect(fmtWhen(null)).toBe("—");
    expect(fmtWhen("2026-12-15T10:10:00Z")).toMatch(/15 Dec 2026/);
  });
});

describe("checkSetting", () => {
  it("program switch and sending accept only their options", () => {
    expect(checkSetting("referral_live", " Campus ")).toEqual({ ok: true, value: "campus" });
    expect(checkSetting("referral_live", "maybe").ok).toBe(false);
    expect(checkSetting("referral_send", "LIVE")).toEqual({ ok: true, value: "live" });
  });
  it("empty clears a template / test contact ('none')", () => {
    expect(checkSetting("referral_wa_template", "")).toEqual({ ok: true, value: "none" });
    expect(checkSetting("referral_test_email", " ")).toEqual({ ok: true, value: "none" });
  });
  it("template names, e-mails and phones are checked", () => {
    expect(checkSetting("referral_paid_wa_template", "vedam_referral_friend_paid")).toEqual({ ok: true, value: "vedam_referral_friend_paid" });
    expect(checkSetting("referral_wa_template", "bad name!").ok).toBe(false);
    expect(checkSetting("referral_test_email", "You@Vedam.org")).toEqual({ ok: true, value: "you@vedam.org" });
    expect(checkSetting("referral_test_email", "not-an-email").ok).toBe(false);
    expect(checkSetting("referral_test_phone", "+91 99529 07339")).toEqual({ ok: true, value: "919952907339" });
    expect(checkSetting("referral_test_phone", "12345").ok).toBe(false);
  });
  it("'none' shows as empty", () => {
    expect(settingShown("none")).toBe("");
    expect(settingShown("abc")).toBe("abc");
  });
});

describe("splitCsvLine / parseCampusPaste", () => {
  it("splits quoted cells and tab-separated paste", () => {
    expect(splitCsvLine('a@x.com,"Sharma, Riya",Pune')).toEqual(["a@x.com", "Sharma, Riya", "Pune"]);
    expect(splitCsvLine('a@x.com,"He said ""hi"""')).toEqual(["a@x.com", 'He said "hi"']);
    expect(splitCsvLine("a@x.com\tRiya\tGurugram")).toEqual(["a@x.com", "Riya", "Gurugram"]);
  });
  it("plain lines: e-mail, name, campus; lower-cased; bad lines reported with their line number", () => {
    const r = parseCampusPaste("Riya@Vedam.org, Riya Sharma, Pune\n\nnot-an-email\nAman@vedam.org");
    expect(r.rows).toEqual([{ email: "riya@vedam.org", full_name: "Riya Sharma", campus: "Pune" }, { email: "aman@vedam.org" }]);
    expect(r.bad).toEqual([{ line: 3, text: "not-an-email" }]);
    expect(r.tooMany).toBe(false);
  });
  it("a header row picks the columns, in any order", () => {
    const r = parseCampusPaste("Campus,Student Name,Email ID\nGurugram,Aman Gupta,aman@vedam.org");
    expect(r.rows).toEqual([{ email: "aman@vedam.org", full_name: "Aman Gupta", campus: "Gurugram" }]);
  });
  it("a repeated e-mail keeps its last line and is counted", () => {
    const r = parseCampusPaste("a@vedam.org,Old\nA@vedam.org,New");
    expect(r.rows).toEqual([{ email: "a@vedam.org", full_name: "New" }]);
    expect(r.dupes).toBe(1);
  });
  it("more than 5,000 students is flagged", () => {
    const text = Array.from({ length: 5001 }, (_, i) => `s${i}@vedam.org`).join("\n");
    expect(parseCampusPaste(text).tooMany).toBe(true);
  });
});

describe("campusMobile / parseCampusPaste with a mobile column (0250)", () => {
  it("keeps 10 digits from the forms people type; refuses anything else (same rule as comm__phone91)", () => {
    expect(campusMobile("9876543210")).toBe("9876543210");
    expect(campusMobile("+91 98765 43210")).toBe("9876543210");
    expect(campusMobile("919876543210")).toBe("9876543210");
    expect(campusMobile("09876543210")).toBe("9876543210");
    expect(campusMobile("98765-43210")).toBe("9876543210");
    for (const bad of ["", "12345", "5876543210", "98765432101", "+1 415 555 0100", "9876543210.0"]) expect(campusMobile(bad)).toBeNull();
  });
  it("reads e-mail, name, campus, mobile by position; a line with only a mobile is a student", () => {
    const r = parseCampusPaste("riya@example.com, Riya Sharma, Pune, +91 98765 43210\n, Aman Gupta, Gurugram, 9123456780");
    expect(r.rows).toEqual([
      { email: "riya@example.com", mobile: "9876543210", full_name: "Riya Sharma", campus: "Pune" },
      { mobile: "9123456780", full_name: "Aman Gupta", campus: "Gurugram" },
    ]);
    expect(r.bad).toEqual([]);
  });
  it("understands a header with a mobile column in any position, with or without an e-mail column", () => {
    expect(parseCampusPaste("Mobile Number,Name\n9123456780,Aman").rows).toEqual([{ mobile: "9123456780", full_name: "Aman" }]);
    expect(parseCampusPaste("Name,Email,Phone,Campus\nRiya,Riya@Example.com,9876543210,Pune").rows)
      .toEqual([{ email: "riya@example.com", mobile: "9876543210", full_name: "Riya", campus: "Pune" }]);
  });
  it("a filled-in cell that is not valid makes the whole line invalid (never silently dropped)", () => {
    const r = parseCampusPaste("bad@, Riya, Pune, 9876543210\nriya@example.com, Riya, Pune, 12345\n, Nobody, Pune,");
    expect(r.rows).toEqual([]);
    expect(r.bad.map((b) => b.line)).toEqual([1, 2, 3]);
  });
  it("the same mobile on two different e-mails in one paste is invalid; a repeated mobile-only line is merged", () => {
    const r = parseCampusPaste("a@example.com,,,9876543210\nb@example.com,,,9876543210\n,Old,,9123456780\n,New,,9123456780");
    expect(r.rows).toEqual([{ email: "a@example.com", mobile: "9876543210" }, { mobile: "9123456780", full_name: "New" }]);
    expect(r.bad.map((b) => b.line)).toEqual([2]);
    expect(r.dupes).toBe(1);
  });
});

describe("checkSlab", () => {
  const base = { kind: "each_paid" as const, threshold: "", reward_label: "₹500 Amazon voucher", reward_value: "500", active: true };
  it("builds the body the database expects", () => {
    expect(checkSlab(base)).toEqual({ ok: true, body: { kind: "each_paid", reward_label: "₹500 Amazon voucher", active: true, reward_value: 500 } });
    expect(checkSlab({ ...base, id: "x", kind: "paid_milestone", threshold: "5", reward_value: "₹2,000" }))
      .toEqual({ ok: true, body: { id: "x", kind: "paid_milestone", reward_label: "₹500 Amazon voucher", active: true, threshold: 5, reward_value: 2000 } });
  });
  it("an empty value is allowed (gift without a price); a milestone needs its count", () => {
    expect(checkSlab({ ...base, reward_value: "" })).toEqual({ ok: true, body: { kind: "each_paid", reward_label: "₹500 Amazon voucher", active: true } });
    expect(checkSlab({ ...base, kind: "paid_milestone", threshold: "" }).ok).toBe(false);
    expect(checkSlab({ ...base, kind: "paid_milestone", threshold: "0" }).ok).toBe(false);
    expect(checkSlab({ ...base, reward_label: "  " }).ok).toBe(false);
    expect(checkSlab({ ...base, reward_value: "-5" }).ok).toBe(false);
  });
  it("photo (0248): left out keeps it, null removes it, a server-made path sets it, anything else is refused", () => {
    const path = "slabs/63116b7a-bc8c-4f8c-9a97-51801d4746aa.png";
    expect(checkSlab(base).ok && "image_path" in (checkSlab(base) as { body: Record<string, unknown> }).body).toBe(false);
    expect(checkSlab({ ...base, image_path: null })).toEqual({ ok: true, body: { kind: "each_paid", reward_label: "₹500 Amazon voucher", active: true, reward_value: 500, image_path: null } });
    expect(checkSlab({ ...base, image_path: path })).toEqual({ ok: true, body: { kind: "each_paid", reward_label: "₹500 Amazon voucher", active: true, reward_value: 500, image_path: path } });
    for (const bad of ["../x.png", "slabs/x.png", `${path} `, "https://evil.example/a.png", ""]) {
      expect(checkSlab({ ...base, image_path: bad })).toEqual({ ok: false, error: "That photo could not be used. Upload it again." });
    }
  });
});

describe("review flag in the Rewards Queue (0251)", () => {
  const rv = (checked: boolean, same_device: boolean, same_network: boolean) => ({ review: { checked, same_device, same_network } });
  it("flagged rewards show the strongest hint first; a clean, checked reward shows nothing", () => {
    expect(reviewBadges(rv(true, true, false)).map((b) => b.key)).toEqual(["device"]);
    expect(reviewBadges(rv(true, false, true)).map((b) => b.key)).toEqual(["network"]);
    expect(reviewBadges(rv(true, true, true)).map((b) => b.label)).toEqual(["Same device", "Same network"]);
    expect(reviewBadges(rv(true, false, false))).toEqual([]);
  });
  it("an invite that was never compared says so; a flag wins over 'not checked'", () => {
    expect(reviewBadges(rv(false, false, false)).map((b) => b.label)).toEqual(["Not checked"]);
    expect(reviewBadges(rv(false, true, false)).map((b) => b.key)).toEqual(["device"]);
  });
  it("a milestone reward (null), an old database (no field) and a wrong shape show nothing", () => {
    expect(reviewBadges({ review: null })).toEqual([]);
    expect(reviewBadges({})).toEqual([]);
    expect(reviewBadges({ review: "true" as unknown as null })).toEqual([]);
    // only a real true counts: text or a number from a broken answer is not a flag
    expect(reviewBadges({ review: { checked: true, same_device: "true", same_network: 1 } as unknown as null })).toEqual([]);
  });
  it("every badge explains itself and never calls anyone a cheat", () => {
    for (const b of reviewBadges(rv(false, true, true)).concat(reviewBadges(rv(false, false, false)))) {
      expect(b.title.length).toBeGreaterThan(30);
      expect(`${b.label} ${b.title}`).not.toMatch(/fraud|cheat|fake|scam/i);
    }
  });
  it("the referrer line counts flagged friends, singular and plural, or is absent", () => {
    expect(referrerFlagNote({ referrer_flagged: { same_device: 1, same_network: 0 } })).toBe("1 friend on the same device");
    expect(referrerFlagNote({ referrer_flagged: { same_device: 3, same_network: 0 } })).toBe("3 friends on the same device");
    expect(referrerFlagNote({ referrer_flagged: { same_device: 0, same_network: 2 } })).toBe("2 friends on the same network");
    expect(referrerFlagNote({ referrer_flagged: { same_device: 2, same_network: 5 } })).toBe("2 friends on the same device, 5 on the same network");
    expect(referrerFlagNote({ referrer_flagged: { same_device: 0, same_network: 0 } })).toBeNull();
    expect(referrerFlagNote({ referrer_flagged: null })).toBeNull();
    expect(referrerFlagNote({})).toBeNull();
    expect(referrerFlagNote({ referrer_flagged: { same_device: "x", same_network: -1 } as unknown as null })).toBeNull();
  });
});
