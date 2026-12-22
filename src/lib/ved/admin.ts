/**
 * Ved chatbot · helpers for the admin page (/admin/ved): types, CSV export, messages. Pure functions, unit-tested
 * in admin.test.ts. Every read and write goes through the ved_admin_* database functions, which check is_admin()
 * themselves (migrations 0268, 0271); the page only shows what they return.
 */
import { csvCell } from "@/lib/counsellor/request";
import { FAQ_MAX_ANSWER, FAQ_MAX_QUESTION, type FaqRow } from "./faq";

export type AdminFaq = { id: string; stage: string; question: string; answer: string; active: boolean; updated_at: string; updated_by: string | null };
export type FaqFilter = "all" | "live" | "draft" | "hidden";
export type FaqCounts = Record<FaqFilter, number>;

export type UnansweredStatus = "new" | "added_to_faq" | "ignored";
export type UnansweredFilter = UnansweredStatus | "all";
export type Unanswered = { id: number; question: string; status: UnansweredStatus; note: string | null; created_at: string; handled_at: string | null; handled_by: string | null };
export type UnansweredCounts = Record<UnansweredFilter, number>;

export const FAQ_FILTERS: { id: FaqFilter; label: string }[] = [
  { id: "all", label: "All" }, { id: "live", label: "Live" }, { id: "draft", label: "No answer yet" }, { id: "hidden", label: "Hidden" },
];
export const UNANSWERED_FILTERS: { id: UnansweredFilter; label: string }[] = [
  { id: "new", label: "New" }, { id: "added_to_faq", label: "Added to FAQ" }, { id: "ignored", label: "Ignored" }, { id: "all", label: "All" },
];

/** live = Ved uses it · draft = no answer yet · hidden = switched off */
export const faqState = (f: Pick<AdminFaq, "active" | "answer">): Exclude<FaqFilter, "all"> => (!f.active ? "hidden" : f.answer.trim() ? "live" : "draft");
export const FAQ_STATE_LABEL: Record<Exclude<FaqFilter, "all">, string> = { live: "Live", draft: "No answer yet", hidden: "Hidden" };

const ERRORS: Record<string, string> = {
  FORBIDDEN: "Only admins can open this page.",
  NOT_LOGGED_IN: "Please log in again.",
  NOT_FOUND: "This row no longer exists. Reload the list.",
  QUESTION_LENGTH: `The question must be 1 to ${FAQ_MAX_QUESTION} characters.`,
  ANSWER_LENGTH: `The answer can be at most ${FAQ_MAX_ANSWER} characters.`,
  BAD_REQUEST: "That could not be saved. Please check the fields and try again.",
};
/** What the admin reads for a code from a ved_admin_* function (unknown codes and network errors → a generic line). */
export const adminError = (code: unknown): string => (typeof code === "string" && Object.prototype.hasOwnProperty.call(ERRORS, code) ? ERRORS[code] : "Something went wrong. Please try again.");

/** Check an edited FAQ before sending it (the database checks again). */
export function checkFaq(question: string, answer: string): string | null {
  const q = question.replace(/\s+/g, " ").trim();
  if (q.length < 1 || q.length > FAQ_MAX_QUESTION) return ERRORS.QUESTION_LENGTH;
  if (answer.replace(/\s+/g, " ").trim().length > FAQ_MAX_ANSWER) return ERRORS.ANSWER_LENGTH;
  return null;
}

/** Search box: every word must be in the id, stage, question or answer (any letter case). O(rows × words). */
export function searchFaqs(rows: AdminFaq[], query: string): AdminFaq[] {
  const terms = query.toLowerCase().split(/\s+/).filter(Boolean);
  if (terms.length === 0) return rows;
  return rows.filter((r) => { const hay = `${r.id} ${r.stage} ${r.question} ${r.answer}`.toLowerCase(); return terms.every((t) => hay.includes(t)); });
}

/** India time, e.g. "22 Dec 2026, 3:05 pm". */
export function fmtIst(iso: string | null | undefined): string {
  if (!iso) return "";
  const d = new Date(iso);
  return Number.isNaN(d.getTime()) ? "" : d.toLocaleString("en-IN", { timeZone: "Asia/Kolkata", day: "numeric", month: "short", year: "numeric", hour: "numeric", minute: "2-digit", hour12: true });
}

const line = (cells: (string | number | null | undefined)[]) => cells.map(csvCell).join(",");

/** Same four columns the import reads, plus the status, so an export can be edited in a sheet and imported again. */
export function faqCsv(rows: AdminFaq[]): string {
  return [line(["FAQ ID", "Admission Stage", "Student Question", "Answer", "Status", "Updated (IST)", "Updated by"]),
    ...rows.map((r) => line([r.id, r.stage, r.question, r.answer, FAQ_STATE_LABEL[faqState(r)], fmtIst(r.updated_at), r.updated_by]))].join("\r\n");
}

export function unansweredCsv(rows: Unanswered[]): string {
  return [line(["Asked (IST)", "Question", "Status", "Note", "Handled (IST)", "Handled by"]),
    ...rows.map((r) => line([fmtIst(r.created_at), r.question, r.status, r.note, fmtIst(r.handled_at), r.handled_by]))].join("\r\n");
}

export const csvName = (what: "faq" | "unanswered", d = new Date()): string =>
  `ved-${what}-${d.getFullYear()}-${String(d.getMonth() + 1).padStart(2, "0")}-${String(d.getDate()).padStart(2, "0")}.csv`;

/** What the admin sees before confirming an import. */
export const importSummary = (rows: FaqRow[]): string => {
  const answered = rows.filter((r) => r.answer).length;
  return rows.length === 0 ? "No FAQ rows found. The file needs the columns FAQ ID, Admission Stage, Student Question, Answer and IDs like FAQ-012."
    : `${rows.length} FAQ rows found (${answered} with an answer, ${rows.length - answered} without).`;
};
