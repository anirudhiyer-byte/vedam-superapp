import { afterEach, beforeEach, describe, expect, it, vi } from "vitest";
import { wheeboxDecrypt, wheeboxEncrypt } from "@/lib/wheebox/crypto";

/**
 * The three admin "pull result" routes against a fake Wheebox and a fake service-role client.
 *
 * Why: "Pull results" never stored a result on production (every stored result came from the callback). The fake
 * Wheebox below behaves the way the live result API was seen to behave on 24 Dec 2026:
 *   - no `Content-Type: application/json` header → HTTP 415;
 *   - a blank dateOfExam → every attempt; an exact end time → that attempt; anything else → no attempt;
 *   - success is plain JSON { status: "success", result: [ … ] }, one element per attempt (a student with no attempt
 *     still gets one element with only their details); an error is an encrypted (hex) JSON body;
 *   - two VSAT dates can share one test (23 and 24 Dec 2026 both used 172202).
 */
type Row = Record<string, unknown>;
const KEY = "8nLNssE3VEyW"; // the sample key printed in the Wheebox API doc — not a real secret

const db = vi.hoisted(() => ({
  user: { id: "admin-1" } as { id: string } | null,
  isAdmin: true,
  tables: {} as Record<string, Record<string, unknown>[]>,
  inserts: [] as { table: string; row: Record<string, unknown> }[],
  updates: [] as { table: string; set: Record<string, unknown>; where: [string, unknown][] }[],
}));

vi.mock("@/lib/supabase/server", () => ({
  createClient: async () => ({
    auth: { getUser: async () => ({ data: { user: db.user } }) },
    rpc: async () => ({ data: db.isAdmin, error: null }),
  }),
}));

vi.mock("@/lib/peerpath/meet-sync", () => ({
  adminDb: () => ({
    from(table: string) {
      const where: [string, unknown][] = [];
      let set: Row | null = null;
      const rows = () => (db.tables[table] ?? []).filter((r) => where.every(([c, v]) => r[c] === v));
      const b = {
        select: () => b,
        eq: (c: string, v: unknown) => { where.push([c, v]); return b; },
        limit: () => b,
        update: (s: Row) => { set = s; return b; },
        insert: (row: Row) => {
          db.inserts.push({ table, row });
          (db.tables[table] ??= []).push(row);
          return Promise.resolve({ error: null });
        },
        maybeSingle: () => Promise.resolve({ data: rows()[0] ?? null, error: null }),
        then: (res: (v: unknown) => unknown, rej?: (e: unknown) => unknown) => {
          if (set) {
            db.updates.push({ table, set, where: [...where] });
            for (const r of rows()) Object.assign(r, set);
            return Promise.resolve({ error: null }).then(res, rej);
          }
          return Promise.resolve({ data: rows(), error: null }).then(res, rej);
        },
      };
      return b;
    },
  }),
}));

import { POST as bulkPull } from "./bulk-pull-result/route";
import { POST as pullMock } from "./pull-mock/route";
import { POST as pullOne } from "./pull-result/route";

// ── fake Wheebox ───────────────────────────────────────────────────────────────────────────────
type Attempt = { OVERALL: Record<string, unknown>; SECTIONWISE: Record<string, unknown>[] };
const wb = {
  /** loginId → "domain|test" → attempts */
  students: {} as Record<string, Record<string, Attempt[]>>,
  calls: [] as { loginId: string; domainName: string; testName: string; osr: string; dateOfExam: string }[],
};

const attempt = (id: string, testId: string, testName: string, domainName: string, start: string, end: string, marks: string): Attempt => ({
  OVERALL: {
    "Test Id": testId, test_start_time: start, test_end_time: end, registration_num: "", comp_code: "1553000",
    totalQuestionAttempted: 50, domainName, percentage: String(Number(marks) / 2), name: "student", correctAttempt: "44",
    leftBlank: "0", maximumMark: "200.0", obtainMark: marks, incorrectAttempt: "6", email: id, testName, totalQuestion: "50",
  },
  SECTIONWISE: [
    { sectionName: "English", markObtainInSection: "28.0", maximumMarkInSection: "28.0" },
    { sectionName: "Mathematics", markObtainInSection: "80.0", maximumMarkInSection: "100.0" },
  ],
});
const vsat = (id: string, start: string, end: string, marks: string) => attempt(id, "172202", "Vsat", "Vsat Dec", start, end, marks);
const mock = (id: string, start: string, end: string, marks: string) => attempt(id, "167696", "Mock Nov 2025", "Mock 2025", start, end, marks);
const give = (id: string, ...attempts: Attempt[]) => {
  wb.students[id] ??= {};
  for (const a of attempts) (wb.students[id][`${a.OVERALL.domainName}|${a.OVERALL.testName}`] ??= []).push(a);
};

