import { describe, expect, it } from "vitest";
import { canOpenVsatPanel } from "./panel-access";

type Answer = { data: unknown; error: unknown };
const client = (roles: Answer, growth: Answer) => ({
  rpc: (fn: "vsat_my_roles" | "is_admin" | "is_growth") =>
    Promise.resolve(fn === "vsat_my_roles" ? roles : fn === "is_growth" ? growth : { data: false, error: null }),
});
const no = { data: false, error: null };

describe("canOpenVsatPanel: who sees the VSAT Admin Panel link without being admin", () => {
  it("an interviewer or counsellor (Divyansh, Aishani)", async () => {
    expect(await canOpenVsatPanel(client({ data: { admin: false, roles: ["interviewer"] }, error: null }, no))).toBe(true);
  });

  it("a Growth member with no team role (Harshita)", async () => {
    expect(await canOpenVsatPanel(client({ data: { admin: false, roles: [] }, error: null }, { data: true, error: null }))).toBe(true);
  });

  it("team + Growth (Pawan, Chandan)", async () => {
    expect(await canOpenVsatPanel(client({ data: { admin: false, roles: ["counsellor"] }, error: null }, { data: true, error: null }))).toBe(true);
  });

  it("a student / caller with neither", async () => {
    expect(await canOpenVsatPanel(client({ data: { admin: false, roles: [] }, error: null }, no))).toBe(false);
    expect(await canOpenVsatPanel(client({ data: null, error: { message: "x" } }, { data: null, error: { message: "x" } }))).toBe(false);
  });

  it("odd answers are not trusted", async () => {
    expect(await canOpenVsatPanel(client({ data: { roles: [""] }, error: null }, { data: "true", error: null }))).toBe(false);
  });
});
