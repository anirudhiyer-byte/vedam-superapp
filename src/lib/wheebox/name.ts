/**
 * The candidate name we send to Wheebox when registering an applicant.
 *
 * Wheebox rejects names with digits (1 Dec 2026, staging: "Testing 21" → registration failed, so the
 * student only saw "Couldn't open the test"; "Testing Gupta" worked). Letters and spaces are the only
 * characters proven to work on the live account, so only those are sent. Our own records keep the
 * name exactly as the student typed it; results are matched by application id, never by name.
 *
 * Names made only of letters and single spaces come out exactly as before (first word = first name,
 * the rest = last name).
 */
export function wheeboxName(fullName: string | null | undefined): { firstName: string; lastName?: string } {
  const clean = (fullName ?? "")
    .normalize("NFKD").replace(/[̀-ͯ]/g, "") // "José" → "Jose"
    .replace(/[.'’`]/g, "")                              // "D'Souza" → "DSouza", "R.K." → "RK"
    .replace(/[^A-Za-z ]+/g, " ")                        // digits, other symbols, other scripts → space
    .replace(/ {2,}/g, " ")
    .trim();
  if (!clean) return { firstName: "Candidate" };
  const sp = clean.indexOf(" ");
  return sp > 0 ? { firstName: clean.slice(0, sp), lastName: clean.slice(sp + 1) } : { firstName: clean };
}