const fakeWheebox = async (url: unknown, init?: { method?: string; headers?: Record<string, string> }) => {
  const reply = (status: number, body: string) => ({ status, ok: status >= 200 && status < 300, text: async () => body });
  const segs = new URL(String(url)).pathname.split("/").filter(Boolean); // wheeboxApi, result, cc, domain, test, login, osr, date
  if (segs[0] !== "wheeboxApi" || segs[1] !== "result" || init?.method !== "POST" || init.headers?.accessToken !== KEY) return reply(401, "nope");
  if (init.headers["Content-Type"] !== "application/json") return reply(415, "<html><body>Unsupported Media Type</body></html>");
  const [domainName, testName, loginId, osr, dateOfExam] = segs.slice(3).map((s) => wheeboxDecrypt(s, KEY));
  wb.calls.push({ loginId, domainName, testName, osr, dateOfExam });
  const student = wb.students[loginId];
  if (!student) return reply(200, wheeboxEncrypt(JSON.stringify({ error: { errorMessage: "candidateLoginIdNotFound", errorCode: 526 }, status: "error" }), KEY));
  const all = student[`${domainName}|${testName}`] ?? [];
  const hit = dateOfExam === "" ? all : all.filter((a) => a.OVERALL.test_end_time === dateOfExam);
  const result = hit.length ? hit : [{ OVERALL: { name: "student", email: loginId, comp_code: "1553000", registration_num: "" } }];
  return reply(200, JSON.stringify({ status: "success", result }));
};

// ── helpers ────────────────────────────────────────────────────────────────────────────────────
const HOST = "staging.example";
const post = (path: string, body: unknown, headers: Record<string, string> = { origin: `https://${HOST}`, "x-forwarded-host": HOST }) =>
  new Request(`https://${HOST}${path}`, { method: "POST", headers: { "content-type": "application/json", ...headers }, body: JSON.stringify(body) });
const insertsFor = (id: string) => db.inserts.filter((i) => i.table === "vsat_exam_results" && i.row.application_id === id).map((i) => i.row);
const updatesFor = (lead: string) => db.updates.filter((u) => u.table === "application_manager" && u.where.some(([c, v]) => c === "lead_id" && v === lead)).map((u) => u.set);
const endOf = (row: Row) => ((row.raw as Attempt).OVERALL.test_end_time as string);

const D23 = "d23", D24 = "d24";
beforeEach(() => {
  process.env.WHEEBOX_BASE_URL = "https://wgc.wheebox.example";
  process.env.WHEEBOX_COMPANY_CODE = "1553000";
  process.env.WHEEBOX_ACCESS_TOKEN = KEY;
  process.env.WHEEBOX_PRIVATE_KEY = KEY;
  db.user = { id: "admin-1" }; db.isAdmin = true; db.inserts = []; db.updates = [];
  db.tables = {
    vsat_exam_settings: [{ id: 1, mock_test_id: "167696", mock_test_name: "Mock Nov 2025", mock_domain_name: "Mock 2025", osr_format: "osr" }],
    vsat_exam_dates: [
      { id: D23, label: "VSAT - 2", wheebox_test_id: "172202", test_name: "Vsat", domain_name: "Vsat Dec", exam_date: "2026-12-23" },
      { id: D24, label: "VSAT - 2 (24 Dec)", wheebox_test_id: "172202", test_name: "Vsat", domain_name: "Vsat Dec", exam_date: "2026-12-24" },
      { id: "no-test", label: "Draft", wheebox_test_id: null, test_name: null, domain_name: null, exam_date: "2026-12-30" },
    ],
    application_manager: [],
    vsat_exam_results: [],
  };
  wb.students = {}; wb.calls = [];
  vi.stubGlobal("fetch", vi.fn(fakeWheebox));
});
afterEach(() => vi.unstubAllGlobals());

const app = (id: string, extra: Row = {}) => {
  const row = { application_id: id, lead_id: `lead-${id}`, wheebox_login_id: id, exam_date_id: D23, mock_assigned: false, mock_given: false, mock_launched_at: null, ...extra };
  db.tables.application_manager.push(row);
  return row;
};

