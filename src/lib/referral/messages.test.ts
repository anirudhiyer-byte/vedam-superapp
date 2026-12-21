import { describe, expect, it } from "vitest";
import { emailHtml, emailSubject, escapeHtml, inviteLink, parseSendJob, safeName, validTill, WA_TEMPLATE, waBodyvar, type SendJob } from "./messages";

const SITE = "https://one.vedam.org";
const RAW = {
  id: "63116b7a-bc8c-4f8c-9a97-51801d4746aa", claimed_at: "2026-12-14T07:18:26.970358+00:00", attempt: 1,
  friend_name: "Rahul", referrer_name: "Riya Sharma", discount: 800, expires_at: "2026-12-16T13:30:00+00:00",
  coupon_code: "REFABCD234", token: "0123456789abcdef0123456789abcdef",
  email: "rahul@example.com", phone: "919876543210", wa_template: "vedam_referral_invite_v1",
};
const job = (over: Partial<Record<keyof typeof RAW, unknown>> = {}): SendJob => {
  const j = parseSendJob({ ...RAW, ...over });
  if (!j) throw new Error("bad fixture");
  return j;
};

describe("parseSendJob", () => {
  it("reads a claimed job and keeps claimed_at exactly as sent (it must match the claim)", () => {
    const j = job();
    expect(j.claimedAt).toBe(RAW.claimed_at);
    expect(j).toMatchObject({ friendName: "Rahul", referrerName: "Riya Sharma", discount: 800, couponCode: "REFABCD234", phone: "919876543210" });
  });
  it("refuses a malformed job", () => {
    for (const bad of [
      { id: "nope" }, { token: "short" }, { token: "0123456789ABCDEF0123456789ABCDEF" }, { coupon_code: "VSAT10" },
      { claimed_at: "soon" }, { expires_at: null }, { discount: 0 }, { discount: "x" }, { attempt: 0 }, { friend_name: "" },
    ]) expect(parseSendJob({ ...RAW, ...bad })).toBeNull();
    expect(parseSendJob(null)).toBeNull();
    expect(parseSendJob([RAW])).toBeNull();
  });
  it("drops a contact or template that is not well-formed (that channel is not used)", () => {
    const j = job({ email: "not an email", phone: "+91 98765 43210", wa_template: "Bad Name" });
    expect([j.email, j.phone, j.waTemplate]).toEqual([null, null, null]);
  });
});

describe("names in Vedam's message", () => {
  it("uses a plain name and falls back for a link, markup or hidden characters", () => {
    expect(safeName("  Riya   Sharma ", "Your friend")).toBe("Riya Sharma");
    expect(safeName("Win prizes at evil.com", "Your friend")).toBe("Your friend");
    expect(safeName("<b>Riya</b>", "Your friend")).toBe("Your friend");
    expect(safeName("Ri" + String.fromCharCode(0x202e) + "ya", "Your friend")).toBe("Your friend");
    expect(safeName(null, "Your friend")).toBe("Your friend");
  });
});

describe("WhatsApp", () => {
  it("fills the four ref_15dec variables in order: friend, referrer, code, link", () => {
    expect(waBodyvar(job(), SITE)).toEqual([
      "Rahul", "Riya Sharma", "REFABCD234", "https://one.vedam.org/r/0123456789abcdef0123456789abcdef",
    ]);
  });
  it("the template is ref_15dec: image header (sent as media), exactly four variables, the right words", () => {
    expect(WA_TEMPLATE.name).toBe("ref_15dec");
    expect(WA_TEMPLATE.header).toBe("image");
    expect(WA_TEMPLATE.messageType).toBe("media");
    const vars = WA_TEMPLATE.body.match(/\{\{\d\}\}/g) ?? [];
    expect(vars).toEqual(["{{1}}", "{{2}}", "{{3}}", "{{4}}"]);
    expect(WA_TEMPLATE.samples).toHaveLength(4);
    expect(waBodyvar(job(), SITE)).toHaveLength(vars.length);
    expect(WA_TEMPLATE.body).toContain("Vedam School of Technology");
    expect(WA_TEMPLATE.footer).toContain("STOP");
    expect(WA_TEMPLATE.body + WA_TEMPLATE.footer).not.toMatch(/B\.?\s?Tech/i);
  });
  it("never puts a line break or a typed link into a variable", () => {
    const v = waBodyvar(job({ referrer_name: "Win prizes at evil.com", friend_name: "Ra\nhul" }), SITE);
    expect(v[1]).toBe("Your friend");
    for (const x of v) expect(x).not.toMatch(/[\r\n\t]| {4,}/);
  });
});

describe("e-mail", () => {
  it("subject names the referrer (or a safe fallback)", () => {
    expect(emailSubject(job())).toBe("Riya Sharma has referred you to Vedam School of Technology");
    expect(emailSubject(job({ referrer_name: null }))).toBe("A friend has referred you to Vedam School of Technology");
  });
  it("carries the code, the discount, the end time and the personal link", () => {
    const h = emailHtml(job(), SITE);
    expect(h).toContain("REFABCD234");
    expect(h).toContain("₹800 off");
    expect(h).toContain("16 Dec, 7:00 pm IST");
    expect(h).toContain('href="https://one.vedam.org/r/0123456789abcdef0123456789abcdef"');
    expect(h).toContain("CS &amp; AI program");
    expect(h).not.toMatch(/B\.?\s?Tech/i);
  });
  it("a hostile name cannot add markup or a link (it is replaced, and everything is escaped)", () => {
    const h = emailHtml(job({ friend_name: '"><img src=x onerror=alert(1)>', referrer_name: "<a href='https://evil.example'>x</a>" }), SITE);
    expect(h).not.toContain("<img src=x");
    expect(h).not.toContain("evil.example");
    expect(h).toContain("Hi there,");
    expect(escapeHtml(`<a href="x">'&`)).toBe("&lt;a href=&quot;x&quot;&gt;&#39;&amp;");
  });
});

describe("helpers", () => {
  it("builds the link without a double slash and shows the end time in IST", () => {
    expect(inviteLink("https://one.vedam.org/", "abc")).toBe("https://one.vedam.org/r/abc");
    expect(validTill("2026-12-16T18:29:00Z")).toBe("16 Dec, 11:59 pm IST");
  });
});
