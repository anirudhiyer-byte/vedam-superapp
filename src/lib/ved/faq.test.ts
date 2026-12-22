import { describe, expect, it, vi } from "vitest";
import { FAQ_MAX_ANSWER, FAQ_MAX_ROWS, VedFaqError, createFaqLoader, faqFromRows, parseCsv, parseFaqCsv, parseFaqCsvRows } from "./faq";

const HEAD = "FAQ ID,Admission Stage,Student Question,Answer";
const CSV = [
  HEAD,
  "FAQ-001,General,What is Vedam School of Technology?,A 4-year full-time program.",
  'FAQ-002,VSAT,"What is VSAT, exactly?","It is the entrance test. It says ""top 5%"".\nSecond line."',
  "FAQ-003,Hostel,What is the hostel fee?,",
  "FAQ-004,Application,What is the application fee?,\"The application fee is ₹1,000.\"",
].join("\r\n");

describe("parseCsv", () => {
  it("quotes, doubled quotes, commas and new lines inside quotes, CRLF, BOM", () => {
    expect(parseCsv('\uFEFFa,b\r\n"x, y","he said ""hi"""\n"line1\nline2",z')).toEqual([["a", "b"], ["x, y", 'he said "hi"'], ["line1\nline2", "z"]]);
  });
  it("empty text and a trailing new line", () => {
    expect(parseCsv("")).toEqual([]);
    expect(parseCsv("a,b\n")).toEqual([["a", "b"]]);
    expect(parseCsv("a,,c")).toEqual([["a", "", "c"]]);
  });
});

describe("parseFaqCsv", () => {
  it("reads rows with an answer and skips the ones without", () => {
    const faq = parseFaqCsv(CSV);
    expect([...faq.keys()]).toEqual(["FAQ-001", "FAQ-002", "FAQ-004"]);
    expect(faq.get("FAQ-002")).toEqual({ id: "FAQ-002", stage: "VSAT", question: "What is VSAT, exactly?", answer: 'It is the entrance test. It says "top 5%". Second line.' });
    expect(faq.get("FAQ-004")?.answer).toBe("The application fee is ₹1,000.");
  });
  it("finds the header below other rows, and columns in any order", () => {
    const faq = parseFaqCsv("## Sheet name: Website FAQ\nAnswer,Student Question,FAQ ID,Admission Stage\nYes.,Is it full time?,FAQ-9,General");
    expect(faq.get("FAQ-9")).toEqual({ id: "FAQ-9", stage: "General", question: "Is it full time?", answer: "Yes." });
  });
  it("skips bad IDs, reserved IDs and repeated IDs (first wins)", () => {
    const faq = parseFaqCsv([HEAD, "bad id!,G,Q1?,A1", ",G,Q2?,A2", "NONE,G,Q3?,A3", "fees,G,Q4?,A4", "FAQ-1,G,Q5?,first", "FAQ-1,G,Q6?,second"].join("\n"));
    expect([...faq.keys()]).toEqual(["FAQ-1"]);
    expect(faq.get("FAQ-1")?.answer).toBe("first");
  });
  it("cuts very long answers, removes control characters, caps the row count", () => {
    const long = parseFaqCsv(`${HEAD}\nFAQ-1,G,Q?,${"x".repeat(FAQ_MAX_ANSWER + 500)}\nFAQ-2,G,Q\u0007?,A\u0000B`);
    expect(long.get("FAQ-1")?.answer.length).toBe(FAQ_MAX_ANSWER);
    expect(long.get("FAQ-2")).toMatchObject({ question: "Q?", answer: "AB" });
    const many = parseFaqCsv([HEAD, ...Array.from({ length: FAQ_MAX_ROWS + 50 }, (_, i) => `FAQ-${i},G,Q${i}?,A${i}`)].join("\n"));
    expect(many.size).toBe(FAQ_MAX_ROWS);
  });
  it("no header, a web page instead of CSV, empty or non-string input → empty map", () => {
    expect(parseFaqCsv("just,some,cells\n1,2,3").size).toBe(0);
    expect(parseFaqCsv("<!doctype html><html><body>Sign in</body></html>").size).toBe(0);
    expect(parseFaqCsv("").size).toBe(0);
    expect(parseFaqCsv(undefined as unknown as string).size).toBe(0);
    expect(parseFaqCsv("FAQ ID,Something else\nFAQ-1,x").size).toBe(0);
  });
});

