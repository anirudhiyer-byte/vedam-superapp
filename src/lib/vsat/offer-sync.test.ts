import { describe, expect, it } from "vitest";
import type { SupabaseClient } from "@supabase/supabase-js";
import { letterInput, loadOfferNoticeConfig, offerStepFor, sendOfferNotices, type OfferNoticeConfig } from "./offer-sync";
import type { LetterInput } from "./offer-letter";
import type { OfferJob } from "./offers";

function fakeDb(answers: Record<string, unknown>) {
  const calls: { fn: string; args: Record<string, unknown> }[] = [];
  const db = {
    rpc: async (fn: string, args: Record<string, unknown>) => {
      calls.push({ fn, args });
      const a = answers[fn];
      return { data: a ?? null, error: a instanceof Error ? { message: a.message } : null };
    },
  } as unknown as SupabaseClient;
  return { db, calls };
}

const job: OfferJob = {
  id: "ev-1", kind: "released", attempts: 1, sent_to: [], scholarship_pct: 40, released_at: "2026-11-23T10:00:00Z",
  expires_at: "2026-11-28T18:29:59Z", amount: "50000",
  student: { name: "Ravi <b>K</b>", email: "ravi@example.com", lead_id: "lead-1", application_no: "V-1", campus: "gurugram" },
};
const cfg = (over: Partial<OfferNoticeConfig> = {}, step: Partial<NonNullable<OfferNoticeConfig["step"]>> = {}): OfferNoticeConfig => ({
  master: true, testEmail: "qa@vedam.org",
  step: { step_key: "offer_released", title: "Offer released → student", enabled: true, test_mode: false, email_enabled: true,
          email_subject: "Your offer: {{scholarship}}%", email_body: "<p>Hi {{student_name}}, {{campus}}, ₹{{amount}} by {{deadline_date}}</p>", ...step },
  ...over,
});
const SITE = "https://one.vedam.org";

