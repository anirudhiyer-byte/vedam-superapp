/**
 * Referral · Phase 5 · "your friend paid" — the notice a referrer gets when a friend pays the VSAT fee.
 * Server only (the /api/cron/referral-notify job). Same shape as the invite sender (send.ts):
 *
 *   referral_notify_claim → up to `limit` notices (0239: the database decides test vs live, opt-outs, blocked)
 *   for each: e-mail through deliverEmail (kind referral_update: an unsubscribe is respected) and WhatsApp through
 *             TrustSignal (only with an approved template, sent from the template's WABA number)
 *   referral_notify_done  → which channels went out / failed; a failed channel is retried, a sent one never
 *
 * Names in the message are re-checked with the invite name rule and HTML-escaped in the e-mail. Wording: "Vedam
 * School of Technology"; never "Vedam B.Tech". Nothing is logged that identifies the friend beyond the template id.
 */
import type { SupabaseClient } from "@supabase/supabase-js";
import { deliverEmail } from "@/lib/email/deliver";
import { campaignShell } from "@/lib/email/shell";
import { waListTemplates, waReceipt, waSendSingle } from "@/lib/whatsapp/client";
import { vsatSender } from "@/lib/vsat/sender";
import { REFERRALS_PATH } from "@/lib/referral/constants";
import { escapeHtml, safeName } from "@/lib/referral/messages";
import { providerCode, reason, wabaLookup } from "@/lib/referral/send";

/** The WhatsApp template to submit to TrustSignal / Meta (MARKETING; WABA 2005071317139500). 4 variables. */
export const PAID_WA_TEMPLATE = {
  name: "vedam_referral_friend_paid",
  category: "MARKETING",
  body:
    "Hi {{1}}, good news! {{2}} has paid the VSAT fee using your referral. You now have {{3}} paid referrals. " +
    "Our team will confirm your reward soon. See your referrals: {{4}}\n\nReply STOP to opt out.",
  samples: ["Riya", "Rahul", "3", "https://one.vedam.org/apply/dashboard/referrals"],
} as const;

export type NoticeJob = {
  id: string;
  claimedAt: string;
  attempt: number;
  referrerName: string | null;
  friendName: string;
  paidCount: number;
  email: string | null;
  phone: string | null;
  waTemplate: string | null;
};

const UUID = /^[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}$/i;
const PHONE91 = /^91[6-9][0-9]{9}$/;
const EMAIL = /^[a-z0-9._%+-]+@[a-z0-9-]+(\.[a-z0-9-]+)*\.[a-z]{2,}$/;
const TEMPLATE = /^[a-z0-9_]{1,128}$/;
const str = (v: unknown, max: number): string | null => (typeof v === "string" && v.length > 0 && v.length <= max ? v : null);

/** Read one claimed notice; anything malformed → null (closed as failed, retried later). */
export function parseNoticeJob(raw: unknown): NoticeJob | null {
  if (!raw || typeof raw !== "object" || Array.isArray(raw)) return null;
  const r = raw as Record<string, unknown>;
  const id = str(r.id, 36);
  const claimedAt = str(r.claimed_at, 40);
  const friendName = str(r.friend_name, 80);
  const attempt = typeof r.attempt === "number" ? r.attempt : Number(r.attempt);
  const paidCount = typeof r.paid_count === "number" ? r.paid_count : Number(r.paid_count);
  if (r.kind !== "friend_paid" || !id || !UUID.test(id) || !claimedAt || Number.isNaN(Date.parse(claimedAt)) || !friendName) return null;
  if (!Number.isInteger(attempt) || attempt < 1 || !Number.isInteger(paidCount) || paidCount < 0 || paidCount > 100000) return null;
  return {
    id, claimedAt, attempt, friendName, paidCount,
    referrerName: str(r.referrer_name, 60),
    email: typeof r.email === "string" && r.email.length <= 254 && EMAIL.test(r.email) ? r.email : null,
    phone: typeof r.phone === "string" && PHONE91.test(r.phone) ? r.phone : null,
    waTemplate: typeof r.wa_template === "string" && TEMPLATE.test(r.wa_template) ? r.wa_template : null,
  };
}

const firstName = (s: string): string => s.split(/\s+/)[0] || s;
const referralsLink = (site: string): string => `${site.replace(/\/$/, "")}${REFERRALS_PATH}`;
const paidText = (n: number): string => (n === 1 ? "1 paid referral" : `${n} paid referrals`);

/** The four template variables, in order (no line breaks; Meta refuses them). */
export function noticeBodyvar(job: NoticeJob, site: string): string[] {
  return [
    firstName(safeName(job.referrerName, "there")).slice(0, 60),
    safeName(job.friendName, "Your friend").replace(/\s+/g, " ").slice(0, 80),
    String(job.paidCount),
    referralsLink(site),
  ];
}

export function noticeSubject(job: NoticeJob): string {
  return `${safeName(job.friendName, "Your friend")} has paid the VSAT fee with your referral`;
}

