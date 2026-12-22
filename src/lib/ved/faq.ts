/**
 * Ved chatbot · the FAQ list. It lives in the database (public.ved_faq, migration 0271; owner's decision of
 * 22 Dec 2026, replacing the published Google Sheet). The team edits it in the admin page; Ved only reads it.
 * Pure functions: the chat route supplies the database read, the admin page uses the CSV parser for "Import CSV".
 *
 * CSV columns for an import (header row, any order): FAQ ID · Admission Stage · Student Question · Answer.
 * Ved uses a row only when it has an answer; rows without one are drafts the team is still writing.
 *
 * Data structure: Map<FAQ ID, Faq>, built once per refresh → O(1) check that the AI picked a real FAQ.
 *   Not used: an array (O(n) per check), a database read on every message (an extra query each time for data
 *   that changes a few times a month).
 * Cost: one database read of ~100 short rows every 2 minutes per server instance; ~20 KB in memory.
 *   Trade-off: an edit in the admin page reaches Ved within about 2 minutes, not at once.
 */

export type Faq = { id: string; stage: string; question: string; answer: string };
export type FaqMap = ReadonlyMap<string, Faq>;

/** Same shape as ved_messages.faq_id in migration 0268. */
export const FAQ_ID_RE = /^[A-Za-z0-9_-]{1,32}$/;
/** Words the AI uses instead of a FAQ ID; a sheet row may not use them. */
export const RESERVED_IDS: ReadonlySet<string> = new Set(["NONE", "FEES"]);

export const FAQ_MAX_ROWS = 400;
export const FAQ_MAX_QUESTION = 300;
export const FAQ_MAX_ANSWER = 1500;

/** RFC 4180 CSV → rows of cells. Handles quotes, "" inside quotes, commas and new lines inside quotes, CRLF, BOM. O(n). */
export function parseCsv(text: string): string[][] {
  const rows: string[][] = [];
  let row: string[] = [];
  let cell = "";
  let quoted = false;
  const src = text.charCodeAt(0) === 0xfeff ? text.slice(1) : text;
  for (let i = 0; i < src.length; i++) {
    const c = src[i];
    if (quoted) {
      if (c === '"') {
        if (src[i + 1] === '"') { cell += '"'; i++; } else quoted = false;
      } else cell += c;
    } else if (c === '"' && cell === "") quoted = true;
    else if (c === ",") { row.push(cell); cell = ""; }
    else if (c === "\n" || c === "\r") {
      if (c === "\r" && src[i + 1] === "\n") i++;
      row.push(cell); cell = "";
      rows.push(row); row = [];
    } else cell += c;
  }
  if (cell !== "" || row.length > 0) { row.push(cell); rows.push(row); }
  return rows;
}

const clean = (v: string | undefined): string =>
  (v ?? "").replace(/[\u0000-\u0008\u000B\u000C\u000E-\u001F\u007F]/g, "").replace(/\s+/g, " ").trim();

/** One row as the admin import sends it to ved_admin_faq_import (the answer may be empty: a draft). */
export type FaqRow = { id: string; stage: string; question: string; answer: string };

/** An imported row must carry the team's own kind of ID: FAQ-1 … FAQ-999999. */
export const IMPORT_ID_RE = /^FAQ-\d{1,6}$/;

/**
 * CSV text → rows, for the admin page's "Import CSV". Skips: rows before the header, rows whose ID is not
 * FAQ-<number>, rows without a question, repeated IDs (the first one wins), anything after FAQ_MAX_ROWS. Long cells
 * are cut. Rows without an answer are kept (drafts). Returns [] when there is no header row with the column names.
 *
 * Privacy: the team's workbook has other tabs with student data (sessions, devices, phone numbers, IP addresses).
 * Only FAQ rows may come out of this function, so (1) reading stops where another tab starts ("## Sheet name: …"
 * in a multi-tab export, or a second header-like row), and (2) only FAQ-<number> IDs pass: a date, a device ID or
 * a session ID in the first column can never become a FAQ row.
 */
