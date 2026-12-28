import { beforeEach, describe, expect, it, vi } from "vitest";

/** A tiny lead table: updates only touch rows that pass every filter, as in the real database. */
type Lead = { lead_id: string; lead_stage: string; application_submitted: boolean };
const m = vi.hoisted(() => ({
  getUser: vi.fn(), existing: vi.fn(), insertApp: vi.fn(), updateApp: vi.fn(), comms: vi.fn(), paid: vi.fn(),
  leads: [] as { lead_id: string; lead_stage: string; application_submitted: boolean }[],
}));

vi.mock("@/lib/vsat/comms", () => ({ sendVsatStepComms: m.comms }));
vi.mock("@supabase/supabase-js", () => {
  const updateLeads = (patch: Partial<Lead>) => {
    const tests: ((l: Lead) => boolean)[] = [];
    const q = {
      eq: (c: keyof Lead, v: unknown) => { tests.push((l) => l[c] === v); return q; },
      then: (done: (r: { error: null }) => unknown) => {
        m.leads.filter((l) => tests.every((t) => t(l))).forEach((l) => Object.assign(l, patch));
        return Promise.resolve({ error: null }).then(done);
      },
    };
    return q;
  };
  return {
    createClient: () => ({
      auth: { getUser: m.getUser },
      from: (table: string) => {
        if (table === "lead_manager") return { update: updateLeads };
        if (table === "crm_activity_log") return { insert: async () => ({ error: null }) };
        if (table === "app_flags") return { select: () => ({ in: async () => ({ data: [] }) }) };
        if (table === "vsat_payments") return { select: () => ({ eq: (_c: string, id: string) => ({ maybeSingle: () => m.paid(id) }) }) };
        if (table === "profiles") return { select: () => ({ eq: () => ({ maybeSingle: async () => ({ data: { public_id: "VED-1" } }) }) }) };
        return {
          select: () => ({ eq: () => ({ maybeSingle: m.existing }) }),
          insert: m.insertApp,
          update: () => ({ eq: m.updateApp }),
        };
      },
    }),
  };
});

import { POST } from "./route";

const post = (body: unknown = { accessToken: "t", app: { name: "ZZ Test" } }) =>
  POST(new Request("https://staging.example/api/vsat/application", { method: "POST", body: JSON.stringify(body) }));
const lead = (id = "u-1") => m.leads.find((l) => l.lead_id === id)!;

beforeEach(() => {
  vi.clearAllMocks();
  process.env.NEXT_PUBLIC_SUPABASE_URL = "https://placeholder.supabase.co";
  process.env.SUPABASE_SERVICE_ROLE_KEY = "placeholder-not-a-key";
  m.leads.splice(0, m.leads.length,
    { lead_id: "u-1", lead_stage: "lead", application_submitted: false },
    { lead_id: "u-2", lead_stage: "lead", application_submitted: false });
  m.getUser.mockResolvedValue({ data: { user: { id: "u-1" } } });
  m.existing.mockResolvedValue({ data: null });
  m.paid.mockResolvedValue({ data: null, error: null });
  m.insertApp.mockResolvedValue({ error: null });
  m.updateApp.mockResolvedValue({ error: null });
});

describe("POST /api/vsat/application: lead stage", () => {
  it("a new, unpaid lead becomes applicant_unpaid", async () => {
    expect((await post()).status).toBe(200);
    expect(lead()).toMatchObject({ lead_stage: "applicant_unpaid", application_submitted: true });
  });

  it("a lead that paid before applying (School Connect) stays applicant_paid", async () => {
    lead().lead_stage = "applicant_paid";
    expect((await post()).status).toBe(200);
    expect(lead()).toMatchObject({ lead_stage: "applicant_paid", application_submitted: true });
  });

  it("never moves a later stage back", async () => {
    for (const stage of ["slot_selected", "interview_selected", "offer_released", "enrolled"]) {
      Object.assign(lead(), { lead_stage: stage, application_submitted: false });
      await post();
      expect(lead()).toMatchObject({ lead_stage: stage, application_submitted: true });
    }
  });

  it("only the signed-in student's lead changes; ids and stages typed in the request are ignored", async () => {
    lead().lead_stage = "applicant_paid";
    await post({ accessToken: "t", lead_id: "u-2", app: { lead_id: "u-2", lead_stage: "enrolled" } });
    expect(lead().lead_stage).toBe("applicant_paid");
    expect(lead("u-2")).toEqual({ lead_id: "u-2", lead_stage: "lead", application_submitted: false });
  });

  it("an existing application leaves the lead alone", async () => {
    m.existing.mockResolvedValue({ data: { application_id: "VDM-1" } });
    expect(await (await post()).json()).toMatchObject({ ok: true, existing: true });
    expect(lead()).toEqual({ lead_id: "u-1", lead_stage: "lead", application_submitted: false });
  });

  it("no login or a failed insert changes nothing", async () => {
    m.getUser.mockResolvedValueOnce({ data: { user: null } });
    expect((await post()).status).toBe(401);
    m.insertApp.mockResolvedValueOnce({ error: { message: "x" } });
    expect((await post()).status).toBe(500);
    expect(lead()).toEqual({ lead_id: "u-1", lead_stage: "lead", application_submitted: false });
  });
});

describe("POST /api/vsat/application: the \"pay your fee\" message", () => {
  it("goes to a student who has not paid", async () => {
    await post();
    expect(m.comms).toHaveBeenCalledTimes(1);
    expect(m.comms).toHaveBeenCalledWith("application_started", expect.objectContaining({ leadId: "u-1", amount: 800 }));
  });

  it("does not go to a student who already paid, and the application still starts", async () => {
    m.paid.mockImplementation(async (id: string) => ({ data: id === "u-1" ? { lead_id: "u-1" } : null, error: null }));
    const res = await post();
    expect(await res.json()).toMatchObject({ ok: true, application_id: expect.any(String) });
    expect(m.insertApp).toHaveBeenCalledTimes(1);
    expect(m.comms).not.toHaveBeenCalled();
  });

  it("is not sent when the payment cannot be checked: never ask for a fee that may be paid", async () => {
    m.paid.mockResolvedValue({ data: null, error: { message: "timeout" } });
    expect((await post()).status).toBe(200);
    expect(m.comms).not.toHaveBeenCalled();
  });
});
