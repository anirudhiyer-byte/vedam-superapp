import { beforeEach, describe, expect, it, vi } from "vitest";

// the TrustSignal template list (which WABA each template lives in) — never fetched for real in tests
const tpl = vi.hoisted(() => ({
  list: vi.fn(async () => ({
    ok: true, status: 200, url: "x",
    data: { templates: [{ name: "vedam_referral_invite_v1", status: "APPROVED", waba_id: "2005071317139500" }] },
  })),
}));
vi.mock("@/lib/whatsapp/client", async (orig) => ({
  waReceipt: (await orig<typeof import("@/lib/whatsapp/client")>()).waReceipt,
  waListTemplates: tpl.list,
  waSendSingle: vi.fn(async () => { throw new Error("tests inject their own WhatsApp sender"); }),
}));

import { sendReferralInvites, wabaByTemplate } from "./send";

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
    const wa = waOk.mock.calls[0][0] as { to: string; templateId: string; messageType: string; sample: { bodyvar: string[] } };
    expect(wa.to).toBe("919876543210");
    expect(wa.templateId).toBe("vedam_referral_invite_v1");
    expect(wa.messageType).toBe("media");           // ref_15dec has an image header
    expect(wa.sample.bodyvar).toHaveLength(4);
  });

  it("the WhatsApp log row never holds the invite link or the coupon code", async () => {
    const f = fakeDb({ ok: true, mode: "live", jobs: [JOB] });
    await sendReferralInvites(f.db, { site: "https://one.vedam.org" }, { deliver: deliverOk, wa: waOk });
    expect(f.inserts).toHaveLength(1);
    expect(JSON.stringify(f.inserts)).not.toMatch(/REFABCD234|0123456789abcdef0123456789abcdef/);
    expect(f.inserts[0]).toMatchObject({ to_number: "919876543210", status: "sent", campaign_name: "Referral invite", message_type: "media" });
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

  it("sends WhatsApp from the template's own WABA, fetching the template list once per run", async () => {
    const f = fakeDb({ ok: true, mode: "live", jobs: [JOB, { ...JOB, id: ID2 }] });
    await sendReferralInvites(f.db, { site: "https://one.vedam.org" }, { deliver: deliverOk, wa: waOk });
    expect(tpl.list).toHaveBeenCalledTimes(1);
    expect(waOk).toHaveBeenCalledTimes(2);
    for (const c of waOk.mock.calls) expect((c[0] as { wabaId?: string }).wabaId).toBe("2005071317139500");
  });

  it("no WhatsApp job in the run → the template list is not fetched", async () => {
    const f = fakeDb({ ok: true, mode: "live", jobs: [{ ...JOB, phone: null }] });
    await sendReferralInvites(f.db, { site: "https://one.vedam.org" }, { deliver: deliverOk, wa: waOk });
    expect(tpl.list).not.toHaveBeenCalled();
  });

  it("template list down or failing → still sends, from the default number (no WABA)", async () => {
    for (const templates of [
      vi.fn(async () => ({ ok: false, status: 500, url: "x", data: {} })),
      vi.fn(async () => { throw new Error("network"); }),
    ]) {
      vi.clearAllMocks();
      const f = fakeDb({ ok: true, mode: "live", jobs: [JOB] });
      const out = await sendReferralInvites(f.db, { site: "https://one.vedam.org" }, { deliver: deliverOk, wa: waOk, templates: templates as never });
      expect(out).toMatchObject({ sent: 1, failed: 0 });
      expect((waOk.mock.calls[0][0] as { wabaId?: string }).wabaId).toBeUndefined();
    }
  });

  it("TrustSignal's own error code is kept in the invite's error (e.g. 114 = invalid sender)", async () => {
    const f = fakeDb({ ok: true, mode: "live", jobs: [{ ...JOB, email: null }] });
    const wa114 = vi.fn(async () => ({
      ok: false, status: 400, url: "x",
      data: { errors: [{ code: "114", codeMsg: "INVALID_SENDERID", message: "invalid sender id 9198..." }], success: false },
    }));
    await sendReferralInvites(f.db, { site: "https://one.vedam.org" }, { deliver: deliverOk, wa: wa114 });
    const done = f.calls.find((c) => c.fn === "referral_send_done")!.p;
    expect(done).toEqual({ id: ID, claimed_at: JOB.claimed_at, sent: [], failed: ["whatsapp"], error: "whatsapp_http_400_114" });
  });
  it("logs TrustSignal's transaction id and cost (from results[0]) so receipts and Spend line up", async () => {
    const f = fakeDb({ ok: true, mode: "live", jobs: [{ ...JOB, email: null }] });
    const waReal = vi.fn(async () => ({
      ok: true, status: 200, url: "x",
      data: { message: "Request process successfully", results: [{ to: "919876543210", transaction_id: "1797241791", cost: 0.85 }], success: true },
    }));
    await sendReferralInvites(f.db, { site: "https://one.vedam.org" }, { deliver: deliverOk, wa: waReal });
    expect(f.inserts[0]).toMatchObject({ transaction_id: "1797241791", cost: 0.85, status: "sent" });
  });
});

describe("wabaByTemplate", () => {
  it("maps APPROVED templates to their WABA; skips unapproved, malformed and ambiguous names", () => {
    const m = wabaByTemplate({ templates: [
      { name: "a", status: "APPROVED", waba_id: "W1" },
      { name: "b", status: "In_review", waba_id: "W1" },
      { name: "c", status: "APPROVED", waba_id: "W1" },
      { name: "c", status: "APPROVED", waba_id: "W2" },   // same name approved in two WABAs → not guessed
      { name: "d", status: "approved", waba_id: "W2" },
      { name: "d", status: "APPROVED", waba_id: "W2" },   // duplicate in the same WABA is fine
      { name: "e", status: "APPROVED", waba_id: "W1" },
      { name: "e", status: "failed", waba_id: "W2" },     // a failed copy elsewhere doesn't count
      { name: "f", status: "APPROVED" }, null, "x", { status: "APPROVED", waba_id: "W1" },
    ] });
    expect([...m.entries()]).toEqual([["a", "W1"], ["d", "W2"], ["e", "W1"]]);
    expect(wabaByTemplate(null).size).toBe(0);
    expect(wabaByTemplate({ templates: "nope" }).size).toBe(0);
  });
});
