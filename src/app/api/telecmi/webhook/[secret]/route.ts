/**
 * Calling CRM · TeleCMI webhook — call detail records (CDR) and live events.
 *
 * TeleCMI POSTs a JSON CDR when a call completes (and live events during a call) to the
 * URL we register in the TeleCMI dashboard. There is no signature, so the shared secret
 * lives in the PATH and must equal TELECMI_WEBHOOK_SECRET:
 *     POST|GET  https://<us>/api/telecmi/webhook/<secret>
 *
 * Each record is handed to calling_telecmi_ingest (migration 0147) via the service role —
 * the only caller allowed, so a browser can never fabricate a call record. Ingest matches
 * the call to a lead by phone and to the caller by TeleCMI agent id, and is tolerant:
 * an unmatched call is still stored. We accept a single object, a `cdr` array, or an array.
 * If the database refuses a record we log the error code and answer 500 (never a silent 200).
 */
import { NextResponse } from "next/server";
import { adminDb } from "@/lib/supabase/service";
import { ingestRecords, records, timingSafeEq } from "@/lib/calling/telecmi-webhook";

export const dynamic = "force-dynamic";
export const maxDuration = 30;
export const preferredRegion = "bom1";

const json = (body: unknown, status = 200) => NextResponse.json(body, { status });

type Params = { params: Promise<{ secret: string }> };

async function handle(req: Request, { params }: Params): Promise<NextResponse> {
  const secret = process.env.TELECMI_WEBHOOK_SECRET;
  if (!secret) return json({ ok: false, code: "NOT_CONFIGURED" }, 503);
  const { secret: urlSecret } = await params;
  if (!timingSafeEq(urlSecret ?? "", secret)) return json({ ok: false, code: "FORBIDDEN" }, 403);

  // Accept the record(s) from the JSON body, a form field, or ?payload= / the query itself.
  let payload: unknown = null;
  const url = new URL(req.url);
  if (req.method === "POST") {
    const ctype = (req.headers.get("content-type") ?? "").toLowerCase();
    try {
      if (ctype.includes("application/json")) payload = await req.json();
      else {
        const form = await req.formData();
        const p = form.get("payload") ?? form.get("cdr") ?? form.get("data");
        payload = typeof p === "string" ? JSON.parse(p) : Object.fromEntries([...form.entries()].map(([k, v]) => [k, typeof v === "string" ? v : ""]));
      }
    } catch { /* fall through to query */ }
  }
  if (!payload) {
    const q = url.searchParams.get("payload") ?? url.searchParams.get("cdr");
    if (q) { try { payload = JSON.parse(q); } catch { /* ignore */ } }
    else if ([...url.searchParams.keys()].length) payload = Object.fromEntries(url.searchParams.entries());
  }

  const recs = records(payload);
  if (recs.length === 0) return json({ ok: true, ingested: 0 });

  const admin = adminDb();
  const { ingested, failed, codes } = await ingestRecords(recs, (rec) => admin.rpc("calling_telecmi_ingest", { p: rec }));
  if (failed > 0) {
    // The database refused a record. Say so (code only — never the payload, it holds phone numbers)
    // and answer 500 so the loss is visible and TeleCMI can send it again.
    console.error(`[telecmi/webhook] calling_telecmi_ingest failed for ${failed} record(s) (code ${codes.join(",")})`);
    return json({ ok: false, code: "INGEST_FAILED", ingested, failed }, 500);
  }
  return json({ ok: true, ingested });
}

export async function POST(req: Request, ctx: Params) { return handle(req, ctx); }
export async function GET(req: Request, ctx: Params) { return handle(req, ctx); }
