import type { Stage, Status } from "@/lib/vsat/pipeline";

/** Shapes returned by the VSAT pipeline RPCs (0080 / 0081). The database decides what each role gets. */
export type Effective = {
  /** source (0135): "stored" = an imported / frozen vps_score, "curve" = the VSAT's curve on the percentile. */
  vps: { calculated: number | null; override: number | null; value: number | null; source?: "stored" | "curve" | null; percentile?: number | null };
  eligible: { calculated: boolean | null; override: boolean | null; value: boolean | null; detail?: { class12?: string; pcm_total?: number } };
};

export type ListRow = {
  application_id: string; application_no: string | null; name: string | null; email: string | null; mobile: string | null;
  campus: "pune" | "gurugram" | null; exam_date_id: string | null; batch: string | null; attempt_no: number;
  stage: Stage; status: Status; stage_changed_at: string; exam_percentile: number | null; effective: Effective | null;
  interview: null | {
    interviewer: string | null; interviewer_id: string | null; slot: string | null; meet_link: string | null; attendance: string | null;
    score: number | null; calc_verdict: string | null; interviewer_verdict: string | null; cheating_seen: boolean | null; submitted: boolean;
  };
  counselling: null | {
    counsellor: string | null; counsellor_id: string | null; slot: string | null; meeting_link: string | null; attendance: string | null;
    category: number | null; pct: number | null;
  };
};

export type ListResult = { total: number; counts: Partial<Record<Stage, number>>; rows: ListRow[]; limit: number; offset: number };

export type Batch = { id: string; label: string; exam_date: string; cleared_vps_cutoff: number | null };
export type TeamMember = { user_id: string; name: string | null; email: string | null; roles: string[]; campus: string | null };

export type HistoryRow = {
  // statuses are plain text here: history written before 0177 can hold the retired not_selected / absent
  at: string; from_stage: Stage | null; to_stage: Stage; from_status: string | null; to_status: string;
  reason: string | null; source: string; attempt_no: number; by: string | null;
};

export type Student = {
  can_manage: boolean;
  pipeline: { stage: Stage; status: Status; attempt_no: number; stage_changed_at: string };
  profile: {
    application_id: string; application_no: string | null; name: string | null; email: string | null; mobile: string | null;
    gender: string | null; date_of_birth: string | null; city: string | null; state: string | null; campus: string | null;
    campus_applied: string | null; father_occupation: string | null; mother_occupation: string | null;
    counselling_mode?: "online" | "offline" | null; // 0179 (absent on a database without 0179)
  };
  academics: Record<string, number | string | boolean | null>;
  exam: {
    batch: { label: string } | null; exam_given: boolean; percentile: number | null; marks: number | null; max_marks: number | null;
    sections?: Record<string, unknown> | null; // exam_sections {section: marks}, sent by vsat_student since 0081
  };
  effective: Effective;
  interview: null | (Record<string, unknown> & {
    interviewer: string | null; slot_datetime: string | null; meet_link: string | null; attendance: string | null;
    weighted_avg: number | null; calc_verdict: string | null; interviewer_verdict: string | null; cheating_seen: boolean | null;
    remarks: Record<string, string> | null; rubric_behavioural: number | null; rubric_math: number | null; rubric_passion: number | null;
    rubric_achievements: number | null; rubric_why_program: number | null; why_accept: string | null; financial_capability: string | null;
    /** 0173: Selected / Maybe / Rejected from Interview Evaluation (null = not decided yet) */
    verdict?: string | null;
  });
  counselling: null | (Record<string, unknown> & {
    counsellor: string | null; counsellor_id?: string | null; slot_datetime: string | null; zoom_link: string | null; attendance: string | null;
    /** 0145: Google Meet / cancel / attendance details (same columns as the interview row) */
    duration_min?: number | null; cancelled_at?: string | null; submitted_at?: string | null;
    calc_score: number | null; calc_category: number | null; chosen_step: number | null; calculated_pct: number | null;
    actual_pct: number | null; actual_reason: string | null; special_rating: number | null; bonus_applied: boolean | null;
    scholarship_pct: number | null; scholarship_category: number | null;
    /** 0184: the "Selected for counselling" sheet's counsellor answers and the ±5 adjustment */
    counsellor_feedback?: string | null; parent_present?: string | null; connected_students?: boolean | null;
    heard_from?: string | null; adjust_pct?: number | null; counsellor_remarks?: string | null; meet_mode?: string | null;
    /** 0186: the sheet's "Offline Form Filled" */
    offline_form_filled?: boolean | null;
    /** 0217: the counsellor's Override % (special cases) and why */
    override_pct?: number | null; override_reason?: string | null;
    /** Profile analyser (0085): AI briefing for the counsellor, saved by the server only. */
    profile_analysis?: { text?: unknown; generated_at?: unknown; model?: unknown } | null;
  });
  /** The offer the payment gate reads (0144 fills it when the student moves to Offer sent). */
  offer?: { released_at: string | null; expires_at: string | null; scholarship_pct: number | null; category: number | null } | null;
  overrides: { field: string; value: unknown; calculated: unknown; reason: string; set_at: string; by: string | null; cleared_at: string | null }[];
  history: HistoryRow[];
};

