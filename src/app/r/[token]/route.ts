/**
 * Referral · Phase 4 · the friend's link: one.vedam.org/r/<token>
 *
 * Checks the invite (0238 referral_link_open, service role, per-IP limit), remembers the TOKEN in an httpOnly cookie
 * (never the code), and sends the friend to the VSAT page tagged utm_source=referral. Login and the checkout prefill
 * happen there. A dead, unknown or rate-limited link goes to the same page without the cookie, so nothing about the
 * invite (or whether a token exists) is revealed. Link previews (WhatsApp etc.) are not counted as an open.
 */
import { REF_LANDING, isBot, isRefToken, openLink, refCookie } from "@/lib/referral/link";
import { rateHit, serviceDb, trustedIp } from "@/lib/referral/server";
import { deviceFromCookie, noteSignal } from "@/lib/referral/signal";

export const runtime = "nodejs";
export const dynamic = "force-dynamic";

/** Link opens per IP per 10 minutes (a family on one Wi-Fi opening a few links is fine; a token-guessing script is not). */
const OPENS_PER_IP = 30;

function go(req: Request, cookie?: string): Response {
  const res = new Response(null, { status: 303, headers: { Location: new URL(REF_LANDING, req.url).toString() } });
  res.headers.set("Cache-Control", "no-store");
  res.headers.set("Referrer-Policy", "no-referrer"); // the token never travels on as a Referer
  res.headers.set("X-Robots-Tag", "noindex, nofollow");
  if (cookie) res.headers.append("Set-Cookie", cookie);
  return res;
}

export async function GET(req: Request, ctx: { params: Promise<{ token: string }> }) {
  const { token: raw } = await ctx.params;
  if (!isRefToken(raw)) return go(req);
  const token = raw.toLowerCase();

  const db = serviceDb();
  if (!db) return go(req);
  const ip = trustedIp(req) ?? "unknown";
  if ((await rateHit(db, `ref_open:${ip}`, OPENS_PER_IP, 600)) !== "ok") return go(req);

  const bot = isBot(req.headers.get("user-agent"));
  const open = await openLink(db, token, bot);
  if (bot) return go(req); // previews never get the cookie
  // a dead link leaves any earlier cookie alone (it may belong to a newer, live invite)
  if (!open.ok) return go(req);
  // review flag (0251): which device and network opened this live link. The device cookie is only READ here (it is set
  // when someone makes an invite), so this response is unchanged. Best effort; a failure never stops the redirect.
  await noteSignal(db, { side: "friend", token, ip: ip === "unknown" ? null : ip, device: deviceFromCookie(req.headers.get("cookie")) });
  return go(req, refCookie(token, open.expiresAt));
}
