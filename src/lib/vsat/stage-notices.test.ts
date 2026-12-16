import { describe, expect, it } from "vitest";
import type { SupabaseClient } from "@supabase/supabase-js";
import { STAGE_NOTICE_STEPS, STAGE_SCORE_STEPS, offlineDatesText, scoreText, sendStageNotices, stageEmailVars, type StageNoticeConfig, type StageNoticeJob } from "./stage-notices";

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

const job: StageNoticeJob = {
  id: "sn-1", stage: "pi_cleared", attempts: 1, sent_to: [],
  student: { name: "Asha <i>R</i>", email: "asha@example.com", lead_id: "lead-9", application_no: "VED-42", campus: "pune" },
};
const cfg = (over: Partial<StageNoticeConfig> = {}, step: Partial<NonNullable<StageNoticeConfig["steps"]["pi_cleared"]>> = {}): StageNoticeConfig => ({
  master: true, testEmail: "qa@vedam.org",
  steps: {
    pi_cleared: { step_key: "pi_cleared", title: "PI cleared → student", enabled: true, test_mode: false, email_enabled: true,
                  email_subject: "You've cleared your Vedam interview, {{name}}", email_body: "<p>Hi {{name}} ({{application_no}}): {{dashboard_link}}</p>", ...step },
  },
  ...over,
});
const SITE = "https://one.vedam.org";

describe("sendStageNotices (PI cleared → student)", () => {
  // 0252 (owner's decision, 16 Dec 2026): VSAT cleared / not cleared and PI not cleared send an email too (was: PI cleared only)
  it("PI cleared, VSAT cleared, VSAT not cleared and PI not cleared send an email", () => {
    expect([...STAGE_NOTICE_STEPS]).toEqual(["pi_cleared", "vsat_cleared", "vsat_not_cleared", "pi_not_cleared"]);
  });
  it("emails the student through the step and records it", async () => {
    const sent: Record<string, unknown>[] = [];
    const { db, calls } = fakeDb({ vsat_stage_notices_claim: [job], vsat_stage_notice_done: { updated: true } });
    const r = await sendStageNotices(db, { site: SITE, ids: ["A1"] }, { config: cfg(), deliver: async (o) => { sent.push(o); return { ok: true }; } });
    expect(r).toEqual({ jobs: 1, sent: 1, failed: 0, off: 0 });
    expect(calls[0]).toEqual({ fn: "vsat_stage_notices_claim", args: { p: { limit: 20, application_ids: ["A1"] } } });
    expect(sent[0]).toMatchObject({ to: "asha@example.com", subject: "You've cleared your Vedam interview, Asha <i>R</i>", kind: "vsat_pi_cleared",
      userId: "lead-9", refId: "sn-1", refName: "PI cleared → student" });
    expect(String(sent[0].html)).toBe("<p>Hi Asha &lt;i&gt;R&lt;/i&gt; (VED-42): https://one.vedam.org/apply/dashboard</p>");
    expect(calls.at(-1)).toEqual({ fn: "vsat_stage_notice_done", args: { p: { id: "sn-1", status: "sent", detail: { sent_to: ["student"], test: false } } } });
  });
  it("comms master off, step off, email off, no step or no email → nothing sent, job closed as skipped", async () => {
    for (const c of [cfg({ master: false }), cfg({}, { enabled: false }), cfg({}, { email_enabled: false }), cfg({ steps: {} })]) {
      const { db, calls } = fakeDb({ vsat_stage_notices_claim: [job], vsat_stage_notice_done: { updated: true } });
      let n = 0;
      const r = await sendStageNotices(db, { site: SITE }, { config: c, deliver: async () => { n++; return { ok: true }; } });
      expect(n).toBe(0);
      expect(r.off).toBe(1);
      expect((calls.at(-1)!.args.p as { status: string }).status).toBe("skipped");
    }
    const { db } = fakeDb({ vsat_stage_notices_claim: [{ ...job, student: { ...job.student, email: " " } }], vsat_stage_notice_done: {} });
    expect((await sendStageNotices(db, { site: SITE }, { config: cfg(), deliver: async () => ({ ok: true }) })).off).toBe(1);
  });
  it("a stage without its own email step is closed as skipped", async () => {
    let n = 0;
    const { db, calls } = fakeDb({ vsat_stage_notices_claim: [{ ...job, stage: "counselling_done" }], vsat_stage_notice_done: {} });
    const r = await sendStageNotices(db, { site: SITE }, { config: cfg(), deliver: async () => { n++; return { ok: true }; } });
    expect(n).toBe(0);
    expect(r.off).toBe(1);
    expect((calls.at(-1)!.args.p as { status: string }).status).toBe("skipped");
  });
  it("test mode → the comms test inbox, never the student, no user id", async () => {
    const sent: Record<string, unknown>[] = [];
    const { db, calls } = fakeDb({ vsat_stage_notices_claim: [job], vsat_stage_notice_done: {} });
    await sendStageNotices(db, { site: SITE }, { config: cfg({}, { test_mode: true }), deliver: async (o) => { sent.push(o); return { ok: true }; } });
    expect(sent[0]).toMatchObject({ to: "qa@vedam.org", userId: null });
    expect((calls.at(-1)!.args.p as { detail: { test: boolean } }).detail.test).toBe(true);
  });
  it("delivery fails or throws → failed (the database retries it)", async () => {
    for (const deliver of [async () => ({ ok: false, error: "smtp" }), async () => { throw new Error("down"); }]) {
      const { db, calls } = fakeDb({ vsat_stage_notices_claim: [job], vsat_stage_notice_done: {} });
      const r = await sendStageNotices(db, { site: SITE }, { config: cfg(), deliver });
      expect(r.failed).toBe(1);
      expect((calls.at(-1)!.args.p as { status: string }).status).toBe("failed");
    }
  });
  it("already delivered on an earlier try → not sent twice", async () => {
    let n = 0;
    const { db, calls } = fakeDb({ vsat_stage_notices_claim: [{ ...job, sent_to: ["student"] }], vsat_stage_notice_done: {} });
    await sendStageNotices(db, { site: SITE }, { config: cfg(), deliver: async () => { n++; return { ok: true }; } });
    expect(n).toBe(0);
    expect((calls.at(-1)!.args.p as { status: string }).status).toBe("sent");
  });
  it("nothing queued → no config read, no calls after the claim; a claim error throws", async () => {
    const { db, calls } = fakeDb({ vsat_stage_notices_claim: [] });
    expect(await sendStageNotices(db, { site: SITE })).toEqual({ jobs: 0, sent: 0, failed: 0, off: 0 });
    expect(calls).toHaveLength(1);
    const bad = fakeDb({ vsat_stage_notices_claim: new Error("FORBIDDEN") });
    await expect(sendStageNotices(bad.db, { site: SITE })).rejects.toThrow("stage_notices_claim: FORBIDDEN");
  });
  it("placeholders: a missing name reads Student", () => {
    expect(stageEmailVars({ ...job, student: { ...job.student, name: " " } }, SITE)).toEqual({
      name: "Student", application_no: "VED-42", dashboard_link: "https://one.vedam.org/apply/dashboard",
      offline_dates: "to be announced soon", // 0184: new placeholder (no dates on the job → the holding line)
      score: "", // 0252: new placeholder (no score on the job)
    });
  });
});

