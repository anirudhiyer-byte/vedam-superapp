/**
 * Calling CRM · TeleCMI webhook helpers (pure logic, unit-tested in telecmi-webhook.test.ts).
 * Used only by src/app/api/telecmi/webhook/[secret]/route.ts.
 */

export type Rec = Record<string, unknown>;

/** TeleCMI can batch records; we never ingest more than this many from one request. */
export const MAX_RECORDS = 200;

export function timingSafeEq(a: string, b: string): boolean {
  if (a.length !== b.length) return false;
  let out = 0;
  for (let i = 0; i < a.length; i++) out |= a.charCodeAt(i) ^ b.charCodeAt(i);
  return out === 0;
}

/** Pull the call records out of whatever shape TeleCMI sent (single object, {cdr:[…]}, or an array). */
export function records(payload: unknown): Rec[] {
  if (Array.isArray(payload)) return payload.filter((x): x is Rec => !!x && typeof x === "object");
  if (payload && typeof payload === "object") {
    const o = payload as Rec;
    if (Array.isArray(o.cdr)) return (o.cdr as unknown[]).filter((x): x is Rec => !!x && typeof x === "object");
    // webhook names (cmiuuid, user — migration 0246) and the older report-API names (cmiuid, agent)
    if (o.cmiuuid || o.cmiuid || o.to || o.user || o.agent || o.status) return [o];
  }
  return [];
}

/** One call to calling_telecmi_ingest. The route passes the service-role client; tests pass a fake. */
export type IngestRpc = (rec: Rec) => PromiseLike<{ data: unknown; error: { code?: string | null } | null }>;

export type IngestResult = { ingested: number; failed: number; codes: string[] };

/** Only a short error code may reach the logs — never a message, which could carry a phone number. */
const safeCode = (c: unknown): string => (typeof c === "string" && /^[A-Za-z0-9_]{1,20}$/.test(c) ? c : "unknown");

/**
 * Hand every record to the database, one after another (order matters: a call's live event
 * must land before its CDR). A record the database refused is COUNTED, not dropped silently —
 * the route answers 500 so the failure is visible and TeleCMI can send the batch again.
 * O(n) calls, n ≤ MAX_RECORDS.
 */
export async function ingestRecords(recs: Rec[], rpc: IngestRpc): Promise<IngestResult> {
  let ingested = 0;
  let failed = 0;
  const codes = new Set<string>();
  for (const rec of recs.slice(0, MAX_RECORDS)) {
    const { data, error } = await rpc(rec);
    if (!error && (data as { ok?: boolean } | null)?.ok === true) { ingested += 1; continue; }
    failed += 1;
    codes.add(error ? safeCode(error.code) : "not_ok");
  }
  return { ingested, failed, codes: [...codes] };
}
