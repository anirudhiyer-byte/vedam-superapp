/**
 * Referral · Phase 3 · the invite message the friend receives (WhatsApp + e-mail). Pure, unit-tested.
 *
 * Every value that comes from a person (friend's name, referrer's name) is checked again here with the
 * same rule as the database (validName) and HTML-escaped in the e-mail, so Vedam's own message can never
 * carry a link or markup someone typed. Wording: "Vedam School of Technology" and the CS & AI program;
 * never "Vedam B.Tech" (the degree is awarded by the partner universities).
 */
import { campaignShell } from "@/lib/email/shell";
import { validName, cleanName } from "@/lib/referral/invite-request";
import { rupees } from "@/lib/referral/view";

/** One invite handed out by referral_send_claim (0235). */
export type SendJob = {
  id: string;
  claimedAt: string; // passed back to referral_send_done exactly as received
  attempt: number;
  friendName: string;
  referrerName: string | null;
  discount: number;
  expiresAt: string;
  couponCode: string;
  token: string;
  email: string | null; // the friend's address, or the test address in test mode; null = no e-mail this time
  phone: string | null; // 91XXXXXXXXXX (friend or test); null = no WhatsApp this time
  waTemplate: string | null;
};

const UUID = /^[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}$/i;
const TOKEN = /^[0-9a-f]{32}$/;
const COUPON = /^REF[A-Z2-9]{7}$/;
const PHONE91 = /^91[6-9][0-9]{9}$/;
const EMAIL = /^[a-z0-9._%+-]+@[a-z0-9-]+(\.[a-z0-9-]+)*\.[a-z]{2,}$/;
const TEMPLATE = /^[a-z0-9_]{1,128}$/;

const str = (v: unknown, max: number): string | null => (typeof v === "string" && v.length > 0 && v.length <= max ? v : null);

/** Read one claimed job; anything malformed → null (the sender skips it and reports it as failed). */
export function parseSendJob(raw: unknown): SendJob | null {
  if (!raw || typeof raw !== "object" || Array.isArray(raw)) return null;
  const r = raw as Record<string, unknown>;
  const id = str(r.id, 36);
  const claimedAt = str(r.claimed_at, 40);
  const token = str(r.token, 32);
  const couponCode = str(r.coupon_code, 10);
  const expiresAt = str(r.expires_at, 40);
  const friendName = str(r.friend_name, 80);
  const discount = typeof r.discount === "number" ? r.discount : Number(r.discount);
  const attempt = typeof r.attempt === "number" ? r.attempt : Number(r.attempt);
  if (!id || !UUID.test(id) || !claimedAt || Number.isNaN(Date.parse(claimedAt))) return null;
  if (!token || !TOKEN.test(token) || !couponCode || !COUPON.test(couponCode)) return null;
  if (!expiresAt || Number.isNaN(Date.parse(expiresAt)) || !friendName) return null;
  if (!Number.isFinite(discount) || discount <= 0 || !Number.isInteger(attempt) || attempt < 1) return null;
  const email = typeof r.email === "string" && r.email.length <= 254 && EMAIL.test(r.email) ? r.email : null;
  const phone = typeof r.phone === "string" && PHONE91.test(r.phone) ? r.phone : null;
  const waTemplate = typeof r.wa_template === "string" && TEMPLATE.test(r.wa_template) ? r.wa_template : null;
  const referrerName = str(r.referrer_name, 60);
  return { id, claimedAt, attempt, friendName, referrerName, discount, expiresAt, couponCode, token, email, phone, waTemplate };
}

/** A name that may appear in Vedam's message, else the fallback. */
export function safeName(raw: string | null | undefined, fallback: string): string {
  if (!raw || !validName(raw)) return fallback;
  return cleanName(raw);
}

/** The friend's personal link (the page is built in Phase 4). */
export const inviteLink = (site: string, token: string): string => `${site.replace(/\/$/, "")}/r/${token}`;

