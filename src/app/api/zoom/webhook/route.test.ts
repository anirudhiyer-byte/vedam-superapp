import crypto from "crypto";
import { beforeEach, describe, expect, it, vi } from "vitest";

type Call = { table: string; method: string; args: unknown[] };
const m = vi.hoisted(() => ({
  calls: [] as { table: string; method: string; args: unknown[] }[],
  events: [] as unknown[],
  open: null as null | { id: number; join_time: string },
  rpc: vi.fn(),
  zoomToken: vi.fn(),
  reconcile: vi.fn(),
}));

// A fake Supabase: every builder method is recorded and returns the builder; awaiting it gives the table's data.
vi.mock("@supabase/supabase-js", () => ({
  createClient: () => ({
    rpc: m.rpc,
    from: (table: string) => {
      const result = () => ({ data: table === "events" ? m.events : m.open, error: null });
      const builder: unknown = new Proxy(function () {}, {
        get(_t, prop) {
          if (prop === "then") return (ok: (v: unknown) => unknown, bad?: (e: unknown) => unknown) => Promise.resolve(result()).then(ok, bad);
          return (...args: unknown[]) => { m.calls.push({ table, method: String(prop), args }); return builder; };
        },
      });
      return builder;
    },
  }),
}));
vi.mock("@/lib/zoom", () => ({ zoomToken: m.zoomToken, reconcileAttendance: m.reconcile }));

import { POST } from "./route";

const SECRET = "test-webhook-secret";
const WEBINAR_ID = 81234567890;
const EVENT = { id: "ev-1", zoom_meeting_id: "812 3456 7890", zoom_id: null, starts_at: "2026-12-19T10:30:00Z" };

function req(body: unknown, opts: { sign?: boolean; signature?: string } = {}) {
  const raw = JSON.stringify(body);
  const ts = "1766140200";
  const headers: Record<string, string> = { "content-type": "application/json" };
  if (opts.sign !== false) {
    headers["x-zm-request-timestamp"] = ts;
    headers["x-zm-signature"] = opts.signature ?? "v0=" + crypto.createHmac("sha256", SECRET).update(`v0:${ts}:${raw}`).digest("hex");
  }
  return new Request("https://staging.example/api/zoom/webhook", { method: "POST", body: raw, headers });
}
const hook = (event: string, participant?: Record<string, unknown>, id: unknown = WEBINAR_ID) =>
  ({ event, payload: { object: { id, uuid: "uuid==abc", ...(participant ? { participant } : {}) } } });
const of = (table: string, method: string): Call[] => m.calls.filter((c) => c.table === table && c.method === method);

beforeEach(() => {
  vi.clearAllMocks();
  m.calls.length = 0;
  m.events = [EVENT];
  m.open = null;
  process.env.ZOOM_WEBHOOK_SECRET = SECRET;
  process.env.NEXT_PUBLIC_SUPABASE_URL = "https://placeholder.supabase.co";
  process.env.SUPABASE_SERVICE_ROLE_KEY = "placeholder-not-a-key";
  m.zoomToken.mockResolvedValue("zoom-token");
  m.reconcile.mockResolvedValue({ applied: 1, source: "report" });
  m.rpc.mockResolvedValue({ data: 0, error: null });
});

describe("POST /api/zoom/webhook — webinars", () => {
  it("webinar.participant_joined saves an attendance row on the event, though the id is saved with spaces", async () => {
    const res = await POST(req(hook("webinar.participant_joined", { email: "Riya@X.in", user_name: "Riya", join_time: "2026-12-19T10:31:00Z" })));
    expect(res.status).toBe(200);
    const ins = of("zoom_attendance", "insert");
    expect(ins).toHaveLength(1);
    expect(ins[0].args[0]).toMatchObject({ event_id: "ev-1", meeting_id: "81234567890", participant_email: "riya@x.in", participant_name: "Riya", join_time: "2026-12-19T10:31:00Z" });
  });

  it("webinar.participant_left closes the open row with the seconds stayed", async () => {
    m.open = { id: 7, join_time: "2026-12-19T10:31:00Z" };
    const res = await POST(req(hook("webinar.participant_left", { email: "riya@x.in", user_name: "Riya", leave_time: "2026-12-19T11:31:00Z" })));
    expect(res.status).toBe(200);
    const upd = of("zoom_attendance", "update");
    expect(upd).toHaveLength(1);
    expect(upd[0].args[0]).toEqual({ leave_time: "2026-12-19T11:31:00Z", duration_seconds: 3600 });
    expect(of("zoom_attendance", "insert")).toHaveLength(0);
  });

  it("webinar.participant_left with no open row saves a leave-only row on the event", async () => {
    await POST(req(hook("webinar.participant_left", { email: "riya@x.in", user_name: "Riya", leave_time: "2026-12-19T11:31:00Z" })));
    const ins = of("zoom_attendance", "insert");
    expect(ins).toHaveLength(1);
    expect(ins[0].args[0]).toMatchObject({ event_id: "ev-1", meeting_id: "81234567890", participant_email: "riya@x.in", leave_time: "2026-12-19T11:31:00Z" });
  });

  it("webinar.ended pulls Zoom's webinar report for the event", async () => {
    const res = await POST(req(hook("webinar.ended")));
    expect(res.status).toBe(200);
    expect(m.reconcile).toHaveBeenCalledTimes(1);
    expect(m.reconcile).toHaveBeenCalledWith(expect.anything(), "zoom-token", "ev-1", "uuid==abc", "webinar");
    expect(m.rpc).not.toHaveBeenCalled();
  });

  it("webinar.ended with Zoom not configured, or the report failing, still finalizes from the saved rows", async () => {
    m.zoomToken.mockResolvedValueOnce(null);
    await POST(req(hook("webinar.ended")));
    expect(m.reconcile).not.toHaveBeenCalled();
    expect(m.rpc).toHaveBeenCalledWith("zoom_finalize_event", { p_event_id: "ev-1" });

    m.rpc.mockClear();
    m.reconcile.mockRejectedValueOnce(new Error("zoom down"));
    const res = await POST(req(hook("webinar.ended")));
    expect(res.status).toBe(200);
    expect(m.rpc).toHaveBeenCalledWith("zoom_finalize_event", { p_event_id: "ev-1" });
  });

  it("webinar.ended for a webinar that is not one of our events does nothing", async () => {
    await POST(req(hook("webinar.ended", undefined, 99999999999)));
    expect(m.reconcile).not.toHaveBeenCalled();
    expect(m.rpc).not.toHaveBeenCalled();
  });
});

