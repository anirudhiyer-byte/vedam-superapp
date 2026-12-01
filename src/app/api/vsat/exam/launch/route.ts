/**
 * VSAT exam · launch — returns the Wheebox URL to open for this logged-in
 * applicant's MOCK or main VSAT test.
 *
 * Who is launching comes ONLY from the login (auth.uid()). The browser sends just
 * { kind: "mock" | "exam" }; name/email/test-id/window are read from the database.
 *
 * Flow (server-side, service role, Wheebox creds from env):
 *   login → load application + eligibility → resolve test id + window
 *   → register on Wheebox (once) → assign the test for the window
 *   → get the test link → (if the link needs a login) authenticate + verify token
 *   → return the launchable URL.
 *
 * The sandbox cannot egress to wheebox.com, so the Wheebox calls only succeed from
 * a deployed environment; here they return a WHEEBOX_* error code the UI surfaces.
 */
import { NextResponse } from "next/server";
import { createClient as createTokenClient } from "@supabase/supabase-js";
import { createClient as createCookieClient } from "@/lib/supabase/server";
import { adminDb } from "@/lib/peerpath/meet-sync";
import { bearerToken, sameOrigin, readJsonObject } from "@/lib/peerpath/book-request";
import { wheeboxCreds } from "@/lib/wheebox/crypto";
import { registerCandidate, assignTest, getTestLink, authenticate, verifyTokenUrl, toWheeboxDate, type RegisterInput } from "@/lib/wheebox/api";
import { extractLaunchUrl, extractAuthToken, isWheeboxOk } from "@/lib/wheebox/exam";
import { wheeboxName } from "@/lib/wheebox/name";
import { formSubmitted } from "@/lib/vsat/form-missing";

export const dynamic = "force-dynamic";
export const maxDuration = 30;
export const preferredRegion = "bom1";

const json = (body: unknown, status = 200) => NextResponse.json(body, { status });

/** A generous mock window: openable now, valid for 2 days. */
const MOCK_WINDOW_MS = 2 * 24 * 3600 * 1000;

