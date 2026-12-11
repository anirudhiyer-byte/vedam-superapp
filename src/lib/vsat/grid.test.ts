import { describe, expect, it } from "vitest";
import {
  COUNSELLING_SHEET_COLUMNS, DEFAULT_COLUMNS, NO_COUNSELLOR, NO_INTERVIEWER, VALUE_CHOICES, columnLabel, describeClause, formatValue, isFilterable, linkText, meetLink, panelScope, parseSearchValues,
  peopleOptions, pickSummary, requestColumns, sanitizeColumns, toCsv, type GridColumn, type GridRow,
} from "./grid";
import { PANEL_STAGES } from "./pipeline";

const col = (key: string, type: GridColumn["type"] = "text", restricted = false, group = "Personal"): GridColumn => ({ key, type, group, virtual: false, restricted });

describe("columnLabel", () => {
  it("uses the readable names for the common columns", () => {
    expect(columnLabel("registered_name")).toBe("Student");
    expect(columnLabel("vsat")).toBe("VSAT");
    expect(columnLabel("counselling_pct")).toBe("Scholarship %");
    expect(columnLabel("class12_percentage")).toBe("Class 12 %");
  });
  it("humanises anything else, keeping the abbreviations", () => {
    expect(columnLabel("olympiad1_intl_rank")).toBe("Olympiad1 intl. rank");
    expect(columnLabel("jee_appeared_when")).toBe("JEE appeared");
    expect(columnLabel("coding2_percentile")).toBe("Coding2 percentile");
    expect(columnLabel("some_new_column_url")).toBe("Some new column URL");
  });
});

describe("default columns and the request", () => {
  it("every panel starts with the student column and the stage", () => {
    for (const p of ["apps", "exam", "intv", "couns"] as const) {
      expect(DEFAULT_COLUMNS[p][0]).toBe("registered_name");
      expect(DEFAULT_COLUMNS[p]).toContain("stage");
    }
  });
  it("adds the app no. and the override markers the cells need", () => {
    expect(requestColumns(["registered_name", "vps_effective"])).toEqual(expect.arrayContaining(["application_no", "vps_override"]));
    expect(requestColumns(["eligible_effective"])).toContain("eligible_override");
    expect(requestColumns(["campus"])).not.toContain("vps_override");
  });
  it("the Applications panel has no scope; the others send their stages", () => {
    expect(panelScope("apps")).toBeUndefined();
    expect(panelScope("intv")).toEqual([...PANEL_STAGES.intv]);
  });
});

describe("sanitizeColumns", () => {
  const catalog = [col("registered_name"), col("campus"), col("stage", "stage"), col("registered_email", "text", true)];
  it("drops saved columns the catalogue no longer offers (e.g. a contact column for an interviewer)", () => {
    expect(sanitizeColumns(["registered_name", "campus", "registered_mobile"], catalog, ["stage"])).toEqual(["registered_name", "campus"]);
  });
  it("falls back to the defaults when nothing valid was saved, and keeps the student column first", () => {
    expect(sanitizeColumns(null, catalog, ["stage", "registered_name", "nope"])).toEqual(["registered_name", "stage"]);
    expect(sanitizeColumns("garbage", catalog, ["campus"])).toEqual(["registered_name", "campus"]);
  });
});

describe("parseSearchValues", () => {
  it("splits on commas, new lines, semicolons, slashes and tabs; trims; dedupes", () => {
    expect(parseSearchValues("GRD1, grd3\n GRD1 ;\tGRD4/GRD5")).toEqual(["GRD1", "grd3", "GRD4", "GRD5"]);
  });
  it("drops values the database would refuse (under 2 or over 100 characters)", () => {
    expect(parseSearchValues("a, ok, " + "x".repeat(101))).toEqual(["ok"]);
  });
  it("stops at 200 values", () => {
    const many = Array.from({ length: 250 }, (_, i) => `v${i}`).join(",");
    expect(parseSearchValues(many)).toHaveLength(200);
  });
});

