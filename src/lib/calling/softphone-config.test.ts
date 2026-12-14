import { describe, expect, it } from "vitest";
import { AUTO_ANSWER_WINDOW_MS, DEFAULT_SBC, passwordEnvName, sbcHost, shouldAutoAnswer } from "./softphone-config";

describe("passwordEnvName", () => {
  it("builds the variable name for a plain TeleCMI user id", () => {
    expect(passwordEnvName("5001_33339518")).toBe("TELECMI_PW_5001_33339518");
    expect(passwordEnvName("101_1111112")).toBe("TELECMI_PW_101_1111112");
  });

  it("refuses anything that is not <digits>_<digits> (so no other env variable can be read)", () => {
    for (const bad of ["", "5001", "_33339518", "5001_", "abc_123456", "5001_3333 9518", "5001_33339518\n", "../5001_33339518",
      "SUPABASE_SERVICE_ROLE_KEY", "5001_33339518_X", "123456789_33339518", "5001_123"]) {
      expect(passwordEnvName(bad)).toBeNull();
    }
  });
});

describe("sbcHost", () => {
  it("defaults to India", () => {
    expect(sbcHost(undefined)).toBe(DEFAULT_SBC);
    expect(sbcHost("")).toBe("sbcind.telecmi.com");
  });

  it("takes another TeleCMI SBC, trimmed and lower-cased", () => {
    expect(sbcHost("sbcindncr.telecmi.com")).toBe("sbcindncr.telecmi.com");
    expect(sbcHost(" SBCSG.telecmi.com ")).toBe("sbcsg.telecmi.com");
  });

  it("never connects to a host outside telecmi.com", () => {
    for (const bad of ["evil.com", "sbcind.telecmi.com.evil.com", "wss://sbcind.telecmi.com", "sbcind.telecmi.com/x", "telecmi.com", "x.telecmi.com"]) {
      expect(sbcHost(bad)).toBe(DEFAULT_SBC);
    }
  });
});

describe("shouldAutoAnswer", () => {
  const t = 1_000_000;
  it("answers only within the window after this tab placed a call", () => {
    expect(shouldAutoAnswer(t, t)).toBe(true);
    expect(shouldAutoAnswer(t, t + AUTO_ANSWER_WINDOW_MS)).toBe(true);
    expect(shouldAutoAnswer(t, t + AUTO_ANSWER_WINDOW_MS + 1)).toBe(false);
  });

  it("never answers when no call was placed, or for a time before the call", () => {
    expect(shouldAutoAnswer(null, t)).toBe(false);
    expect(shouldAutoAnswer(t, t - 1)).toBe(false);
  });
});
