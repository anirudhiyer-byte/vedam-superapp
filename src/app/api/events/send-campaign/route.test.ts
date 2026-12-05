import { beforeEach, describe, expect, it, vi } from "vitest";

const m = vi.hoisted(() => ({ getUser: vi.fn(), rpc: vi.fn(), tpl: vi.fn(), deliver: vi.fn() }));

vi.mock("@supabase/supabase-js", () => ({
  createClient: () => ({
    auth: { getUser: m.getUser },
    rpc: m.rpc,
    from: () => ({ select: () => ({ eq: () => ({ maybeSingle: m.tpl }) }) }),
  }),
}));
vi.mock("@/lib/email/deliver", () => ({ deliverEmail: m.deliver }));

import { POST } from "./route";

const req = (body: unknown) => new Request("https://staging.example/api/events/send-campaign", { method: "POST", body: JSON.stringify(body), headers: { "content-type": "application/json" } });
const base = { subject: "x", body: "x", accessToken: "t", templateId: "tpl-1" };
const merged = (email: string, values: Record<string, string | null>, match = "application") => ({ email, match, application_id: "VDM-1", values });

let rpcMerge: unknown;
beforeEach(() => {
  vi.clearAllMocks();
  process.env.NEXT_PUBLIC_SUPABASE_URL = "https://placeholder.supabase.co";
  process.env.NEXT_PUBLIC_SUPABASE_ANON_KEY = "placeholder-anon";
  process.env.SUPABASE_SERVICE_ROLE_KEY = "placeholder-not-a-key";
  m.getUser.mockResolvedValue({ data: { user: { id: "admin-1" } }, error: null });
  rpcMerge = { data: [], error: null };
  m.rpc.mockImplementation(async (fn: string) => (fn === "is_admin" ? { data: true } : fn === "comms_merge_fields" ? rpcMerge : { data: null }));
  m.tpl.mockResolvedValue({ data: { subject: "Your VSAT, {{first_name}}", message: "Hey {{name}}, VPS: {{VPS}}", template_style: "brand", image: null, buttons: [] } });
  m.deliver.mockResolvedValue({ ok: true });
});

