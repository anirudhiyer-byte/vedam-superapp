import { beforeEach, describe, expect, it, vi } from "vitest";

const tpl = vi.hoisted(() => ({
  list: vi.fn(async () => ({ ok: true, status: 200, url: "x", data: { templates: [{ name: "vedam_referral_friend_paid", status: "APPROVED", waba_id: "2005071317139500" }] } })),
}));
vi.mock("@/lib/whatsapp/client", async (orig) => ({
  waReceipt: (await orig<typeof import("@/lib/whatsapp/client")>()).waReceipt,
  waListTemplates: tpl.list,
  waSendSingle: vi.fn(async () => { throw new Error("tests inject their own WhatsApp sender"); }),
}));

import { PAID_WA_TEMPLATE, noticeBodyvar, noticeHtml, noticeSubject, parseNoticeJob, sendReferralNotices } from "./notify";

const ID = "63116b7a-bc8c-4f8c-9a97-51801d4746aa";
const JOB = {
  id: ID, claimed_at: "2026-12-15T09:00:00.123456+00:00", attempt: 1, kind: "friend_paid",
  referrer_name: "Riya Sharma", friend_name: "Rahul Verma", paid_count: 3,
  email: "riya@example.com", phone: "919876543210", wa_template: "vedam_referral_friend_paid",
};
const SITE = "https://one.vedam.org";

function fakeDb(claim: unknown) {
  const calls: { fn: string; p: Record<string, unknown> }[] = [];
  const inserts: Record<string, unknown>[] = [];
  const db = {
    rpc: vi.fn(async (fn: string, args: { p: Record<string, unknown> }) => {
      calls.push({ fn, p: args.p });
      return fn === "referral_notify_claim" ? { data: claim, error: null } : { data: { ok: true }, error: null };
    }),
    from: vi.fn(() => ({ insert: async (row: Record<string, unknown>) => { inserts.push(row); return { error: null }; } })),
  };
  return { db: db as never, calls, inserts };
}
const deliverOk = vi.fn(async (o: unknown) => (o ? { ok: true } : { ok: false }));
const waOk = vi.fn(async (o: unknown) => ({ ok: !!o, status: 200, url: "x", data: { results: [{ transaction_id: "t9", cost: 0.85 }] } }));

beforeEach(() => { vi.clearAllMocks(); vi.spyOn(console, "error").mockImplementation(() => undefined); });

describe("parseNoticeJob", () => {
  it("keeps a good job", () => {
    expect(parseNoticeJob(JOB)).toEqual({
      id: ID, claimedAt: JOB.claimed_at, attempt: 1, referrerName: "Riya Sharma", friendName: "Rahul Verma", paidCount: 3,
      email: "riya@example.com", phone: "919876543210", waTemplate: "vedam_referral_friend_paid",
    });
  });
  it("odd shapes → null; odd contact / template → dropped", () => {
    for (const bad of [null, [], "x", { ...JOB, kind: "other" }, { ...JOB, id: "1" }, { ...JOB, claimed_at: "soon" }, { ...JOB, friend_name: "" },
      { ...JOB, attempt: 0 }, { ...JOB, paid_count: -1 }, { ...JOB, paid_count: 1.5 }]) expect(parseNoticeJob(bad)).toBeNull();
    expect(parseNoticeJob({ ...JOB, email: "x@", phone: "12345", wa_template: "Bad Name" })).toMatchObject({ email: null, phone: null, waTemplate: null });
  });
});

describe("message", () => {
  const job = parseNoticeJob(JOB)!;
  it("template has 4 variables and the samples fit", () => {
    expect(PAID_WA_TEMPLATE.body.match(/\{\{\d\}\}/g)).toEqual(["{{1}}", "{{2}}", "{{3}}", "{{4}}"]);
    expect(PAID_WA_TEMPLATE.samples).toHaveLength(4);
    expect(PAID_WA_TEMPLATE.body).not.toMatch(/B\.?Tech/i);
  });
  it("WhatsApp variables: referrer first name, friend, count, the referrals page", () => {
    expect(noticeBodyvar(job, SITE + "/")).toEqual(["Riya", "Rahul Verma", "3", "https://one.vedam.org/apply/dashboard/referrals"]);
  });
  it("a name that fails the name rule is never put in the message", () => {
    const evil = { ...job, friendName: "Win at evil.com", referrerName: "<script>x</script>" };
    expect(noticeBodyvar(evil, SITE).slice(0, 2)).toEqual(["there", "Your friend"]);
    expect(noticeHtml(evil, SITE)).not.toMatch(/evil\.com|<script>/);
    expect(noticeSubject(evil)).toBe("Your friend has paid the VSAT fee with your referral");
  });
  it("e-mail says who, the count (singular / plural) and links to My referrals; no B.Tech", () => {
    const h = noticeHtml(job, SITE);
    expect(h).toContain("<b>Rahul Verma</b> has paid the VSAT fee");
    expect(h).toContain("3 paid referrals");
    expect(noticeHtml({ ...job, paidCount: 1 }, SITE)).toContain("1 paid referral<");
    expect(h).toContain('href="https://one.vedam.org/apply/dashboard/referrals"');
    expect(h).not.toMatch(/B\.?Tech/i);
  });
});