export function parseFaqCsvRows(text: string): FaqRow[] {
  const out: FaqRow[] = [];
  if (typeof text !== "string" || !text) return out;
  const rows = parseCsv(text);
  const head = rows.findIndex((r) => r.some((c) => clean(c).toLowerCase() === "faq id"));
  if (head < 0) return out;
  const names = rows[head].map((c) => clean(c).toLowerCase());
  const col = { id: names.indexOf("faq id"), stage: names.indexOf("admission stage"), q: names.indexOf("student question"), a: names.indexOf("answer") };
  if (col.q < 0 || col.a < 0) return out;

  const seen = new Set<string>();
  for (let i = head + 1; i < rows.length && out.length < FAQ_MAX_ROWS; i++) {
    const r = rows[i];
    const id = clean(r[col.id]);
    if (id.startsWith("##")) break; // the next tab of a multi-tab export starts here
    if (!IMPORT_ID_RE.test(id) || seen.has(id)) continue;
    const question = clean(r[col.q]).slice(0, FAQ_MAX_QUESTION);
    if (!question) continue;
    seen.add(id);
    out.push({ id, stage: col.stage >= 0 ? clean(r[col.stage]).slice(0, 60) : "", question, answer: clean(r[col.a]).slice(0, FAQ_MAX_ANSWER) });
  }
  return out;
}

/**
 * Rows (from ved_faq_for_chat, or from a parsed CSV) → the FAQ map Ved answers from. The rows are checked again
 * here: wrong shapes, bad or reserved IDs, repeated IDs and rows without a question or an answer are dropped.
 */
export function faqFromRows(raw: unknown): Map<string, Faq> {
  const out = new Map<string, Faq>();
  if (!Array.isArray(raw)) return out;
  for (const r of raw) {
    if (out.size >= FAQ_MAX_ROWS) break;
    if (!r || typeof r !== "object") continue;
    const { id, stage, question, answer } = r as Record<string, unknown>;
    if (typeof id !== "string" || typeof question !== "string" || typeof answer !== "string") continue;
    const fid = id.trim();
    if (!FAQ_ID_RE.test(fid) || RESERVED_IDS.has(fid.toUpperCase()) || out.has(fid)) continue;
    const q = clean(question).slice(0, FAQ_MAX_QUESTION);
    const a = clean(answer).slice(0, FAQ_MAX_ANSWER);
    if (!q || !a) continue;
    out.set(fid, { id: fid, stage: typeof stage === "string" ? clean(stage).slice(0, 60) : "", question: q, answer: a });
  }
  return out;
}

/** CSV text → the FAQ map (answered rows only). Used by tests and to preview an import. */
export const parseFaqCsv = (text: string): Map<string, Faq> => faqFromRows(parseFaqCsvRows(text));

export class VedFaqError extends Error {
  constructor(public code: "FETCH_FAILED" | "EMPTY") {
    super(code);
    this.name = "VedFaqError";
  }
}

type LoaderDeps = {
  /** reads the rows Ved may use (the chat route passes the ved_faq_for_chat call); may throw */
  fetchRows: () => Promise<unknown>;
  /** for tests: replaces the clock */
  now?: () => number;
  /** how long a loaded list is used before it is read again (default 2 minutes) */
  ttlMs?: number;
  /** after a failed refresh, how long the old list keeps being used before the next try (default 1 minute) */
  retryMs?: number;
};

/**
 * The FAQ list with a per-instance cache. One read at a time (callers share it). If a refresh fails and an older
 * list exists, the older list keeps being served (a database hiccup must not switch Ved off); with nothing loaded
 * yet it throws VedFaqError and the route answers with the counsellor card.
 */
export function createFaqLoader(deps: LoaderDeps) {
  const now = deps.now ?? (() => Date.now());
  const ttlMs = deps.ttlMs ?? 2 * 60_000;
  const retryMs = deps.retryMs ?? 60_000;
  let cache: { faq: FaqMap; until: number } | null = null;
  let inFlight: Promise<FaqMap> | null = null;

  async function refresh(): Promise<FaqMap> {
    let rows: unknown;
    try {
      rows = await deps.fetchRows();
    } catch {
      throw new VedFaqError("FETCH_FAILED");
    }
    const faq = faqFromRows(rows);
    if (faq.size === 0) throw new VedFaqError("EMPTY"); // no answered FAQ yet, or an unexpected answer
    return faq;
  }

  return {
    async load(): Promise<FaqMap> {
      if (cache && now() < cache.until) return cache.faq;
      inFlight ??= refresh()
        .then((faq) => {
          cache = { faq, until: now() + ttlMs };
          return faq;
        })
        .catch((e) => {
          if (!cache) throw e;
          cache = { faq: cache.faq, until: now() + retryMs };
          return cache.faq;
        })
        .finally(() => {
          inFlight = null;
        });
      return inFlight;
    },
  };
}