/** Documents + communication history (0103 vsat_student_comms). Managers only; others get empty lists. */
export type StudentDoc = { key: string; label: string; url: string };
export type StudentComm = {
  channel: "email" | "whatsapp";
  title: string;
  status: string | null;
  at: string | null;
  kind?: string | null;
  template?: string | null;
  to?: string | null;
  by?: string | null;
  delivered_at?: string | null;
  opened_at?: string | null;
  read_at?: string | null;
  failed_reason?: string | null;
};
export type StudentExtras = { can_manage: boolean; documents: StudentDoc[]; comms: StudentComm[] };

export type Preview = {
  case: string; score: number; category: number | null; min_award: number | null; max_award: number | null;
  award_steps: number[]; jee_floor: number | null; missing: string[]; inputs: Record<string, number | null>;
  campus: string; jee_floor_enabled: boolean; programme_fee: number;
  /** Interview "Achievements & extracurriculars" score (1–5), sheet column BQ. 5 → +10% when 30% or less. Set by the database (0082). */
  special_rating: number | null;
  /** Step from the score (sheet column BK), null when the score is in no band. Set by the database (0083). */
  auto_step: number | null;
};

/** vsat_exam_analysis (0135): the results sheet's analysis box for the chosen VSAT(s). */
export type GenderCount = { male: number; female: number; other: number };
export type ExamAnalysis = {
  booked: number; takers: number; disqualified: number;
  avg_percentage: number | null; avg_percentile: number | null; above_70: number;
  /** 0172: not disqualified, and the highest / lowest of every taker (like the average). Missing before 0172. */
  not_disqualified?: number;
  max_percentage?: number | null; min_percentage?: number | null; max_percentile?: number | null; min_percentile?: number | null;
  slabs: { label: string; n: number }[];
  gender: GenderCount;
  cutoff: null | {
    percentile: number; vps: number | null; total: number; overall: GenderCount;
    by_campus: Partial<Record<"pune" | "gurugram" | "none", GenderCount & { total: number }>>;
  };
};

/** vsat_exam_below_cutoff (0172): students of one VSAT below the cut-off Select for PI saved (admins). */
export type BelowCutoffStudent = {
  application_id: string; application_no: string | null; name: string | null; stage: string;
  percentile: number | null; percentage: number | null; vps: number;
  vps_calculated: number | null; vps_override: number | null; gender: string; campus: string | null;
};
export type BelowCutoff = { vsat: string; vps_cutoff: number | null; total: number; students: BelowCutoffStudent[] };
/** vsat_exam_raise (0172): the student's new VPS and the move to VSAT cleared. */
export type RaiseResult = { application_id: string; vps: number; vps_cutoff: number; from_stage: string; stage: string; moved: boolean };

/** vsat_select_for_pi (0135): preview (applied false) or the result of moving them (applied true). */
export type PiBucket = "selected" | "below_cutoff" | "disqualified" | "no_result" | "already_selected" | "not_active" | "not_eligible";
export type PiCandidate = { application_id: string; application_no: string | null; name: string | null; percentile: number; gender: string; campus: string | null; stage: string };
export type PiResult = {
  vsat: string; exam_date_id: string; percentile: number; vps_cutoff: number | null;
  /** 0195: the VSAT's new VPS curve (the cut-off percentile at the pass VPS); null when its curve is kept. */
  vps_anchors?: { percentile: number; vps: number }[] | null;
  counts: Record<PiBucket, number>;
  selected: { total: number; male: number; female: number; other: number; pune: number; gurugram: number };
  candidates: PiCandidate[];
  applied: boolean; moved?: number; unchanged?: number; skipped?: { application_id: string; code: string }[];
};
