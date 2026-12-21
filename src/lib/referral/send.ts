/**
 * Referral · Phase 3 · send claimed invites (server only: the /api/cron/referral-send job, every 5 minutes on
 * production; on staging Vercel runs no crons, so the route is called by hand with the Preview CRON_SECRET).
 *
 *   referral_send_claim  → up to `limit` invites (0235; the database decides who may get what, test vs live,
 *                          opt-outs, expiry, blocked referrers)
 *   for each: e-mail through deliverEmail (SMTP2GO, unsubscribe + opt-out built in) and WhatsApp through
 *             TrustSignal (approved template only, sent from the number of the template's WABA)
 *   referral_send_done   → which channels went out / failed; a failed channel is retried later, never a sent one
 *
 * Nothing here decides eligibility. Errors never escape: the next cron run picks up whatever is left.
 * The invite token and coupon code go only into the message to the friend; they are never logged here.
 */
import type { SupabaseClient } from "@supabase/supabase-js";
import { deliverEmail } from "@/lib/email/deliver";
import { waListTemplates, waReceipt, waSendSingle } from "@/lib/whatsapp/client";
import { vsatSender } from "@/lib/vsat/sender";
import { WA_TEMPLATE, emailHtml, emailSubject, parseSendJob, waBodyvar, type SendJob } from "@/lib/referral/messages";

type Deliver = typeof deliverEmail;
type WaSend = typeof waSendSingle;
type WaTemplates = typeof waListTemplates;
export type SendDeps = { deliver?: Deliver; wa?: WaSend; templates?: WaTemplates };
export type SendSummary = { mode: string; jobs: number; sent: number; failed: number; bad: number };

/** A short, code-like reason for the invite row (no addresses, no provider text). */
export const reason = (channel: "email" | "whatsapp", detail: string | number): string =>
  `${channel}_${String(detail).toLowerCase().replace(/[^a-z0-9_]/g, "_").slice(0, 40)}`;

/**
 * Template name -> the WABA (WhatsApp account) it is APPROVED under, from TrustSignal's template list.
 * The WABA picks the sender number (TRUSTSIGNAL_SENDER_<wabaId>, see whatsapp/client.ts), the same way
 * the admin broadcast does it. A name APPROVED under two different WABAs is left out: we don't guess the number.
 */
export function wabaByTemplate(list: unknown): Map<string, string> {
  const data = (list ?? {}) as { templates?: unknown };
  const seen = new Map<string, string | null>();
  for (const t of Array.isArray(data.templates) ? data.templates : []) {
    const r = (t ?? {}) as { name?: unknown; status?: unknown; waba_id?: unknown };
    if (typeof r.name !== "string" || typeof r.waba_id !== "string" || !r.waba_id) continue;
    if (String(r.status ?? "").toUpperCase() !== "APPROVED") continue;
    const prev = seen.get(r.name);
    seen.set(r.name, prev === undefined || prev === r.waba_id ? r.waba_id : null);
  }
  const out = new Map<string, string>();
  for (const [name, waba] of seen) if (waba) out.set(name, waba);
  return out;
}

/** TrustSignal's own error code (e.g. 114 = invalid sender), if the response has one. */
export function providerCode(data: unknown): string | null {
  const errs = (data as { errors?: { code?: unknown }[] } | null)?.errors;
  const code = Array.isArray(errs) ? errs[0]?.code : undefined;
  return typeof code === "string" || typeof code === "number" ? String(code) : null;
}

type WaCtx = { wabaFor: (template: string) => Promise<string | undefined> };

/** Template name → its WABA, from one template-list fetch per run (lazy: only when asked; cached 5 min in the client). */
export function wabaLookup(templates: WaTemplates): (template: string) => Promise<string | undefined> {
  let map: Promise<Map<string, string>> | null = null;
  return async (template) => {
    map ??= templates()
      .then((r) => (r.ok ? wabaByTemplate(r.data) : new Map<string, string>()))
      .catch(() => new Map<string, string>());
    return (await map).get(template);
  };
}

