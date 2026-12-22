import { describe, expect, it, vi } from "vitest";
import { FAQ_MAX_ANSWER, FAQ_MAX_ROWS, VedFaqError, createFaqLoader, isAllowedFaqUrl, parseCsv, parseFaqCsv } from "./faq";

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

describe("isAllowedFaqUrl", () => {
  it("only an https Google Sheets link", () => {
    expect(isAllowedFaqUrl("https://docs.google.com/spreadsheets/d/e/abc/pub?gid=0&single=true&output=csv")).toBe(true);
    for (const u of ["http://docs.google.com/spreadsheets/d/e/abc/pub", "https://docs.google.com.evil.example/spreadsheets/x", "https://evil.example/spreadsheets/x",
      "https://docs.google.com/document/d/abc", "file:///etc/passwd", "http://169.254.169.254/latest/meta-data", "not a url", ""]) {
      expect(isAllowedFaqUrl(u)).toBe(false);
    }
  });
});

describe("createFaqLoader", () => {
  const URL_OK = "https://docs.google.com/spreadsheets/d/e/abc/pub?output=csv";
  const ok = (body: string) => vi.fn(async () => new Response(body, { status: 200 }));

  it("loads once, then serves from the cache until the 10 minutes are over", async () => {
    let t = 0;
    const f = ok(CSV);
    const loader = createFaqLoader({ url: () => URL_OK, fetch: f as unknown as typeof fetch, now: () => t });
    expect((await loader.load()).size).toBe(3);
    t = 9 * 60_000;
    await loader.load();
    expect(f).toHaveBeenCalledTimes(1);
    t = 10 * 60_000 + 1;
    await loader.load();
    expect(f).toHaveBeenCalledTimes(2);
  });

  it("many callers at the same time share one fetch", async () => {
    const f = ok(CSV);
    const loader = createFaqLoader({ url: () => URL_OK, fetch: f as unknown as typeof fetch });
    await Promise.all([loader.load(), loader.load(), loader.load()]);
    expect(f).toHaveBeenCalledTimes(1);
  });

  it("a failed refresh keeps the old list and tries again after a minute", async () => {
    let t = 0;
    let fail = false;
    const f = vi.fn(async () => (fail ? new Response("down", { status: 500 }) : new Response(CSV, { status: 200 })));
    const loader = createFaqLoader({ url: () => URL_OK, fetch: f as unknown as typeof fetch, now: () => t });
    await loader.load();
    fail = true;
    t = 11 * 60_000;
    expect((await loader.load()).size).toBe(3); // old list
    t += 30_000;
    await loader.load();
    expect(f).toHaveBeenCalledTimes(2); // not hammering the sheet
    fail = false;
    t += 31_000;
    await loader.load();
    expect(f).toHaveBeenCalledTimes(3);
  });

  it("nothing loaded yet: no URL, a bad URL, a failed fetch, a page that is not the CSV → VedFaqError", async () => {
    const code = (p: Promise<unknown>) => p.then(() => "no error", (e) => (e instanceof VedFaqError ? e.code : "other"));
    expect(await code(createFaqLoader({ url: () => undefined }).load())).toBe("NOT_CONFIGURED");
    const never = vi.fn();
    expect(await code(createFaqLoader({ url: () => "https://evil.example/x.csv", fetch: never as unknown as typeof fetch }).load())).toBe("BAD_URL");
    expect(never).not.toHaveBeenCalled();
    const boom = vi.fn(async () => { throw new Error("network"); });
    expect(await code(createFaqLoader({ url: () => URL_OK, fetch: boom as unknown as typeof fetch }).load())).toBe("FETCH_FAILED");
    expect(await code(createFaqLoader({ url: () => URL_OK, fetch: ok("<html>Sign in</html>") as unknown as typeof fetch }).load())).toBe("EMPTY");
    expect(await code(createFaqLoader({ url: () => URL_OK, fetch: ok("x".repeat(1_000_001)) as unknown as typeof fetch }).load())).toBe("FETCH_FAILED");
  });
});
