/**
 * VSAT offers · server job (service role). Server-only.
 *
 *   sendOfferNotices   the offer emails through their VSAT comms steps:
 *                        released → "Offer released → student" with both offer letters: offer_released (Pune and the
 *                                   default), offer_released_gurugram for a Gurugram student (0252, its own campus links)
 *                        reminder_1 → "Offer: reminder 1 (3 days before) → student" (offer_reminder_1, 0189)
 *                        reminder_2 → "Offer: reminder 2 (1 day before) → student" (offer_reminder_2, 0189)
 *                        lapsed   → "Offer lapsed → student" (offer_lapsed, 0157)
 *
 * The database queues the jobs (vsat_offer_events: one per release, per lapse, and sir's two reminders per offer at
 * 10 am IST, 3 days and 1 day before its last date) and hands each job out once (vsat_offer_notices_claim). A job that no longer fits
 * (offer cancelled or re-released, deadline passed, fee paid) is skipped there, so a student never gets an
 * outdated email. With the step or the comms master switch off, the job is closed as skipped (no late emails
 * when it is turned on). Called by the "send now" route after a release and by the VSAT cron (every 10 minutes,
 * production).
 *
 * The student's two offer letters (PDFs, offer-letter-pdf.ts, Early Intake templates) go with the offer email
 * (released only): OL1, the university's provisional offer, and OL2, Vedam's. If they cannot be drawn (no campus),
 * the email is not sent and the job is marked failed, so a student never gets the email without the letters it
 * asks them to accept and sign.
 */
import type { SupabaseClient } from "@supabase/supabase-js";
import { deliverEmail } from "@/lib/email/deliver";
import { vsatSender } from "./sender";
import { fillTemplate } from "./interviews";
import { OFFER_GURUGRAM_STEP, OFFER_JOB_STEP, OFFER_STEP, offerEmailVars, type OfferJob, type OfferJobKind } from "./offers";
import { campusKey, letterFileName, type LetterInput, type LetterKind } from "./offer-letter";
import { buildOfferLetterPdfBase64 } from "./offer-letter-pdf";

if (typeof window !== "undefined") throw new Error("vsat/offer-sync is server-only");

type StepCfg = { step_key: string; title: string; enabled: boolean; test_mode: boolean; email_enabled: boolean; email_subject: string; email_body: string };
/**
 * `step` = offer_released; `steps` = the other offer steps by job kind (reminder_1, reminder_2, lapsed). A missing step = off.
 * `gurugram` (0252) = offer_released_gurugram, used for a Gurugram student's offer email when the step exists (with its own
 * on / off and test mode); while it does not exist (before migration 0252), every campus uses `step`, as before.
 */
export type OfferNoticeConfig = {
  master: boolean; testEmail: string; step: StepCfg | null;
  gurugram?: StepCfg | null;
  steps?: Partial<Record<Exclude<OfferJobKind, "released">, StepCfg | null>>;
};

/** The step that sends a student's offer email: the Gurugram step for a Gurugram student when there is one, else the offer step. */
export function offerStepFor(cfg: OfferNoticeConfig, campus: string | null | undefined): StepCfg | null {
  return campusKey(campus) === "gurugram" && cfg.gurugram ? cfg.gurugram : cfg.step;
}

export async function loadOfferNoticeConfig(db: SupabaseClient): Promise<OfferNoticeConfig> {
  const [{ data: stepRows }, { data: settings }] = await Promise.all([
    db.from("vsat_comm_steps").select("step_key, title, enabled, test_mode, email_enabled, email_subject, email_body").in("step_key", [...Object.values(OFFER_JOB_STEP), OFFER_GURUGRAM_STEP]),
    db.from("vsat_comm_settings").select("master, test_email").eq("id", true).maybeSingle(),
  ]);
  const s = settings as { master?: boolean; test_email?: string } | null;
  const byKey = new Map(((stepRows ?? []) as StepCfg[]).map((r) => [r.step_key, r]));
  return {
    master: !!s?.master, testEmail: (s?.test_email ?? "").trim(), step: byKey.get(OFFER_STEP) ?? null,
    gurugram: byKey.get(OFFER_GURUGRAM_STEP) ?? null,
    steps: {
      reminder_1: byKey.get(OFFER_JOB_STEP.reminder_1) ?? null, reminder_2: byKey.get(OFFER_JOB_STEP.reminder_2) ?? null,
      lapsed: byKey.get(OFFER_JOB_STEP.lapsed) ?? null,
    },
  };
}