describe("formatValue", () => {
  it("formats by type", () => {
    expect(formatValue("bool", "x", true)).toBe("Yes");
    expect(formatValue("bool", "x", false)).toBe("No");
    expect(formatValue("num", "vps_effective", 8.43)).toBe("8.43");
    expect(formatValue("num", "exam_percentile", 80)).toBe("80");
    expect(formatValue("num", "counselling_pct", 30)).toBe("30%");
    expect(formatValue("num", "class12_percentage", "80.00")).toBe("80%");
    expect(formatValue("stage", "stage", "vsat_cleared")).toBe("VSAT cleared");
    expect(formatValue("status", "status", "on_hold")).toBe("On hold");
    expect(formatValue("text", "x", null)).toBe("—");
    expect(formatValue("date", "date_of_birth", "2008-05-14")).toMatch(/14 May 2008/);
  });
});

describe("toCsv", () => {
  it("writes the labels as the header, the app no. first, and quotes every field", () => {
    const rows: GridRow[] = [
      { application_id: "A1", application_no: "VSAT/26/1", stage: "booked", status: "active", attempt_no: 1, registered_name: 'Asha "AJ" Rao', campus: "pune", vps_effective: null },
    ];
    const csv = toCsv(rows, [{ key: "registered_name", type: "text" }, { key: "campus", type: "text" }, { key: "vps_effective", type: "num" }]);
    expect(csv.split("\n")[0]).toBe('"App no.","Student","Campus","VPS"');
    expect(csv.split("\n")[1]).toBe('"VSAT/26/1","Asha ""AJ"" Rao","pune",""');
  });
});

describe("pickSummary", () => {
  it("All / the one label / N selected", () => {
    const l = (v: string) => v.toUpperCase();
    expect(pickSummary([], l)).toBe("All");
    expect(pickSummary(["booked"], l)).toBe("BOOKED");
    expect(pickSummary(["a", "b", "c"], l)).toBe("3 selected");
  });
});

describe("VSAT Exam results (0135)", () => {
  it("the Exam panel opens on the results sheet: %, percentile, the three sections, VPS, eligibility, proctoring", () => {
    expect(DEFAULT_COLUMNS.exam).toEqual(expect.arrayContaining([
      "exam_percentage", "exam_percentile", "exam_section_maths", "exam_section_lr", "exam_section_cs", "vps_effective", "eligible_effective", "proctoring",
    ]));
  });
  it("VPS brings its calculated value along so the cell can show it next to an override", () => {
    expect(requestColumns(["vps_effective"])).toEqual(expect.arrayContaining(["vps_override", "vps_calculated"]));
    expect(requestColumns(["exam_percentage"])).not.toContain("vps_calculated");
  });
  it("labels the new columns in plain words and keeps the stored VPS apart from the calculated one", () => {
    expect(columnLabel("exam_percentage")).toBe("Exam %");
    expect(columnLabel("exam_section_lr")).toBe("Logical reasoning");
    expect(columnLabel("vps_calculated")).toBe("VPS (calculated)");
    expect(columnLabel("vps_score")).toBe("VPS (stored)");
    expect(columnLabel("exam_overall")).toBe("Result (Wheebox)");
  });
  it("formats the exam % with a sign and fixed-list values with their words", () => {
    expect(formatValue("num", "exam_percentage", 75.5)).toBe("75.5%");
    expect(formatValue("text", "proctoring", "disqualified")).toBe("Disqualified");
    expect(formatValue("text", "class12_result", "yet_to_graduate")).toBe("Yet to graduate");
    expect(formatValue("text", "class12_result", "something_new")).toBe("something_new");
  });
  it("the filter builder trusts the database's filterable flag, else real columns of a filterable type only", () => {
    const v = (key: string, type: GridColumn["type"], filterable?: boolean): GridColumn => ({ key, type, group: "Exam", virtual: true, restricted: false, filterable });
    expect(isFilterable(v("vps_effective", "num", true))).toBe(true);
    expect(isFilterable(v("stage", "stage", false))).toBe(false);
    expect(isFilterable(v("vsat", "text"))).toBe(false);                 // virtual, no flag (older response) → not offered
    expect(isFilterable(col("class12_percentage", "num"))).toBe(true);   // real, no flag → by type
    expect(isFilterable(col("form_data", "json"))).toBe(false);
  });
  it("filter chips show the readable value for fixed-list columns", () => {
    expect(describeClause({ column: "proctoring", op: "eq", v: "disqualified" }, "text")).toBe("Proctoring is Disqualified");
    expect(describeClause({ column: "class12_result", op: "in", v: ["pass", "yet_to_graduate"] }, "text")).toBe("12th result is any of Pass, Yet to graduate");
    expect(describeClause({ column: "vps_effective", op: "gte", v: "7.4" }, "num")).toBe("VPS ≥ 7.4");
    expect(VALUE_CHOICES.proctoring.map((c) => c.value)).toEqual(["disqualified", "cleared"]);
  });
});

