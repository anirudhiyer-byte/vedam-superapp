/**
 * Which emails does an unsubscribe stop?
 * Only marketing / update mail. Process emails a person needs to act on (VSAT steps, interview and
 * offer emails, payment receipts, event passes, certificates, their own query, OTP-style confirmations)
 * always go — this is what the unsubscribe page promises.
 * New kinds are treated as marketing by default, so an opt-out is respected unless a kind is listed here.
 */
const ALWAYS_SEND = new Set([
  "confirmation",
  "payment_receipt",
  "passes",
  "certificate",
  "certificates",
  "winner_certificates",
  "applicant_query",
  "test",
]);

export function respectsOptOut(kind: string | null | undefined): boolean {
  const k = (kind ?? "").trim().toLowerCase();
  if (!k) return true;
  if (k.startsWith("vsat_")) return false; // every VSAT process email (stages, interview, counselling, offer)
  return !ALWAYS_SEND.has(k);
}
