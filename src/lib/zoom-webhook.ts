/** Zoom webhook helpers — pure (no network, no database), so they are unit-tested directly. */

export type ZoomKind = { action: "joined" | "left" | "ended"; zType: "meeting" | "webinar" };

// Zoom sends the same three attendance events under two prefixes: `meeting.*` for meetings and
// `webinar.*` for webinars. A Map (not an object) so names like "constructor" can never match.
const KINDS = new Map<string, ZoomKind>([
  ["meeting.participant_joined", { action: "joined", zType: "meeting" }],
  ["meeting.participant_left", { action: "left", zType: "meeting" }],
  ["meeting.ended", { action: "ended", zType: "meeting" }],
  ["webinar.participant_joined", { action: "joined", zType: "webinar" }],
  ["webinar.participant_left", { action: "left", zType: "webinar" }],
  ["webinar.ended", { action: "ended", zType: "webinar" }],
]);

/** What a Zoom webhook event name asks us to do, or null for an event we do not handle. */
export function zoomEventKind(name: unknown): ZoomKind | null {
  return typeof name === "string" ? KINDS.get(name) ?? null : null;
}

/** Only the digits of a Zoom id. Admins paste ids the way Zoom shows them ("812 3456 7890"); Zoom sends 81234567890. */
export function zoomDigits(v: unknown): string {
  return typeof v === "string" || typeof v === "number" ? String(v).replace(/\D/g, "") : "";
}

export type ZoomEventRef = { id: string; zoom_meeting_id: string | null; zoom_id: string | null; starts_at: string | null };

/**
 * The event a Zoom meeting / webinar id belongs to, comparing digits only.
 * Reads zoom_meeting_id first, then zoom_id — the same order as the admin sync (/api/zoom/sync).
 * If one Zoom id is reused on several events, the one starting closest to `nowMs` wins.
 * One pass over the list: O(events).
 */
export function pickEventForZoomId(events: ZoomEventRef[], zoomId: unknown, nowMs: number = Date.now()): string | null {
  const want = zoomDigits(zoomId);
  if (!want) return null;
  let best: string | null = null;
  let bestGap = Infinity;
  for (const e of events) {
    if (zoomDigits(e.zoom_meeting_id || e.zoom_id) !== want) continue;
    const t = e.starts_at ? new Date(e.starts_at).getTime() : NaN;
    const gap = Number.isFinite(t) ? Math.abs(t - nowMs) : Number.MAX_SAFE_INTEGER;
    if (gap < bestGap) { best = e.id; bestGap = gap; }
  }
  return best;
}
