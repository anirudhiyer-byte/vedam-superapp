/**
 * Talk to your Counsellor · reminder after 24 hours — the student's own waiting request only (migration 0261).
 * Same pattern and checks as ../request/route.ts; the database (ctc_send_reminder) decides whether 24 hours have
 * passed since the request or the last reminder (TOO_SOON otherwise) and keeps the reminder on the same request.
 * Below: the original notes of the request route, which apply here too.
 *
 * Who is asking comes ONLY from the login (auth.uid() inside ctc_request_callback). The browser sends the
 * question and where it came from (vedam_one / vedam_org); nothing else is forwarded. Name / phone / email
 * are read from the database when the admin list is built, never from this request.
 *
 * Order: CSRF (cookie requests) → JSON → per-IP limit → login → ctc_request_callback (as the user) → answer.
 * The database does the rest: request shape, 10–500 characters, must already be a lead, one waiting
 * request per student, 5 tries an hour per student.
 *
 * Same pattern as /api/peerpath/book. A logged-in user can also call ctc_request_callback straight through the
 * Supabase API with their own token: same checks, only this route's per-IP limit is skipped.
 */
import { NextResponse } from "next/server";
import { createClient as createTokenClient } from "@supabase/supabase-js";
import { createClient as createCookieClient } from "@/lib/supabase/server";
import { adminDb, allowIp, trustedIp } from "@/lib/peerpath/meet-sync";
import { bearerToken, readJsonObject, sameOrigin } from "@/lib/peerpath/book-request";
import { REMINDER_FIELDS, parseCode, pickRequestFields } from "@/lib/counsellor/request";

export const dynamic = "force-dynamic";
export const maxDuration = 15;
export const preferredRegion = "bom1"; // same region as the Supabase database (ap-south-1, Mumbai)

/** Requests per visitor IP per hour (a school or hostel Wi-Fi is many students). */
const REQUESTS_PER_IP_PER_HOUR = 60;

const HEADERS = { "Cache-Control": "no-store, max-age=0", "X-Content-Type-Options": "nosniff" };
const json = (body: unknown, status = 200) => NextResponse.json(body, { status, headers: HEADERS });
/** HTTP status for a database answer: limits → 429, no login → 401, everything else is a normal 200 answer. */
const statusFor = (code: string) => (code === "RATE_LIMITED" ? 429 : code === "NOT_LOGGED_IN" ? 401 : 200);

export async function POST(req: Request) {
  const token = bearerToken(req);
  if (!token && !sameOrigin(req)) return json({ ok: false, code: "FORBIDDEN" }, 403);
  if (!(req.headers.get("content-type") ?? "").toLowerCase().includes("application/json")) {
    return json({ ok: false, code: "BAD_REQUEST" }, 415);
  }
  const raw = await readJsonObject(req, 4096);
  if (!raw) return json({ ok: false, code: "BAD_REQUEST" }, 400);

  // per-IP limit BEFORE the login check, so a flood of junk tokens never reaches Supabase Auth
  const ip = trustedIp(req);
  if (!(await allowIp(adminDb(ip), "ctc_reminder", ip, REQUESTS_PER_IP_PER_HOUR, 3600))) {
    return json({ ok: false, code: "RATE_LIMITED" }, 429);
  }

  const sb = token
    ? createTokenClient(process.env.NEXT_PUBLIC_SUPABASE_URL!, process.env.NEXT_PUBLIC_SUPABASE_ANON_KEY!, {
        auth: { persistSession: false, autoRefreshToken: false },
        global: { headers: { Authorization: `Bearer ${token}` } },
      })
    : await createCookieClient();
  const { data: auth } = token ? await sb.auth.getUser(token) : await sb.auth.getUser();
  if (!auth?.user) return json({ ok: false, code: "NOT_LOGGED_IN" }, 401);

  const { data, error } = await sb.rpc("ctc_send_reminder", { p: pickRequestFields(raw, REMINDER_FIELDS) });
  if (error) {
    console.error(`[ctc] ctc_send_reminder failed (code ${String(error.code ?? "unknown")})`);
    return json({ ok: false, code: error.code === "42501" ? "FORBIDDEN" : "SERVER" }, error.code === "42501" ? 403 : 500);
  }
  const code = parseCode(data);
  if (code === "SERVER") return json({ ok: false, code }, 500);
  // only the code (and for a waiting request its time) goes back; never the raw database answer
  const d = data as Record<string, unknown>;
  return json({ ok: code === "OK", code, reminder_at: typeof d.reminder_at === "string" ? d.reminder_at : null }, statusFor(code));
}