describe("offline counselling dates in the PI-cleared email (0184)", () => {
  it("lists the campus's dates with their note, in order", () => {
    expect(offlineDatesText([{ date: "2026-11-28", note: "Campus, 10 am" }, { date: "2026-12-03", note: null }]))
      .toBe("Sat, 28 Nov 2026 (Campus, 10 am); Thu, 3 Dec 2026");
  });
  it("none set yet → a holding line, never an empty gap", () => {
    expect(offlineDatesText([])).toBe("to be announced soon");
    expect(offlineDatesText(null)).toBe("to be announced soon");
  });
  it("is a placeholder of the email, escaped like the others", () => {
    const v = stageEmailVars({ ...job, offline_dates: [{ date: "2026-11-28", note: "<b>Hall A</b>" }] }, SITE);
    expect(v.offline_dates).toBe("Sat, 28 Nov 2026 (<b>Hall A</b>)");
    expect(v.name).toBe("Asha <i>R</i>");
  });
});

// 0252: the admissions team's stage-wise emails (16 Dec 2026)
describe("scorecard and PI-result emails (0252)", () => {
  const step = (key: string, title: string) => ({ step_key: key, title, enabled: true, test_mode: false, email_enabled: true,
    email_subject: "Your VSAT scorecard and result", email_body: "<p>Hey {{name}},</p><p><b>VSAT Performance Score: {{score}}/10.0</b></p>" });
  const all: StageNoticeConfig = {
    master: true, testEmail: "qa@vedam.org",
    steps: {
      vsat_cleared: step("vsat_cleared", "VSAT cleared → student (scorecard)"),
      vsat_not_cleared: step("vsat_not_cleared", "VSAT not cleared → student (scorecard)"),
      pi_not_cleared: { ...step("pi_not_cleared", "PI not cleared → student"), email_subject: "Your Vedam Personal Interview result", email_body: "<p>Hey {{name}},</p><p><b>PI Status: Not Selected</b></p>" },
    },
  };
  const run = async (j: StageNoticeJob, config: StageNoticeConfig = all) => {
    const sent: Record<string, unknown>[] = [];
    const { db, calls } = fakeDb({ vsat_stage_notices_claim: [j], vsat_stage_notice_done: {} });
    const r = await sendStageNotices(db, { site: SITE }, { config, deliver: async (o) => { sent.push(o); return { ok: true }; } });
    return { r, sent, done: calls.at(-1)!.args.p as { status: string; detail: Record<string, unknown> } };
  };

  it("VSAT cleared and VSAT not cleared carry the score out of 10, through their own step", async () => {
    for (const [stage, title] of [["vsat_cleared", "VSAT cleared → student (scorecard)"], ["vsat_not_cleared", "VSAT not cleared → student (scorecard)"]]) {
      const { r, sent, done } = await run({ ...job, stage, score: 6.6 });
      expect(r).toEqual({ jobs: 1, sent: 1, failed: 0, off: 0 });
      expect(sent[0]).toMatchObject({ to: "asha@example.com", subject: "Your VSAT scorecard and result", kind: `vsat_${stage}`, userId: "lead-9", refName: title });
      expect(String(sent[0].html)).toBe("<p>Hey Asha &lt;i&gt;R&lt;/i&gt;,</p><p><b>VSAT Performance Score: 6.6/10.0</b></p>");
      expect(done).toEqual({ id: "sn-1", status: "sent", detail: { sent_to: ["student"], test: false } });
    }
  });

  it("a scorecard is never sent without a score: failed with the reason, so it is retried", async () => {
    for (const score of [null, undefined, "", "abc", -1, 10.5]) {
      const { r, sent, done } = await run({ ...job, stage: "vsat_not_cleared", score: score as StageNoticeJob["score"] });
      expect(sent).toHaveLength(0);
      expect(r).toEqual({ jobs: 1, sent: 0, failed: 1, off: 0 });
      expect(done).toEqual({ id: "sn-1", status: "failed", detail: { sent_to: [], test: false, why: "no_score" } });
    }
  });

  it("the score as the dashboard prints it; 0 and 10 are scores", () => {
    expect([6.6, "8.70", 7, "2.05", 0, 10].map(scoreText)).toEqual(["6.6", "8.7", "7", "2.05", "0", "10"]);
    expect([null, undefined, "", "  ", "abc", -0.5, 10.01, Number.NaN].map((v) => scoreText(v as number))).toEqual(Array(8).fill(""));
    expect(stageEmailVars({ ...job, score: "8.70" }, SITE).score).toBe("8.7");
    expect([...STAGE_SCORE_STEPS]).toEqual(["vsat_cleared", "vsat_not_cleared"]);
  });

  it("PI not cleared and PI cleared need no score", async () => {
    const a = await run({ ...job, stage: "pi_not_cleared", score: null });
    expect(a.r.sent).toBe(1);
    expect(a.sent[0]).toMatchObject({ subject: "Your Vedam Personal Interview result", kind: "vsat_pi_not_cleared", refName: "PI not cleared → student" });
    expect(String(a.sent[0].html)).toBe("<p>Hey Asha &lt;i&gt;R&lt;/i&gt;,</p><p><b>PI Status: Not Selected</b></p>");
    const b = await run({ ...job, score: null }, cfg());
    expect(b.r.sent).toBe(1);
  });

  it("each stage follows only its own step: off, or missing (before the migration), means nothing is sent", async () => {
    const off = await run({ ...job, stage: "vsat_cleared", score: 7 }, { ...all, steps: { ...all.steps, vsat_cleared: { ...all.steps.vsat_cleared!, enabled: false } } });
    expect(off.sent).toHaveLength(0);
    expect(off.done.status).toBe("skipped");
    const missing = await run({ ...job, stage: "pi_not_cleared" }, cfg()); // only the PI-cleared step exists
    expect(missing.sent).toHaveLength(0);
    expect(missing.done.status).toBe("skipped");
    // a switched-off scorecard with no score is closed as skipped, not kept failing
    const offNoScore = await run({ ...job, stage: "vsat_cleared", score: null }, { ...all, master: false });
    expect(offNoScore.done).toEqual({ id: "sn-1", status: "skipped", detail: { sent_to: [], test: false } });
  });

  it("test mode on a scorecard step → the test inbox only", async () => {
    const { sent, done } = await run({ ...job, stage: "vsat_cleared", score: 9 }, { ...all, steps: { ...all.steps, vsat_cleared: { ...all.steps.vsat_cleared!, test_mode: true } } });
    expect(sent[0]).toMatchObject({ to: "qa@vedam.org", userId: null });
    expect(done.detail.test).toBe(true);
  });
});
