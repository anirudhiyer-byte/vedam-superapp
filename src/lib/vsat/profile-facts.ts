/**
 * VSAT profile analysis v2 (0228) · the only facts about Vedam the AI may use in a counselling briefing.
 *
 * Why: the briefing suggests what to say to the student. Without a fixed list the AI fills gaps with guesses
 * (placements, a laptop, "Vedam's B.Tech"), which are wrong and a compliance risk. Keep this list short and true;
 * the admissions team owns it. Change it here (and its test) when a fact changes.
 */
export const VEDAM_FACTS: readonly string[] = [
  "Vedam School of Technology runs a 4-year, on-campus Computer Science & AI (CS & AI) program, built around learning by building.",
  "The B.Tech degree is awarded by the partner university, not by Vedam: Ajeenkya DY Patil University (Pune campus) or Sushant University (Gurugram campus, Golf Course Road), both UGC-recognised. Never say \"Vedam B.Tech\" or that Vedam awards the degree.",
  "Admission is through VSAT, Vedam's own entrance test; only about the top 5% of applicants are selected. JEE is not required at any campus; a JEE score only counts towards the scholarship.",
  "Vedam's first batch graduates in 2029, so there is no Vedam placement record yet. Hiring partners shown on the website belong to the group company Elevate, not to Vedam. Never promise jobs, packages or placement numbers.",
  "Student clubs: Competitive Coding, ICPC, Open Source, Entrepreneurship and Cultural.",
  "Vedam does not give students a laptop or MacBook.",
  "The scholarship comes from a fixed formula (VSAT, academics, interview, and JEE if taken). The counsellor can move it by up to 5 points either way, or in special cases give a different % (an override); both need a written reason. A % already given at counselling is the student's current offer. Never promise a % that has not been given.",
  "An offer stays open for the number of days given in the student data; the seat is blocked by paying the enrollment amount stated in the offer.",
  "For anything not in this list (hostel, loans, fee instalments, exact dates), the counsellor should say the admissions team will confirm; never guess.",
];

export function vedamFactsText(): string {
  return VEDAM_FACTS.map((f) => `- ${f}`).join("\n");
}
