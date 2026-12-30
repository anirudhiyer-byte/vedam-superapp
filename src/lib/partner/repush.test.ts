import { describe, expect, it } from "vitest";
import { applyPartnerUpdate, parentFields, readApplyResult, type RepushAdmin } from "./repush";

describe("parentFields (parent's name / mobile from a push)", () => {
  it("reads the top-level fields", () => {
    expect(parentFields({ parent_name: " Asha Rao ", parent_mobile: "9888099001" }, {})).toEqual({ parent_name: "Asha Rao", parent_mobile: "9888099001" });
  });
  it("accepts parent_phone, +91 / spaces / dashes, and a number", () => {
    expect(parentFields({ parent_phone: "+91 98880-99002" }, {})).toEqual({ parent_mobile: "9888099002" });
    expect(parentFields({ parent_mobile: 9888099003 }, {})).toEqual({ parent_mobile: "9888099003" });
  });
  it("falls back to the same keys inside extra; the top level wins", () => {
    expect(parentFields({}, { parent_name: "From Extra", parent_phone: "9888099004" })).toEqual({ parent_name: "From Extra", parent_mobile: "9888099004" });
    expect(parentFields({ parent_name: "Top" }, { parent_name: "Extra", parent_mobile: "9888099005" })).toEqual({ parent_name: "Top", parent_mobile: "9888099005" });
  });
  it("drops empty, too-short or non-text values (the stored value is then left alone)", () => {
    expect(parentFields({ parent_name: "   ", parent_mobile: "12345" }, {})).toEqual({});
    expect(parentFields({ parent_name: 42, parent_mobile: { a: 1 } }, { parent_name: null, parent_mobile: [] })).toEqual({});
  });
  it("cuts a very long name to 120 characters", () => {
    expect(parentFields({ parent_name: "x".repeat(300) }, {}).parent_name).toHaveLength(120);
  });
});

describe("readApplyResult (answer of partner_apply_update)", () => {
  it("reads an applied update", () => {
    expect(readApplyResult({ applied: true, log_id: "L1", fields: ["name", "mobile"], login: { mobile: "change", email: "held_in_use" }, login_mobile: "+919888000002", login_email: null }))
      .toEqual({ applied: true, reason: undefined, fields: ["name", "mobile"], login: { mobile: "change", email: "held_in_use" }, logId: "L1", loginMobile: "+919888000002", loginEmail: null });
  });
  it("reads a refusal", () => {
    expect(readApplyResult({ applied: false, reason: "first_push" })).toEqual({ applied: false, reason: "first_push", fields: [], login: {}, logId: null, loginMobile: null, loginEmail: null });
  });
  it("anything unexpected is a safe 'not applied' (no login change is ever read from it)", () => {
    for (const v of [null, undefined, "x", 3, [], { applied: "yes", login_mobile: 5, fields: "name", login: { mobile: "delete everything" } }]) {
      const r = readApplyResult(v);
      expect(r.applied).toBe(false);
      expect(r.loginMobile).toBeNull();
      expect(r.fields).toEqual([]);
      expect(r.login).toEqual({});
    }
  });
});

/** A stand-in for the service-role client: records every call, answers from the given script. */
function fakeAdmin(apply: unknown, opts: { rpcError?: boolean; phoneFails?: boolean; emailFails?: boolean } = {}) {
  const calls: { kind: string; args: unknown }[] = [];
  const admin: RepushAdmin = {
    rpc: async (fn, args) => {
      calls.push({ kind: fn, args });
      if (fn === "partner_apply_update") return opts.rpcError ? { data: null, error: { message: "boom" } } : { data: apply, error: null };
      return { data: { ok: true }, error: null };
    },
    auth: { admin: { updateUserById: async (id, attrs) => {
      calls.push({ kind: "auth", args: { id, ...attrs } });
      const fail = ("phone" in attrs && opts.phoneFails) || ("email" in attrs && opts.emailFails);
      return { error: fail ? { message: "taken" } : null };
    } } },
  };
  return { admin, calls };
}