describe("sendOfferNotices", () => {
  it("emails the student and records it", async () => {
    const sent: Record<string, unknown>[] = [];
    const { db, calls } = fakeDb({ vsat_offer_notices_claim: [job], vsat_offer_notice_done: { updated: true } });
    const r = await sendOfferNotices(db, { site: SITE, ids: ["A1"] }, { config: cfg(), deliver: async (o) => { sent.push(o); return { ok: true }; } });
    expect(r).toEqual({ jobs: 1, sent: 1, failed: 0, off: 0 });
    expect(calls[0]).toEqual({ fn: "vsat_offer_notices_claim", args: { p: { limit: 20, application_ids: ["A1"] } } });
    expect(sent[0]).toMatchObject({ to: "ravi@example.com", subject: "Your offer: 40%", kind: "vsat_offer_released", userId: "lead-1", refId: "ev-1" });
    expect(String(sent[0].html)).toBe("<p>Hi Ravi &lt;b&gt;K&lt;/b&gt;, Gurugram, ₹50,000 by Sat, 28 Nov 2026</p>");
    expect(calls.at(-1)).toEqual({ fn: "vsat_offer_notice_done", args: { p: { id: "ev-1", status: "sent", detail: { sent_to: ["student"], test: false } } } });
  });
  it("comms master off, step off or no email → nothing sent, job closed as skipped", async () => {
    for (const c of [cfg({ master: false }), cfg({}, { enabled: false }), cfg({}, { email_enabled: false }), cfg({ step: null })]) {
      const { db, calls } = fakeDb({ vsat_offer_notices_claim: [job], vsat_offer_notice_done: { updated: true } });
      let n = 0;
      const r = await sendOfferNotices(db, { site: SITE }, { config: c, deliver: async () => { n++; return { ok: true }; } });
      expect(n).toBe(0);
      expect(r.off).toBe(1);
      expect((calls.at(-1)!.args.p as { status: string }).status).toBe("skipped");
    }
    const { db } = fakeDb({ vsat_offer_notices_claim: [{ ...job, student: { ...job.student, email: " " } }], vsat_offer_notice_done: {} });
    expect((await sendOfferNotices(db, { site: SITE }, { config: cfg(), deliver: async () => ({ ok: true }) })).off).toBe(1);
  });
  it("test mode → the comms test inbox, never the student, no user id", async () => {
    const sent: Record<string, unknown>[] = [];
    const { db, calls } = fakeDb({ vsat_offer_notices_claim: [job], vsat_offer_notice_done: {} });
    await sendOfferNotices(db, { site: SITE }, { config: cfg({}, { test_mode: true }), deliver: async (o) => { sent.push(o); return { ok: true }; } });
    expect(sent[0]).toMatchObject({ to: "qa@vedam.org", userId: null });
    expect((calls.at(-1)!.args.p as { detail: { test: boolean } }).detail.test).toBe(true);
  });
  it("delivery fails or throws → failed (the database retries it)", async () => {
    for (const deliver of [async () => ({ ok: false, error: "smtp" }), async () => { throw new Error("down"); }]) {
      const { db, calls } = fakeDb({ vsat_offer_notices_claim: [job], vsat_offer_notice_done: {} });
      const r = await sendOfferNotices(db, { site: SITE }, { config: cfg(), deliver });
      expect(r.failed).toBe(1);
      expect((calls.at(-1)!.args.p as { status: string }).status).toBe("failed");
    }
  });
  it("already delivered on an earlier try → not sent twice", async () => {
    let n = 0;
    const { db, calls } = fakeDb({ vsat_offer_notices_claim: [{ ...job, sent_to: ["student"] }], vsat_offer_notice_done: {} });
    await sendOfferNotices(db, { site: SITE }, { config: cfg(), deliver: async () => { n++; return { ok: true }; } });
    expect(n).toBe(0);
    expect((calls.at(-1)!.args.p as { status: string }).status).toBe("sent");
  });
  it("nothing queued → no config read, no calls after the claim", async () => {
    const { db, calls } = fakeDb({ vsat_offer_notices_claim: [] });
    expect(await sendOfferNotices(db, { site: SITE })).toEqual({ jobs: 0, sent: 0, failed: 0, off: 0 });
    expect(calls).toHaveLength(1);
  });
  it("claim error → throws (the cron reports it)", async () => {
    const { db } = fakeDb({ vsat_offer_notices_claim: new Error("boom") });
    await expect(sendOfferNotices(db, { site: SITE })).rejects.toThrow(/offer_notices_claim/);
  });
});

