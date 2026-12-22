/**
 * Ved chatbot · the FAQ list. Read-only from the "Ved FAQ" Google Sheet, published as CSV (decisions D6, D10).
 * Ved never writes to the sheet. Server-only for the loader; the parser is a pure function.
 *
 * Sheet columns (header row, any order): FAQ ID · Admission Stage · Student Question · Answer.
 * Rows without an answer are skipped (the team is still writing them).
 *
 * Data structure: Map<FAQ ID, Faq>, built once per refresh → O(1) check that the AI picked a real FAQ.
 *   Not used: an array (O(n) per check), a copy in Supabase (needs a sync job; the owner chose the sheet).
 * Cost: parsing is O(size of the CSV) once every 10 minutes per server instance; ~20 KB in memory.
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
const CSV_MAX_BYTES = 1_000_000;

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

/**
 * CSV text → the FAQ map. Skips: rows before the header, rows without a valid FAQ ID, rows without a question
 * or an answer, repeated IDs (the first one wins), anything after FAQ_MAX_ROWS. Long cells are cut.
 * Returns an empty map when there is no header row with the four column names.
 */
export function parseFaqCsv(text: string): Map<string, Faq> {
  const out = new Map<string, Faq>();
  if (typeof text !== "string" || !text) return out;
  const rows = parseCsv(text);
  const head = rows.findIndex((r) => r.some((c) => clean(c).toLowerCase() === "faq id"));
  if (head < 0) return out;
  const names = rows[head].map((c) => clean(c).toLowerCase());
  const col = { id: names.indexOf("faq id"), stage: names.indexOf("admission stage"), q: names.indexOf("student question"), a: names.indexOf("answer") };
  if (col.q < 0 || col.a < 0) return out;

  for (let i = head + 1; i < rows.length && out.size < FAQ_MAX_ROWS; i++) {
    const r = rows[i];
    const id = clean(r[col.id]);
    if (!FAQ_ID_RE.test(id) || RESERVED_IDS.has(id.toUpperCase()) || out.has(id)) continue;
    const question = clean(r[col.q]).slice(0, FAQ_MAX_QUESTION);
    const answer = clean(r[col.a]).slice(0, FAQ_MAX_ANSWER);
    if (!question || !answer) continue;
    out.set(id, { id, stage: col.stage >= 0 ? clean(r[col.stage]).slice(0, 60) : "", question, answer });
  }
  return out;
}

export class VedFaqError extends Error {
  constructor(public code: "NOT_CONFIGURED" | "BAD_URL" | "FETCH_FAILED" | "EMPTY") {
    super(code);
    this.name = "VedFaqError";
  }
}

/** Only a published Google Sheet may be the source (the URL comes from the server's env, never from a request). */
export const isAllowedFaqUrl = (url: string): boolean => {
  try {
    const u = new URL(url);
    return u.protocol === "https:" && u.hostname === "docs.google.com" && u.pathname.startsWith("/spreadsheets/");
  } catch {
    return false;
  }
};

type LoaderDeps = {
  /** where the CSV is; default: process.env.VED_FAQ_CSV_URL */
  url?: () => string | undefined;
  /** for tests: replaces the network */
  fetch?: typeof fetch;
  /** for tests: replaces the clock */
  now?: () => number;
  /** how long a loaded list is used before it is fetched again (default 10 minutes) */
  ttlMs?: number;
  /** after a failed refresh, how long the old list keeps being used before the next try (default 1 minute) */
  retryMs?: number;
};

/**
 * The FAQ list with a per-instance cache. One fetch at a time (callers share it). If a refresh fails and an older
 * list exists, the older list keeps being served (a broken sheet must not switch Ved off); with nothing loaded yet
 * it throws VedFaqError and the route answers with the counsellor card.
 */
export function createFaqLoader(deps: LoaderDeps = {}) {
  const getUrl = deps.url ?? (() => process.env.VED_FAQ_CSV_URL);
  const now = deps.now ?? (() => Date.now());
  const ttlMs = deps.ttlMs ?? 10 * 60_000;
  const retryMs = deps.retryMs ?? 60_000;
  let cache: { faq: FaqMap; until: number } | null = null;
  let inFlight: Promise<FaqMap> | null = null;

  async function refresh(): Promise<FaqMap> {
    const url = getUrl();
    if (!url) throw new VedFaqError("NOT_CONFIGURED");
    if (!isAllowedFaqUrl(url)) throw new VedFaqError("BAD_URL");
    let text: string;
    try {
      const r = await (deps.fetch ?? fetch)(url, { cache: "no-store", redirect: "follow", signal: AbortSignal.timeout(8000) });
      if (!r.ok) throw new Error(String(r.status));
      text = await r.text();
    } catch {
      throw new VedFaqError("FETCH_FAILED");
    }
    if (text.length > CSV_MAX_BYTES) throw new VedFaqError("FETCH_FAILED");
    const faq = parseFaqCsv(text);
    if (faq.size === 0) throw new VedFaqError("EMPTY"); // e.g. a sign-in page instead of the CSV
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
