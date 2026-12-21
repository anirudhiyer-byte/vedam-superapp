/**
 * Referral · review flag (0251) · server only.
 *
 * "Was the friend's side on the referrer's device or network?" — a hint an admin sees in the Rewards Queue before
 * approving a reward. It never blocks an invite, a discount or a payment.
 *
 * The device id is a random value in an httpOnly cookie that only our server sets and reads. It is set when someone
 * MAKES an invite, and only read on the friend's side (link open, referral price): a browser without it is, by
 * definition, not the referrer's. It is not a fingerprint: clearing cookies or another browser gives a new one.
 * The database stores the id and the IP as hashes and only ever tells an admin "same device" / "same network".
 */
import type { SupabaseClient } from "@supabase/supabase-js";

export const DEVICE_COOKIE = "vedam_dev";
const DEVICE_RE = /^[0-9a-f]{32}$/;

/** The device id this browser already carries, or null (also for a value that is not ours). */
export function deviceFromCookie(cookieHeader: string | null | undefined): string | null {
  for (const part of (cookieHeader ?? "").split(";")) {
    const i = part.indexOf("=");
    if (i < 0 || part.slice(0, i).trim() !== DEVICE_COOKIE) continue;
    const v = part.slice(i + 1).trim().toLowerCase();
    return DEVICE_RE.test(v) ? v : null;
  }
  return null;
}

/** A new random device id (128 bits, 32 hex characters). */
export function newDeviceId(): string {
  return crypto.randomUUID().replace(/-/g, "");
}

/** Set-Cookie value for the device id: one year, httpOnly, Secure, SameSite=Lax (same attributes as vedam_ref). */
export function deviceCookie(id: string): string {
  return `${DEVICE_COOKIE}=${id}; Path=/; Max-Age=31536000; HttpOnly; Secure; SameSite=Lax`;
}

export type ReviewSignal = { side: "referrer" | "friend"; ip: string | null; device: string | null } &
  ({ invite_id: string } | { token: string } | { code: string });

/**
 * Best-effort note of a review signal. Never throws and never changes what the route answers:
 * the flag is a hint for an admin, so a failure here must not cost anyone an invite or a quote.
 */
export async function noteSignal(db: SupabaseClient | null, s: ReviewSignal): Promise<void> {
  if (!db || (!s.ip && !s.device)) return;
  const p: Record<string, string> = { side: s.side };
  if ("invite_id" in s) p.invite_id = s.invite_id;
  else if ("token" in s) p.token = s.token;
  else p.code = s.code;
  if (s.ip) p.ip = s.ip;
  if (s.device) p.device = s.device;
  try {
    await db.rpc("referral_note_signal", { p });
  } catch {
    /* a review hint must never break the route */
  }
}