describe("sendOfferNotices · both offer letters attached (Early Intake)", () => {
  it("attaches OL1 (university) and OL2 (Vedam), named as the approved samples", async () => {
    const sent: Record<string, unknown>[] = [];
    const seen: LetterInput[] = [];
    const { db } = fakeDb({ vsat_offer_notices_claim: [job], vsat_offer_notice_done: {} });
    await sendOfferNotices(db, { site: SITE }, { config: cfg(), deliver: async (o) => { sent.push(o); return { ok: true }; }, letter: async (i) => { seen.push(i); return `PDF-${i.kind}` } });
    expect(seen).toEqual([
      { kind: "ol1", name: "Ravi <b>K</b>", campus: "gurugram", pct: 40, releasedAt: "2026-11-23T10:00:00Z" },
      { kind: "ol2", name: "Ravi <b>K</b>", campus: "gurugram", pct: 40, releasedAt: "2026-11-23T10:00:00Z" },
    ]);
    expect(sent[0].attachments).toEqual([
      { filename: "EarlyIntake_OL1_SU_Provisional_Offer_Ravi_b_K_b.pdf", content: "PDF-ol1", mimetype: "application/pdf" },
      { filename: "EarlyIntake_OL2_Vedam_Provisional_Offer_Ravi_b_K_b.pdf", content: "PDF-ol2", mimetype: "application/pdf" },
    ]);
  });
  it("the real letters are PDFs", async () => {
    const sent: Record<string, unknown>[] = [];
    const { db } = fakeDb({ vsat_offer_notices_claim: [job], vsat_offer_notice_done: {} });
    await sendOfferNotices(db, { site: SITE }, { config: cfg(), deliver: async (o) => { sent.push(o); return { ok: true }; } });
    const att = sent[0].attachments as { content: string }[];
    expect(att).toHaveLength(2);
    for (const a of att) expect(Buffer.from(a.content, "base64").subarray(0, 5).toString()).toBe("%PDF-");
  }, 30_000);
  it("no campus → no email without its letter: failed, reason kept", async () => {
    let n = 0;
    const { db, calls } = fakeDb({ vsat_offer_notices_claim: [{ ...job, student: { ...job.student, campus: null } }], vsat_offer_notice_done: {} });
    const r = await sendOfferNotices(db, { site: SITE }, { config: cfg(), deliver: async () => { n++; return { ok: true }; } });
    expect(n).toBe(0);
    expect(r.failed).toBe(1);
    expect(calls.at(-1)!.args.p).toEqual({ id: "ev-1", status: "failed", detail: { sent_to: [], test: false, why: "letter_no_campus" } });
  });
  it("the letter cannot be drawn → not sent, failed (retried)", async () => {
    let n = 0;
    const { db, calls } = fakeDb({ vsat_offer_notices_claim: [job], vsat_offer_notice_done: {} });
    const r = await sendOfferNotices(db, { site: SITE }, { config: cfg(), deliver: async () => { n++; return { ok: true }; }, letter: async () => { throw new Error("font"); } });
    expect(n).toBe(0);
    expect(r.failed).toBe(1);
    expect((calls.at(-1)!.args.p as { detail: { why: string } }).detail.why).toBe("letter_failed");
  });
  it("letterInput: the student's name, campus, scholarship % and release time; nothing without a campus", () => {
    expect(letterInput(job, "ol2")).toEqual({ kind: "ol2", name: "Ravi <b>K</b>", campus: "gurugram", pct: 40, releasedAt: "2026-11-23T10:00:00Z" });
    expect(letterInput({ ...job, student: { ...job.student, name: "  " } }, "ol1")?.name).toBe("Student");
    expect(letterInput({ ...job, student: { ...job.student, campus: "Mumbai" } }, "ol1")).toBeNull();
  });
});

