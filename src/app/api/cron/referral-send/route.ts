/**
 * Referral · Phase 3 · cron (every 5 minutes, vercel.json): send queued invites and retry failures.
 * The invite route does not send by itself: its service-role key stays limited to the limiter and the attempt
 * log (0232). So a friend gets the message within about 5 minutes. Nothing is sent unless
 * app_flags.referral_send is 'test' or 'live' (0235).
 * Fails closed without CRON_SECRET.
 */
import { NextResponse } from "next/server";
import { serviceDb } from "@/lib/referral/server";
import { sendReferralInvites } from "@/lib/referral/send";
import { siteBase } from "@/lib/referral/constants";

export const dynamic = "force-dynamic";
export const maxDuration = 300;
export const preferredRegion = "bom1";

export async function GET(req: Request) {
  if (!process.env.CRON_SECRET || req.headers.get("authorization") !== `Bearer ${process.env.CRON_SECRET}`) {
    return new Response("unauthorized", { status: 401 });
  }
  const db = serviceDb();
  if (!db) return NextResponse.json({ ok: false, error: "not_configured" }, { status: 500 });
  try {
    const out = await sendReferralInvites(db, { site: siteBase(), limit: 50 });
    return NextResponse.json({ ok: true, ...out });
  } catch (e) {
    return NextResponse.json({ ok: false, error: String(e).slice(0, 200) }, { status: 500 });
  }
}
