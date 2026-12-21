/**
 * Referral · Phase 5 · cron (every 5 minutes on production, vercel.json): send the queued "your friend paid"
 * notices (0239 referral_notify_claim / referral_notify_done) and retry failures. On staging Vercel runs no crons:
 * call it by hand with the Preview CRON_SECRET (docs/referral/README.md). Nothing is sent unless
 * app_flags.referral_send is 'test' or 'live'. Fails closed without CRON_SECRET.
 */
import { NextResponse } from "next/server";
import { serviceDb } from "@/lib/referral/server";
import { sendReferralNotices } from "@/lib/referral/notify";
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
    const out = await sendReferralNotices(db, { site: siteBase(), limit: 50 });
    return NextResponse.json({ ok: true, ...out });
  } catch (e) {
    return NextResponse.json({ ok: false, error: String(e).slice(0, 200) }, { status: 500 });
  }
}