// 0189 (owner's decision 25 Nov, sir's review): the 0157 last-day reminder was replaced by Reminder 1 (3 days before the last date)
// and Reminder 2 (1 day before), each with its own step; these tests now use those two kinds (same checks as for 0157)
describe("sendOfferNotices · sir's two reminders (0189) and the lapsed email (0157)", () => {
  const SUBJECT: Record<string, string> = { offer_reminder_1: "3 days left: {{scholarship}}%", offer_reminder_2: "Tomorrow: {{scholarship}}%", offer_lapsed: "Expired: {{scholarship}}%" };
  const step = (key: string, over: Partial<NonNullable<OfferNoticeConfig["step"]>> = {}) => ({
    step_key: key, title: key, enabled: true, test_mode: false, email_enabled: true, email_subject: SUBJECT[key] ?? "x",
    email_body: "<p>Dear {{student_name}}, {{campus}}, by {{deadline_date}} {{deadline_time}}</p>", ...over,
  });
  const cfg2 = (over: Partial<OfferNoticeConfig> = {}): OfferNoticeConfig =>
    cfg({ steps: { reminder_1: step("offer_reminder_1"), reminder_2: step("offer_reminder_2"), lapsed: step("offer_lapsed") }, ...over });

  it("reminder and lapsed jobs use their own step, carry no letter, and are recorded", async () => {
    for (const kind of ["reminder_1", "reminder_2", "lapsed"] as const) {
      const sent: Record<string, unknown>[] = [];
      let drawn = 0;
      const { db, calls } = fakeDb({ vsat_offer_notices_claim: [{ ...job, kind }], vsat_offer_notice_done: {} });
      const r = await sendOfferNotices(db, { site: SITE }, {
        config: cfg2(), deliver: async (o) => { sent.push(o); return { ok: true }; }, letter: async () => { drawn++; return "JVBERi0="; },
      });
      expect(r).toEqual({ jobs: 1, sent: 1, failed: 0, off: 0 });
      expect(drawn).toBe(0);
      expect(sent[0]).toMatchObject({
        to: "ravi@example.com", subject: { reminder_1: "3 days left: 40%", reminder_2: "Tomorrow: 40%", lapsed: "Expired: 40%" }[kind],
        kind: `vsat_offer_${kind}`, userId: "lead-1", refId: "ev-1",
      });
      expect(sent[0]).not.toHaveProperty("attachments");
      expect(String(sent[0].html)).toBe("<p>Dear Ravi &lt;b&gt;K&lt;/b&gt;, Gurugram, by Sat, 28 Nov 2026 11:59 pm</p>");
      expect(calls.at(-1)).toEqual({ fn: "vsat_offer_notice_done", args: { p: { id: "ev-1", status: "sent", detail: { sent_to: ["student"], test: false } } } });
    }
  });

  it("each kind follows only its own step: the offer step on does not send a reminder whose step is off", async () => {
    for (const c of [cfg(), cfg2({ steps: { reminder_1: step("offer_reminder_1", { enabled: false }), reminder_2: step("offer_reminder_2"), lapsed: step("offer_lapsed") } }),
                     cfg2({ steps: { reminder_1: step("offer_reminder_1", { email_enabled: false }) } }), cfg2({ master: false }),
                     cfg2({ steps: { reminder_2: step("offer_reminder_2") } })]) {
      let n = 0;
      const { db, calls } = fakeDb({ vsat_offer_notices_claim: [{ ...job, kind: "reminder_1" }], vsat_offer_notice_done: {} });
      const r = await sendOfferNotices(db, { site: SITE }, { config: c, deliver: async () => { n++; return { ok: true }; } });
      expect(n).toBe(0);
      expect(r.off).toBe(1);
      expect((calls.at(-1)!.args.p as { status: string }).status).toBe("skipped");
    }
  });

  it("the offer step off does not stop a lapsed email whose step is on", async () => {
    let n = 0;
    const { db } = fakeDb({ vsat_offer_notices_claim: [{ ...job, kind: "lapsed" }], vsat_offer_notice_done: {} });
    const c = cfg2();
    const r = await sendOfferNotices(db, { site: SITE }, { config: { ...c, step: { ...c.step!, enabled: false } }, deliver: async () => { n++; return { ok: true }; } });
    expect(n).toBe(1);
    expect(r.sent).toBe(1);
  });

  it("test mode on the reminder step → the test inbox only", async () => {
    const sent: Record<string, unknown>[] = [];
    const { db } = fakeDb({ vsat_offer_notices_claim: [{ ...job, kind: "reminder_2" }], vsat_offer_notice_done: {} });
    await sendOfferNotices(db, { site: SITE }, {
      config: cfg2({ steps: { reminder_2: step("offer_reminder_2", { test_mode: true }) } }), deliver: async (o) => { sent.push(o); return { ok: true }; },
    });
    expect(sent[0]).toMatchObject({ to: "qa@vedam.org", userId: null });
  });

  it("an unknown kind (e.g. cancelled, or the 0157 \"reminder\") is never emailed: closed as skipped", async () => {
    let n = 0;
    for (const kind of ["cancelled", "reminder"]) {
      const { db, calls } = fakeDb({ vsat_offer_notices_claim: [{ ...job, kind: kind as unknown as OfferJob["kind"] }], vsat_offer_notice_done: {} });
      const r = await sendOfferNotices(db, { site: SITE }, { config: cfg2(), deliver: async () => { n++; return { ok: true }; } });
      expect(r.off).toBe(1);
      expect((calls.at(-1)!.args.p as { status: string }).status).toBe("skipped");
    }
    expect(n).toBe(0);
  });

  // 0252 (owner's decision, 16 Dec 2026): the Gurugram offer email is its own step, read in the same query (was: four steps)
  it("loadOfferNoticeConfig reads all five steps in one query", async () => {
    const rows = [
      { step_key: "offer_released", title: "Offer released → student", enabled: true, test_mode: true, email_enabled: true, email_subject: "a", email_body: "b" },
      { step_key: "offer_reminder_1", title: "Offer: reminder 1 (3 days before) → student", enabled: false, test_mode: true, email_enabled: true, email_subject: "c", email_body: "d" },
      { step_key: "offer_reminder_2", title: "Offer: reminder 2 (1 day before) → student", enabled: true, test_mode: true, email_enabled: true, email_subject: "g", email_body: "h" },
      { step_key: "offer_lapsed", title: "Offer lapsed → student", enabled: true, test_mode: false, email_enabled: true, email_subject: "e", email_body: "f" },
    ];
    const asked: unknown[] = [];
    const q = (data: unknown) => ({
      select: () => ({
        in: (_c: string, v: unknown) => { asked.push(v); return Promise.resolve({ data }); },
        eq: () => ({ maybeSingle: () => Promise.resolve({ data: { master: true, test_email: " qa@vedam.org " } }) }),
        then: (f: (x: unknown) => unknown) => Promise.resolve({ data: [] }).then(f),
      }),
    });
    const db = { from: (t: string) => q(t === "vsat_comm_steps" ? rows : null) } as unknown as SupabaseClient;
    const c = await loadOfferNoticeConfig(db);
    expect(asked[0]).toEqual(["offer_released", "offer_reminder_1", "offer_reminder_2", "offer_lapsed", "offer_released_gurugram"]);
    expect(c.gurugram).toBeNull(); // no Gurugram row yet (before migration 0252)
    expect(c.master).toBe(true);
    expect(c.testEmail).toBe("qa@vedam.org");
    expect(c.step?.step_key).toBe("offer_released");
    expect(c.steps?.reminder_1?.enabled).toBe(false);
    expect(c.steps?.reminder_2?.step_key).toBe("offer_reminder_2");
    expect(c.steps?.lapsed?.step_key).toBe("offer_lapsed");
  });
});