// ── bulk pull for one VSAT date ────────────────────────────────────────────────────────────────
describe("POST /api/vsat/exam/bulk-pull-result", () => {
  it("stores every student's result for that date (before the fix nothing was stored)", async () => {
    app("VDM-ONE"); give("VDM-ONE", vsat("VDM-ONE", "2026-12-23 15:17:15", "2026-12-23 15:32:51", "170.0"));
    app("VDM-TWO"); give("VDM-TWO", vsat("VDM-TWO", "2026-12-23 15:43:12", "2026-12-23 15:57:47", "185.0"), vsat("VDM-TWO", "2026-12-23 15:06:38", "2026-12-23 15:38:39", "157.0"));
    app("VDM-OTHERDAY"); give("VDM-OTHERDAY", vsat("VDM-OTHERDAY", "2026-12-24 15:05:00", "2026-12-24 16:30:00", "120.0"));
    app("VDM-NOSHOW"); give("VDM-NOSHOW");
    app("VDM-UNKNOWN");
    app("VDM-DONE"); db.tables.vsat_exam_results.push({ application_id: "VDM-DONE", wheebox_test_id: "172202", is_mock: false });
    app("VDM-ELSEWHERE", { exam_date_id: D24 });

    const res = await bulkPull(post("/api/vsat/exam/bulk-pull-result", { exam_date_id: D23 }));
    expect(res.status).toBe(200);
    const body = await res.json();
    expect(body).toMatchObject({ ok: true, vsat: "VSAT - 2", total: 6, pulled: 2, failed: 3, remaining: 0 });
    expect(body.results).toEqual([
      { application_id: "VDM-ONE", ok: true, percentile: 85 },
      { application_id: "VDM-TWO", ok: true, percentile: 92.5 },
      { application_id: "VDM-OTHERDAY", ok: false, error: "no result yet" },
      { application_id: "VDM-NOSHOW", ok: false, error: "no result yet" },
      { application_id: "VDM-UNKNOWN", ok: false, error: "wheebox: candidateLoginIdNotFound" },
    ]);

    // the call: one per pending student, overall + section-wise, every attempt (blank date), the date's test names
    expect(wb.calls).toEqual(["VDM-ONE", "VDM-TWO", "VDM-OTHERDAY", "VDM-NOSHOW", "VDM-UNKNOWN"].map((loginId) =>
      ({ loginId, domainName: "Vsat Dec", testName: "Vsat", osr: "OS", dateOfExam: "" })));

    // one attempt → one ledger row, stored in the callback shape (OVERALL at the root), admin-only exam fields on the application
    expect(insertsFor("VDM-ONE")).toEqual([expect.objectContaining({ lead_id: "lead-VDM-ONE", wheebox_test_id: "172202", is_mock: false, obtained_marks: 170, max_marks: 200 })]);
    expect((insertsFor("VDM-ONE")[0].raw as Attempt).OVERALL["Test Id"]).toBe("172202");
    expect(updatesFor("lead-VDM-ONE")).toEqual([{ exam_given: true, exam_overall: null, exam_obtained_marks: 170, exam_max_marks: 200, exam_percentile: 85, exam_sections: { English: "28.0", Mathematics: "80.0" } }]);

    // two attempts the same day → both in the ledger, oldest first; the application ends on the later one (as the callback would)
    expect(insertsFor("VDM-TWO").map(endOf)).toEqual(["2026-12-23 15:38:39", "2026-12-23 15:57:47"]);
    expect(updatesFor("lead-VDM-TWO").map((u) => u.exam_obtained_marks)).toEqual([157, 185]);
    expect(db.tables.application_manager.find((r) => r.application_id === "VDM-TWO")).toMatchObject({ exam_given: true, exam_obtained_marks: 185 });

    // nothing is written for a student without a result that day, and nothing student-visible is ever written here
    for (const id of ["VDM-OTHERDAY", "VDM-NOSHOW", "VDM-UNKNOWN", "VDM-DONE", "VDM-ELSEWHERE"]) {
      expect(insertsFor(id)).toEqual([]);
      expect(updatesFor(`lead-${id}`)).toEqual([]);
    }
    expect(db.updates.every((u) => !("mock_result" in u.set) && !("vps_score" in u.set))).toBe(true);
  });

  it("uses the attempt of the date being pulled when two dates share one test", async () => {
    app("VDM-MOVED", { exam_date_id: D24 });
    give("VDM-MOVED", vsat("VDM-MOVED", "2026-12-23 15:10:00", "2026-12-23 15:20:00", "40.0"), vsat("VDM-MOVED", "2026-12-24 15:05:00", "2026-12-24 16:30:00", "120.0"));
    const body = await (await bulkPull(post("/api/vsat/exam/bulk-pull-result", { exam_date_id: D24 }))).json();
    expect(body).toMatchObject({ ok: true, vsat: "VSAT - 2 (24 Dec)", total: 1, pulled: 1 });
    expect(insertsFor("VDM-MOVED").map(endOf)).toEqual(["2026-12-24 16:30:00"]);
    expect(updatesFor("lead-VDM-MOVED")).toEqual([expect.objectContaining({ exam_obtained_marks: 120 })]);
  });

  it("is resumable: a second run does not ask Wheebox again for students who now have a result", async () => {
    app("VDM-ONE"); give("VDM-ONE", vsat("VDM-ONE", "2026-12-23 15:17:15", "2026-12-23 15:32:51", "170.0"));
    await bulkPull(post("/api/vsat/exam/bulk-pull-result", { exam_date_id: D23 }));
    wb.calls = []; db.inserts = [];
    const body = await (await bulkPull(post("/api/vsat/exam/bulk-pull-result", { exam_date_id: D23 }))).json();
    expect(body).toMatchObject({ ok: true, total: 1, pulled: 0, failed: 0, remaining: 0 });
    expect(wb.calls).toEqual([]);
    expect(db.inserts).toEqual([]);
  });

  it("refuses when not logged in, not an admin, cross-origin, or given a bad body — and never calls Wheebox", async () => {
    app("VDM-ONE"); give("VDM-ONE", vsat("VDM-ONE", "2026-12-23 15:17:15", "2026-12-23 15:32:51", "170.0"));
    db.user = null;
    expect((await bulkPull(post("/api/vsat/exam/bulk-pull-result", { exam_date_id: D23 }))).status).toBe(401);
    db.user = { id: "student-1" }; db.isAdmin = false;
    expect((await bulkPull(post("/api/vsat/exam/bulk-pull-result", { exam_date_id: D23 }))).status).toBe(403);
    db.isAdmin = true;
    expect((await bulkPull(post("/api/vsat/exam/bulk-pull-result", { exam_date_id: D23 }, { origin: "https://evil.example", "x-forwarded-host": HOST }))).status).toBe(403);
    expect((await bulkPull(post("/api/vsat/exam/bulk-pull-result", {}))).status).toBe(400);
    expect((await bulkPull(post("/api/vsat/exam/bulk-pull-result", { exam_date_id: 5 }))).status).toBe(400);
    const noTest = await bulkPull(post("/api/vsat/exam/bulk-pull-result", { exam_date_id: "no-test" }));
    expect(noTest.status).toBe(409);
    expect(await noTest.json()).toEqual({ ok: false, code: "DATE_UNAVAILABLE" });
    expect(wb.calls).toEqual([]);
    expect(db.inserts).toEqual([]);
    expect(db.updates).toEqual([]);
  });

  it("says Wheebox is not configured when a credential is missing", async () => {
    delete process.env.WHEEBOX_ACCESS_TOKEN;
    const res = await bulkPull(post("/api/vsat/exam/bulk-pull-result", { exam_date_id: D23 }));
    expect(res.status).toBe(503);
    expect(await res.json()).toEqual({ ok: false, code: "WHEEBOX_NOT_CONFIGURED" });
  });
});

