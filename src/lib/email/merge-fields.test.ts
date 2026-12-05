import { describe, expect, it } from "vitest";
import { MERGE_FIELDS, SAMPLE_VALUES, applyFields, checkTemplate, fillText, missingFor, placeholdersIn, templatePlaceholders } from "./merge-fields";

describe("merge fields — finding placeholders", () => {
  it("finds {{field}} with any case and inner spaces, once each, in order", () => {
    expect(placeholdersIn("Hey {{name}}, your {{ VPS }} and {{Name}} {{vps}}")).toEqual(["name", "vps"]);
  });
  it("ignores single braces and empty / odd braces", () => {
    expect(placeholdersIn("{name} {{}} {{ 1x }} {{a-b}} {{{x}")).toEqual([]);
  });
  it("looks in subject, message, button labels and links", () => {
    expect(templatePlaceholders({ subject: "Hi {{first_name}}", message: "{{vps}}", buttons: [{ label: "Join {{interview_time}}", url: "{{interview_link}}" }] }))
      .toEqual(["first_name", "vps", "interview_time", "interview_link"]);
  });
  it("splits known fields from unknown ones (unknown blocks sending)", () => {
    expect(checkTemplate({ message: "{{name}} {{VPS}} {{score}} {{amount}}" })).toEqual({ fields: ["name", "vps"], unknown: ["score", "amount"] });
  });
  it("every listed field has a sample value", () => {
    for (const f of MERGE_FIELDS) expect(SAMPLE_VALUES[f.key]).toBeTruthy();
  });
});

describe("merge fields — filling", () => {
  it("fills the message and HTML-escapes the student's values", () => {
    expect(fillText("Hey {{name}}, VPS: {{vps}}", { name: `<b>Riya</b> & "Co"`, vps: "7.85" }, "html"))
      .toBe("Hey &lt;b&gt;Riya&lt;/b&gt; &amp; &quot;Co&quot;, VPS: 7.85");
  });
  it("a plain-text message stays plain after filling (no fake tags flip it into HTML)", () => {
    expect(fillText("Hi {{name}}", { name: "<script>x</script>" }, "html")).not.toMatch(/<script/);
  });
  it("subject / labels drop line breaks (no header injection)", () => {
    expect(fillText("Hi {{name}}", { name: "A\r\nBcc: x@y.z" }, "plain")).toBe("Hi A Bcc: x@y.z");
  });
  it("a whole-link placeholder keeps the link; inside a link the value is URL-encoded", () => {
    expect(fillText("{{interview_link}}", { interview_link: "https://meet.google.com/abc-defg-hij" }, "url")).toBe("https://meet.google.com/abc-defg-hij");
    expect(fillText(" {{ Interview_Link }} ", { interview_link: "https://x.y/z" }, "url")).toBe("https://x.y/z");
    expect(fillText("https://one.vedam.org/apply?id={{application_id}}", { application_id: "VDM-A&B" }, "url")).toBe("https://one.vedam.org/apply?id=VDM-A%26B");
  });
  it("leaves unknown placeholders untouched", () => {
    expect(fillText("{{name}} {{score}}", { name: "Riya" }, "html")).toBe("Riya {{score}}");
  });
  it("applyFields fills subject, message and buttons and keeps the rest", () => {
    const t = { subject: "Your VSAT, {{first_name}}", message: "VPS {{vps}}", buttons: [{ label: "Join", url: "{{interview_link}}" }], template_style: "brand" };
    const out = applyFields(t, { first_name: "Riya", vps: "7.85", interview_link: "https://meet.google.com/x" });
    expect(out).toEqual({ subject: "Your VSAT, Riya", message: "VPS 7.85", buttons: [{ label: "Join", url: "https://meet.google.com/x" }], template_style: "brand" });
    expect(t.message).toBe("VPS {{vps}}"); // the template itself is not changed
  });
});

describe("merge fields — missing values", () => {
  it("null, undefined and blank count as missing", () => {
    expect(missingFor(["name", "vps", "campus", "exam_date"], { name: "Riya", vps: null, campus: "  " })).toEqual(["vps", "campus", "exam_date"]);
    expect(missingFor(["name"], null)).toEqual(["name"]);
    expect(missingFor([], {})).toEqual([]);
  });
});
