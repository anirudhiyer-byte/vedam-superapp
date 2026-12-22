import { describe, expect, it } from "vitest";
import { MAX_RECORDS, ingestRecords, records, timingSafeEq, type IngestRpc, type Rec } from "./telecmi-webhook";

describe("timingSafeEq", () => {
  it("is true only for the same string", () => {
    expect(timingSafeEq("s3cret-abc", "s3cret-abc")).toBe(true);
    expect(timingSafeEq("s3cret-abc", "s3cret-abd")).toBe(false);
    expect(timingSafeEq("s3cret-abc", "S3CRET-ABC")).toBe(false);
  });

  it("is false when the lengths differ, including a prefix and an empty string", () => {
    expect(timingSafeEq("s3cret", "s3cret-abc")).toBe(false);
    expect(timingSafeEq("s3cret-abc", "s3cret")).toBe(false);
    expect(timingSafeEq("", "s3cret")).toBe(false);
  });

  it("two empty strings are equal (the route refuses an unset secret before it compares)", () => {
    expect(timingSafeEq("", "")).toBe(true);
  });
});

describe("records", () => {
  it("takes a single CDR object", () => {
    expect(records({ cmiuid: "c1", to: "919000000001" })).toEqual([{ cmiuid: "c1", to: "919000000001" }]);
  });

  it("takes a single object that only has agent or status", () => {
    expect(records({ agent: "101_123" })).toHaveLength(1);
    expect(records({ status: "ringing" })).toHaveLength(1);
  });

  it("takes a single CDR with TeleCMI's webhook names (cmiuuid / user)", () => {
    const cdr = { type: "cdr", cmiuuid: "760df326", to: 9100000000, status: "answered", user: "103_1111113", answeredsec: 13 };
    expect(records(cdr)).toEqual([cdr]);
    expect(records({ cmiuuid: "x" })).toHaveLength(1);
    expect(records({ user: "103_1111113" })).toHaveLength(1);
  });

  it("takes a { cdr: [...] } wrapper and a bare array, dropping non-objects", () => {
    expect(records({ cdr: [{ cmiuid: "a" }, null, "x", 5, { cmiuid: "b" }] })).toEqual([{ cmiuid: "a" }, { cmiuid: "b" }]);
    expect(records([{ cmiuid: "a" }, null, "x", { to: "1" }])).toEqual([{ cmiuid: "a" }, { to: "1" }]);
  });

  it("gives nothing for an object with none of the known fields", () => {
    expect(records({ hello: "world" })).toEqual([]);
    expect(records({})).toEqual([]);
  });

  it("gives nothing for null, text, numbers and an empty array", () => {
    expect(records(null)).toEqual([]);
    expect(records(undefined)).toEqual([]);
    expect(records("cmiuid")).toEqual([]);
    expect(records(42)).toEqual([]);
    expect(records([])).toEqual([]);
  });
});

describe("ingestRecords", () => {
  const ok: IngestRpc = async () => ({ data: { ok: true }, error: null });

  it("counts every accepted record", async () => {
    expect(await ingestRecords([{ cmiuid: "a" }, { cmiuid: "b" }], ok)).toEqual({ ingested: 2, failed: 0, codes: [] });
  });

  it("does nothing for an empty list", async () => {
    let calls = 0;
    const rpc: IngestRpc = async () => { calls += 1; return { data: { ok: true }, error: null }; };
    expect(await ingestRecords([], rpc)).toEqual({ ingested: 0, failed: 0, codes: [] });
    expect(calls).toBe(0);
  });

  it("counts a record the database refused and keeps going with the rest", async () => {
    const seen: string[] = [];
    const rpc: IngestRpc = async (rec) => {
      seen.push(String(rec.cmiuid));
      return rec.cmiuid === "bad" ? { data: null, error: { code: "22P02" } } : { data: { ok: true }, error: null };
    };
    const out = await ingestRecords([{ cmiuid: "a" }, { cmiuid: "bad" }, { cmiuid: "c" }], rpc);
    expect(out).toEqual({ ingested: 2, failed: 1, codes: ["22P02"] });
    expect(seen).toEqual(["a", "bad", "c"]);
  });

  it("reports each different error code once", async () => {
    const codes = ["22P02", "22P02", "23505"];
    let i = 0;
    const rpc: IngestRpc = async () => ({ data: null, error: { code: codes[i++] } });
    expect(await ingestRecords([{}, {}, {}], rpc)).toEqual({ ingested: 0, failed: 3, codes: ["22P02", "23505"] });
  });

  it("never passes an error message or an odd code to the log (only a short code)", async () => {
    const odd: IngestRpc = async () => ({ data: null, error: { code: "call to 919000000001 failed\nboom" } });
    expect((await ingestRecords([{}], odd)).codes).toEqual(["unknown"]);
    const none: IngestRpc = async () => ({ data: null, error: {} });
    expect((await ingestRecords([{}], none)).codes).toEqual(["unknown"]);
    const nul: IngestRpc = async () => ({ data: null, error: { code: null } });
    expect((await ingestRecords([{}], nul)).codes).toEqual(["unknown"]);
  });

  it("treats an answer without ok:true as failed, not as accepted", async () => {
    const notOk: IngestRpc = async () => ({ data: { ok: false }, error: null });
    expect(await ingestRecords([{}], notOk)).toEqual({ ingested: 0, failed: 1, codes: ["not_ok"] });
    const empty: IngestRpc = async () => ({ data: null, error: null });
    expect(await ingestRecords([{}], empty)).toEqual({ ingested: 0, failed: 1, codes: ["not_ok"] });
  });

  it("keeps the order of the records", async () => {
    const seen: unknown[] = [];
    const rpc: IngestRpc = async (rec) => { seen.push(rec.n); return { data: { ok: true }, error: null }; };
    await ingestRecords([{ n: 1 }, { n: 2 }, { n: 3 }], rpc);
    expect(seen).toEqual([1, 2, 3]);
  });

  it(`stops at ${MAX_RECORDS} records`, async () => {
    let calls = 0;
    const rpc: IngestRpc = async () => { calls += 1; return { data: { ok: true }, error: null }; };
    const many: Rec[] = Array.from({ length: MAX_RECORDS + 50 }, (_, n) => ({ cmiuid: `c${n}` }));
    expect((await ingestRecords(many, rpc)).ingested).toBe(MAX_RECORDS);
    expect(calls).toBe(MAX_RECORDS);
  });
});