describe("parseFaqCsvRows (admin import)", () => {
  it("keeps rows without an answer as drafts, in sheet order", () => {
    expect(parseFaqCsvRows(CSV)).toEqual([
      { id: "FAQ-001", stage: "General", question: "What is Vedam School of Technology?", answer: "A 4-year full-time program." },
      { id: "FAQ-002", stage: "VSAT", question: "What is VSAT, exactly?", answer: 'It is the entrance test. It says "top 5%". Second line.' },
      { id: "FAQ-003", stage: "Hostel", question: "What is the hostel fee?", answer: "" },
      { id: "FAQ-004", stage: "Application", question: "What is the application fee?", answer: "The application fee is ₹1,000." },
    ]);
  });
  it("skips bad, reserved and repeated IDs and rows without a question; other tabs of an export are ignored", () => {
    const rows = parseFaqCsvRows([HEAD, "bad id!,G,Q?,A", "NONE,G,Q?,A", "FAQ-1,G,,A", "FAQ-2,G,Q2?,A2", "FAQ-2,G,again?,B", "## Sheet name: Interested Students", "Submitted,Name,Phone,Language", "22 Dec,Asha,9876543210,en"].join("\n"));
    expect(rows).toEqual([{ id: "FAQ-2", stage: "G", question: "Q2?", answer: "A2" }]);
    expect(JSON.stringify(rows)).not.toContain("9876543210");
  });
  it("student data from other tabs can never become a FAQ row, with or without the tab marker", () => {
    const other = ["Date (IST),IP Address,Questions Asked,Last Updated (UTC)", "2026-12-20,203.0.113.7,4,2026-12-20 10:00", "dev-8f3a21,2026-12-01,2026-12-20,3",
      "Submitted,Name,Phone,Language", "a1b2c3d4-e5f6,Asha Rao,9876543210,en"];
    for (const csv of [[HEAD, "FAQ-1,G,Q1?,A1", "## Sheet name: Daily Usage", ...other, "FAQ-7,G,after the marker?,ignored"], [HEAD, "FAQ-1,G,Q1?,A1", ...other]]) {
      const rows = parseFaqCsvRows(csv.join("\n"));
      expect(rows.map((r) => r.id)).toEqual(["FAQ-1"]);
      expect(JSON.stringify(rows)).not.toMatch(/203\.0\.113\.7|9876543210|Asha|dev-8f3a21/);
    }
  });
  it("no header / empty / not a string → []", () => {
    expect(parseFaqCsvRows("a,b\n1,2")).toEqual([]);
    expect(parseFaqCsvRows("")).toEqual([]);
    expect(parseFaqCsvRows(null as unknown as string)).toEqual([]);
  });
});

describe("faqFromRows (what Ved answers from)", () => {
  const ROWS = [
    { id: "FAQ-001", stage: "VSAT", question: "What is VSAT?", answer: "The entrance test." },
    { id: "FAQ-002", stage: "Hostel", question: "What is the hostel fee?", answer: "" },
    { id: "FAQ-003", stage: "General", question: " Is it  full time? ", answer: "Yes.\u0000" },
  ];
  it("answered rows only, text cleaned, order kept", () => {
    const faq = faqFromRows(ROWS);
    expect([...faq.keys()]).toEqual(["FAQ-001", "FAQ-003"]);
    expect(faq.get("FAQ-003")).toEqual({ id: "FAQ-003", stage: "General", question: "Is it full time?", answer: "Yes." });
  });
  it("wrong shapes, bad / reserved / repeated IDs are dropped; not an array → empty", () => {
    const faq = faqFromRows([null, "x", 5, {}, { id: 1, question: "q", answer: "a" }, { id: "FAQ-1", question: "q" }, { id: "bad id!", question: "q", answer: "a" },
      { id: "FEES", question: "q", answer: "a" }, { id: "none", question: "q", answer: "a" }, { id: "FAQ-9", question: "q?", answer: "first" }, { id: "FAQ-9", question: "q?", answer: "second" },
      { id: "constructor", question: "q?", answer: "a", stage: 7 }]);
    expect([...faq.keys()]).toEqual(["FAQ-9", "constructor"]);
    expect(faq.get("FAQ-9")?.answer).toBe("first");
    expect(faq.get("constructor")?.stage).toBe("");
    for (const v of [null, undefined, "rows", 5, {}, { rows: ROWS }]) expect(faqFromRows(v).size).toBe(0);
  });
  it("very long cells are cut and the row count is capped", () => {
    expect(faqFromRows([{ id: "FAQ-1", question: "q?", answer: "x".repeat(FAQ_MAX_ANSWER + 9) }]).get("FAQ-1")?.answer.length).toBe(FAQ_MAX_ANSWER);
    expect(faqFromRows(Array.from({ length: FAQ_MAX_ROWS + 20 }, (_, i) => ({ id: `F-${i}`, question: "q?", answer: "a" }))).size).toBe(FAQ_MAX_ROWS);
  });
});

