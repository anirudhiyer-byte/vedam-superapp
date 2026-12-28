import { createClient } from "@supabase/supabase-js";
import { sendVsatStepComms } from "@/lib/vsat/comms";
export const dynamic = "force-dynamic";
export const runtime = "nodejs";

const appId = () => "VDM-" + Math.random().toString(36).slice(2, 7).toUpperCase() + Date.now().toString(36).slice(-3).toUpperCase();

/** Create the application_manager row (applicant) on "Start application". */
export async function POST(req: Request) {
  const url = process.env.NEXT_PUBLIC_SUPABASE_URL, svc = process.env.SUPABASE_SERVICE_ROLE_KEY;
  if (!url || !svc) return Response.json({ ok: false, error: "not configured" }, { status: 500 });
  let b: { accessToken?: string; app?: Record<string, unknown> };
  try { b = await req.json(); } catch { return Response.json({ ok: false, error: "bad request" }, { status: 400 }); }
  const admin = createClient(url, svc);
  const { data: { user } } = await admin.auth.getUser(b.accessToken || "");
  if (!user) return Response.json({ ok: false, error: "unauthorized" }, { status: 401 });
  const A = b.app ?? {};
  // prof + existing are independent (both keyed by the user) — fetch together.
  // one application per lead. CRITICAL: if the applicant already exists, NEVER
  // reset their stages / created_at / attempt — a revisit to /vsat must not wipe
  // payment/application/form progress. Only refresh the contact fields that were
  // actually provided.
  const [{ data: prof }, { data: existing }] = await Promise.all([
    admin.from("profiles").select("public_id").eq("id", user.id).maybeSingle(),
    admin.from("application_manager").select("application_id").eq("lead_id", user.id).maybeSingle(),
  ]);

  if (existing?.application_id) {
    const upd: Record<string, unknown> = { last_updated_date: new Date().toISOString() };
    if (A.name) upd.registered_name = A.name;
    if (A.email) upd.registered_email = A.email;
    if (A.phone) upd.registered_mobile = A.phone;
    if (A.campusPref) upd.campus_applied = A.campusPref;
    if (A.stream) upd.class_12_stream = A.stream;
    if (A.gradYear) upd.class12_year = A.gradYear;
    if (A.state) upd.state = A.state;
    if (A.city) upd.city = A.city;
    const { error } = await admin.from("application_manager").update(upd).eq("application_id", existing.application_id);
    if (error) return Response.json({ ok: false, error: error.message }, { status: 500 });
    return Response.json({ ok: true, application_id: existing.application_id, existing: true });
  }

  // brand-new applicant → insert with the initial stages
  const application_id = appId();
  const row = {
    application_id,
    lead_id: user.id,
    application_no: prof?.public_id ?? null,
    registered_name: A.name ?? null, registered_email: A.email ?? null, registered_mobile: A.phone ?? null,
    campus_applied: A.campusPref ?? null,
    class_12_stream: A.stream ?? null,
    class12_year: A.gradYear ?? null,
    state: A.state ?? null, city: A.city ?? null,
    form_name: "VSAT Application",
    form_stage_1: "form_initiated",
    payment_stage_1: "payment_not_initiated",
    application_stage_1: "payment_not_initiated",
    current_attempt: 1,
    created_at: new Date().toISOString(),
  };
  const { error } = await admin.from("application_manager").insert(row);
  if (error) return Response.json({ ok: false, error: error.message }, { status: 500 });
  // These follow-ups are independent of each other — run them together instead of serially.
  const [, , , { data: fflags }, { data: paid, error: paidErr }] = await Promise.all([
    // School Connect leads can pay before they apply: only a lead that has not moved on yet becomes
    // "unpaid", so a paid (or later) stage is never set back. One conditional update, so no race.
    admin.from("lead_manager").update({ lead_stage: "applicant_unpaid" }).eq("lead_id", user.id).eq("lead_stage", "lead"),
    admin.from("lead_manager").update({ application_submitted: true }).eq("lead_id", user.id),
    admin.from("crm_activity_log").insert({ entity_type: "application", application_id, lead_id: user.id, action: "stage_change", stage_type: "application", to_value: "applicant", actor: "applicant", path: "/apply" }),
    // stage comm fee (early-bird amount). Fires once, best-effort.
    admin.from("app_flags").select("key, value").in("key", ["vsat_fee", "vsat_discount_24h"]),
    admin.from("vsat_payments").select("lead_id").eq("lead_id", user.id).maybeSingle(),
  ]);
  // The message below asks for the fee: skip it when the fee is paid, or when we could not check.
  if (paid || paidErr) return Response.json({ ok: true, application_id });
  const fee = Number(fflags?.find((f) => f.key === "vsat_fee")?.value ?? 1000);
  const disc = Number(fflags?.find((f) => f.key === "vsat_discount_24h")?.value ?? 200);
  await sendVsatStepComms("application_started", { leadId: user.id, name: (A.name as string) ?? null, email: (A.email as string) ?? null, phone: (A.phone as string) ?? null, amount: Math.max(0, fee - disc) });
  return Response.json({ ok: true, application_id });
}
