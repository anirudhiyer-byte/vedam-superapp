import { beforeEach, describe, expect, it, vi } from "vitest";
import { sendReferralInvites } from "./send";

const ID = "63116b7a-bc8c-4f8c-9a97-51801d4746aa";
const ID2 = "73116b7a-bc8c-4f8c-9a97-51801d4746ab";
const JOB = {
  id: ID, claimed_at: "2026-12-14T07:18:26.970358+00:00", attempt: 1, friend_name: "Rahul", referrer_name: "Riya Sharma",
  discount: 800, expires_at: "2026-12-16T13:30:00+00:00", coupon_code: "REFABCD234", token: "0123456789abcdef0123456789abcdef",
  email: "rahul@example.com", phone: "919876543210", wa_template: "vedam_referral_invite_v1",
};

function fakeDb(claim: unknown) {
  const calls: { fn: string; p: Record<string, unknown> }[] = [];
  const inserts: Record<string, unknown>[] = [];
  const db = {
    rpc: vi.fn(async (fn: string, args: { p: Record<string, unknown> }) => {
      calls.push({ fn, p: args.p });
      if (fn === "referral_send_claim") return { data: claim, error: null };
      return { data: { ok: true }, error: null };
    }),
    from: vi.fn(() => ({ insert: async (row: Record<string, unknown>) => { inserts.push(row); return { error: null }; } })),
  };
  return { db: db as never, calls, inserts };
}

const deliverOk = vi.fn(async (o: unknown) => (o ? { ok: true } : { ok: false }));
const waOk = vi.fn(async (o: unknown) => ({ ok: !!o, status: 200, url: "x", data: { transaction_id: "t1" } }));

beforeEach(() => { vi.clearAllMocks(); vi.spyOn(console, "error").mockImplementation(() => undefined); });

