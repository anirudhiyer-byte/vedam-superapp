/**
 * Referral · invite a friend — logged-in users only.
 *
 * Who is inviting comes ONLY from the login (auth.uid() inside referral_create_invite).
 * The browser sends the friend's name and ONE contact (WhatsApp number or e-mail); nothing
 * else is forwarded. Eligibility, limits, "new friends only", the one-use coupon and the
 * expiry are decided in the database (0231 + 0232), never here.
 *
 * Order (cheap and safe first):
 *   1. CSRF: a cookie request must come from this site (Origin) → 403
 *   2. JSON only, one object, at most 2 KB → 415 / 400
 *   3. per-IP limit on the trusted Vercel IP, BEFORE the login check, so a flood of junk
 *      tokens never reaches Supabase Auth → 429 (limiter down → 503: fail closed)
 *   4. login: cookie session, or `Authorization: Bearer <token>` for API clients → 401
 *   5. only the three invite fields, strings only → 400
 *   6. referral_create_invite runs AS THE USER (its own per-user limits, checks and log)
 *
 * The answer never carries the invite link or the coupon code: those go to the friend only.
 * A logged-in user can also call referral_create_invite straight through the Supabase API
 * with their own token: same checks and per-user limits, but not this route's per-IP limit
 * (same accepted trade-off as PeerPath's pp_book).
 */
import { NextResponse } from "next/server";
import { createClient as createTokenClient } from "@supabase/supabase-js";
import { createClient as createCookieClient } from "@/lib/supabase/server";
import { bearerToken, readJsonObject, sameOrigin } from "@/lib/peerpath/book-request";
import { inviteStatus, parseInviteResult, type InviteFailCode, type InviteResult } from "@/lib/referral/invite-codes";
import { MAX_INVITE_BODY_BYTES, pickInviteFields } from "@/lib/referral/invite-request";
import { logRouteBlock, rateHit, serviceDb, trustedIp } from "@/lib/referral/server";
import { deviceCookie, deviceFromCookie, newDeviceId, noteSignal } from "@/lib/referral/signal";

export const dynamic = "force-dynamic";
export const maxDuration = 15;
export const preferredRegion = "bom1"; // same region as the Supabase database (ap-south-1, Mumbai)

/** Invite attempts per visitor IP per hour (shared Wi-Fi in a hostel or school is many students). */
const INVITES_PER_IP_PER_HOUR = 60;

const HEADERS = { "Cache-Control": "no-store, max-age=0", "X-Content-Type-Options": "nosniff" };
const answer = (res: InviteResult) => NextResponse.json(res, { status: inviteStatus(res), headers: HEADERS });
const fail = (code: InviteFailCode, status?: number) =>
  NextResponse.json({ ok: false, code }, { status: status ?? inviteStatus({ ok: false, code }), headers: HEADERS });

export async function POST(req: Request) {
  const token = bearerToken(req);
  if (!token && !sameOrigin(req)) return fail("FORBIDDEN");
  if (!(req.headers.get("content-type") ?? "").toLowerCase().includes("application/json")) return fail("INVALID", 415);
  const raw = await readJsonObject(req, MAX_INVITE_BODY_BYTES);
  if (!raw) return fail("INVALID");

  const url = process.env.NEXT_PUBLIC_SUPABASE_URL;
  const anon = process.env.NEXT_PUBLIC_SUPABASE_ANON_KEY;
  if (!url || !anon) return fail("UNAVAILABLE");

  const ip = trustedIp(req);
  const svc = serviceDb();
  if (!ip) {
    // on Vercel the header is always set, so a missing IP fails closed; local dev only otherwise
    if (process.env.VERCEL) return fail("RATE_LIMITED");
  } else {
    const hit = await rateHit(svc, `ref_invite:ip:${ip}`, INVITES_PER_IP_PER_HOUR, 3600);
    if (hit === "error") return fail("UNAVAILABLE");
    if (hit === "limited") {
      await logRouteBlock(svc, ip);
      return fail("RATE_LIMITED");
    }
  }

  const sb = token
    ? createTokenClient(url, anon, {
        auth: { persistSession: false, autoRefreshToken: false },
        global: { headers: { Authorization: `Bearer ${token}` } },
      })
    : await createCookieClient();
  const { data: auth } = token ? await sb.auth.getUser(token) : await sb.auth.getUser();
  if (!auth?.user) return fail("NOT_LOGGED_IN");

  const body = pickInviteFields(raw);
  if (!body) return fail("INVALID");

  const { data, error } = await sb.rpc("referral_create_invite", { p: body });
  if (error) {
    // never echo a database message; the code alone is enough to find it in the logs
    console.error(`[referral] referral_create_invite failed (code ${String(error.code ?? "unknown")})`);
    return fail(error.code === "42501" ? "FORBIDDEN" : "SERVER");
  }
  const result = parseInviteResult(data);
  const res = answer(result);
  if (result.ok) {
    // review flag (0251): remember which device and network made this invite. Best effort, after the invite exists;
    // a Bearer caller (no cookies) gets no device cookie and is noted by IP only.
    const had = deviceFromCookie(req.headers.get("cookie"));
    const device = had ?? (token ? null : newDeviceId());
    await noteSignal(svc, { side: "referrer", invite_id: result.inviteId, ip, device });
    if (!had && device) res.headers.append("Set-Cookie", deviceCookie(device));
  }
  return res;
}