/** "16 Dec, 7:00 pm IST" — when the offer ends, in India time. */
export function validTill(iso: string): string {
  const d = new Date(iso);
  const date = new Intl.DateTimeFormat("en-IN", { timeZone: "Asia/Kolkata", day: "numeric", month: "short" }).format(d);
  const time = new Intl.DateTimeFormat("en-IN", { timeZone: "Asia/Kolkata", hour: "numeric", minute: "2-digit", hour12: true })
    .format(d).replace(/\s+/g, " ").toLowerCase();
  return `${date}, ${time} IST`;
}

/**
 * The WhatsApp template for the invite: ref_15dec (TrustSignal, category MARKETING: it is an offer), made by the team on
 * 15 Dec 2026. It has an IMAGE header (the image is stored with the template, so nothing is sent for it: message_type
 * "media") and four body variables, which must stay in the order of waBodyvar(). Set app_flags.referral_wa_template to
 * the approved template name. The text says "valid for 48 hours" as fixed words: if referral_valid_hours changes, a new
 * template is needed (the e-mail shows the real end time and discount).
 */
export const WA_TEMPLATE = {
  name: "ref_15dec",
  category: "MARKETING",
  header: "image",
  messageType: "media",
  body:
    "Hi {{1}}, you have been referred by {{2}} for the 4 year on-campus *CS & AI programme at Vedam School of Technology.*\n\n" +
    "*Referral Code*: {{3}}\n*Complete your application here*: {{4}}\n\n" +
    "This referral is valid for 48 hours.",
  footer: "Reply STOP to pause messages.",
  samples: ["Rahul", "Riya Sharma", "REFABCD234", "https://one.vedam.org/r/0123456789abcdef0123456789abcdef"],
} as const;

/** WhatsApp variables can't hold line breaks, tabs or long space runs (Meta refuses them). */
const waSafe = (s: string, max = 80): string => s.replace(/\s+/g, " ").trim().slice(0, max);

/** The four template variables, in order: friend's name, referrer's name, referral code, personal link. */
export function waBodyvar(job: SendJob, site: string): string[] {
  return [
    waSafe(safeName(job.friendName, "there")),
    waSafe(safeName(job.referrerName, "Your friend")),
    job.couponCode,
    inviteLink(site, job.token),
  ];
}

const ESC: Record<string, string> = { "&": "&amp;", "<": "&lt;", ">": "&gt;", '"': "&quot;", "'": "&#39;" };
export const escapeHtml = (s: string): string => s.replace(/[&<>"']/g, (c) => ESC[c]);

export function emailSubject(job: SendJob): string {
  return `${safeName(job.referrerName, "A friend")} has referred you to Vedam School of Technology`;
}

/** The e-mail body inside the standard Vedam shell. The unsubscribe link is added by deliverEmail's tracking. */
export function emailHtml(job: SendJob, site: string): string {
  const friend = escapeHtml(safeName(job.friendName, "there"));
  const referrer = escapeHtml(safeName(job.referrerName, "A friend"));
  const off = escapeHtml(rupees(job.discount));
  const link = escapeHtml(inviteLink(site, job.token));
  const code = escapeHtml(job.couponCode);
  const till = escapeHtml(validTill(job.expiresAt));
  const body =
    `<p style="margin:0 0 14px">Hi ${friend},</p>` +
    `<p style="margin:0 0 14px"><b>${referrer}</b> has referred you to Vedam School of Technology for its CS &amp; AI program.</p>` +
    `<p style="margin:0 0 14px">As their friend, you get <b>${off} off</b> the VSAT fee. VSAT is our entrance test.</p>` +
    `<p style="margin:0 0 6px">Your personal code:</p>` +
    `<p style="margin:0 0 18px;font:700 20px/1.3 'Courier New',monospace;letter-spacing:2px">${code}</p>` +
    `<p style="margin:0 0 22px"><a href="${link}" style="display:inline-block;background:#8A18FF;color:#ffffff;text-decoration:none;` +
    `font-weight:700;padding:12px 22px;border-radius:10px">Claim your ${off} off</a></p>` +
    `<p style="margin:0 0 14px">This offer is only for you and ends on <b>${till}</b>.</p>` +
    `<p style="margin:0;color:#7a7790;font-size:12px">You got this e-mail because ${referrer} entered your address on Vedam One. ` +
    `If you don't want e-mails like this, use the unsubscribe link below.</p>`;
  return campaignShell(body, "brand");
}
