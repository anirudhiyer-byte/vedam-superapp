import { createClient } from "@supabase/supabase-js";
import { deliverEmail } from "@/lib/email/deliver";
import { campaignShell, type EmailTemplate } from "@/lib/email/templates";
import { renderEmailTemplateHtml, type EmailTpl } from "@/lib/email/render";
import { applyFields, checkTemplate, fillText, missingFor, type MergeFieldKey, type MergeValues } from "@/lib/email/merge-fields";

export const runtime = "nodejs";

type Recip = string | { email?: unknown; application_id?: unknown };
type Merge = { email: string; match: string; application_id: string | null; values: MergeValues };

/**
 * Admin-only batch campaign send to a list of recipients (max 40 per call).
 *
 * Personal fields (0202): a template may contain {{name}}, {{vps}}, … (see src/lib/email/merge-fields.ts). The values
 * are looked up per recipient in the database (`comms_merge_fields`, called as the signed-in admin) — never taken
 * from the request. A recipient missing any used field is skipped and listed; an unknown {{field}} refuses the whole
 * call. `dryRun: true` sends nothing and returns each recipient's check (used by the preview and the pre-send check).
 * Recipients are emails, or { email, application_id } from VSAT Applications (the database checks they belong together).
 */
export async function POST(req: Request) {
  try {
    const { subject, body, recipients, template, accessToken, templateId, kind, refName, campaignId, dryRun } = (await req.json()) as {
      subject: string; body: string; recipients: Recip[]; template?: EmailTemplate; accessToken?: string; templateId?: string; kind?: string; refName?: string; campaignId?: string; dryRun?: boolean;
    };
    if (!Array.isArray(recipients) || recipients.length === 0 || (!dryRun && (!subject || !body)))
      return Response.json({ ok: false, error: "Missing subject, body, or recipients" }, { status: 400 });
    if (recipients.length > 40)
      return Response.json({ ok: false, error: "Batch too large (max 40 per request)" }, { status: 400 });
    const list = recipients
      .map((r) => typeof r === "string"
        ? { email: r.trim(), application_id: null as string | null }
        : { email: String(r?.email ?? "").trim(), application_id: typeof r?.application_id === "string" && r.application_id.trim() ? r.application_id.trim() : null })
      .filter((r) => r.email);
    if (list.length === 0) return Response.json({ ok: false, error: "Missing subject, body, or recipients" }, { status: 400 });

    // Gate: only a signed-in admin may send a campaign (RBAC via is_admin()).
    const url = process.env.NEXT_PUBLIC_SUPABASE_URL;
    const anon = process.env.NEXT_PUBLIC_SUPABASE_ANON_KEY;
    if (!url || !anon || !accessToken) return Response.json({ ok: false, error: "Not authorized" }, { status: 401 });
    const supa = createClient(url, anon, { global: { headers: { Authorization: `Bearer ${accessToken}` } } });
    const { data: u, error: uerr } = await supa.auth.getUser(accessToken);
    if (uerr || !u?.user) return Response.json({ ok: false, error: "Invalid session" }, { status: 401 });
    const { data: isAdmin } = await supa.rpc("is_admin");
    if (!isAdmin) return Response.json({ ok: false, error: "Admins only" }, { status: 403 });

    let tpl: (EmailTpl & { bg_color?: string }) | null = null;
    if (templateId) {
      const svcU = process.env.NEXT_PUBLIC_SUPABASE_URL!, svcK = process.env.SUPABASE_SERVICE_ROLE_KEY;
      const svcC = svcK ? createClient(svcU, svcK) : supa;
      const { data } = await svcC.from("email_templates").select("subject, message, template_style, image, buttons, bg_color").eq("id", templateId).maybeSingle();
      tpl = (data as (EmailTpl & { bg_color?: string }) | null) ?? null;
    }
    const sendSubject = (tpl?.subject || subject || "").trim();

    // personal fields: which ones this email uses; an unknown {{field}} stops the whole call
    const { fields, unknown } = checkTemplate(tpl ? { ...tpl, subject: sendSubject } : { subject: sendSubject, message: body });
    if (unknown.length)
      return Response.json({ ok: false, code: "UNKNOWN_FIELDS", unknown, error: `Unknown field${unknown.length === 1 ? "" : "s"} in the template: ${unknown.map((k) => `{{${k}}}`).join(", ")}` }, { status: 400 });

    let merged: Merge[] = [];
    if (fields.length) {
      const { data, error } = await supa.rpc("comms_merge_fields", { p: { recipients: list.map((r) => (r.application_id ? r : { email: r.email })) } });
      if (error) {
        // never echo the database message; FORBIDDEN is the only one the screen needs to tell apart
        if (/FORBIDDEN/.test(error.message || "")) return Response.json({ ok: false, error: "Admins only" }, { status: 403 });
        console.error("[send-campaign] comms_merge_fields failed:", error.message);
        return Response.json({ ok: false, error: "Couldn't load the personal fields. Try again." }, { status: 500 });
      }
      merged = (Array.isArray(data) ? data : []) as Merge[];
      if (merged.length !== list.length) return Response.json({ ok: false, error: "Couldn't load the personal fields." }, { status: 500 });
    }
    const pick = (v: MergeValues) => Object.fromEntries(fields.map((k) => [k, v?.[k] ?? null])) as Partial<Record<MergeFieldKey, string | null>>;

    if (dryRun) {
      return Response.json({ ok: true, fields, results: fields.length
        ? list.map((r, i) => ({ email: r.email, match: merged[i]?.match ?? "none", missing: missingFor(fields, merged[i]?.values), values: pick(merged[i]?.values ?? {}) }))
        : [] });
    }

    const render = (vals?: MergeValues): { html: string; subject: string } => {
      if (tpl) {
        const t = vals ? applyFields({ ...tpl, subject: sendSubject }, vals) : { ...tpl, subject: sendSubject };
        return { html: renderEmailTemplateHtml(t), subject: t.subject || "Vedam" };
      }
      return vals
        ? { html: campaignShell(fillText(body, vals, "html"), template), subject: fillText(sendSubject, vals, "plain") || "Vedam" }
        : { html: campaignShell(body, template), subject: sendSubject || "Vedam" };
    };
    const same = fields.length ? null : render();

    let sent = 0;
    const failures: { to: string; error: string }[] = [];
    const skipped: { to: string; missing: MergeFieldKey[] }[] = [];
    for (let i = 0; i < list.length; i++) {
      const addr = list[i].email;
      let mail = same;
      if (!mail) {
        const missing = missingFor(fields, merged[i]?.values);
        if (missing.length) { skipped.push({ to: addr, missing }); continue; }
        mail = render(merged[i].values);
      }
      const r = await deliverEmail({ to: addr, subject: mail.subject, html: mail.html, kind: kind || "campaign", refName: refName || sendSubject, campaignId: campaignId || null });
      if (r.ok) sent++;
      else failures.push({ to: addr, error: r.error || "failed" });
    }
    try { await supa.rpc("log_email_sends", { p_n: sent, p_kind: "campaign", p_event: null }); } catch { /* ignore */ }
    return Response.json({ ok: true, sent, failed: failures.length, failures, skipped: skipped.length, skippedList: skipped });
  } catch (e) {
    return Response.json({ ok: false, error: String((e as Error)?.message || e) }, { status: 500 });
  }
}