// ── mock pull (not tied to a date) ─────────────────────────────────────────────────────────────
describe("POST /api/vsat/exam/pull-mock", () => {
  it("stores the mock result of everyone who took the mock; the latest attempt is what the student sees", async () => {
    app("VDM-M1", { mock_assigned: true, mock_launched_at: "2026-12-22T09:00:00Z" });
    give("VDM-M1", mock("VDM-M1", "2026-12-23 10:00:00", "2026-12-23 10:40:00", "90.0"), mock("VDM-M1", "2026-12-21 18:00:00", "2026-12-21 18:30:00", "60.0"));
    app("VDM-M2", { mock_assigned: true, mock_launched_at: "2026-12-23T05:00:00Z" }); give("VDM-M2");
    app("VDM-M3", { mock_assigned: true, mock_given: true });
    app("VDM-M4", { mock_assigned: false });

    const res = await pullMock(post("/api/vsat/exam/pull-mock", {}));
    expect(res.status).toBe(200);
    expect(await res.json()).toMatchObject({ ok: true, total: 2, pulled: 1, failed: 1, remaining: 0,
      results: [{ application_id: "VDM-M1", ok: true, percentile: 45 }, { application_id: "VDM-M2", ok: false, error: "no result yet" }] });
    expect(wb.calls).toEqual(["VDM-M1", "VDM-M2"].map((loginId) => ({ loginId, domainName: "Mock 2025", testName: "Mock Nov 2025", osr: "OS", dateOfExam: "" })));
    expect(insertsFor("VDM-M1").map((r) => [r.is_mock, r.wheebox_test_id, r.obtained_marks])).toEqual([[true, "167696", 60], [true, "167696", 90]]);
    const last = updatesFor("lead-VDM-M1").at(-1)!;
    expect(last).toMatchObject({ mock_given: true, mock_percentile: 45, mock_result: expect.objectContaining({ Score: "90 / 200" }) });
    expect(last).not.toHaveProperty("exam_obtained_marks");
    expect(insertsFor("VDM-M2")).toEqual([]);
  });

  it("refuses a non-admin and says when the mock test is not set", async () => {
    db.isAdmin = false;
    expect((await pullMock(post("/api/vsat/exam/pull-mock", {}))).status).toBe(403);
    db.isAdmin = true; db.tables.vsat_exam_settings = [{ id: 1, mock_test_id: null }];
    const res = await pullMock(post("/api/vsat/exam/pull-mock", {}));
    expect(res.status).toBe(409);
    expect(await res.json()).toEqual({ ok: false, code: "MOCK_NOT_CONFIGURED" });
    expect(wb.calls).toEqual([]);
  });
});

