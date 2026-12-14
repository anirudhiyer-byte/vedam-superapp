/**
 * Calling CRM · the signed-in caller's own TeleCMI softphone login (web call).
 *
 * A click-to-call in web mode (webrtc: true) rings the caller's TeleCMI softphone first and only then dials the
 * lead. The Caller Console is that softphone: it signs in to TeleCMI's browser SDK with what this route returns.
 * TeleCMI's SDK logs in over SIP with the user's password, so the password has to reach the caller's browser —
 * but only the caller that TeleCMI user is mapped to, never anyone else.
 *
 * Which TeleCMI user comes ONLY from the login + calling_telecmi_softphone (migration 0236): caller or admin,
 * flag on, own active mapping. The password comes from the server environment (TELECMI_PW_<user id>) and is
 * never stored in the database, logged, or cached.
 *
 * Order: CSRF (same-origin, cookie session only — no Bearer) → per-IP limit → login → lookup (as the user)
 * → web mode only → password from env.
 */
import { NextResponse } from "next/server";
import { createClient } from "@/lib/supabase/server";
import { adminDb, allowIp, trustedIp } from "@/lib/peerpath/meet-sync";
import { sameOrigin } from "@/lib/peerpath/book-request";
import { passwordEnvName, sbcHost } from "@/lib/calling/softphone-config";

export const dynamic = "force-dynamic";
export const maxDuration = 15;
export const preferredRegion = "bom1";

/** Softphone sign-ins per IP per hour (a page load or a reconnect is one). */
const SIGNINS_PER_IP_PER_HOUR = 120;

const json = (body: unknown, status = 200) =>
  NextResponse.json(body, { status, headers: { "cache-control": "no-store, private", "x-content-type-options": "nosniff" } });

type Lookup = { ok: boolean; error?: string; telecmi_user_id?: string; call_mode?: string };

export async function POST(req: Request) {
  if (!sameOrigin(req)) return json({ ok: false, code: "FORBIDDEN" }, 403);

  const ip = trustedIp(req);
  if (!(await allowIp(adminDb(ip), "calling_softphone", ip, SIGNINS_PER_IP_PER_HOUR, 3600))) {
    return json({ ok: false, code: "RATE_LIMITED" }, 429);
  }

  const sb = await createClient();
  const { data: auth } = await sb.auth.getUser();
  if (!auth?.user) return json({ ok: false, code: "NOT_LOGGED_IN" }, 401);

  const { data, error } = await sb.rpc("calling_telecmi_softphone");
  if (error) return json({ ok: false, code: "FORBIDDEN" }, 403);
  const r = (data ?? {}) as Lookup;
  if (!r.ok) return json({ ok: false, code: r.error ?? "ERROR" }, r.error === "disabled" ? 503 : 400);
  if (r.call_mode !== "softphone") return json({ ok: false, code: "NOT_SOFTPHONE" }, 400);

  const userId = r.telecmi_user_id ?? "";
  const envName = passwordEnvName(userId);
  const password = envName ? process.env[envName] : undefined;
  if (!password) return json({ ok: false, code: "NOT_CONFIGURED" }, 503);

  return json({ ok: true, user_id: userId, password, region: sbcHost(process.env.TELECMI_SBC) });
}
