/**
 * Partner re-push update (migration 0280) — shared by /api/partner/lead and the admin catch-up route.
 * Server only (service-role client).
 *
 * When Elevate sends a lead again with the same external_id, the database function partner_apply_update
 * writes the corrected name / mobile / e-mail / stream / parent details over the old ones and decides
 * whether the LOGIN mobile / e-mail may change (only for a student who never signed in, and only to a
 * value no other account holds). This file carries that decision out through the Auth admin API —
 * auth tables are never edited in SQL — and reports the result back (partner_login_result).
 */

export type RepushSource = "push" | "catchup";
export type LoginState = "change" | "changed" | "failed" | "held_signed_in" | "held_in_use";
const LOGIN_STATES: readonly string[] = ["change", "changed", "failed", "held_signed_in", "held_in_use"];

export type RepushOutcome = {
  applied: boolean;
  reason?: string;
  /** names of the fields that were (or, in a dry run, would be) written — never their values */
  fields: string[];
  login: { mobile?: LoginState; email?: LoginState };
};

/** The two things this file needs from the service-role client (kept small so tests can stand in for it). */
export type RepushAdmin = {
  rpc: (fn: string, args: Record<string, unknown>) => PromiseLike<{ data: unknown; error: { message: string } | null }>;
  auth: { admin: { updateUserById: (id: string, attrs: { phone?: string; phone_confirm?: boolean; email?: string }) => PromiseLike<{ error: { message: string } | null }> } };
};

const text = (v: unknown, max: number): string | undefined => {
  if (typeof v !== "string") return undefined;
  const t = v.trim();
  return t ? t.slice(0, max) : undefined;
};
const phone10 = (v: unknown): string | undefined => {
  const d = (typeof v === "string" || typeof v === "number" ? String(v) : "").replace(/[^0-9]/g, "");
  return d.length >= 10 ? d.slice(-10) : undefined;
};

/**
 * Parent's name / mobile from a push. Top-level `parent_name`, `parent_mobile` (or `parent_phone`) win over
 * the same keys inside `extra`. Empty or too-short values are dropped, so they never erase a stored value.
 */
export function parentFields(raw: Record<string, unknown>, extra: Record<string, unknown>): { parent_name?: string; parent_mobile?: string } {
  const out: { parent_name?: string; parent_mobile?: string } = {};
  const name = text(raw.parent_name, 120) ?? text(extra.parent_name, 120);
  const mobile = phone10(raw.parent_mobile) ?? phone10(raw.parent_phone) ?? phone10(extra.parent_mobile) ?? phone10(extra.parent_phone);
  if (name) out.parent_name = name;
  if (mobile) out.parent_mobile = mobile;
  return out;
}

type ApplyResult = RepushOutcome & { logId: string | null; loginMobile: string | null; loginEmail: string | null };

/** Read partner_apply_update()'s jsonb answer. Anything unexpected becomes a safe "not applied". */
export function readApplyResult(v: unknown): ApplyResult {
  const o = v && typeof v === "object" && !Array.isArray(v) ? (v as Record<string, unknown>) : {};
  const lg = o.login && typeof o.login === "object" && !Array.isArray(o.login) ? (o.login as Record<string, unknown>) : {};
  const login: RepushOutcome["login"] = {};
  if (typeof lg.mobile === "string" && LOGIN_STATES.includes(lg.mobile)) login.mobile = lg.mobile as LoginState;
  if (typeof lg.email === "string" && LOGIN_STATES.includes(lg.email)) login.email = lg.email as LoginState;
  const str = (x: unknown): string | null => (typeof x === "string" && x ? x : null);
  return {
    applied: o.applied === true,
    reason: typeof o.reason === "string" ? o.reason : undefined,
    fields: Array.isArray(o.fields) ? o.fields.filter((f): f is string => typeof f === "string") : [],
    login,
    logId: str(o.log_id),
    loginMobile: login.mobile === "change" ? str(o.login_mobile) : null,
    loginEmail: login.email === "change" ? str(o.login_email) : null,
  };
}

/**
 * Apply the newest push of an external_id to the lead that owns it.
 * `dryRun` only asks the database what would change; nothing is written and Auth is not called.
 */
export async function applyPartnerUpdate(
  admin: RepushAdmin, leadId: string, partnerLeadId: string, source: RepushSource, dryRun = false,
): Promise<RepushOutcome> {
  const { data, error } = await admin.rpc("partner_apply_update", {
    p_lead_id: leadId, p_partner_lead_id: partnerLeadId, p_source: source, p_dry_run: dryRun,
  });
  if (error) return { applied: false, reason: "rpc_error", fields: [], login: {} };
  const res = readApplyResult(data);
  const out: RepushOutcome = { applied: res.applied, reason: res.reason, fields: res.fields, login: { ...res.login } };
  if (dryRun || !res.applied || !res.logId) return out;

  let mobile: "changed" | "failed" | null = null;
  let email: "changed" | "failed" | null = null;
  if (res.loginMobile) {
    // same shape the intake uses when it creates the placeholder account: phone confirmed, so OTP login works
    const u = await admin.auth.admin.updateUserById(leadId, { phone: res.loginMobile, phone_confirm: true });
    mobile = u.error ? "failed" : "changed";
    out.login.mobile = mobile;
  }
  if (res.loginEmail) {
    const u = await admin.auth.admin.updateUserById(leadId, { email: res.loginEmail });
    email = u.error ? "failed" : "changed";
    out.login.email = email;
  }
  if (mobile || email) {
    await admin.rpc("partner_login_result", { p_log_id: res.logId, p_mobile: mobile, p_email: email });
  }
  return out;
}
