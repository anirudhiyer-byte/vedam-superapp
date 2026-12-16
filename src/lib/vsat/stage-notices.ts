/**
 * VSAT stage emails · server job (service role). Server-only.
 *
 *   sendStageNotices   emails a student when they get to a stage that has its own comms step:
 *                        pi_cleared       → "PI cleared → student" (0173, owner's review: "the student gets the PI-cleared email")
 *                        vsat_cleared     → "VSAT cleared → student (scorecard)"      (0252, admissions' wording, 16 Dec 2026)
 *                        vsat_not_cleared → "VSAT not cleared → student (scorecard)"  (0252)
 *                        pi_not_cleared   → "PI not cleared → student"                (0252)
 *
 * The database queues one job when a student gets to one of these stages (the vsat_stage_notice trigger on vsat_pipeline,
 * once per student, attempt and stage) and hands each job out once (vsat_stage_notices_claim). A job whose student is no
 * longer at that stage (moved back, on hold, dropped) is skipped there, so a student never gets an outdated email.
 * With the step or the comms master switch off, the job is closed as skipped (no late emails when it is turned on).
 * The two scorecard emails carry the VSAT Performance Score: without a stored score the email is not sent and the job is
 * marked failed (retried), so a student never gets a scorecard with an empty score.
 * Called by the "send now" route after admissions moves students, and by the VSAT cron (every 10 minutes).
 */
import type { SupabaseClient } from "@supabase/supabase-js";
import { deliverEmail } from "@/lib/email/deliver";
import { vsatSender } from "./sender";
import { fillTemplate } from "./interviews";
import { offlineDateText } from "./counselling-setup";

if (typeof window !== "undefined") throw new Error("vsat/stage-notices is server-only");

/** The stages that send an email, and their comms step (the step key is the stage, as in vsat_comm_steps). */
export const STAGE_NOTICE_STEPS = ["pi_cleared", "vsat_cleared", "vsat_not_cleared", "pi_not_cleared"] as const;
export type StageNoticeStage = (typeof STAGE_NOTICE_STEPS)[number];
/** The stages whose email is a scorecard: it is only sent with the student's VSAT Performance Score. */
export const STAGE_SCORE_STEPS: readonly string[] = ["vsat_cleared", "vsat_not_cleared"];
/** The placeholders a stage email can use. offline_dates (0184): the student's campus's coming offline counselling dates;
 *  score (0252): the VSAT Performance Score out of 10, as the dashboard shows it. */
export const STAGE_NOTICE_VARS = ["name", "application_no", "dashboard_link", "offline_dates", "score"] as const;

export type OfflineDate = { date: string; note: string | null };
export type StageNoticeJob = {
  id: string; stage: string; attempts: number; sent_to: string[] | null;
  student: { name: string | null; email: string | null; lead_id: string | null; application_no: string | null; campus: string | null };
  /** 0184: the campus's offline counselling dates from today on (set on the Counselling page), oldest first */
  offline_dates?: OfflineDate[] | null;
  /** 0252: the stored VSAT Performance Score (application_manager.vps_score), null until there is one */
  score?: number | string | null;
};

/** 6.6 → "6.6", "8.70" → "8.7", 7 → "7" (as the dashboard prints it); "" when there is no score. */
export function scoreText(v: number | string | null | undefined): string {
  if (v === null || v === undefined || (typeof v === "string" && v.trim() === "")) return "";
  const n = Number(v);
  return Number.isFinite(n) && n >= 0 && n <= 10 ? String(n) : "";
}

/** "Sat, 28 Nov 2026 (Campus, 10 am); Thu, 3 Dec 2026" — or a holding line when the campus has none set yet. */
export function offlineDatesText(list: OfflineDate[] | null | undefined): string {
  const parts = (list ?? [])
    .filter((d) => /^\d{4}-\d{2}-\d{2}$/.test(d.date))
    .map((d) => {
      const day = offlineDateText(d.date);
      const note = (d.note ?? "").trim();
      return note ? `${day} (${note})` : day;
    });
  return parts.length ? parts.join("; ") : "to be announced soon";
}
type StepCfg = { step_key: string; title: string; enabled: boolean; test_mode: boolean; email_enabled: boolean; email_subject: string; email_body: string };
export type StageNoticeConfig = { master: boolean; testEmail: string; steps: Partial<Record<string, StepCfg>> };

