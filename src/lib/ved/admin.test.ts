import { describe, expect, it } from "vitest";
import { adminError, checkFaq, csvName, faqCsv, faqState, fmtIst, importSummary, searchFaqs, unansweredCsv, type AdminFaq, type Unanswered } from "./admin";
import { parseFaqCsvRows } from "./faq";
import { readFileSync } from "node:fs";
import { join } from "node:path";

const F = (over: Partial<AdminFaq>): AdminFaq => ({ id: "FAQ-001", stage: "VSAT", question: "What is VSAT?", answer: "The entrance test.", active: true, updated_at: "2026-12-22T09:35:00Z", updated_by: "admin@vedam.org", ...over });

describe("faqState", () => {
  it("live, draft (no answer yet), hidden", () => {
    expect(faqState(F({}))).toBe("live");
    expect(faqState(F({ answer: "  " }))).toBe("draft");
    expect(faqState(F({ active: false }))).toBe("hidden");
    expect(faqState(F({ active: false, answer: "" }))).toBe("hidden");
  });
});

describe("adminError / checkFaq", () => {
  it("known codes get their own line; anything else a generic one", () => {
    expect(adminError("FORBIDDEN")).toMatch(/admins/);
    expect(adminError("QUESTION_LENGTH")).toMatch(/300/);
    for (const v of ["HACKED", "constructor", "", null, undefined, 5, {}]) expect(adminError(v)).toBe("Something went wrong. Please try again.");
  });
  it("question 1–300 characters, answer at most 1500 (after white space is squeezed)", () => {
    expect(checkFaq("What is VSAT?", "The test.")).toBeNull();
    expect(checkFaq("What is VSAT?", "")).toBeNull();
    expect(checkFaq("   ", "a")).toMatch(/question/);
    expect(checkFaq("q".repeat(301), "a")).toMatch(/question/);
    expect(checkFaq("q?", "a".repeat(1501))).toMatch(/answer/);
    expect(checkFaq("q?", "a".repeat(1500) + "   ")).toBeNull();
  });
});

describe("searchFaqs", () => {
  const rows = [F({}), F({ id: "FAQ-025", stage: "Application", question: "What is the application fee?", answer: "₹1,000." }), F({ id: "FAQ-066", stage: "Hostel", question: "What is the hostel fee?", answer: "" })];
  it("every word must match, any letter case, across id / stage / question / answer", () => {
    expect(searchFaqs(rows, "FEE").map((r) => r.id)).toEqual(["FAQ-025", "FAQ-066"]);
    expect(searchFaqs(rows, "fee hostel").map((r) => r.id)).toEqual(["FAQ-066"]);
    expect(searchFaqs(rows, "faq-025").map((r) => r.id)).toEqual(["FAQ-025"]);
    expect(searchFaqs(rows, "1,000")).toHaveLength(1);
    expect(searchFaqs(rows, "nothing here")).toEqual([]);
    expect(searchFaqs(rows, "   ")).toBe(rows);
  });
});

describe("CSV export", () => {
  it("FAQ export can be read back by the import parser (same columns)", () => {
    const rows = [F({}), F({ id: "FAQ-002", question: 'He said "hi", ok?', answer: "Line one,\nline two", active: false }), F({ id: "FAQ-003", answer: "" })];
    const csv = faqCsv(rows);
    expect(csv.split("\r\n")[0]).toBe("FAQ ID,Admission Stage,Student Question,Answer,Status,Updated (IST),Updated by");
    expect(parseFaqCsvRows(csv)).toEqual([
      { id: "FAQ-001", stage: "VSAT", question: "What is VSAT?", answer: "The entrance test." },
      { id: "FAQ-002", stage: "VSAT", question: 'He said "hi", ok?', answer: "Line one, line two" },
      { id: "FAQ-003", stage: "VSAT", question: "What is VSAT?", answer: "" },
    ]);
    expect(csv).toContain(",Hidden,");
    expect(csv).toContain(",No answer yet,");
  });
  it("a cell that starts like a formula is made harmless (a student wrote the unanswered question)", () => {
    const u: Unanswered[] = [{ id: 1, question: '=HYPERLINK("https://evil.example","click")', status: "new", note: "+1 note", created_at: "2026-12-22T09:35:00Z", handled_at: null, handled_by: null },
      { id: 2, question: "@SUM(A1)", status: "ignored", note: null, created_at: "bad date", handled_at: "2026-12-22T10:00:00Z", handled_by: "admin@vedam.org" }];
    const lines = unansweredCsv(u).split("\r\n");
    expect(lines[0]).toBe("Asked (IST),Question,Status,Note,Handled (IST),Handled by");
    expect(lines[1]).toContain(`"'=HYPERLINK(""https://evil.example"",""click"")"`);
    expect(lines[1]).toContain("'+1 note");
    expect(lines[2].startsWith(",'@SUM(A1),ignored,,")).toBe(true);
  });
  it("file names carry the day", () => {
    expect(csvName("faq", new Date(2026, 11, 5))).toBe("ved-faq-2026-12-05.csv");
    expect(csvName("unanswered", new Date(2027, 0, 22))).toBe("ved-unanswered-2027-01-22.csv");
  });
});

describe("fmtIst / importSummary", () => {
  it("India time; empty for missing or bad values", () => {
    expect(fmtIst("2026-12-22T09:35:00Z")).toMatch(/22 Dec 2026, 3:05 pm/i);
    expect(fmtIst(null)).toBe("");
    expect(fmtIst("junk")).toBe("");
  });
  it("says what an import file holds", () => {
    expect(importSummary([{ id: "FAQ-1", stage: "", question: "q?", answer: "a" }, { id: "FAQ-2", stage: "", question: "q?", answer: "" }])).toBe("2 FAQ rows found (1 with an answer, 1 without).");
    expect(importSummary([])).toMatch(/No FAQ rows found/);
  });
});

describe("the admin page is readable on the black admin surface", () => {
  // Found on staging, 22 Dec 2026: the admin shell is always black (AdminShell: bg-black text-white), but the page
  // used the site's theme colours, which turn dark in a light-theme browser → dark text on black.
  // Admin pages must use the fixed admin kit (src/components/admin/ui/vx.ts), never the theme tokens.
  const source = readFileSync(join(process.cwd(), "src/components/admin/ved-admin.tsx"), "utf8");
  it("uses no theme-dependent colour class", () => {
    const themed = source.match(/\b(?:text|bg|border|divide|placeholder:text|hover:bg|hover:text)-(?:foreground|heading|muted|background|surface|surface-warm|border|border-strong)\b(?![-\w])/g) ?? [];
    expect(themed).toEqual([]);
    expect(source).not.toMatch(/rgb\(var\(--/);
  });
  it("is built from the admin kit", () => {
    expect(source).toMatch(/from "@\/components\/admin\/ui\/vx"/);
    for (const recipe of ["vx.h1", "vx.card", "vx.input", "vx.textarea", "vx.error", "vx.ok"]) expect(source).toContain(recipe);
  });
});

