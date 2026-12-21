/**
 * Referral · server-only helpers for /api/referral/* (never imported by a client component).
 *
 * The service-role key is used for FOUR things only: the private limiter pp_rate_hit (not
 * callable by browsers), writing a per-IP block into referral_invite_attempts, (0248) writing
 * an admin's reward photo into the referral-rewards bucket after the admin check, and (0251)
 * writing a review signal (src/lib/referral/signal.ts → referral_note_signal).
 * It never reads or returns a referrer's data — that always runs AS THE USER.
 */
import { createClient, type SupabaseClient } from "@supabase/supabase-js";

/**
 * The visitor's IP as Vercel sees it. Vercel overwrites X-Forwarded-For and sets
 * x-vercel-forwarded-for itself, so neither can be faked by the browser. (Same rule as
 * PeerPath's trustedIp.)
 */
export function trustedIp(req: Request): string | null {
  const raw = req.headers.get("x-vercel-forwarded-for") ?? req.headers.get("x-real-ip") ?? req.headers.get("x-forwarded-for");
  const ip = raw?.split(",")[0]?.trim();
  return ip && ip.length <= 64 ? ip : null;
}

/** Service-role client, or null when the server is not configured (callers fail closed). */
export function serviceDb(): SupabaseClient | null {
  const url = process.env.NEXT_PUBLIC_SUPABASE_URL;
  const key = process.env.SUPABASE_SERVICE_ROLE_KEY;
  if (!url || !key) return null;
  return createClient(url, key, { auth: { persistSession: false, autoRefreshToken: false } });
}

export type Hit = "ok" | "limited" | "error";

/** One hit on the private limiter. Any failure is "error" (the route answers 503: fail closed). */
export async function rateHit(db: SupabaseClient | null, key: string, max: number, windowSec: number): Promise<Hit> {
  if (!db) return "error";
  try {
    const { data, error } = await db.rpc("pp_rate_hit", { p_key: key, p_max: max, p_window: windowSec });
    if (error) return "error";
    return data === false ? "limited" : "ok";
  } catch {
    return "error";
  }
}

/** Best-effort note of a per-IP block (never throws, never delays the answer on failure). */
export async function logRouteBlock(db: SupabaseClient | null, ip: string | null): Promise<void> {
  if (!db) return;
  try {
    await db.from("referral_invite_attempts").insert({ user_id: null, ip, code: "RATE_LIMITED", source: "route" });
  } catch {
    /* logging must never break the route */
  }
}