export async function loadStageNoticeConfig(db: SupabaseClient): Promise<StageNoticeConfig> {
  const [{ data: stepRows }, { data: settings }] = await Promise.all([
    db.from("vsat_comm_steps").select("step_key, title, enabled, test_mode, email_enabled, email_subject, email_body").in("step_key", [...STAGE_NOTICE_STEPS]),
    db.from("vsat_comm_settings").select("master, test_email").eq("id", true).maybeSingle(),
  ]);
  const s = settings as { master?: boolean; test_email?: string } | null;
  return {
    master: !!s?.master, testEmail: (s?.test_email ?? "").trim(),
    steps: Object.fromEntries(((stepRows ?? []) as StepCfg[]).map((r) => [r.step_key, r])),
  };
}

export function stageEmailVars(job: StageNoticeJob, site: string): Record<(typeof STAGE_NOTICE_VARS)[number], string> {
  return {
    name: (job.student.name ?? "").trim() || "Student",
    application_no: job.student.application_no ?? "",
    dashboard_link: `${site}/apply/dashboard`,
    offline_dates: offlineDatesText(job.offline_dates),
    score: scoreText(job.score),
  };
}

type Deliver = typeof deliverEmail;

/** Claim stage email jobs and send them. `ids` limits it to some students (the route after a move). */
export async function sendStageNotices(
  db: SupabaseClient,
  opts: { ids?: string[]; limit?: number; site: string },
  deps: { deliver?: Deliver; config?: StageNoticeConfig } = {},
): Promise<{ jobs: number; sent: number; failed: number; off: number }> {
  const out = { jobs: 0, sent: 0, failed: 0, off: 0 };
  const p: Record<string, unknown> = { limit: opts.limit ?? 20 };
  if (opts.ids) p.application_ids = opts.ids;
  const { data, error } = await db.rpc("vsat_stage_notices_claim", { p });
  if (error) throw new Error(`stage_notices_claim: ${error.message}`);
  const jobs = (Array.isArray(data) ? data : []) as StageNoticeJob[];
  if (!jobs.length) return out;
  const cfg = deps.config ?? (await loadStageNoticeConfig(db));
  const deliver = deps.deliver ?? deliverEmail;

  for (const job of jobs) {
    out.jobs++;
    const sentTo = [...(job.sent_to ?? [])];
    let failed = false;
    let why: string | null = null;
    // a stage without its own step has nothing to send (closed as skipped)
    const step = (STAGE_NOTICE_STEPS as readonly string[]).includes(job.stage) ? cfg.steps[job.stage] ?? null : null;
    const to = step?.test_mode ? cfg.testEmail : (job.student.email ?? "").trim();
    if (sentTo.includes("student")) {
      // already delivered on an earlier try
    } else if (!cfg.master || !step || !step.enabled || !step.email_enabled || !to) {
      out.off++;
    } else if (STAGE_SCORE_STEPS.includes(job.stage) && scoreText(job.score) === "") {
      // a scorecard without a score is never sent; the job is retried in case the score is stored a little later
      failed = true;
      why = "no_score";
      out.failed++;
    } else {
      const vars = stageEmailVars(job, opts.site);
      try {
        const r = await deliver({
          to,
          ...vsatSender(),
          subject: fillTemplate(step.email_subject, vars, "text"),
          html: fillTemplate(step.email_body, vars, "html"),
          kind: `vsat_${job.stage}`,
          userId: !step.test_mode ? job.student.lead_id : null,
          refId: job.id,
          refName: step.title,
        });
        if (r.ok) { sentTo.push("student"); out.sent++; } else { failed = true; out.failed++; }
      } catch {
        failed = true;
        out.failed++;
      }
    }
    const status = failed ? "failed" : sentTo.length > 0 ? "sent" : "skipped";
    const detail: Record<string, unknown> = { sent_to: sentTo, test: !!step?.test_mode };
    if (why) detail.why = why;
    await db.rpc("vsat_stage_notice_done", { p: { id: job.id, status, detail } });
  }
  return out;
}
