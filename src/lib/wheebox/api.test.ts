import { afterEach, describe, it, expect, vi } from "vitest";
import { wheeboxDecrypt, wheeboxEncrypt } from "./crypto";
import { buildAssignUrl, buildTestLinkUrl, buildAuthenticateUrl, buildResultUrl, buildRegisterUrl, toWheeboxDate, fetchResult, fetchAllResults, type Creds } from "./api";

// doc creds + the known login-id cipher (matches the assignTest/testlink URL examples)
const C: Creds = { base: "https://uat.wheebox.com", companyCode: "0275000", accessToken: "8nLNssE3VEyW", privateKey: "8nLNssE3VEyW" };
const LOGIN = "john.carter@wheebox.com";
const LOGIN_CIPHER = "fe2761cbfa850a8ae7e1879b0c0c979bf650315fa83d23464a42652b20126fa1";

const valOf = (url: string) => decodeURIComponent(url.split("?val=")[1]);

describe("wheebox api url builders", () => {
  it("assignTest: encrypted loginId segment matches the doc vector + val round-trips", () => {
    const assignments = { "113173": { startDate: "2022-08-02 11:00:01", endDate: "2022-08-03 11:00:01" } };
    const url = buildAssignUrl(C, LOGIN, assignments);
    expect(url.startsWith(`https://uat.wheebox.com/wheeboxAPI_v2/assignTest/0275000/${LOGIN_CIPHER}?val=`)).toBe(true);
    expect(JSON.parse(wheeboxDecrypt(valOf(url), C.privateKey))).toEqual(assignments);
  });

  it("testlink: path is /testlink/{cc}/{encTestNo}/{encLoginId}/{encOsr}", () => {
    const url = buildTestLinkUrl(C, "34074", LOGIN, "o");
    const parts = url.replace("https://uat.wheebox.com/wheeboxAPI_v2/testlink/", "").split("/");
    expect(parts[0]).toBe("0275000");
    expect(wheeboxDecrypt(parts[1], C.privateKey)).toBe("34074");
    expect(parts[2]).toBe(LOGIN_CIPHER);
    expect(wheeboxDecrypt(parts[3], C.privateKey)).toBe("o");
  });

  it("authenticate: encrypted loginId + plain token", () => {
    const url = buildAuthenticateUrl(C, LOGIN, "wheebox_dummy_token");
    expect(url).toBe(`https://uat.wheebox.com/wheeboxAPI_v2/authenticate/0275000/${LOGIN_CIPHER}/wheebox_dummy_token`);
  });

  it("result: six encrypted path segments decrypt back", () => {
    const p = { domainName: "ED", testName: "VSAT", loginId: LOGIN, osr: "o", dateOfExam: "2026-11-25 15:00:00" };
    const url = buildResultUrl(C, p);
    const segs = url.replace("https://uat.wheebox.com/wheeboxApi/result/", "").split("/");
    expect(segs[0]).toBe("0275000");
    expect(wheeboxDecrypt(segs[1], C.privateKey)).toBe("ED");
    expect(wheeboxDecrypt(segs[2], C.privateKey)).toBe("VSAT");
    expect(segs[3]).toBe(LOGIN_CIPHER);
    expect(wheeboxDecrypt(segs[4], C.privateKey)).toBe("o");
    expect(wheeboxDecrypt(segs[5], C.privateKey)).toBe("2026-11-25 15:00:00");
  });

  it("register: val carries loginId + assignTests and round-trips", () => {
    const url = buildRegisterUrl(C, { loginId: "VDM-1", firstName: "Aarav", assignTests: [169872] });
    expect(url.startsWith("https://uat.wheebox.com/wheeboxAPI_v2/registration/0275000?val=")).toBe(true);
    const back = JSON.parse(wheeboxDecrypt(valOf(url), C.privateKey));
    expect(back.loginId).toBe("VDM-1");
    expect(back.assignTests).toEqual([169872]);
  });

  it("toWheeboxDate: UTC -> IST 'YYYY-MM-DD HH:MM:SS'", () => {
    expect(toWheeboxDate("2026-11-25T09:30:00Z")).toBe("2026-11-25 15:00:00");
    expect(toWheeboxDate("2026-11-25T18:30:00Z")).toBe("2026-11-26 00:00:00");
  });
});