describe("interviews (0140)", () => {
  it("the Interview panel shows the Meet state and attendance next to the slot", () => {
    expect(DEFAULT_COLUMNS.intv.slice(4, 8)).toEqual(["interviewer", "interview_slot", "interview_meet", "interview_attendance"]);
    expect(columnLabel("interview_meet")).toBe("Interview Meet");
  });
  it("Meet state reads as words in cells and CSV", () => {
    expect(formatValue("text", "interview_meet", "ready")).toBe("Meet ready");
    expect(formatValue("text", "interview_meet", "own_link")).toBe("—");  // Google Meet only: no "Own link" word
    expect(formatValue("text", "interview_meet", "failed")).toBe("Meet failed");
    expect(formatValue("text", "interview_meet", null)).toBe("—");
    expect(formatValue("text", "interview_meet", "something_new")).toBe("something_new");
  });
});

describe("status columns read as words (cells and CSV)", () => {
  // 0166 (owner's review): the attendance column is the Status, Done / No-show / Rescheduled ("Joined" became "Done")
  it("interview and counselling status use the drawer's words; unknown values pass through", () => {
    for (const key of ["interview_attendance", "counselling_attendance"]) {
      expect(formatValue("text", key, "scheduled")).toBe("Not marked yet");
      expect(formatValue("text", key, "done")).toBe("Done");
      expect(formatValue("text", key, "no_show")).toBe("No-show");
      expect(formatValue("text", key, "rescheduled")).toBe("Rescheduled");
      expect(formatValue("text", key, "other")).toBe("other");
      expect(formatValue("text", key, null)).toBe("—");
    }
  });
  it("CSV carries the words too", () => {
    const rows = [{ application_id: "A1", application_no: "A1", stage: "interview_scheduled", status: "active", attempt_no: 1, interview_attendance: "no_show" }] as unknown as GridRow[];
    expect(toCsv(rows, [{ key: "interview_attendance", type: "text" }])).toBe('"App no.","Interview status"\n"A1","No-show"');
  });
});

