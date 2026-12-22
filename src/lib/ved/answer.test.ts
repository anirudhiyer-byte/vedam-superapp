import { describe, expect, it } from "vitest";
import { ANSWER_MAX, parseAiReply, staysInsideFaq } from "./answer";
import { parseFaqCsv } from "./faq";

const faq = parseFaqCsv([
  "FAQ ID,Admission Stage,Student Question,Answer",
  "FAQ-001,VSAT,What is VSAT?,VSAT is the entrance test of Vedam School of Technology.",
  'FAQ-025,Application,What is the application fee?,"The application fee is ₹1,000 and is non-refundable."',
  'FAQ-048,Refund,How does the seat-blocking fee refund work?,"Within 7 days of payment, 90% refund; after that, no refund."',
  "FAQ-070,General,Where can I read more?,See https://www.vedam.org/faqs for details.",
].join("\n"));
const VSAT = "VSAT is the entrance test of Vedam School of Technology.";

describe("parseAiReply · good replies", () => {
  it("a rewritten answer for a real FAQ", () => {
    expect(parseAiReply('{"faq_id":"FAQ-001","answer":"VSAT Vedam ka entrance test hai."}', faq))
      .toEqual({ kind: "answer", faqId: "FAQ-001", text: "VSAT Vedam ka entrance test hai.", source: "ai" });
  });
  it("JSON inside code fences or after a stray word", () => {
    expect(parseAiReply('```json\n{"faq_id":"FAQ-001","answer":"It is the entrance test."}\n```', faq)).toMatchObject({ kind: "answer", source: "ai" });
    expect(parseAiReply('Sure! {"faq_id":"NONE"}', faq)).toEqual({ kind: "unanswered" });
  });
  it("numbers that are in the FAQ may be repeated (with or without commas)", () => {
    expect(parseAiReply('{"faq_id":"FAQ-025","answer":"Application fee Rs 1000 hai, non-refundable."}', faq)).toMatchObject({ source: "ai" });
    expect(parseAiReply('{"faq_id":"FAQ-048","answer":"7 din ke andar 90% refund milta hai."}', faq)).toMatchObject({ source: "ai" });
  });
  it("NONE and FEES (any letter case)", () => {
    expect(parseAiReply('{"faq_id":"NONE"}', faq)).toEqual({ kind: "unanswered" });
    expect(parseAiReply('{"faq_id":"none"}', faq)).toEqual({ kind: "unanswered" });
    expect(parseAiReply('{"faq_id":"FEES"}', faq)).toEqual({ kind: "fees" });
    expect(parseAiReply('{"faq_id":"FEES","answer":"The fee is ₹18,50,000"}', faq)).toEqual({ kind: "fees" });
  });
});

describe("parseAiReply · the AI is not trusted", () => {
  it("an invented fee amount → the team's own FAQ answer, word for word", () => {
    expect(parseAiReply('{"faq_id":"FAQ-001","answer":"VSAT is the test. The program fee is ₹18,50,000."}', faq))
      .toEqual({ kind: "answer", faqId: "FAQ-001", text: VSAT, source: "faq" });
  });
  it("a changed number (₹1,000 → ₹10,000, 90% → 100%) → FAQ answer", () => {
    expect(parseAiReply('{"faq_id":"FAQ-025","answer":"The application fee is ₹10,000."}', faq)).toMatchObject({ source: "faq" });
    expect(parseAiReply('{"faq_id":"FAQ-048","answer":"You get a 100% refund within 7 days."}', faq)).toMatchObject({ source: "faq" });
  });
  it("a link that is not in the FAQ → FAQ answer; the FAQ's own link is fine", () => {
    expect(parseAiReply('{"faq_id":"FAQ-001","answer":"Apply at https://evil.example/apply now."}', faq)).toMatchObject({ source: "faq" });
    expect(parseAiReply('{"faq_id":"FAQ-001","answer":"Visit www.evil.example"}', faq)).toMatchObject({ source: "faq" });
    expect(parseAiReply('{"faq_id":"FAQ-070","answer":"Details: https://www.vedam.org/faqs."}', faq)).toMatchObject({ source: "ai" });
  });
  it('"Vedam B.Tech" → FAQ answer', () => {
    expect(parseAiReply('{"faq_id":"FAQ-001","answer":"VSAT is the test for the Vedam B.Tech."}', faq)).toMatchObject({ source: "faq" });
    expect(parseAiReply('{"faq_id":"FAQ-001","answer":"VSAT is for Vedam\'s BTech."}', faq)).toMatchObject({ source: "faq" });
  });
  it("a FAQ ID that does not exist → unanswered (never shown)", () => {
    expect(parseAiReply('{"faq_id":"FAQ-999","answer":"Made up."}', faq)).toEqual({ kind: "unanswered" });
    expect(parseAiReply('{"faq_id":"constructor","answer":"x"}', faq)).toEqual({ kind: "unanswered" });
    expect(parseAiReply('{"faq_id":"__proto__","answer":"x"}', faq)).toEqual({ kind: "unanswered" });
  });
  it("cut off, empty, too long or wrong-type answer → FAQ answer", () => {
    expect(parseAiReply('{"faq_id":"FAQ-001","answer":"VSAT is the entr"}', faq, "max_tokens")).toMatchObject({ source: "faq", text: VSAT });
    expect(parseAiReply('{"faq_id":"FAQ-001","answer":"   "}', faq)).toMatchObject({ source: "faq" });
    expect(parseAiReply('{"faq_id":"FAQ-001"}', faq)).toMatchObject({ source: "faq" });
    expect(parseAiReply('{"faq_id":"FAQ-001","answer":["a"]}', faq)).toMatchObject({ source: "faq" });
    expect(parseAiReply(JSON.stringify({ faq_id: "FAQ-001", answer: "a".repeat(ANSWER_MAX + 1) }), faq)).toMatchObject({ source: "faq" });
  });
  it("control characters are removed from a good answer", () => {
    expect(parseAiReply(JSON.stringify({ faq_id: "FAQ-001", answer: "It is\u0000 the\u0007 test.\n\n\n\nOk." }), faq))
      .toMatchObject({ text: "It is the test.\n\nOk.", source: "ai" });
  });
});

describe("parseAiReply · broken output → error (not logged as unanswered)", () => {
  it.each([["plain text", "VSAT is the entrance test."], ["broken JSON", '{"faq_id":"FAQ-001","answer":"x'], ["an array", '["FAQ-001"]'],
    ["no faq_id", '{"answer":"x"}'], ["faq_id not a string", '{"faq_id":1}'], ["empty", ""], ["spaces", "   "]])("%s", (_n, raw) => {
    expect(parseAiReply(raw, faq)).toEqual({ kind: "error" });
  });
  it("non-strings never throw", () => {
    for (const v of [null, undefined, 5, {}, []]) expect(parseAiReply(v, faq)).toEqual({ kind: "error" });
  });
});

describe("staysInsideFaq", () => {
  it("numbers and links must come from the FAQ; words are free", () => {
    expect(staysInsideFaq("Fee 1000 hai", "What is the application fee?", "The fee is ₹1,000.")).toBe(true);
    expect(staysInsideFaq("Fee 1,000.00 hai", "q", "The fee is ₹1,000.")).toBe(true);
    expect(staysInsideFaq("Fee 5000 hai", "q", "The fee is ₹1,000.")).toBe(false);
    expect(staysInsideFaq("Class 12 ke baad", "Which Class 12 years?", "2026 or 2027.")).toBe(true);
    expect(staysInsideFaq("No numbers here", "q", "a")).toBe(true);
  });
});