describe("POST /api/zoom/webhook — meetings keep working", () => {
  it("meeting.participant_joined saves a row on the event", async () => {
    await POST(req(hook("meeting.participant_joined", { email: "dev@x.in", user_name: "Dev", join_time: "2026-12-19T10:35:00Z" })));
    const ins = of("zoom_attendance", "insert");
    expect(ins).toHaveLength(1);
    expect(ins[0].args[0]).toMatchObject({ event_id: "ev-1", meeting_id: "81234567890", participant_email: "dev@x.in" });
  });

  it("meeting.ended pulls the meeting report", async () => {
    await POST(req(hook("meeting.ended")));
    expect(m.reconcile).toHaveBeenCalledWith(expect.anything(), "zoom-token", "ev-1", "uuid==abc", "meeting");
  });

  it("a meeting that is not one of our events is saved with no event (as before)", async () => {
    await POST(req(hook("meeting.participant_joined", { email: "dev@x.in", user_name: "Dev" }, 99999999999)));
    const ins = of("zoom_attendance", "insert");
    expect(ins).toHaveLength(1);
    expect(ins[0].args[0]).toMatchObject({ event_id: null, meeting_id: "99999999999" });
  });
});

describe("POST /api/zoom/webhook — break it", () => {
  it("a wrong signature is refused (401) and nothing is read or written", async () => {
    const res = await POST(req(hook("webinar.participant_joined", { email: "riya@x.in" }), { signature: "v0=" + "0".repeat(64) }));
    expect(res.status).toBe(401);
    expect(m.calls).toHaveLength(0);
    expect(m.reconcile).not.toHaveBeenCalled();
  });

  it("a missing signature is refused (401)", async () => {
    const res = await POST(req(hook("webinar.ended"), { sign: false }));
    expect(res.status).toBe(401);
    expect(m.calls).toHaveLength(0);
    expect(m.reconcile).not.toHaveBeenCalled();
  });

  it("bad JSON is refused (400)", async () => {
    const res = await POST(new Request("https://staging.example/api/zoom/webhook", { method: "POST", body: "{not json" }));
    expect(res.status).toBe(400);
    expect(m.calls).toHaveLength(0);
  });

  it("an event we do not handle is answered 200 and writes nothing", async () => {
    for (const event of ["webinar.started", "meeting.started", "recording.completed"]) {
      const res = await POST(req(hook(event, { email: "riya@x.in" })));
      expect(res.status).toBe(200);
    }
    expect(of("zoom_attendance", "insert")).toHaveLength(0);
    expect(of("zoom_attendance", "update")).toHaveLength(0);
    expect(m.reconcile).not.toHaveBeenCalled();
    expect(m.rpc).not.toHaveBeenCalled();
  });

  it("a payload with no object or wrong-type fields is answered 200 without a crash", async () => {
    for (const body of [{ event: "webinar.participant_joined" }, { event: "webinar.participant_joined", payload: { object: { id: { a: 1 }, participant: "x" } } }, { event: "webinar.ended", payload: null }]) {
      const res = await POST(req(body));
      expect(res.status).toBe(200);
    }
    expect(m.reconcile).not.toHaveBeenCalled();
  });

  it("the URL validation handshake still answers with the hashed token", async () => {
    const res = await POST(req({ event: "endpoint.url_validation", payload: { plainToken: "abc" } }, { sign: false }));
    expect(await res.json()).toEqual({ plainToken: "abc", encryptedToken: crypto.createHmac("sha256", SECRET).update("abc").digest("hex") });
    expect(m.calls).toHaveLength(0);
  });
});