describe("counselling (0158): Counsellor dropdown and Counselling Meet", () => {
  it("the Counselling panel shows the Meet state next to the slot", () => {
    expect(DEFAULT_COLUMNS.couns.slice(4, 7)).toEqual(["counsellor", "counselling_slot", "counselling_meet"]);
    expect(columnLabel("counselling_meet")).toBe("Counselling Meet");
  });
  it("Meet state reads as words in cells and CSV, like the interview one", () => {
    expect(formatValue("text", "counselling_meet", "ready")).toBe("Meet ready");
    expect(formatValue("text", "counselling_meet", "creating")).toBe("Creating Meet…");
    expect(formatValue("text", "counselling_meet", "cancelled")).toBe("Cancelled");
    expect(formatValue("text", "counselling_meet", null)).toBe("—");
    expect(formatValue("text", "counselling_meet", "something_new")).toBe("something_new");
    const rows = [{ application_id: "A1", application_no: "A1", stage: "counselling_scheduled", status: "active", attempt_no: 1, counselling_meet: "own_link" }] as unknown as GridRow[];
    expect(toCsv(rows, [{ key: "counselling_meet", type: "text" }])).toBe('"App no.","Counselling Meet"\n"A1",""');  // Google Meet only: an old pasted link is an empty cell, like no value
  });
  it("people dropdown: names A–Z, then the 'nobody yet' option, with counts", () => {
    const opts = peopleOptions({ u2: "Zoya", u1: "Arjun" }, { u1: 3, u2: 1, none: 4 }, [],
      { none: NO_COUNSELLOR, noneLabel: "No counsellor", fallback: "Counsellor", loaded: true });
    expect(opts).toEqual([
      { value: "u1", label: "Arjun", count: 3 }, { value: "u2", label: "Zoya", count: 1 }, { value: "none", label: "No counsellor", count: 4 },
    ]);
  });
  it("a chosen counsellor stays listed at 0 (and without a name), counts are empty before the first load", () => {
    const opts = peopleOptions({}, {}, ["u9", NO_COUNSELLOR], { none: NO_COUNSELLOR, noneLabel: "No counsellor", fallback: "Counsellor", loaded: true });
    expect(opts).toEqual([{ value: "u9", label: "Counsellor", count: 0 }, { value: "none", label: "No counsellor", count: 0 }]);
    const before = peopleOptions(undefined, undefined, [], { none: NO_COUNSELLOR, noneLabel: "No counsellor", fallback: "Counsellor", loaded: false });
    expect(before).toEqual([{ value: "none", label: "No counsellor", count: null }]);
  });
  it("the interviewer dropdown gives the same list it gave before the shared helper", () => {
    const opts = peopleOptions({ a: "Bina" }, { a: 2, none: 1 }, ["b"], { none: NO_INTERVIEWER, noneLabel: "No interviewer", fallback: "Interviewer", loaded: true });
    expect(opts).toEqual([
      { value: "a", label: "Bina", count: 2 }, { value: "b", label: "Interviewer", count: 0 }, { value: "none", label: "No interviewer", count: 1 },
    ]);
  });
});

describe("0165/0166: Join link, reschedule counts, status columns", () => {
  it("meetLink gives only a clean https link that came with its own Meet column", () => {
    const row = { interview_meet_link: "https://meet.google.com/abc-defg-hij", counselling_meet_link: "https://zoom.us/j/123?pwd=x" };
    expect(meetLink(row, "interview_meet")).toBe("https://meet.google.com/abc-defg-hij");
    expect(meetLink(row, "counselling_meet")).toBe("https://zoom.us/j/123?pwd=x");
    expect(meetLink(row, "interview_slot")).toBeNull();
    expect(meetLink({}, "interview_meet")).toBeNull();
    for (const bad of ["http://meet.google.com/x", "javascript:alert(1)", "https://user:pw@evil.example/x", "not a url", 42, null, "https://" + "a".repeat(500)]) {
      expect(meetLink({ interview_meet_link: bad }, "interview_meet")).toBeNull();
    }
  });
  it("linkText drops https:// and shortens long links", () => {
    expect(linkText("https://meet.google.com/abc-defg-hij")).toBe("meet.google.com/abc-defg-hij");
    expect(linkText("https://zoom.us/j/1234567890123456789012345?pwd=abcdef", 20)).toBe("zoom.us/j/123456789…");
  });
  it("the interview / counselling panels show status and reschedule count by default, not the interviewer's verdict", () => {
    expect(DEFAULT_COLUMNS.intv).toEqual(expect.arrayContaining(["interview_attendance", "interview_reschedules", "interview_meet"]));
    expect(DEFAULT_COLUMNS.intv).not.toContain("interviewer_verdict");
    expect(DEFAULT_COLUMNS.couns).toEqual(expect.arrayContaining(["counselling_attendance", "counselling_reschedules", "counselling_meet"]));
    expect(columnLabel("interview_attendance")).toBe("Interview status");
    expect(columnLabel("counselling_attendance")).toBe("Counselling status");
    expect(columnLabel("interview_reschedules")).toBe("Interview reschedules");
    expect(columnLabel("counselling_reschedules")).toBe("Counselling reschedules");
  });
});

