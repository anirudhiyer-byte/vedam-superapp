import crypto from "crypto";
import { createClient } from "@supabase/supabase-js";
import { zoomToken, reconcileAttendance } from "@/lib/zoom";
import { pickEventForZoomId, zoomEventKind, type ZoomEventRef } from "@/lib/zoom-webhook";

export const runtime = "nodejs";

/** Diagnostic: open this URL in a browser to confirm the route is live and the
 * webhook secret is actually present in THIS deployment. Reveals no secret value. */
export async function GET() {
  return Response.json({
    ok: true,
    route: "zoom-webhook",
    secretConfigured: !!process.env.ZOOM_WEBHOOK_SECRET,
    serviceKeyConfigured: !!process.env.SUPABASE_SERVICE_ROLE_KEY,
  });
}

/**
 * Zoom webhook: handles URL validation + participant join/leave for meetings
 * and webinars, writing raw attendance rows keyed by meeting id + participant
 * email. When the session ends, zoom_finalize_event() rolls these up into
 * joined/minutes + points.
 * Verifies Zoom's signature with ZOOM_WEBHOOK_SECRET.
 */
export async function POST(req: Request) {
  const secret = process.env.ZOOM_WEBHOOK_SECRET;
  const raw = await req.text();
  let payload: { event?: string; payload?: Record<string, unknown> };
  try { payload = JSON.parse(raw); } catch { return new Response("bad json", { status: 400 }); }

  // URL validation handshake FIRST — it's self-authenticating (proves we hold
  // the secret) and must be answered before any signature check.
  if (payload.event === "endpoint.url_validation") {
    const plainToken = (payload.payload as { plainToken?: string })?.plainToken || "";
    const encryptedToken = secret ? crypto.createHmac("sha256", secret).update(plainToken).digest("hex") : "";
    return Response.json({ plainToken, encryptedToken });
  }

  // Signature check for real events (Zoom: v0=HMAC-SHA256 of `v0:{ts}:{body}`).
  // Length-guard before timingSafeEqual, which throws on mismatched lengths.
  if (secret) {
    const ts = req.headers.get("x-zm-request-timestamp") || "";
    const sig = req.headers.get("x-zm-signature") || "";
    const expected = "v0=" + crypto.createHmac("sha256", secret).update(`v0:${ts}:${raw}`).digest("hex");
    const a = Buffer.from(sig), b = Buffer.from(expected);
    if (a.length !== b.length || !crypto.timingSafeEqual(a, b)) {
      return new Response("bad signature", { status: 401 });
    }
  }

  const url = process.env.NEXT_PUBLIC_SUPABASE_URL;
  const service = process.env.SUPABASE_SERVICE_ROLE_KEY;
  if (!url || !service) return new Response("ok", { status: 200 });
  const supa = createClient(url, service);

  const obj = (payload.payload as { object?: Record<string, unknown> })?.object || {};
  const meetingId = String((obj as { id?: string | number }).id ?? "");
  const participant = ((obj as { participant?: Record<string, unknown> }).participant) || {};
  const email = String((participant as { email?: string }).email || "").toLowerCase();
  const pname = String((participant as { user_name?: string }).user_name || "");

  // meeting.* and webinar.* carry the same payload; anything else is not ours to handle
  const kind = zoomEventKind(payload.event);
  if (!kind) return new Response("ok", { status: 200 });

  // map meeting / webinar -> event. Ids are saved the way Zoom shows them ("812 3456 7890") while Zoom
  // sends plain digits, so compare digits only (an exact match never found the event).
  let eventId: string | null = null;
  if (meetingId) {
    const { data: evs } = await supa.from("events").select("id, zoom_meeting_id, zoom_id, starts_at")
      .order("starts_at", { ascending: false, nullsFirst: false }).limit(200);
    eventId = pickEventForZoomId((Array.isArray(evs) ? evs : []) as ZoomEventRef[], meetingId);
  }

  if (kind.action === "joined") {
    await supa.from("zoom_attendance").insert({
      event_id: eventId, meeting_id: meetingId, participant_email: email, participant_name: pname,
      join_time: (participant as { join_time?: string }).join_time || new Date().toISOString(), raw: participant,
    });
  } else if (kind.action === "left") {
    const leave = (participant as { leave_time?: string }).leave_time || new Date().toISOString();
    // close the most recent open row for this participant+meeting
    const { data: open } = await supa.from("zoom_attendance")
      .select("id, join_time").eq("meeting_id", meetingId).eq("participant_email", email)
      .is("leave_time", null).order("id", { ascending: false }).limit(1).maybeSingle();
    if (open) {
      const secs = Math.max(0, Math.round((new Date(leave).getTime() - new Date(open.join_time).getTime()) / 1000));
      await supa.from("zoom_attendance").update({ leave_time: leave, duration_seconds: secs }).eq("id", open.id);
    } else {
      await supa.from("zoom_attendance").insert({ event_id: eventId, meeting_id: meetingId, participant_email: email, participant_name: pname, leave_time: leave, raw: participant });
    }
  }
  else if (kind.action === "ended") {
    if (eventId) {
      const uuid = String((obj as { uuid?: string }).uuid || meetingId);
      try {
        const token = await zoomToken();
        if (token) await reconcileAttendance(supa as never, token, eventId, uuid, kind.zType);
        else await supa.rpc("zoom_finalize_event", { p_event_id: eventId });
      } catch {
        try { await supa.rpc("zoom_finalize_event", { p_event_id: eventId }); } catch { /* ignore */ }
      }
    }
  }

  return new Response("ok", { status: 200 });
}