describe("POST /api/events/send-campaign — personal fields (0202)", () => {
  it("fills each recipient's own values (from the database lookup) into subject and body", async () => {
    rpcMerge = { data: [merged("a@x.in", { name: "Riya Sharma", first_name: "Riya", vps: "7.85" }), merged("b@x.in", { name: "Dev Patel", first_name: "Dev", vps: "6.10" })], error: null };
    const res = await POST(req({ ...base, recipients: [{ email: "a@x.in", application_id: "VDM-A" }, "b@x.in"] }));
    const j = await res.json();
    expect(j).toMatchObject({ ok: true, sent: 2, skipped: 0 });
    expect(m.rpc).toHaveBeenCalledWith("comms_merge_fields", { p: { recipients: [{ email: "a@x.in", application_id: "VDM-A" }, { email: "b@x.in" }] } });
    const [a, b] = m.deliver.mock.calls.map((c) => c[0]);
    expect(a.subject).toBe("Your VSAT, Riya"); expect(a.html).toContain("Hey Riya Sharma, VPS: 7.85");
    expect(b.subject).toBe("Your VSAT, Dev"); expect(b.html).toContain("Hey Dev Patel, VPS: 6.10");
    expect(a.html).not.toContain("{{");
  });
  it("skips (does not send to) a recipient with a missing value, and lists it", async () => {
    rpcMerge = { data: [merged("a@x.in", { name: "Riya", first_name: "Riya", vps: null }), merged("b@x.in", { name: "Dev", first_name: "Dev", vps: "6.10" })], error: null };
    const j = await (await POST(req({ ...base, recipients: ["a@x.in", "b@x.in"] }))).json();
    expect(j).toMatchObject({ ok: true, sent: 1, skipped: 1, skippedList: [{ to: "a@x.in", missing: ["vps"] }] });
    expect(m.deliver).toHaveBeenCalledTimes(1);
    expect(m.deliver.mock.calls[0][0].to).toBe("b@x.in");
  });
  it("refuses the whole call for an unknown {{field}} — nothing is sent, nothing looked up", async () => {
    m.tpl.mockResolvedValue({ data: { subject: "Hi", message: "Score {{score}}", template_style: "brand", image: null, buttons: [] } });
    const res = await POST(req({ ...base, recipients: ["a@x.in"] }));
    expect(res.status).toBe(400);
    expect(await res.json()).toMatchObject({ ok: false, code: "UNKNOWN_FIELDS", unknown: ["score"] });
    expect(m.deliver).not.toHaveBeenCalled();
    expect(m.rpc).not.toHaveBeenCalledWith("comms_merge_fields", expect.anything());
  });
  it("escapes a student's name (no HTML from the database reaches the email as markup)", async () => {
    rpcMerge = { data: [merged("a@x.in", { name: "<img src=x onerror=1>", first_name: "X", vps: "1.00" })], error: null };
    await POST(req({ ...base, recipients: ["a@x.in"] }));
    expect(m.deliver.mock.calls[0][0].html).toContain("&lt;img src=x onerror=1&gt;");
    expect(m.deliver.mock.calls[0][0].html).not.toContain("<img src=x");
  });
  it("dryRun sends nothing and returns each recipient's check", async () => {
    rpcMerge = { data: [merged("a@x.in", { name: "Riya", first_name: "Riya", vps: "7.85" }), merged("b@x.in", { name: null, first_name: null, vps: null }, "ambiguous")], error: null };
    const j = await (await POST(req({ accessToken: "t", templateId: "tpl-1", dryRun: true, recipients: ["a@x.in", "b@x.in"] }))).json();
    expect(m.deliver).not.toHaveBeenCalled();
    expect(j).toEqual({ ok: true, fields: ["first_name", "name", "vps"], results: [
      { email: "a@x.in", match: "application", missing: [], values: { first_name: "Riya", name: "Riya", vps: "7.85" } },
      { email: "b@x.in", match: "ambiguous", missing: ["first_name", "name", "vps"], values: { first_name: null, name: null, vps: null } },
    ] });
  });
  it("a template without fields sends exactly as before (no lookup)", async () => {
    m.tpl.mockResolvedValue({ data: { subject: "Hello", message: "Same for all", template_style: "brand", image: null, buttons: [] } });
    const j = await (await POST(req({ ...base, recipients: ["a@x.in", "b@x.in"] }))).json();
    expect(j).toMatchObject({ ok: true, sent: 2, skipped: 0 });
    expect(m.rpc).not.toHaveBeenCalledWith("comms_merge_fields", expect.anything());
    expect(m.deliver.mock.calls[0][0].html).toBe(m.deliver.mock.calls[1][0].html);
  });
  it("does not leak a database error; FORBIDDEN becomes 403", async () => {
    rpcMerge = { data: null, error: { message: 'relation "public.application_manager" does not exist' } };
    let res = await POST(req({ ...base, recipients: ["a@x.in"] }));
    expect(res.status).toBe(500); expect(await res.text()).not.toMatch(/relation|application_manager/);
    rpcMerge = { data: null, error: { message: "FORBIDDEN" } };
    res = await POST(req({ ...base, recipients: ["a@x.in"] }));
    expect(res.status).toBe(403);
    expect(m.deliver).not.toHaveBeenCalled();
  });
  it("still admin-only, and still max 40", async () => {
    m.rpc.mockImplementation(async (fn: string) => (fn === "is_admin" ? { data: false } : { data: null }));
    expect((await POST(req({ ...base, recipients: ["a@x.in"] }))).status).toBe(403);
    expect((await POST(req({ ...base, recipients: Array.from({ length: 41 }, (_, i) => `u${i}@x.in`) }))).status).toBe(400);
  });
});