// 0252: Pune and Gurugram have their own offer email (the admissions team's wording, 16 Dec 2026)
describe("sendOfferNotices · the offer email by campus (0252)", () => {
  const ggnStep = { step_key: "offer_released_gurugram", title: "Offer released → student (Gurugram)", enabled: true, test_mode: false, email_enabled: true,
    email_subject: "Gurugram offer: {{scholarship}}%", email_body: "<p>Dear {{student_name}}, Gurugram Campus Walk Through</p>" };
  const pune: OfferJob = { ...job, id: "ev-2", student: { ...job.student, campus: "pune" } };
  const run = async (j: OfferJob, config: OfferNoticeConfig) => {
    const sent: Record<string, unknown>[] = [];
    const { db, calls } = fakeDb({ vsat_offer_notices_claim: [j], vsat_offer_notice_done: {} });
    const r = await sendOfferNotices(db, { site: SITE }, { config, deliver: async (o) => { sent.push(o); return { ok: true }; }, letter: async (i) => `PDF-${i.kind}` });
    return { r, sent, done: calls.at(-1)!.args.p as { status: string } };
  };

  it("a Gurugram student gets the Gurugram email, a Pune student the Pune one; both with the two letters", async () => {
    const g = await run(job, cfg({ gurugram: ggnStep }));
    expect(g.sent[0]).toMatchObject({ to: "ravi@example.com", subject: "Gurugram offer: 40%", kind: "vsat_offer_released", refName: "Offer released → student (Gurugram)" });
    expect(String(g.sent[0].html)).toBe("<p>Dear Ravi &lt;b&gt;K&lt;/b&gt;, Gurugram Campus Walk Through</p>");
    expect((g.sent[0].attachments as { filename: string }[]).map((a) => a.filename)).toEqual([
      "EarlyIntake_OL1_SU_Provisional_Offer_Ravi_b_K_b.pdf", "EarlyIntake_OL2_Vedam_Provisional_Offer_Ravi_b_K_b.pdf"]);
    const p = await run(pune, cfg({ gurugram: ggnStep }));
    expect(p.sent[0]).toMatchObject({ subject: "Your offer: 40%", kind: "vsat_offer_released", refName: "Offer released → student" });
    expect(String(p.sent[0].html)).not.toContain("Gurugram");
    expect((p.sent[0].attachments as { filename: string }[])[0].filename).toBe("EarlyIntake_OL1_ADYPU_Provisional_Offer_Ravi_b_K_b.pdf");
  });

  it("the Gurugram step has its own switches: off → a Gurugram student gets nothing, Pune is not affected", async () => {
    const config = cfg({ gurugram: { ...ggnStep, enabled: false } });
    const g = await run(job, config);
    expect(g.sent).toHaveLength(0);
    expect(g.r).toEqual({ jobs: 1, sent: 0, failed: 0, off: 1 });
    expect(g.done.status).toBe("skipped");
    expect((await run(pune, config)).r.sent).toBe(1);
    const t = await run(job, cfg({ gurugram: { ...ggnStep, test_mode: true } }));
    expect(t.sent[0]).toMatchObject({ to: "qa@vedam.org", userId: null });
  });

  it("no Gurugram step (before the migration) → every campus uses the offer step, as before", async () => {
    for (const config of [cfg(), cfg({ gurugram: null })]) {
      const g = await run(job, config);
      expect(g.sent[0]).toMatchObject({ subject: "Your offer: 40%", refName: "Offer released → student" });
    }
  });

  it("offerStepFor: by the student's campus; reminders and the lapsed email are not campus emails", async () => {
    const config = cfg({ gurugram: ggnStep, steps: { lapsed: { ...ggnStep, step_key: "offer_lapsed", title: "Offer lapsed → student", email_subject: "Lapsed", email_body: "<p>x</p>" } } });
    expect(offerStepFor(config, "gurugram")?.step_key).toBe("offer_released_gurugram");
    expect(offerStepFor(config, "Sushant University — Gurgaon")?.step_key).toBe("offer_released_gurugram");
    expect(offerStepFor(config, "pune")?.step_key).toBe("offer_released");
    expect(offerStepFor(config, null)?.step_key).toBe("offer_released");
    expect(offerStepFor(cfg({ step: null, gurugram: ggnStep }), "pune")).toBeNull();
    const l = await run({ ...job, kind: "lapsed" }, config);
    expect(l.sent[0]).toMatchObject({ subject: "Lapsed", kind: "vsat_offer_lapsed" });
    expect(l.sent[0].attachments).toBeUndefined();
  });

  it("loadOfferNoticeConfig picks up the Gurugram step when it exists", async () => {
    const rows = [
      { step_key: "offer_released", title: "Offer released → student (Pune)", enabled: true, test_mode: true, email_enabled: true, email_subject: "a", email_body: "b" },
      { ...ggnStep, test_mode: true },
    ];
    const q = (data: unknown) => ({ select: () => ({
      in: () => Promise.resolve({ data }),
      eq: () => ({ maybeSingle: () => Promise.resolve({ data: { master: true, test_email: "qa@vedam.org" } }) }),
    }) });
    const db = { from: (t: string) => q(t === "vsat_comm_steps" ? rows : null) } as unknown as SupabaseClient;
    const c = await loadOfferNoticeConfig(db);
    expect(c.step?.title).toBe("Offer released → student (Pune)");
    expect(c.gurugram?.step_key).toBe("offer_released_gurugram");
    expect(c.steps?.lapsed).toBeNull();
  });
});
