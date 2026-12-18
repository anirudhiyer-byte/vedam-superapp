/**
 * Talk to your Counsellor · topics + short FAQs shown on the question form (owner's decision 5, 18 Dec 2026).
 *
 * The answers are short summaries in our own words of https://www.vedam.org/faqs (read on 18 Dec 2026); the full,
 * current wording stays on vedam.org (FAQ_URL). Fees: no amounts here on purpose — the page lists 2025-26 figures and
 * says 2026-27 is pending, so we point to the page instead of copying a number that may go out of date.
 * Degree wording: awarded by the partner universities (never "Vedam B.Tech").
 */

export const FAQ_URL = "https://www.vedam.org/faqs";

export type CtcTopic = "fees" | "scholarship" | "vsat_exam" | "campus" | "other";

export const TOPICS: { id: CtcTopic; label: string }[] = [
  { id: "fees", label: "Fees" },
  { id: "scholarship", label: "Scholarship" },
  { id: "vsat_exam", label: "VSAT exam" },
  { id: "campus", label: "Campus" },
  { id: "other", label: "Other" },
];

export const TOPIC_LABEL: Record<CtcTopic, string> = Object.fromEntries(TOPICS.map((t) => [t.id, t.label])) as Record<CtcTopic, string>;

/** Own keys only — `"constructor" in TOPIC_LABEL` would be true. */
export const isTopic = (v: unknown): v is CtcTopic => typeof v === "string" && Object.prototype.hasOwnProperty.call(TOPIC_LABEL, v);

export type Faq = { q: string; a: string };

export const FAQS: Record<CtcTopic, Faq[]> = {
  fees: [
    { q: "What is the fee for the program?", a: "The fee is different for the Pune and Gurugram campuses and does not include hostel and mess. See the current fee structure on vedam.org/faqs." },
    { q: "Can I get an education loan?", a: "Yes. Education loans are available through Vedam's financing partners Jodo and Propelled." },
  ],
  scholarship: [
    { q: "What scholarships can I get?", a: "Merit-based scholarships, Women in Tech scholarships and need-based scholarships. You get the eligibility details after selection." },
    { q: "Does the scholarship cover the hostel fee?", a: "No. Scholarships apply to the tuition fee only." },
    { q: "How do I keep my scholarship every year?", a: "It is released in four equal parts, one at the start of each academic year. To keep it you need at least 75% attendance, more than 75% marks (or the equal CGPA), and your dues paid on time." },
  ],
  vsat_exam: [
    { q: "How does selection work?", a: "You take the VSAT, which tests maths, logical reasoning and how quickly you learn. If you are shortlisted, you have an online personal interview." },
    { q: "Is the VSAT online? Is it proctored?", a: "Yes, it is online and proctored. You need a laptop or desktop with a webcam and microphone; a phone does not work." },
    { q: "How many times can I take the VSAT?", a: "Up to two times. It is not best-of-two: each attempt is a new application, the full process starts again, and a scholarship from an earlier attempt does not carry forward." },
    { q: "Is the interview online?", a: "Yes, it happens online on Google Meet or Zoom." },
  ],
  campus: [
    { q: "Where are the campuses?", a: "At Ajeenkya DY Patil University in Pune and Sushant University in Gurugram." },
    { q: "Is it a full-time program?", a: "Yes. It is full-time and on campus; there is no online or correspondence option." },
    { q: "Which degree will I get?", a: "A B.Tech in CS & AI from the partner university of your campus, plus an industry certification from Vedam." },
    { q: "What will I study?", a: "Programming, data structures, software development, machine learning and deep learning, cloud, cybersecurity and more, with hands-on projects." },
  ],
  other: [
    { q: "Who can apply?", a: "Students who appear for Class 12 in 2026 or 2027 with Physics, Chemistry and Maths, and score more than 50% in PCM and more than 50% overall." },
    { q: "My board results are not out yet. Can I still apply?", a: "Yes. Your admission is confirmed once your results meet the criteria." },
    { q: "How do I apply?", a: "Apply on Vedam One and complete the form to book your VSAT." },
    { q: "Can I do a master's degree later?", a: "Yes, you can go on to a master's degree after graduating." },
    { q: "Is an internship or a job guaranteed?", a: "No. Internships, stipends, jobs and salaries are not guaranteed. Vedam helps you prepare with résumé reviews, interview practice, mentor guidance and access to hiring partners. If you do not get an internship, you work on a real-world project with industry mentors." },
  ],
};
