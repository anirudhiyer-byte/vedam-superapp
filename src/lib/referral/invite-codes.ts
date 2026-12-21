/**
 * Referral · invite result codes → what the referrer sees.
 *
 * referral_create_invite (in the database, 0231 + 0232) decides; this file only turns its
 * code into a plain line. Nothing from a database error is ever shown — unknown shapes
 * become SERVER. Pure (no I/O), so it is unit-tested.
 */

export const INVITE_CODES = [
  "OK",
  // answered by the database
  "NOT_LOGGED_IN",
  "BAD_REQUEST",
  "REFERRAL_OFF",
  "NOT_ELIGIBLE",
  "BLOCKED",
  "BAD_NAME",
  "CONTACT_REQUIRED",
  "BAD_PHONE",
  "BAD_EMAIL",
  "SELF_REFERRAL",
  "DAILY_LIMIT",
  "LIVE_LIMIT",
  "RESEND_LIMIT",
  "FRIEND_NOT_NEW",
  "RATE_LIMITED",
  // answered by the route only
  "FORBIDDEN",
  "INVALID",
  "UNAVAILABLE",
  "SERVER",
] as const;

export type InviteCode = (typeof INVITE_CODES)[number];
export type InviteFailCode = Exclude<InviteCode, "OK">;
export type InviteResult =
  | { ok: true; code: "OK"; inviteId: string; expiresAt: string; discount: number }
  | { ok: false; code: InviteFailCode };

const UUID = /^[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}$/i;
const isCode = (c: unknown): c is InviteCode => typeof c === "string" && (INVITE_CODES as readonly string[]).includes(c);

/** Read the database's (or our route's) answer. Anything unexpected is a SERVER failure. */
export function parseInviteResult(data: unknown): InviteResult {
  if (!data || typeof data !== "object" || Array.isArray(data)) return { ok: false, code: "SERVER" };
  const d = data as Record<string, unknown>;
  if (d.ok === true && d.code === "OK") {
    // the database answers invite_id / expires_at; our route answers inviteId / expiresAt
    const id = d.invite_id ?? d.inviteId;
    const exp = d.expires_at ?? d.expiresAt;
    const disc = Number(d.discount);
    if (typeof id === "string" && UUID.test(id) && typeof exp === "string" && Number.isFinite(Date.parse(exp)) && Number.isFinite(disc) && disc > 0) {
      return { ok: true, code: "OK", inviteId: id, expiresAt: new Date(Date.parse(exp)).toISOString(), discount: disc };
    }
    return { ok: false, code: "SERVER" };
  }
  if (d.ok === false && isCode(d.code) && d.code !== "OK") return { ok: false, code: d.code };
  return { ok: false, code: "SERVER" };
}

/** HTTP status for an answer (the body always carries the code). */
export function inviteStatus(res: InviteResult): number {
  if (res.ok) return 200;
  switch (res.code) {
    case "NOT_LOGGED_IN": return 401;
    case "FORBIDDEN": return 403;
    case "RATE_LIMITED": return 429;
    case "INVALID": return 400;
    case "UNAVAILABLE": return 503;
    case "SERVER": return 500;
    default: return 200; // a business answer (limit reached, friend not new, …): the form shows the line below
  }
}

/** Which form field a refusal belongs to (so the message sits under it). */
export function inviteField(code: InviteFailCode): "name" | "contact" | null {
  if (code === "BAD_NAME") return "name";
  if (code === "BAD_PHONE" || code === "BAD_EMAIL" || code === "CONTACT_REQUIRED" || code === "SELF_REFERRAL" || code === "FRIEND_NOT_NEW" || code === "RESEND_LIMIT") return "contact";
  return null;
}

/** The line shown to the referrer. Fixed words only. */
export function inviteMessage(code: InviteFailCode): string {
  switch (code) {
    case "BAD_NAME": return "Please enter your friend's name in letters only (no numbers, links or symbols).";
    case "CONTACT_REQUIRED": return "Enter your friend's WhatsApp number or email.";
    case "BAD_PHONE": return "Please enter a valid 10-digit Indian mobile number.";
    case "BAD_EMAIL": return "Please enter a valid email address.";
    case "SELF_REFERRAL": return "You can't refer yourself. Enter a friend's number or email.";
    case "FRIEND_NOT_NEW": return "This friend can't be referred. They may have already paid for the VSAT or already have an invite.";
    case "RESEND_LIMIT": return "You have already re-sent an invite to this friend.";
    case "DAILY_LIMIT": return "You have reached today's invite limit. Please try again tomorrow.";
    case "LIVE_LIMIT": return "You have too many open invites. Wait for some to be used or to expire.";
    case "RATE_LIMITED": return "Too many tries. Please wait a while and try again.";
    case "NOT_LOGGED_IN": return "Your session expired. Please log in again.";
    case "REFERRAL_OFF":
    case "NOT_ELIGIBLE":
    case "BLOCKED":
    case "FORBIDDEN": return "Referrals are not available on your account right now.";
    default: return "We couldn't create the invite just now. Please try again.";
  }
}