describe("applyPartnerUpdate (database decides, the Auth admin API changes the login)", () => {
  const planned = { applied: true, log_id: "L1", fields: ["mobile"], login: { mobile: "change", email: "change" }, login_mobile: "+919888000002", login_email: "new@example.invalid" };

  it("changes the login mobile and e-mail, then reports both", async () => {
    const { admin, calls } = fakeAdmin(planned);
    const out = await applyPartnerUpdate(admin, "U1", "P1", "push");
    expect(out).toEqual({ applied: true, reason: undefined, fields: ["mobile"], login: { mobile: "changed", email: "changed" } });
    expect(calls).toEqual([
      { kind: "partner_apply_update", args: { p_lead_id: "U1", p_partner_lead_id: "P1", p_source: "push", p_dry_run: false } },
      { kind: "auth", args: { id: "U1", phone: "+919888000002", phone_confirm: true } },
      { kind: "auth", args: { id: "U1", email: "new@example.invalid" } },
      { kind: "partner_login_result", args: { p_log_id: "L1", p_mobile: "changed", p_email: "changed" } },
    ]);
  });
  it("a failed login change is reported as failed; the other one still goes through", async () => {
    const { admin, calls } = fakeAdmin(planned, { phoneFails: true });
    const out = await applyPartnerUpdate(admin, "U1", "P1", "catchup");
    expect(out.login).toEqual({ mobile: "failed", email: "changed" });
    expect(calls.at(-1)).toEqual({ kind: "partner_login_result", args: { p_log_id: "L1", p_mobile: "failed", p_email: "changed" } });
  });
  it("held logins: nothing is sent to Auth", async () => {
    const { admin, calls } = fakeAdmin({ applied: true, log_id: "L2", fields: ["mobile", "name"], login: { mobile: "held_signed_in" }, login_mobile: null, login_email: null });
    const out = await applyPartnerUpdate(admin, "U1", "P1", "push");
    expect(out).toEqual({ applied: true, reason: undefined, fields: ["mobile", "name"], login: { mobile: "held_signed_in" } });
    expect(calls.map((c) => c.kind)).toEqual(["partner_apply_update"]);
  });
  it("dry run: asks the database only, never touches Auth even if a change is planned", async () => {
    const { admin, calls } = fakeAdmin({ ...planned, applied: false, dry_run: true });
    const out = await applyPartnerUpdate(admin, "U1", "P1", "catchup", true);
    expect(out.applied).toBe(false);
    expect(out.login).toEqual({ mobile: "change", email: "change" });
    expect(calls).toEqual([{ kind: "partner_apply_update", args: { p_lead_id: "U1", p_partner_lead_id: "P1", p_source: "catchup", p_dry_run: true } }]);
  });
  it("not applied (first push, no change …): nothing else happens", async () => {
    const { admin, calls } = fakeAdmin({ applied: false, reason: "first_push" });
    expect(await applyPartnerUpdate(admin, "U1", "P1", "push")).toEqual({ applied: false, reason: "first_push", fields: [], login: {} });
    expect(calls).toHaveLength(1);
  });
  it("a planned change without a log id is not carried out", async () => {
    const { admin, calls } = fakeAdmin({ ...planned, log_id: null });
    await applyPartnerUpdate(admin, "U1", "P1", "push");
    expect(calls.map((c) => c.kind)).toEqual(["partner_apply_update"]);
  });
  it("database error → not applied, reason rpc_error", async () => {
    const { admin, calls } = fakeAdmin(planned, { rpcError: true });
    expect(await applyPartnerUpdate(admin, "U1", "P1", "push")).toEqual({ applied: false, reason: "rpc_error", fields: [], login: {} });
    expect(calls).toHaveLength(1);
  });
});