export async function POST(req: Request) {
  const token = bearerToken(req);
  if (!token && !sameOrigin(req)) return json({ ok: false, code: "FORBIDDEN" }, 403);
  const raw = (await readJsonObject(req)) ?? {};
  const kind = raw.kind === "mock" ? "mock" : raw.kind === "exam" ? "exam" : null;
  if (!kind) return json({ ok: false, code: "INVALID" }, 400);

  // ── who ──────────────────────────────────────────────────────────────────
  const sb = token
    ? createTokenClient(process.env.NEXT_PUBLIC_SUPABASE_URL!, process.env.NEXT_PUBLIC_SUPABASE_ANON_KEY!, {
        auth: { persistSession: false, autoRefreshToken: false },
        global: { headers: { Authorization: `Bearer ${token}` } },
      })
    : await createCookieClient();
  const { data: authData } = token ? await sb.auth.getUser(token) : await sb.auth.getUser();
  const user = authData?.user;
  if (!user) return json({ ok: false, code: "NOT_LOGGED_IN" }, 401);
  const isAdminEmail = (user.email ?? "").toLowerCase().endsWith("@vedam.org") && !!user.email_confirmed_at;

  // admin = confirmed @vedam.org OR is_admin(); admins bypass the paid gate, the on/off flags,
  // the once-only mock limit and the exam date window (they can open either test anytime).
  let isAdmin = isAdminEmail;
  if (!isAdmin) { const { data } = await sb.rpc("is_admin"); isAdmin = !!data; }

  const creds = wheeboxCreds();
  if (!creds) return json({ ok: false, code: "WHEEBOX_NOT_CONFIGURED" }, 503);

  const admin = adminDb();

  // student-facing master switches (admins bypass). Default: mock off, exam on.
  const { data: flagRows } = await admin.from("app_flags").select("key, value").in("key", ["vsat_mock_enabled", "vsat_exam_enabled"]);
  const flagOn = (k: string, dflt: boolean) => {
    const v = (flagRows as { key: string; value: string }[] | null)?.find((r) => r.key === k)?.value;
    return v == null ? dflt : v === "on";
  };

  // ── application + eligibility ──────────────────────────────────────────────
  const { data: app } = await admin
    .from("application_manager")
    .select("application_id, registered_name, registered_email, gender, state, city, country, wheebox_login_id, wheebox_registered, exam_date_id, application_stage_1, mock_given, mock_assigned, form_status, form_submitted:form_data->_meta->>submitted")
    .eq("lead_id", user.id)
    .maybeSingle();
  if (!app?.application_id) return json({ ok: false, code: "NOT_AN_APPLICANT" }, 403);

  if (!isAdmin) {
    const { data: paid } = await admin.from("vsat_payments").select("lead_id").eq("lead_id", user.id).maybeSingle();
    if (!paid) return json({ ok: false, code: "NOT_PAID" }, 403);
  }

  // ── settings (mock test id + OSR) ──────────────────────────────────────────
  const { data: settings } = await admin.from("vsat_exam_settings").select("mock_test_id, osr_format").eq("id", 1).maybeSingle();
  const osr = (settings?.osr_format || "o").toString();

  // ── resolve test id + window ───────────────────────────────────────────────
  let testId: string;
  let startAt: string;
  let endAt: string;
  if (kind === "mock") {
    if (!isAdmin && !flagOn("vsat_mock_enabled", false)) return json({ ok: false, code: "MOCK_DISABLED" }, 409);
    // Lock only once a real result is in (mock_given). Before that a student may still re-enter —
    // we can't tell "finished" from "launched then bailed" without the Wheebox callback, so an
    // abandoner must be able to resume. (Wheebox itself blocks re-attempt after submission.)
    if (!isAdmin && app.mock_given === true) return json({ ok: false, code: "MOCK_ALREADY_DONE" }, 409);
    if (!settings?.mock_test_id) return json({ ok: false, code: "MOCK_NOT_CONFIGURED" }, 409);
    testId = String(settings.mock_test_id);
    const now = Date.now();
    startAt = new Date(now - 2 * 60 * 1000).toISOString();
    endAt = new Date(now + MOCK_WINDOW_MS).toISOString();
  } else {
    if (!isAdmin && !flagOn("vsat_exam_enabled", true)) return json({ ok: false, code: "EXAM_DISABLED" }, 409);
    if (app.application_stage_1 !== "slot_selected" || !app.exam_date_id) return json({ ok: false, code: "NO_SLOT" }, 409);
    const { data: date } = await admin
      .from("vsat_exam_dates")
      .select("wheebox_test_id, start_at, end_at, clickable_lead_minutes, enabled")
      .eq("id", app.exam_date_id)
      .maybeSingle();
    if (!date?.wheebox_test_id) return json({ ok: false, code: "DATE_UNAVAILABLE" }, 409);
    const now = Date.now();
    const openFrom = new Date(date.start_at).getTime() - (date.clickable_lead_minutes ?? 15) * 60 * 1000;
    const closeAt = new Date(date.end_at).getTime();
    // admins can open the real exam anytime; students only inside the window
    if (!isAdmin && now < openFrom) return json({ ok: false, code: "NOT_IN_WINDOW" }, 409);
    if (!isAdmin && now > closeAt) return json({ ok: false, code: "WINDOW_CLOSED" }, 409);
    // the application form must be submitted before the main VSAT (admins skip it; the mock doesn't need it)
    if (!isAdmin && !formSubmitted(app)) return json({ ok: false, code: "FORM_INCOMPLETE" }, 409);
    testId = String(date.wheebox_test_id);
    startAt = new Date(date.start_at).toISOString();
    endAt = new Date(date.end_at).toISOString();
  }

  const loginId = app.wheebox_login_id || app.application_id;

  try {
    // ── register once ────────────────────────────────────────────────────────
    if (!app.wheebox_registered) {
      // Letters and spaces only — Wheebox rejects digits in names (lib/wheebox/name). Our record keeps the typed name.
      const { firstName, lastName } = wheeboxName(app.registered_name);
      const input: RegisterInput = {
        loginId,
        firstName,
        lastName,
        emailId: app.registered_email || undefined,
        state: app.state || undefined,
        city: app.city || undefined,
        country: app.country || "India",
        gender: app.gender || undefined,
        regNO: app.application_id,
      };
      const reg = await registerCandidate(input, creds);
      // NOTE: raw Wheebox payloads can carry internal tokens/ids — only ever echo `detail` to an admin.
      if (!isWheeboxOk(reg)) return json({ ok: false, code: "WHEEBOX_REGISTER_FAILED", ...(isAdmin ? { detail: reg } : {}) }, 502);
      await admin.from("application_manager").update({ wheebox_login_id: loginId, wheebox_registered: true }).eq("lead_id", user.id);
    }

    // ── assign the test for its window ─────────────────────────────────────────
    const assignRes = await assignTest(loginId, { [testId]: { startDate: toWheeboxDate(startAt), endDate: toWheeboxDate(endAt) } }, creds);
    if (!isWheeboxOk(assignRes)) return json({ ok: false, code: "WHEEBOX_ASSIGN_FAILED", ...(isAdmin ? { detail: assignRes } : {}) }, 502);
    await admin
      .from("application_manager")
      // record the mock launch day separately from the real exam date — it's the Wheebox
      // result-date anchor for the mock bulk pull (latest launch wins).
      .update(kind === "mock" ? { mock_assigned: true, mock_launched_at: new Date().toISOString() } : { exam_assigned: true })
      .eq("lead_id", user.id);

    // ── get the launch link ────────────────────────────────────────────────────
    const linkRes = await getTestLink(testId, loginId, osr, creds);
    let url = extractLaunchUrl(linkRes);

    // ── if the link needs a login, authenticate + verify token ─────────────────
    if (!url) {
      const t = extractAuthToken(linkRes);
      if (t) {
        const authRes = await authenticate(loginId, t, creds);
        const vt = extractAuthToken(authRes) ?? t;
        url = verifyTokenUrl(creds, vt);
      }
    }
    if (!url) return json({ ok: false, code: "WHEEBOX_NO_LINK", ...(isAdmin ? { detail: linkRes } : {}) }, 502);

    return json({ ok: true, url });
  } catch (e) {
    const msg = e instanceof Error ? e.message : "WHEEBOX_ERROR";
    return json({ ok: false, code: msg === "WHEEBOX_NOT_CONFIGURED" ? msg : "WHEEBOX_ERROR" }, 502);
  }
}
