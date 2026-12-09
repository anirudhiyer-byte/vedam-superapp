/**
 * 0212: the student drawer's "VSAT exam" section also shows the section-wise marks and the time taken to finish the exam.
 * The data comes from vsat_student_exam_detail (same access as the drawer). These helpers turn it into display text, so
 * the drawer stays simple and the rules are unit-tested. If that call fails, the section marks still show from the marks
 * vsat_student already returns (exam.sections), without their maximums, and the time shows "—".
 */
export type ExamSectionDetail = { name: string; marks: unknown; max: unknown };
export type ExamDetail = { time_taken: string | null; sections: ExamSectionDetail[] };

const toNum = (v: unknown): number | null => {
  const n = typeof v === "number" ? v : typeof v === "string" && v.trim() !== "" ? Number(v.trim()) : NaN;
  return Number.isFinite(n) ? n : null;
};

/** The RPC's answer, checked: anything unexpected becomes null (the drawer then falls back). */
export function toExamDetail(data: unknown): ExamDetail | null {
  if (!data || typeof data !== "object" || Array.isArray(data)) return null;
  const d = data as Record<string, unknown>;
  const time = typeof d.time_taken === "string" && d.time_taken.trim() !== "" ? d.time_taken.trim() : null;
  const sections = Array.isArray(d.sections)
    ? d.sections.filter((s): s is ExamSectionDetail => !!s && typeof s === "object" && typeof (s as { name?: unknown }).name === "string")
    : [];
  return { time_taken: time, sections };
}

/** "19 / 40"; "19" when the section's maximum is unknown; "—" when there are no marks. "19.0" shows as 19. */
export function sectionMarksText(marks: unknown, max: unknown): string {
  const m = toNum(marks);
  if (m === null) return "—";
  const x = toNum(max);
  return x === null ? String(m) : `${m} / ${x}`;
}

/**
 * [section name, marks text] rows, one per section, each name once. From the detail when it has sections (the exam's
 * order, with maximums); otherwise from the marks saved on the application ({name: marks}).
 */
export function examSectionRows(detail: ExamDetail | null, saved: unknown): [string, string][] {
  const out: [string, string][] = [];
  const seen = new Set<string>();
  const add = (name: string, text: string) => {
    const n = name.trim();
    if (!n || seen.has(n)) return;
    seen.add(n);
    out.push([n, text]);
  };
  if (detail && detail.sections.length) {
    for (const s of detail.sections) add(s.name, sectionMarksText(s.marks, s.max));
  } else if (saved && typeof saved === "object" && !Array.isArray(saved)) {
    for (const [k, v] of Object.entries(saved as Record<string, unknown>)) add(k, sectionMarksText(v, null));
  }
  return out;
}
