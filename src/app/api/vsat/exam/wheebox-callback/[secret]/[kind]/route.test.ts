import { beforeEach, describe, expect, it, vi } from "vitest";

/**
 * Wheebox result callback: mock vs main VSAT comes from the TEST, not the URL.
 * On 30 Nov 2026 the live account pushed a main-VSAT result (Test Id 169872) to our /mock URL.
 * A fake service-role client records every insert / update.
 */
type Row = Record<string, unknown>;
const db = vi.hoisted(() => ({
  apps: [] as Record<string, unknown>[],
  dates: [] as Record<string, unknown>[],
  settings: null as Record<string, unknown> | null,
  inserts: [] as { table: string; row: Record<string, unknown> }[],
  updates: [] as { table: string; set: Record<string, unknown>; where: [string, unknown][] }[],
}));

vi.mock("@/lib/supabase/service", () => ({
  adminDb: () => ({
    from(table: string) {
      const where: [string, string, unknown][] = [];
      let set: Row | null = null;
      const match = (r: Row) => where.every(([op, c, v]) =>
        op === "ilike" ? String(r[c] ?? "").toLowerCase() === String(v).toLowerCase() : r[c] === v);
      const one = () => {
        if (table === "application_manager") return db.apps.find(match) ?? null;
        if (table === "vsat_exam_settings") return db.settings;
        return null;
      };
      const many = () => {
        if (set) { db.updates.push({ table, set, where: where.map(([, c, v]) => [c, v] as [string, unknown]) }); return { error: null }; }
        if (table === "vsat_exam_dates") return { data: db.dates, error: null };
        return { data: [], error: null };
      };
      const b = {
        select: () => b,
        eq: (c: string, v: unknown) => { where.push(["eq", c, v]); return b; },
        ilike: (c: string, v: unknown) => { where.push(["ilike", c, v]); return b; },
        update: (s: Row) => { set = s; return b; },
        insert: (row: Row) => { db.inserts.push({ table, row }); return Promise.resolve({ error: null }); },
        maybeSingle: () => Promise.resolve({ data: one(), error: null }),
        then: (res: (v: unknown) => unknown, rej?: (e: unknown) => unknown) => Promise.resolve(many()).then(res, rej),
      };
      return b;
    },
  }),
}));

import { POST } from "./route";

const SECRET = "test-callback-secret";
const LEAD = "cd63605a-9216-4487-898f-97a15cf929ef";

/** The shape the live account pushed on 30 Nov (values changed). */
const live = (testId: string | null, testName = "VSAT", domainName = "April 2026") => ({
  OVERALL: {
    comp_code: "1553000", name: "Test Student", email: "VDM-TEST0001", registration_num: "",
    ...(testId ? { "Test Id": testId } : {}), testName, domainName,
    maximumMark: "200", obtainMark: "42", percentage: "21.0", totalQuestion: "50", totalQuestionAttempted: "20",
    correctAttempt: "12", incorrectAttempt: "8", leftBlank: "30",
    test_start_time: "2026-12-03 15:01:00", test_end_time: "2026-12-03 16:55:00",
  },
  SECTIONWISE: [
    { sectionName: "Maths", markObtainInSection: "14" },
    { sectionName: "Logical Reasoning", markObtainInSection: "16" },
    { sectionName: "Computer Science", markObtainInSection: "12" },
  ],
  reportLink: "https://wgc.wheebox.com/WAT-3/fromMail.obj?comp_code=1553000&id=VDM-TEST0001",
});

function call(kind: string, body: unknown, secret = SECRET) {
  const req = new Request(`https://staging.example/api/vsat/exam/wheebox-callback/${secret}/${kind}`, {
    method: "POST", headers: { "content-type": "application/json" }, body: JSON.stringify(body),
  });
  return POST(req, { params: Promise.resolve({ secret, kind }) });
}

const appUpdates = () => db.updates.filter((u) => u.table === "application_manager").map((u) => u.set);

beforeEach(() => {
  process.env.WHEEBOX_CALLBACK_SECRET = SECRET;
  db.apps = [{ lead_id: LEAD, application_id: "VDM-TEST0001", wheebox_login_id: "VDM-TEST0001", registered_email: "s@example.com", mock_result: null }];
  db.dates = [{ wheebox_test_id: "169872", test_name: null, domain_name: null }];
  db.settings = { mock_test_id: "167696", mock_test_name: "Mock Nov 2025", mock_domain_name: "Mock 2025" };
  db.inserts = [];
  db.updates = [];
});

describe("POST /api/vsat/exam/wheebox-callback/<secret>/<kind>", () => {
  it("a main-VSAT result pushed to the /mock URL is stored as the EXAM, never as the student-visible mock", async () => {
    const res = await call("mock", live("169872"));
    expect(res.status).toBe(200);
    expect(await res.json()).toEqual({ ok: true, matched: true, isMock: false, kind: "exam", applied: true });

    const ledger = db.inserts.find((i) => i.table === "vsat_exam_results")!.row;
    expect(ledger).toMatchObject({ application_id: "VDM-TEST0001", lead_id: LEAD, wheebox_test_id: "169872", is_mock: false });

    const sets = appUpdates();
    expect(sets).toHaveLength(1);
    expect(sets[0]).toMatchObject({ exam_given: true, exam_obtained_marks: 42, exam_max_marks: 200 });
    expect(sets[0]).not.toHaveProperty("mock_result");
    expect(sets[0]).not.toHaveProperty("mock_given");
  });

  it("the mock test pushed to the /exam URL is stored as the mock", async () => {
    const res = await call("exam", live("167696", "Mock Nov 2025", "Mock 2025"));
    expect(await res.json()).toMatchObject({ ok: true, isMock: true, kind: "mock", applied: true });
    const sets = appUpdates();
    expect(sets[0]).toMatchObject({ mock_given: true });
    expect(sets[0]).toHaveProperty("mock_result");
    expect(sets.some((s) => "exam_given" in s || "exam_obtained_marks" in s)).toBe(false);
  });

  it("a test we don't know goes to the admin ledger only and touches no student", async () => {
    const res = await call("mock", live("999999", "OCT PM TEST", "TestingPM"));
    expect(await res.json()).toMatchObject({ ok: true, matched: true, kind: "unknown_test", applied: false });
    expect(db.inserts.filter((i) => i.table === "vsat_exam_results")).toHaveLength(1);
    expect(appUpdates()).toHaveLength(0);
  });

  it("without a Test Id it goes by test name + domain set on the VSAT date", async () => {
    db.dates = [{ wheebox_test_id: "169872", test_name: "VSAT", domain_name: "April 2026" }];
    const res = await call("mock", live(null));
    expect(await res.json()).toMatchObject({ kind: "exam", isMock: false, applied: true });
    expect(appUpdates()[0]).toMatchObject({ exam_given: true });
  });

  it("a wrong secret is refused before anything is read or written", async () => {
    const res = await call("exam", live("169872"), "wrong-secret-xx");
    expect(res.status).toBe(403);
    expect(db.inserts).toHaveLength(0);
    expect(db.updates).toHaveLength(0);
  });
});