describe("Counselling table: the 'Selected for counselling' sheet (0184)", () => {
  it("defaults to the booking columns, then the sheet's columns in order, the fee maths at the end", () => {
    const c = DEFAULT_COLUMNS.couns;
    expect(c.slice(0, 4)).toEqual(["registered_name", "campus", "vsat", "stage"]);
    const at = (k: string) => c.indexOf(k);
    for (const k of ["pi_score_x20", "iv_cs_x20", "iv_lr_x20", "cs_score", "cs_feedback", "cs_parent_present", "cs_connected_students",
      "cs_heard_from", "cs_remarks", "campus_fee", "cs_scholarship_amount", "cs_first_year_scholarship", "cs_actual_fee"]) expect(at(k)).toBeGreaterThan(0);
    expect(at("interview_score")).toBeLessThan(at("pi_score_x20"));
    expect(at("counselling_calculated_pct")).toBeLessThan(at("cs_adjust_pct"));
    expect(at("cs_adjust_pct")).toBeLessThan(at("counselling_pct"));
    expect(at("counselling_pct")).toBeLessThan(at("cs_feedback"));
    expect(at("campus_fee")).toBeLessThan(at("cs_scholarship_amount"));
    expect(at("cs_first_year_scholarship")).toBeLessThan(at("cs_actual_fee"));
    expect(new Set(c).size).toBe(c.length); // a column shows once
  });
  it("cells: Zoom in the Meet column, rupees for the fee columns, a signed adjustment, the sheet's words", () => {
    expect(formatValue("text", "counselling_meet", "zoom")).toBe("Zoom");
    expect(formatValue("num", "campus_fee", 1850000)).toBe("₹18,50,000");
    expect(formatValue("num", "cs_first_year_scholarship", 161875)).toBe("₹1,61,875");
    expect(formatValue("num", "cs_adjust_pct", 5)).toBe("+5%");
    expect(formatValue("num", "cs_adjust_pct", -2)).toBe("-2%");
    expect(formatValue("num", "cs_adjust_pct", 0)).toBe("0%");
    expect(formatValue("text", "cs_feedback", "may_or_may_not")).toBe("Medium");
    expect(columnLabel("cs_feedback")).toBe("Likeliness to pay");
    expect(formatValue("text", "cs_parent_present", "mother")).toBe("Yes (Mother)");
    expect(columnLabel("cs_heard_from")).toBe("Came to know about Vedam from");
  });
});

describe("Counselling table: offline sessions (0186)", () => {
  it("the Meet column says Offline; Offline form filled is a default column, after the booking columns", () => {
    expect(formatValue("text", "counselling_meet", "offline")).toBe("Offline");
    expect(columnLabel("cs_offline_form_filled")).toBe("Offline form filled");
    const c = DEFAULT_COLUMNS.couns;
    expect(c.indexOf("cs_offline_form_filled")).toBe(c.indexOf("counselling_reschedules") + 1);
    expect(formatValue("bool", "cs_offline_form_filled", true)).toBe("Yes");
    expect(formatValue("bool", "cs_offline_form_filled", false)).toBe("No");
  });
});

describe("Counselling table: the sheet's three scholarship columns (0192)", () => {
  it("come right after the fee columns, in the sheet's order (Weightage, JEE Mains, Max)", () => {
    const c = DEFAULT_COLUMNS.couns;
    const at = (k: string) => c.indexOf(k);
    expect(at("cs_weightage_pct")).toBe(at("cs_actual_fee") + 1);
    expect(at("cs_jee_pct")).toBe(at("cs_weightage_pct") + 1);
    expect(at("cs_max_pct")).toBe(at("cs_jee_pct") + 1);
    expect(new Set(c).size).toBe(c.length); // a column shows once
  });
  it("use the sheet's names and show as percentages", () => {
    expect(columnLabel("cs_weightage_pct")).toBe("Scholarship as per weightage");
    expect(columnLabel("cs_jee_pct")).toBe("Scholarship as per JEE Mains");
    expect(columnLabel("cs_max_pct")).toBe("Max scholarship");
    expect(formatValue("num", "cs_weightage_pct", 25)).toBe("25%");
    expect(formatValue("num", "cs_jee_pct", 40)).toBe("40%");
    expect(formatValue("num", "cs_max_pct", 50)).toBe("50%");
    expect(formatValue("num", "cs_max_pct", null)).toBe("—");
  });
});

