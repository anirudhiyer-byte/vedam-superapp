/**
 * Ved chatbot · turn the AI's raw text into something safe to show. The AI is not trusted:
 *
 *   1. It must return one JSON object with a faq_id. Anything else → "error" (the student sees "try again";
 *      the question is NOT logged as unanswered, because the FAQ may well have the answer).
 *   2. faq_id NONE → "unanswered" (logged for the team). faq_id FEES → "fees" (the official links).
 *      An ID that is not in the FAQ list → "unanswered": the AI made it up.
 *   3. The rewritten answer is shown only if it stays inside the chosen FAQ:
 *        every number in it is a number of that FAQ (so no invented fee, date or percentage),
 *        every link in it is a link of that FAQ,
 *        it does not say "Vedam B.Tech" (the degree is the partner university's).
 *      Otherwise — or if the reply was cut off or empty — the team's own FAQ answer is shown word for word.
 *
 * Data structure: a Set of the FAQ's numbers / links per reply → O(length of the reply + the FAQ answer).
 */
import { RESERVED_IDS, type FaqMap } from "./faq";

export const ANSWER_MAX = 1200;

export type VedReply =
  | { kind: "answer"; faqId: string; text: string; source: "ai" | "faq" }
  | { kind: "fees" }
  | { kind: "unanswered" }
  | { kind: "error" };

/** The first {...} in the text, parsed. The AI sometimes wraps JSON in ``` fences or adds a word before it. */
function firstJsonObject(raw: string): Record<string, unknown> | null {
  const start = raw.indexOf("{");
  const end = raw.lastIndexOf("}");
  if (start < 0 || end <= start) return null;
  try {
    const v: unknown = JSON.parse(raw.slice(start, end + 1));
    return v && typeof v === "object" && !Array.isArray(v) ? (v as Record<string, unknown>) : null;
  } catch {
    return null;
  }
}

/** "₹1,000" and "1000" are the same number; "7" in "7 days" counts too. */
const numbersIn = (s: string): string[] => (s.match(/\d[\d,]*(?:\.\d+)?/g) ?? []).map((n) => n.replace(/,/g, "").replace(/\.0+$/, ""));
const linksIn = (s: string): string[] => (s.match(/(?:https?:\/\/|www\.)[^\s)>\]"']+/gi) ?? []).map((u) => u.replace(/[.,;:!?]+$/, "").toLowerCase());

const VEDAM_BTECH = /vedam(?:'s)?\s+b\.?\s?tech/i;

/** True when the rewritten text adds nothing the FAQ does not have (numbers, links, the forbidden degree phrase). */
export function staysInsideFaq(text: string, faqQuestion: string, faqAnswer: string): boolean {
  const source = `${faqQuestion}\n${faqAnswer}`;
  const okNumbers = new Set(numbersIn(source));
  if (numbersIn(text).some((n) => !okNumbers.has(n))) return false;
  const okLinks = new Set(linksIn(source));
  if (linksIn(text).some((u) => !okLinks.has(u))) return false;
  if (VEDAM_BTECH.test(text) && !VEDAM_BTECH.test(faqAnswer)) return false;
  return true;
}

/**
 * raw: the text the AI returned · faq: the list it was given · stopReason: the API's stop_reason.
 * Never throws.
 */
export function parseAiReply(raw: unknown, faq: FaqMap, stopReason?: string | null): VedReply {
  if (typeof raw !== "string" || !raw.trim()) return { kind: "error" };
  const o = firstJsonObject(raw);
  const id = o && typeof o.faq_id === "string" ? o.faq_id.trim() : "";
  if (!o || !id) return { kind: "error" };

  const upper = id.toUpperCase();
  if (upper === "NONE") return { kind: "unanswered" };
  if (upper === "FEES") return { kind: "fees" };
  const row = RESERVED_IDS.has(upper) ? undefined : faq.get(id);
  if (!row) return { kind: "unanswered" };

  const own: VedReply = { kind: "answer", faqId: row.id, text: row.answer.slice(0, ANSWER_MAX), source: "faq" };
  if (stopReason === "max_tokens" || typeof o.answer !== "string") return own;
  const text = o.answer.replace(/[\u0000-\u0008\u000B\u000C\u000E-\u001F\u007F]/g, "").replace(/\n{3,}/g, "\n\n").trim();
  if (!text || text.length > ANSWER_MAX || !staysInsideFaq(text, row.question, row.answer)) return own;
  return { kind: "answer", faqId: row.id, text, source: "ai" };
}