describe("createFaqLoader (reads the database rows, cached per server instance)", () => {
  const ROWS = [{ id: "FAQ-001", stage: "VSAT", question: "What is VSAT?", answer: "The entrance test." }, { id: "FAQ-002", stage: "G", question: "Full time?", answer: "Yes." }];

  it("loads once, then serves from the cache until the 2 minutes are over", async () => {
    let t = 0;
    const f = vi.fn(async () => ROWS);
    const loader = createFaqLoader({ fetchRows: f, now: () => t });
    expect((await loader.load()).size).toBe(2);
    t = 119_000;
    await loader.load();
    expect(f).toHaveBeenCalledTimes(1);
    t = 120_001;
    await loader.load();
    expect(f).toHaveBeenCalledTimes(2);
  });

  it("an edit in the admin page shows up after the next refresh", async () => {
    let t = 0;
    let rows = ROWS;
    const loader = createFaqLoader({ fetchRows: async () => rows, now: () => t });
    expect((await loader.load()).get("FAQ-002")?.answer).toBe("Yes.");
    rows = [ROWS[0], { ...ROWS[1], answer: "Yes, on campus." }];
    expect((await loader.load()).get("FAQ-002")?.answer).toBe("Yes.");
    t = 120_001;
    expect((await loader.load()).get("FAQ-002")?.answer).toBe("Yes, on campus.");
  });

  it("many callers at the same time share one read", async () => {
    const f = vi.fn(async () => ROWS);
    const loader = createFaqLoader({ fetchRows: f });
    await Promise.all([loader.load(), loader.load(), loader.load()]);
    expect(f).toHaveBeenCalledTimes(1);
  });

  it("a failed refresh keeps the old list and tries again after a minute", async () => {
    let t = 0;
    let fail = false;
    const f = vi.fn(async () => { if (fail) throw new Error("db down"); return ROWS; });
    const loader = createFaqLoader({ fetchRows: f, now: () => t });
    await loader.load();
    fail = true;
    t = 121_000;
    expect((await loader.load()).size).toBe(2); // old list
    t += 30_000;
    await loader.load();
    expect(f).toHaveBeenCalledTimes(2); // not hammering the database
    fail = false;
    t += 31_000;
    await loader.load();
    expect(f).toHaveBeenCalledTimes(3);
  });

  it("nothing loaded yet: the read fails, or there is no answered FAQ → VedFaqError", async () => {
    const code = (p: Promise<unknown>) => p.then(() => "no error", (e) => (e instanceof VedFaqError ? e.code : "other"));
    expect(await code(createFaqLoader({ fetchRows: async () => { throw new Error("42501"); } }).load())).toBe("FETCH_FAILED");
    expect(await code(createFaqLoader({ fetchRows: async () => [] }).load())).toBe("EMPTY");
    expect(await code(createFaqLoader({ fetchRows: async () => ({ message: "permission denied" }) }).load())).toBe("EMPTY");
    expect(await code(createFaqLoader({ fetchRows: async () => [{ id: "FAQ-1", question: "q?", answer: "" }] }).load())).toBe("EMPTY");
  });
});