describe("Counselling table: Confirmation, Additional comments, Proposed fee (0193)", () => {
  it("sit where the sheets have them: Confirmation after the Meet column, the other two after OL cancelled", () => {
    const c = DEFAULT_COLUMNS.couns;
    const at = (k: string) => c.indexOf(k);
    expect(at("cs_confirmation")).toBe(at("counselling_meet") + 1);
    expect(at("cs_additional_comments")).toBe(at("ol_cancelled") + 1);
    expect(at("cs_proposed_fee")).toBe(at("cs_additional_comments") + 1);
    expect(at("cs_proposed_fee")).toBeLessThan(at("campus_fee"));
    expect(new Set(c).size).toBe(c.length); // a column shows once
  });
  it("use the sheets' names; the fee in rupees, Confirmation as Yes / No", () => {
    expect(columnLabel("cs_confirmation")).toBe("Confirmation");
    expect(columnLabel("cs_additional_comments")).toBe("Additional comments");
    expect(columnLabel("cs_proposed_fee")).toBe("Proposed fee");
    expect(formatValue("num", "cs_proposed_fee", 1500000)).toBe("₹15,00,000");
    expect(formatValue("bool", "cs_confirmation", true)).toBe("Yes");
    expect(formatValue("bool", "cs_confirmation", false)).toBe("No");
    expect(formatValue("bool", "cs_confirmation", null)).toBe("—");
    expect(formatValue("text", "cs_additional_comments", "Father will call back")).toBe("Father will call back");
  });
});

describe("Counselling table: the counsellor's Override % (0217)", () => {
  it("shows Override % and its reason between the ±5 and the final %, once each", () => {
    const c = DEFAULT_COLUMNS.couns;
    const at = (k: string) => c.indexOf(k);
    expect(at("cs_adjust_pct")).toBeLessThan(at("cs_override_pct"));
    expect(at("cs_override_pct")).toBeLessThan(at("cs_override_reason"));
    expect(at("cs_override_reason")).toBeLessThan(at("counselling_pct"));
    expect(c.filter((k) => k === "cs_override_pct" || k === "cs_override_reason")).toHaveLength(2);
  });
  it("labels and cells: a plain %, the reason as written, empty when no override", () => {
    expect(columnLabel("cs_override_pct")).toBe("Override % (special case)");
    expect(columnLabel("cs_override_reason")).toBe("Reason for the override");
    expect(formatValue("num", "cs_override_pct", 48)).toBe("48%");
    expect(formatValue("num", "cs_override_pct", 0)).toBe("0%");
    expect(formatValue("num", "cs_override_pct", null)).toBe("—");
    expect(formatValue("text", "cs_override_reason", "Sibling at Vedam")).toBe("Sibling at Vedam");
  });
});

describe("Counselling panel default columns (11 Dec 2026)", () => {
  it("Scholarship category is not on by default (it stays available in Columns)", () => {
    expect(DEFAULT_COLUMNS.couns).not.toContain("counselling_category");
    expect(columnLabel("counselling_category")).toBe("Scholarship category");
  });
  it("every other column of the sheet is still on by default, in the sheet's order", () => {
    expect(DEFAULT_COLUMNS.couns).toEqual(COUNSELLING_SHEET_COLUMNS.filter((k) => k !== "counselling_category"));
    expect(DEFAULT_COLUMNS.couns).toHaveLength(COUNSELLING_SHEET_COLUMNS.length - 1);
  });
});