type Deliver = typeof deliverEmail;
type Letter = (input: LetterInput) => Promise<string>;

const LETTERS: LetterKind[] = ["ol1", "ol2"];

/** What one letter needs for an email job (everything else is fixed by the templates). Null without a campus. */
export function letterInput(job: OfferJob, kind: LetterKind): LetterInput | null {
  const campus = campusKey(job.student.campus);
  if (!campus) return null;
  return { kind, name: (job.student.name ?? "").trim() || "Student", campus, pct: job.scholarship_pct, releasedAt: job.released_at };
}

/** Claim offer email jobs and send them. `ids` limits it to some students (the route after a release). */
export async function sendOfferNotices(
  db: SupabaseClient,
  opts: { ids?: string[]; limit?: number; site: string },
  deps: { deliver?: Deliver; config?: OfferNoticeConfig; letter?: Letter } = {},
): Promise<{ jobs: number; sent: number; failed: number; off: number }> {
  const out = { jobs: 0, sent: 0, failed: 0, off: 0 };
  const p: Record<string, unknown> = { limit: opts.limit ?? 20 };
  if (opts.ids) p.application_ids = opts.ids;
  const { data, error } = await db.rpc("vsat_offer_notices_claim", { p });
  if (error) throw new Error(`offer_notices_claim: ${error.message}`);
  const jobs = (Array.isArray(data) ? data : []) as OfferJob[];
  if (!jobs.length) return out;
  const cfg = deps.config ?? (await loadOfferNoticeConfig(db));
  const deliver = deps.deliver ?? deliverEmail;
  const letter = deps.letter ?? buildOfferLetterPdfBase64;

  for (const job of jobs) {
    out.jobs++;
    const sentTo = [...(job.sent_to ?? [])];
    let failed = false;
    let why: string | null = null;
    // each kind has its own step; an unknown kind has none (closed as skipped)
    const step = job.kind === "released" ? offerStepFor(cfg, job.student.campus)
      : job.kind === "reminder_1" || job.kind === "reminder_2" || job.kind === "lapsed" ? cfg.steps?.[job.kind] ?? null : null;
    const to = step?.test_mode ? cfg.testEmail : (job.student.email ?? "").trim();
    if (sentTo.includes("student")) {
      // already delivered on an earlier try
    } else if (!cfg.master || !step || !step.enabled || !step.email_enabled || !to) {
      out.off++;
    } else {
      const vars = offerEmailVars(job, opts.site);
      try {
        let attachments: { filename: string; content: string; mimetype: string }[] | undefined;
        if (job.kind === "released") {
          attachments = [];
          for (const kind of LETTERS) {
            const input = letterInput(job, kind);
            if (!input) throw Object.assign(new Error("no campus"), { why: "letter_no_campus" });
            const pdf = await letter(input).catch((e: unknown) => { throw Object.assign(new Error(String(e)), { why: "letter_failed" }); });
            attachments.push({ filename: letterFileName(kind, input.campus, job.student.name), content: pdf, mimetype: "application/pdf" });
          }
        }
        const r = await deliver({
          to,
          ...vsatSender(),
          subject: fillTemplate(step.email_subject, vars, "text"),
          html: fillTemplate(step.email_body, vars, "html"),
          kind: `vsat_${OFFER_JOB_STEP[job.kind]}`,
          userId: !step.test_mode ? job.student.lead_id : null,
          refId: job.id,
          refName: step.title,
          ...(attachments ? { attachments } : {}),
        });
        if (r.ok) { sentTo.push("student"); out.sent++; } else { failed = true; out.failed++; }
      } catch (e) {
        failed = true;
        why = (e as { why?: string }).why ?? null;
        out.failed++;
      }
    }
    const status = failed ? "failed" : sentTo.length > 0 ? "sent" : "skipped";
    const detail: Record<string, unknown> = { sent_to: sentTo, test: !!step?.test_mode };
    if (why) detail.why = why;
    await db.rpc("vsat_offer_notice_done", { p: { id: job.id, status, detail } });
  }
  return out;
}