describe("sendReferralNotices", () => {
  it("off: claims, sends nothing", async () => {
    const f = fakeDb({ ok: true, mode: "off", jobs: [] });
    expect(await sendReferralNotices(f.db, { site: SITE }, { deliver: deliverOk, wa: waOk })).toEqual({ mode: "off", jobs: 0, sent: 0, failed: 0, bad: 0 });
    expect(f.calls).toEqual([{ fn: "referral_notify_claim", p: { limit: 50 } }]);
    expect(tpl.list).not.toHaveBeenCalled();
  });

  it("sends e-mail (referral_update) + WhatsApp from the template's WABA, logs the receipt, reports done", async () => {
    const f = fakeDb({ ok: true, mode: "test", jobs: [JOB] });
    const out = await sendReferralNotices(f.db, { site: SITE, limit: 10 }, { deliver: deliverOk, wa: waOk });
    expect(out).toEqual({ mode: "test", jobs: 1, sent: 1, failed: 0, bad: 0 });
    expect(f.calls[0]).toEqual({ fn: "referral_notify_claim", p: { limit: 10 } });
    expect(deliverOk.mock.calls[0][0]).toMatchObject({ to: "riya@example.com", kind: "referral_update", refId: ID });
    expect(waOk.mock.calls[0][0]).toMatchObject({ to: "919876543210", templateId: "vedam_referral_friend_paid", wabaId: "2005071317139500", sample: { bodyvar: noticeBodyvar(parseNoticeJob(JOB)!, SITE) } });
    expect(f.inserts[0]).toMatchObject({ transaction_id: "t9", cost: 0.85, status: "sent", campaign_name: "Referral friend paid" });
    expect(f.calls.find((c) => c.fn === "referral_notify_done")!.p).toEqual({ id: ID, claimed_at: JOB.claimed_at, sent: ["email", "whatsapp"], failed: [] });
  });

  it("a failed WhatsApp keeps TrustSignal's code; e-mail still counts as sent", async () => {
    const f = fakeDb({ ok: true, mode: "live", jobs: [JOB] });
    const wa114 = vi.fn(async () => ({ ok: false, status: 400, url: "x", data: { errors: [{ code: "114" }] } }));
    const out = await sendReferralNotices(f.db, { site: SITE }, { deliver: deliverOk, wa: wa114 });
    expect(out).toMatchObject({ sent: 1, failed: 1 });
    expect(f.calls.find((c) => c.fn === "referral_notify_done")!.p).toEqual({ id: ID, claimed_at: JOB.claimed_at, sent: ["email"], failed: ["whatsapp"], error: "whatsapp_http_400_114" });
  });

  it("no template / no phone → no WhatsApp; opted-out e-mail (skipped) is neither sent nor failed", async () => {
    const f = fakeDb({ ok: true, mode: "live", jobs: [{ ...JOB, wa_template: null }] });
    const skipped = vi.fn(async () => ({ ok: true, skipped: true }));
    await sendReferralNotices(f.db, { site: SITE }, { deliver: skipped, wa: waOk });
    expect(waOk).not.toHaveBeenCalled();
    expect(f.calls.find((c) => c.fn === "referral_notify_done")!.p).toEqual({ id: ID, claimed_at: JOB.claimed_at, sent: [], failed: [] });
  });

  it("exceptions are caught per channel and never leak the address", async () => {
    const f = fakeDb({ ok: true, mode: "live", jobs: [JOB] });
    const boom = vi.fn(async () => { throw new Error("smtp down for riya@example.com"); });
    await sendReferralNotices(f.db, { site: SITE }, { deliver: boom, wa: boom as never });
    const done = f.calls.find((c) => c.fn === "referral_notify_done")!.p;
    expect(done).toMatchObject({ sent: [], failed: ["email", "whatsapp"], error: "email_exception whatsapp_exception" });
    expect(JSON.stringify(done)).not.toContain("riya@");
  });

  it("a malformed job is closed as failed (bad_job); a claim error throws", async () => {
    const f = fakeDb({ ok: true, mode: "live", jobs: [{ ...JOB, kind: "x" }] });
    expect((await sendReferralNotices(f.db, { site: SITE }, { deliver: deliverOk, wa: waOk })).bad).toBe(1);
    expect(f.calls.find((c) => c.fn === "referral_notify_done")!.p).toMatchObject({ id: ID, failed: ["email"], error: "bad_job" });
    const bad = { rpc: vi.fn(async () => ({ data: null, error: { code: "42501" } })), from: vi.fn() };
    await expect(sendReferralNotices(bad as never, { site: SITE }, { deliver: deliverOk, wa: waOk })).rejects.toThrow("referral_notify_claim: 42501");
  });
});
