/**
 * Partner (Elevate / School Connect) stream → the values a Vedam One profile accepts.
 *
 * profiles.stream only takes PCM / PCMB / PCB / Others (and "Others" needs stream_other). Elevate
 * sends its own words — "Other", "Commerce", … — and a value outside the list made the profile insert
 * fail silently (handle_new_user logs it to signup_failures), so the student got an account with no
 * profile. The database helper partner__stream (migration 0194) uses the same mapping.
 */
export const PROFILE_STREAMS = ["PCM", "PCMB", "PCB", "Others"] as const;
export type ProfileStream = (typeof PROFILE_STREAMS)[number];

/** "pcm" → PCM; "Other" / "Others" → Others; any other text → Others with the original kept in streamOther. */
export function partnerStream(raw: unknown): { stream: ProfileStream; streamOther: string | null } | null {
  if (typeof raw !== "string") return null;
  const t = raw.trim().slice(0, 60);
  if (!t) return null;
  const up = t.toUpperCase();
  if (up === "PCM" || up === "PCMB" || up === "PCB") return { stream: up, streamOther: null };
  if (up === "OTHER" || up === "OTHERS") return { stream: "Others", streamOther: "Other" };
  return { stream: "Others", streamOther: t };
}