async function sendOne(db: SupabaseClient, job: SendJob, site: string, deps: Required<SendDeps>, ctx: WaCtx) {
  const sent: ("email" | "whatsapp")[] = [];
  const failed: ("email" | "whatsapp")[] = [];
  const errors: string[] = [];

  if (job.email) {
    try {
      const r = await deps.deliver({
        to: job.email,
        ...vsatSender(),
        subject: emailSubject(job),
        html: emailHtml(job, site),
        kind: "referral_invite", // not a process e-mail: an unsubscribe is respected (optout-policy.ts)
        refId: job.id,
        refName: "Referral invite",
      });
      if (r.ok && !r.skipped) sent.push("email");
      else if (!r.ok) { failed.push("email"); errors.push(reason("email", r.error ? "failed" : "unknown")); }
      // r.skipped = opted out since the claim: neither sent nor failed; the next claim closes the invite
    } catch {
      failed.push("email");
      errors.push(reason("email", "exception"));
    }
  }

  if (job.phone && job.waTemplate) {
    try {
      const wabaId = await ctx.wabaFor(job.waTemplate);
      // image header stored with the template → "media"; the body variables still go in sample.bodyvar
      const res = await deps.wa({ to: job.phone, templateId: job.waTemplate, messageType: WA_TEMPLATE.messageType, wabaId, sample: { bodyvar: waBodyvar(job, site) } });
      const d = waReceipt(res.data); // TrustSignal puts it in results[0]
      if (res.ok) sent.push("whatsapp");
      else {
        failed.push("whatsapp");
        const code = providerCode(res.data);
        errors.push(reason("whatsapp", code ? `http_${res.status}_${code}` : `http_${res.status}`));
      }
      try {
        // same log as every other WhatsApp send (delivery receipts come back through /api/whatsapp/webhook)
        await db.from("whatsapp_sends").insert({
          to_number: job.phone, template_id: job.waTemplate, message_type: WA_TEMPLATE.messageType,
          status: res.ok ? "sent" : "failed", http_status: res.status,
          transaction_id: d.transaction_id, cost: d.cost, campaign_name: "Referral invite",
        });
      } catch { /* logging is best-effort */ }
    } catch {
      failed.push("whatsapp");
      errors.push(reason("whatsapp", "exception"));
    }
  }

  const { error } = await db.rpc("referral_send_done", {
    p: { id: job.id, claimed_at: job.claimedAt, sent, failed, ...(errors.length ? { error: errors.join(" ") } : {}) },
  });
  if (error) console.error(`[referral] referral_send_done failed (code ${String(error.code ?? "unknown")})`);
  return { sent: sent.length > 0, failed: failed.length > 0 };
}

/** Claim and send. `ids` limits the run to those invites (tests and manual runs). */
export async function sendReferralInvites(
  db: SupabaseClient,
  opts: { site: string; limit?: number; ids?: string[] },
  deps: SendDeps = {},
): Promise<SendSummary> {
  const out: SendSummary = { mode: "off", jobs: 0, sent: 0, failed: 0, bad: 0 };
  const p: Record<string, unknown> = { limit: opts.limit ?? 50 };
  if (opts.ids?.length) p.invite_ids = opts.ids;
  const { data, error } = await db.rpc("referral_send_claim", { p });
  if (error) throw new Error(`referral_send_claim: ${String(error.code ?? "error")}`);
  const res = (data ?? {}) as { ok?: boolean; mode?: string; jobs?: unknown[] };
  out.mode = typeof res.mode === "string" ? res.mode : "off";
  const full: Required<SendDeps> = { deliver: deps.deliver ?? deliverEmail, wa: deps.wa ?? waSendSingle, templates: deps.templates ?? waListTemplates };

  // the template list is fetched at most once per run, and only if a WhatsApp job needs it
  const ctx: WaCtx = { wabaFor: wabaLookup(full.templates) };


  for (const raw of Array.isArray(res.jobs) ? res.jobs : []) {
    out.jobs++;
    const job = parseSendJob(raw);
    if (!job) {
      // a job we can't read is closed as failed (retried later) rather than sent half-formed
      out.bad++;
      const r = raw as { id?: unknown; claimed_at?: unknown } | null;
      if (r && typeof r.id === "string" && typeof r.claimed_at === "string") {
        await db.rpc("referral_send_done", { p: { id: r.id, claimed_at: r.claimed_at, sent: [], failed: ["email"], error: "bad_job" } });
      }
      continue;
    }
    const r = await sendOne(db, job, opts.site, full, ctx);
    if (r.sent) out.sent++;
    if (r.failed) out.failed++;
  }
  return out;
}