describe("sendReferralInvites", () => {
  it("off: claims, sends nothing", async () => {
    const f = fakeDb({ ok: true, mode: "off", jobs: [] });
    const out = await sendReferralInvites(f.db, { site: "https://one.vedam.org" }, { deliver: deliverOk, wa: waOk });
    expect(out).toEqual({ mode: "off", jobs: 0, sent: 0, failed: 0, bad: 0 });
    expect(deliverOk).not.toHaveBeenCalled();
    expect(waOk).not.toHaveBeenCalled();
    expect(f.calls.map((c) => c.fn)).toEqual(["referral_send_claim"]);
  });

  it("sends e-mail + WhatsApp and reports both, passing claimed_at back unchanged", async () => {
    const f = fakeDb({ ok: true, mode: "live", jobs: [JOB] });
    const out = await sendReferralInvites(f.db, { site: "https://one.vedam.org", limit: 50 }, { deliver: deliverOk, wa: waOk });
    expect(out).toMatchObject({ mode: "live", jobs: 1, sent: 1, failed: 0 });
    expect(f.calls[0]).toEqual({ fn: "referral_send_claim", p: { limit: 50 } });
    const done = f.calls.find((c) => c.fn === "referral_send_done")!.p;
    expect(done).toEqual({ id: ID, claimed_at: JOB.claimed_at, sent: ["email", "whatsapp"], failed: [] });
    const mail = deliverOk.mock.calls[0][0] as Record<string, unknown>;
    expect(mail).toMatchObject({ to: "rahul@example.com", kind: "referral_invite", refId: ID });
    const wa = waOk.mock.calls[0][0] as { to: string; templateId: string; sample: { bodyvar: string[] } };
    expect(wa.to).toBe("919876543210");
    expect(wa.templateId).toBe("vedam_referral_invite_v1");
    expect(wa.sample.bodyvar).toHaveLength(6);
  });

  it("the WhatsApp log row never holds the invite link or the coupon code", async () => {
    const f = fakeDb({ ok: true, mode: "live", jobs: [JOB] });
    await sendReferralInvites(f.db, { site: "https://one.vedam.org" }, { deliver: deliverOk, wa: waOk });
    expect(f.inserts).toHaveLength(1);
    expect(JSON.stringify(f.inserts)).not.toMatch(/REFABCD234|0123456789abcdef0123456789abcdef/);
    expect(f.inserts[0]).toMatchObject({ to_number: "919876543210", status: "sent", campaign_name: "Referral invite" });
  });

  it("a failed channel is reported as failed with a short code; the other still counts as sent", async () => {
    const f = fakeDb({ ok: true, mode: "live", jobs: [JOB] });
    const waFail = vi.fn(async () => ({ ok: false, status: 502, url: "x", data: { error: "upstream says 9198..." } }));
    const out = await sendReferralInvites(f.db, { site: "https://one.vedam.org" }, { deliver: deliverOk, wa: waFail });
    expect(out).toMatchObject({ sent: 1, failed: 1 });
    expect(f.calls.find((c) => c.fn === "referral_send_done")!.p).toEqual({
      id: ID, claimed_at: JOB.claimed_at, sent: ["email"], failed: ["whatsapp"], error: "whatsapp_http_502",
    });
  });

  it("an exception in a sender is caught and reported as that channel failing", async () => {
    const f = fakeDb({ ok: true, mode: "live", jobs: [JOB] });
    const boom = vi.fn(async () => { throw new Error("smtp down for rahul@example.com"); });
    await sendReferralInvites(f.db, { site: "https://one.vedam.org" }, { deliver: boom, wa: waOk });
    const done = f.calls.find((c) => c.fn === "referral_send_done")!.p;
    expect(done).toMatchObject({ sent: ["whatsapp"], failed: ["email"], error: "email_exception" });
    expect(JSON.stringify(done)).not.toContain("rahul@example.com");
  });

  it("an e-mail skipped for an opt-out is neither sent nor failed", async () => {
    const f = fakeDb({ ok: true, mode: "live", jobs: [{ ...JOB, phone: null }] });
    const skipped = vi.fn(async () => ({ ok: true, skipped: true }));
    await sendReferralInvites(f.db, { site: "https://one.vedam.org" }, { deliver: skipped, wa: waOk });
    expect(f.calls.find((c) => c.fn === "referral_send_done")!.p).toEqual({ id: ID, claimed_at: JOB.claimed_at, sent: [], failed: [] });
    expect(waOk).not.toHaveBeenCalled();
  });

  it("only the channels the claim gave are used (no phone → no WhatsApp; no template → no WhatsApp)", async () => {
    const f = fakeDb({ ok: true, mode: "test", jobs: [{ ...JOB, phone: null }, { ...JOB, id: ID2, email: null, wa_template: null }] });
    await sendReferralInvites(f.db, { site: "https://one.vedam.org" }, { deliver: deliverOk, wa: waOk });
    expect(deliverOk).toHaveBeenCalledTimes(1);
    expect(waOk).not.toHaveBeenCalled();
  });

  it("a malformed job is not sent, and is closed as failed so it is retried", async () => {
    const f = fakeDb({ ok: true, mode: "live", jobs: [{ ...JOB, token: "../../etc" }] });
    const out = await sendReferralInvites(f.db, { site: "https://one.vedam.org" }, { deliver: deliverOk, wa: waOk });
    expect(out.bad).toBe(1);
    expect(deliverOk).not.toHaveBeenCalled();
    expect(f.calls.find((c) => c.fn === "referral_send_done")!.p).toMatchObject({ id: ID, failed: ["email"], error: "bad_job" });
  });

  it("passes invite_ids through and throws on a claim error (the cron reports it)", async () => {
    const f = fakeDb({ ok: true, mode: "live", jobs: [] });
    await sendReferralInvites(f.db, { site: "https://one.vedam.org", ids: [ID], limit: 1 }, { deliver: deliverOk, wa: waOk });
    expect(f.calls[0].p).toEqual({ limit: 1, invite_ids: [ID] });
    const bad = { rpc: vi.fn(async () => ({ data: null, error: { code: "42501", message: "permission denied" } })), from: vi.fn() };
    await expect(sendReferralInvites(bad as never, { site: "x" }, { deliver: deliverOk, wa: waOk })).rejects.toThrow("referral_send_claim: 42501");
  });
});