// ── single student pull ────────────────────────────────────────────────────────────────────────
describe("POST /api/vsat/exam/pull-result", () => {
  it("main VSAT: stores the attempt(s) of the student's exam date and returns the latest", async () => {
    app("VDM-ONE"); give("VDM-ONE", vsat("VDM-ONE", "2026-12-23 15:06:38", "2026-12-23 15:38:39", "157.0"), vsat("VDM-ONE", "2026-12-23 15:43:12", "2026-12-23 15:57:47", "185.0"));
    const res = await pullOne(post("/api/vsat/exam/pull-result", { applicationId: "VDM-ONE" }));
    expect(res.status).toBe(200);
    expect(await res.json()).toMatchObject({ ok: true, parsed: { obtainedMarks: 185, maxMarks: 200 } });
    expect(wb.calls).toEqual([{ loginId: "VDM-ONE", domainName: "Vsat Dec", testName: "Vsat", osr: "OS", dateOfExam: "" }]);
    expect(insertsFor("VDM-ONE").map((r) => r.obtained_marks)).toEqual([157, 185]);
    expect(updatesFor("lead-VDM-ONE").at(-1)).toMatchObject({ exam_given: true, exam_obtained_marks: 185 });
  });

  it("mock: stores the mock attempts and the student-visible mock result", async () => {
    app("VDM-M1", { mock_assigned: true }); give("VDM-M1", mock("VDM-M1", "2026-12-21 18:00:00", "2026-12-21 18:30:00", "60.0"));
    const res = await pullOne(post("/api/vsat/exam/pull-result", { applicationId: "VDM-M1", kind: "mock" }));
    expect(await res.json()).toMatchObject({ ok: true, parsed: { obtainedMarks: 60 } });
    expect(wb.calls[0]).toMatchObject({ domainName: "Mock 2025", testName: "Mock Nov 2025", osr: "OS", dateOfExam: "" });
    expect(updatesFor("lead-VDM-M1")).toEqual([expect.objectContaining({ mock_given: true, mock_percentile: 30 })]);
  });

  it("answers NO_RESULT and writes nothing when there is no attempt or Wheebox refuses", async () => {
    app("VDM-NOSHOW"); give("VDM-NOSHOW");
    app("VDM-UNKNOWN");
    for (const id of ["VDM-NOSHOW", "VDM-UNKNOWN"]) {
      const res = await pullOne(post("/api/vsat/exam/pull-result", { applicationId: id }));
      expect(res.status).toBe(409);
      expect(await res.json()).toMatchObject({ ok: false, code: "NO_RESULT" });
    }
    expect(db.inserts).toEqual([]);
    expect(db.updates).toEqual([]);
  });

  it("refuses bad input, unknown students and non-admins", async () => {
    expect((await pullOne(post("/api/vsat/exam/pull-result", {}))).status).toBe(400);
    expect((await pullOne(post("/api/vsat/exam/pull-result", { applicationId: "VDM-NOPE" }))).status).toBe(404);
    db.isAdmin = false;
    expect((await pullOne(post("/api/vsat/exam/pull-result", { applicationId: "VDM-NOPE" }))).status).toBe(403);
    db.user = null;
    expect((await pullOne(post("/api/vsat/exam/pull-result", { applicationId: "VDM-NOPE" }))).status).toBe(401);
    expect(wb.calls).toEqual([]);
  });
});