export function noticeHtml(job: NoticeJob, site: string): string {
  const who = escapeHtml(firstName(safeName(job.referrerName, "there")));
  const friend = escapeHtml(safeName(job.friendName, "Your friend"));
  const link = escapeHtml(referralsLink(site));
  const body =
    `<p style="margin:0 0 14px">Hi ${who},</p>` +
    `<p style="margin:0 0 14px">Good news! <b>${friend}</b> has paid the VSAT fee using your referral to Vedam School of Technology.</p>` +
    `<p style="margin:0 0 14px">You now have <b>${escapeHtml(paidText(job.paidCount))}</b>. Our team will confirm your reward soon.</p>` +
    `<p style="margin:0 0 22px"><a href="${link}" style="display:inline-block;background:#8A18FF;color:#ffffff;text-decoration:none;` +
    `font-weight:700;padding:12px 22px;border-radius:10px">See your referrals</a></p>` +
    `<p style="margin:0;color:#7a7790;font-size:12px">You got this e-mail because you referred a friend on Vedam One. ` +
    `If you don't want e-mails like this, use the unsubscribe link below.</p>`;
  return campaignShell(body, "brand");
}

type Deps = { deliver?: typeof deliverEmail; wa?: typeof waSendSingle; templates?: typeof waListTemplates };
export type NoticeSummary = { mode: string; jobs: number; sent: number; failed: number; bad: number };

async function sendOne(db: SupabaseClient, job: NoticeJob, site: string, deps: Required<Deps>, wabaFor: (t: string) => Promise<string | undefined>) {
  const sent: ("email" | "whatsapp")[] = [];
  const failed: ("email" | "whatsapp")[] = [];
  const errors: string[] = [];

  if (job.email) {
    try {
      const r = await deps.deliver({
        to: job.email, ...vsatSender(), subject: noticeSubject(job), html: noticeHtml(job, site),
        kind: "referral_update", refId: job.id, refName: "Referral friend paid",
      });
      if (r.ok && !r.skipped) sent.push("email");
      else if (!r.ok) { failed.push("email"); errors.push(reason("email", r.error ? "failed" : "unknown")); }
    } catch {
      failed.push("email");
      errors.push(reason("email", "exception"));
    }
  }

  if (job.phone && job.waTemplate) {
    try {
      const wabaId = await wabaFor(job.waTemplate);
      const res = await deps.wa({ to: job.phone, templateId: job.waTemplate, messageType: "text", wabaId, sample: { bodyvar: noticeBodyvar(job, site) } });
      const d = waReceipt(res.data);
      if (res.ok) sent.push("whatsapp");
      else {
        failed.push("whatsapp");
        const code = providerCode(res.data);
        errors.push(reason("whatsapp", code ? `http_${res.status}_${code}` : `http_${res.status}`));
      }
      try {
        await db.from("whatsapp_sends").insert({
          to_number: job.phone, template_id: job.waTemplate, message_type: "text",
          status: res.ok ? "sent" : "failed", http_status: res.status,
          transaction_id: d.transaction_id, cost: d.cost, campaign_name: "Referral friend paid",
        });
      } catch { /* logging is best-effort */ }
    } catch {
      failed.push("whatsapp");
      errors.push(reason("whatsapp", "exception"));
    }
  }

  const { error } = await db.rpc("referral_notify_done", {
    p: { id: job.id, claimed_at: job.claimedAt, sent, failed, ...(errors.length ? { error: errors.join(" ") } : {}) },
  });
  if (error) console.error(`[referral] referral_notify_done failed (code ${String(error.code ?? "unknown")})`);
  return { sent: sent.length > 0, failed: failed.length > 0 };
}

/** Claim and send the "your friend paid" notices. */
export async function sendReferralNotices(db: SupabaseClient, opts: { site: string; limit?: number }, deps: Deps = {}): Promise<NoticeSummary> {
  const out: NoticeSummary = { mode: "off", jobs: 0, sent: 0, failed: 0, bad: 0 };
  const { data, error } = await db.rpc("referral_notify_claim", { p: { limit: opts.limit ?? 50 } });
  if (error) throw new Error(`referral_notify_claim: ${String(error.code ?? "error")}`);
  const res = (data ?? {}) as { mode?: string; jobs?: unknown[] };
  out.mode = typeof res.mode === "string" ? res.mode : "off";
  const full: Required<Deps> = { deliver: deps.deliver ?? deliverEmail, wa: deps.wa ?? waSendSingle, templates: deps.templates ?? waListTemplates };
  const wabaFor = wabaLookup(full.templates);

  for (const raw of Array.isArray(res.jobs) ? res.jobs : []) {
    out.jobs++;
    const job = parseNoticeJob(raw);
    if (!job) {
      out.bad++;
      const r = raw as { id?: unknown; claimed_at?: unknown } | null;
      if (r && typeof r.id === "string" && typeof r.claimed_at === "string") {
        await db.rpc("referral_notify_done", { p: { id: r.id, claimed_at: r.claimed_at, sent: [], failed: ["email"], error: "bad_job" } });
      }
      continue;
    }
    const r = await sendOne(db, job, opts.site, full, wabaFor);
    if (r.sent) out.sent++;
    if (r.failed) out.failed++;
  }
  return out;
}
