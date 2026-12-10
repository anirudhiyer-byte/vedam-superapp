/**
 * VSAT · email verified (Dec 2026) — after the dashboard's Account panel "Verify email" popup.
 *
 * The popup changes/confirms the login email with Supabase's email-change code. This route then copies
 * that VERIFIED login email onto the applicant's own records (profiles, lead, application) so emails go
 * to the right address. Nothing typed is trusted: the body only carries the access token; the email comes
 * from the login record and only when it is confirmed (verifiedLoginEmail). Rows are matched by the
 * user's own id only. Same token-in-body pattern as /api/vsat/me (no cookie, so no CSRF surface).
 */
import { createClient } from "@supabase/supabase-js";
import { verifiedLoginEmail } from "@/lib/vsat/email-status";

export const dynamic = "force-dynamic";
export const runtime = "nodejs";

export async function POST(req: Request) {
  const url = process.env.NEXT_PUBLIC_SUPABASE_URL, svc = process.env.SUPABASE_SERVICE_ROLE_KEY;
  if (!url || !svc) return Response.json({ ok: false, error: "not configured" }, { status: 500 });
  let b: { accessToken?: unknown };
  try { b = await req.json(); } catch { return Response.json({ ok: false, error: "bad request" }, { status: 400 }); }
  if (typeof b?.accessToken !== "string" || !b.accessToken) return Response.json({ ok: false, error: "unauthorized" }, { status: 401 });

  const admin = createClient(url, svc);
  const { data: { user } } = await admin.auth.getUser(b.accessToken);
  if (!user) return Response.json({ ok: false, error: "unauthorized" }, { status: 401 });

  const email = verifiedLoginEmail(user);
  if (!email) return Response.json({ ok: false, code: "EMAIL_NOT_VERIFIED" }, { status: 409 });

  const now = new Date().toISOString();
  const [p, l, a] = await Promise.all([
    admin.from("profiles").update({ email, email_verified: true }).eq("id", user.id),
    admin.from("lead_manager").update({ registered_email: email }).eq("lead_id", user.id),
    admin.from("application_manager").update({ registered_email: email, last_updated_date: now }).eq("lead_id", user.id),
  ]);
  if (p.error || l.error || a.error) return Response.json({ ok: false, error: "save failed" }, { status: 500 });
  return Response.json({ ok: true, email });
}