/**
 * The result pull. "Pull results" never stored a result on production; the call a developer verified against the
 * live account on 24 Dec 2026 differs from ours in three ways: a Content-Type header (415 without it), a blank
 * dateOfExam (= every attempt) and the format "OS". See docs/decisions/0004-wheebox-result-pull.md.
 */
describe("fetchResult / fetchAllResults (the result pull call)", () => {
  afterEach(() => vi.unstubAllGlobals());
  const P = { domainName: "Vsat Dec", testName: "Vsat", loginId: "VDM-1", osr: "OS", dateOfExam: "" };
  const reply = (status: number, body: string) => ({ status, ok: status >= 200 && status < 300, text: async () => body });
  type Init = { method: string; headers: Record<string, string> };
  /** Replace fetch with a fixed answer; returns the calls made ([url, init]). */
  const stub = (status: number, body: string) => {
    const calls: [string, Init][] = [];
    vi.stubGlobal("fetch", async (url: string, init: Init) => { calls.push([url, init]); return reply(status, body); });
    return calls;
  };

  it("sends POST with the accessToken AND Content-Type: application/json", async () => {
    const calls = stub(200, JSON.stringify({ status: "success", result: [] }));
    await fetchResult(P, C);
    expect(calls).toHaveLength(1);
    const [url, init] = calls[0];
    expect(url).toBe(buildResultUrl(C, P));
    expect(init.method).toBe("POST");
    expect(init.headers).toEqual({ accessToken: C.accessToken, "Content-Type": "application/json" });
  });

  it("returns a plain-JSON success body as it is", async () => {
    const body = { status: "success", result: [{ OVERALL: { "Test Id": "172202", obtainMark: "170.0" } }] };
    stub(200, JSON.stringify(body));
    expect(await fetchResult(P, C)).toEqual(body);
  });

  it("decrypts a hex body (Wheebox sends its errors encrypted)", async () => {
    const err = { error: { errorMessage: "candidateLoginIdNotFound", errorCode: 526 }, status: "error" };
    stub(200, wheeboxEncrypt(JSON.stringify(err), C.privateKey));
    expect(await fetchResult(P, C)).toEqual(err);
  });

  it("keeps the HTTP status when the body is unreadable, so a refused call is not mistaken for 'no result'", async () => {
    stub(415, "<html><body>Unsupported Media Type</body></html>");
    expect(await fetchResult(P, C)).toMatchObject({ status: "error", httpStatus: 415 });
  });

  it("keeps the HTTP status on an empty body too", async () => {
    stub(500, "");
    expect(await fetchResult(P, C)).toMatchObject({ status: "error", httpStatus: 500 });
  });

  it("fetchAllResults asks for overall + section-wise ('OS') and every attempt (blank date)", async () => {
    const calls = stub(200, JSON.stringify({ status: "success", result: [] }));
    await fetchAllResults({ domainName: "Vsat Dec", testName: "Vsat", loginId: "VDM-1" }, C);
    const segs = calls[0][0].replace("https://uat.wheebox.com/wheeboxApi/result/", "").split("/");
    expect(segs).toHaveLength(6);
    expect(wheeboxDecrypt(segs[1], C.privateKey)).toBe("Vsat Dec");
    expect(wheeboxDecrypt(segs[2], C.privateKey)).toBe("Vsat");
    expect(wheeboxDecrypt(segs[3], C.privateKey)).toBe("VDM-1");
    expect(wheeboxDecrypt(segs[4], C.privateKey)).toBe("OS");
    expect(wheeboxDecrypt(segs[5], C.privateKey)).toBe("");
  });
});
