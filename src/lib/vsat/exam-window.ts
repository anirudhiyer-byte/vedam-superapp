/**
 * The booked VSAT slot as the applicant dashboard sees it: when the Start-exam button unlocks, whether the
 * window is open or closed, and IST display pieces. Pure — the dashboard passes the clock in.
 *
 * Same rules as before (vsat-exam-block): the chosen date comes from the open-dates list
 * (vsat_exam_open_dates); if it is not there, the stored slot start is used, it unlocks at the start and
 * the window is 2 hours. The launch route checks the real window again on the server.
 */

export type OpenDate = {
  id: string; label: string; examDate: string; startAt: string; endAt: string; clickableFrom: string;
  /** 0198: last moment to book this date (null = no cut-off). bookingOpen is false only for the caller's own booked date. */
  bookingClosesAt?: string | null; bookingOpen?: boolean;
};

export type ExamWindow = {
  slotSelected: boolean;
  sel: OpenDate | null;
  startMs: number;
  endMs: number;
  clickableFromMs: number;
  /** Start-exam button usable now. */
  inWindow: boolean;
  windowClosed: boolean;
  /** Booked and not unlocked yet. */
  upcoming: boolean;
};

const ms = (v: unknown): number => {
  const t = v ? new Date(String(v)).getTime() : 0;
  return Number.isFinite(t) ? t : 0;
};

export function examWindow(app: Record<string, unknown>, dates: OpenDate[], now: number): ExamWindow {
  const slotSelected = String(app.application_stage_1 ?? "") === "slot_selected";
  const id = app.exam_date_id ? String(app.exam_date_id) : "";
  const sel = (id && dates.find((d) => d.id === id)) || null;
  const startMs = sel ? ms(sel.startAt) : ms(app.vsat_slot_datetime_1);
  const clickableFromMs = sel ? ms(sel.clickableFrom) : startMs;
  const endMs = sel ? ms(sel.endAt) : startMs ? startMs + 2 * 3600 * 1000 : 0;
  return {
    slotSelected, sel, startMs, endMs, clickableFromMs,
    inWindow: slotSelected && startMs > 0 && now >= clickableFromMs && now <= endMs,
    windowClosed: slotSelected && endMs > 0 && now > endMs,
    upcoming: slotSelected && startMs > 0 && now < clickableFromMs,
  };
}

/**
 * "Book by 22 Dec" for a date's booking cut-off (0198), in IST. A cut-off at the end of a day (11:59 pm) shows the day
 * only; any other time shows it too ("Book by 3 Dec, 2:00 pm"). Null when there is no cut-off.
 */
export function bookByLabel(closesAt: string | null | undefined): string | null {
  const t = ms(closesAt);
  if (!t) return null;
  const p = istParts(t);
  return p.time === "11:59 pm" ? `Book by ${p.dayMon}` : `Book by ${p.dayMon}, ${p.time}`;
}

/** Whole days / hours / minutes left until `target` (floored; all 0 once passed). */
export function timeLeft(target: number, now: number): { d: number; h: number; m: number } {
  const left = Math.max(0, target - now);
  const totalMin = Math.floor(left / 60_000);
  return { d: Math.floor(totalMin / 1440), h: Math.floor((totalMin % 1440) / 60), m: totalMin % 60 };
}

const TZ = "Asia/Kolkata";
/** IST display pieces: { mon: "DEC", day: "3", wd: "Wed", weekday: "Wednesday", dayMon: "3 Dec", time: "3:00 pm" }. */
export function istParts(t: number) {
  const d = new Date(t);
  const f = (o: Intl.DateTimeFormatOptions) => d.toLocaleString("en-IN", { timeZone: TZ, ...o });
  return {
    mon: f({ month: "short" }).toUpperCase(),
    day: f({ day: "numeric" }),
    wd: f({ weekday: "short" }),
    weekday: f({ weekday: "long" }),
    dayMon: f({ day: "numeric", month: "short" }),
    time: f({ hour: "numeric", minute: "2-digit", hour12: true }).toLowerCase(),
  };
}
