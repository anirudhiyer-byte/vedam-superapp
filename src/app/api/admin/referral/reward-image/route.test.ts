/**
 * Referral · POST /api/admin/referral/reward-image: integration + break-it.
 * Supabase is faked: a user client (auth + is_admin) and the service-role client, which may only hit the limiter
 * and upload into the referral-rewards bucket.
 */
import { beforeEach, describe, expect, it, vi } from "vitest";

const m = vi.hoisted(() => ({
  getUser: vi.fn(), isAdmin: vi.fn(), rateHit: vi.fn(), upload: vi.fn(),
  buckets: [] as string[], tokenClients: [] as Array<{ key: string; authorization?: string }>,
}));

vi.mock("@/lib/supabase/server", () => ({ createClient: async () => ({ auth: { getUser: m.getUser }, rpc: (fn: string) => m.isAdmin(fn) }) }));
vi.mock("@supabase/supabase-js", () => ({
  createClient: (_u: string, key: string, opts?: { global?: { headers?: Record<string, string> } }) => {
    if (key === "service-key") {
      return {
        rpc: (fn: string, args: unknown) => m.rateHit(fn, args),
        storage: { from: (b: string) => { m.buckets.push(b); return { upload: (...a: unknown[]) => m.upload(...a) }; } },
      };
    }
    m.tokenClients.push({ key, authorization: opts?.global?.headers?.Authorization });
    return { auth: { getUser: m.getUser }, rpc: (fn: string) => m.isAdmin(fn) };
  },
}));

import { POST } from "./route";

const ORIGIN = "https://staging.example";
const PNG = new Uint8Array([0x89, 0x50, 0x4e, 0x47, 0x0d, 0x0a, 0x1a, 0x0a, 0, 0, 0, 13, 73, 72, 68, 82]);
const JPG = new Uint8Array([0xff, 0xd8, 0xff, 0xe0, 0, 16, 74, 70, 73, 70]);
const SVG = new TextEncoder().encode("<svg xmlns='http://www.w3.org/2000/svg' onload='alert(1)'></svg>");
const PATH = /^slabs\/[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}\.(png|jpg|webp)$/;

type Part = { name: string; data: Uint8Array | string; filename?: string; type?: string };
function form(parts: Part[]): FormData {
  const f = new FormData();
  for (const p of parts) {
    if (typeof p.data === "string" && p.filename === undefined) f.append(p.name, p.data);
    else f.append(p.name, new Blob([p.data as BlobPart], { type: p.type ?? "application/octet-stream" }), p.filename ?? "photo.bin");
  }
  return f;
}
async function req(body: FormData | string, headers: Record<string, string | null> = {}) {
  const r = new Request(`${ORIGIN}/x`, { method: "POST", body });
  const raw = new Uint8Array(await r.arrayBuffer());
  const h: Record<string, string> = {
    host: "staging.example", origin: ORIGIN, "x-vercel-forwarded-for": "203.0.113.7",
    "content-type": r.headers.get("content-type") ?? "text/plain", "content-length": String(raw.byteLength),
  };
  for (const [k, v] of Object.entries(headers)) { if (v === null) delete h[k]; else h[k] = v; }
  return new Request(`${ORIGIN}/api/admin/referral/reward-image`, { method: "POST", body: raw, headers: h });
}
const good = () => req(form([{ name: "file", data: PNG, filename: "buds.png", type: "image/png" }]));

beforeEach(() => {
  vi.clearAllMocks();
  m.buckets.length = 0; m.tokenClients.length = 0;
  process.env.NEXT_PUBLIC_SUPABASE_URL = "https://staging-project.supabase.co";
  process.env.NEXT_PUBLIC_SUPABASE_ANON_KEY = "anon-key";
  process.env.SUPABASE_SERVICE_ROLE_KEY = "service-key";
  process.env.VERCEL = "1";
  m.getUser.mockResolvedValue({ data: { user: { id: "admin-1" } }, error: null });
  m.isAdmin.mockResolvedValue({ data: true, error: null });
  m.rateHit.mockResolvedValue({ data: true, error: null });
  m.upload.mockResolvedValue({ data: { path: "x" }, error: null });
  vi.spyOn(console, "error").mockImplementation(() => undefined);
});

describe("full flow (admin, cookie session)", () => {
  it("stores the photo under a server-made name with the type from its bytes, and answers the path", async () => {
    const res = await POST(await good());
    expect(res.status).toBe(200);
    expect(res.headers.get("cache-control")).toContain("no-store");
    const body = await res.json();
    expect(body.ok).toBe(true);
    expect(body.path).toMatch(PATH);
    expect(body.path.endsWith(".png")).toBe(true);
    expect(m.buckets).toEqual(["referral-rewards"]);
    const [path, data, opts] = m.upload.mock.calls[0];
    expect(path).toBe(body.path);
    expect(Array.from(data as Uint8Array)).toEqual(Array.from(PNG));
    expect(opts).toEqual({ contentType: "image/png", upsert: false, cacheControl: "31536000" });
  });
  it("uses the bytes, not the name or the browser's type: a JPEG called photo.png is stored as .jpg", async () => {
    const res = await POST(await req(form([{ name: "file", data: JPG, filename: "photo.png", type: "image/png" }])));
    const body = await res.json();
    expect(body.path.endsWith(".jpg")).toBe(true);
    expect(m.upload.mock.calls[0][2].contentType).toBe("image/jpeg");
  });
  it("makes a new name each time (never overwrites)", async () => {
    const a = await (await POST(await good())).json();
    const b = await (await POST(await good())).json();
    expect(a.path).not.toBe(b.path);
  });
  it("hits the per-IP limiter with the trusted IP before the login check", async () => {
    await POST(await good());
    expect(m.rateHit).toHaveBeenCalledWith("pp_rate_hit", { p_key: "ref_img:ip:203.0.113.7", p_max: 60, p_window: 3600 });
    expect(m.rateHit.mock.invocationCallOrder[0]).toBeLessThan(m.getUser.mock.invocationCallOrder[0]);
  });
});

describe("API clients (Bearer token)", () => {
  it("accepts a Bearer token without an Origin and checks admin with that token", async () => {
    const res = await POST(await req(form([{ name: "file", data: PNG, type: "image/png" }]), { origin: null, authorization: "Bearer admin.jwt" }));
    expect(res.status).toBe(200);
    expect(m.tokenClients).toEqual([{ key: "anon-key", authorization: "Bearer admin.jwt" }]);
    expect(m.isAdmin).toHaveBeenCalledWith("is_admin");
  });
});

describe("break it", () => {
  it("refuses a cookie request without this site's Origin (CSRF) before doing anything", async () => {
    for (const origin of [null, "https://evil.example", "null"]) {
      const res = await POST(await req(form([{ name: "file", data: PNG }]), { origin }));
      expect(res.status).toBe(403);
    }
    expect(m.rateHit).not.toHaveBeenCalled();
    expect(m.upload).not.toHaveBeenCalled();
  });
  it("refuses a non-multipart body (415) and a missing or huge Content-Length (411 / 413) before reading it", async () => {
    expect((await POST(await req("hello", { "content-type": "application/json" }))).status).toBe(415);
    expect((await POST(await req(form([{ name: "file", data: PNG }]), { "content-length": null }))).status).toBe(411);
    expect((await POST(await req(form([{ name: "file", data: PNG }]), { "content-length": "99999999" }))).status).toBe(413);
    expect((await POST(await req(form([{ name: "file", data: PNG }]), { "content-length": "-1" }))).status).toBe(411);
    expect(m.getUser).not.toHaveBeenCalled();
  });
  it("401 without a login, 403 for a logged-in non-admin; nothing is stored", async () => {
    m.getUser.mockResolvedValueOnce({ data: { user: null }, error: null });
    expect((await POST(await good())).status).toBe(401);
    m.isAdmin.mockResolvedValue({ data: false, error: null });
    const res = await POST(await good());
    expect(res.status).toBe(403);
    expect(await res.json()).toEqual({ ok: false, code: "FORBIDDEN" });
    expect(m.upload).not.toHaveBeenCalled();
  });
  it("refuses a file that is not PNG / JPEG / WebP by its bytes, whatever its name or type (SVG, HTML, GIF)", async () => {
    for (const p of [
      { name: "file", data: SVG, filename: "x.png", type: "image/png" },
      { name: "file", data: new TextEncoder().encode("<html><script>alert(1)</script>"), filename: "x.jpg", type: "image/jpeg" },
      { name: "file", data: new TextEncoder().encode("GIF89a.."), filename: "x.webp", type: "image/webp" },
    ]) {
      const res = await POST(await req(form([p])));
      expect(res.status).toBe(415);
      expect(await res.json()).toEqual({ ok: false, code: "BAD_TYPE" });
    }
    expect(m.upload).not.toHaveBeenCalled();
  });
  it("refuses an empty file, a file over 2 MB, two files, a missing file, extra fields and a typed path", async () => {
    const status = async (parts: Part[], headers: Record<string, string | null> = {}) => (await POST(await req(form(parts), headers))).status;
    expect(await status([{ name: "file", data: new Uint8Array(0) }])).toBe(400);
    const big = new Uint8Array(2 * 1024 * 1024 + 1); big.set(PNG);
    // the header claims a size under the limit; the file itself is still measured
    expect(await status([{ name: "file", data: big }], { "content-length": "2000000" })).toBe(413);
    expect(await status([{ name: "file", data: PNG }, { name: "file", data: PNG }])).toBe(400);
    expect(await status([{ name: "photo", data: PNG }])).toBe(400);
    expect(await status([{ name: "file", data: PNG }, { name: "path", data: "slabs/../../x.png" }])).toBe(400);
    expect(await status([{ name: "file", data: "just text" }])).toBe(400);
    expect(m.upload).not.toHaveBeenCalled();
  });
  it("is rate limited per IP (429), fails closed when the limiter is down (503) or the IP is missing on Vercel (429)", async () => {
    m.rateHit.mockResolvedValueOnce({ data: false, error: null });
    expect((await POST(await good())).status).toBe(429);
    m.rateHit.mockResolvedValueOnce({ data: null, error: { message: "down" } });
    expect((await POST(await good())).status).toBe(503);
    expect((await POST(await req(form([{ name: "file", data: PNG }]), { "x-vercel-forwarded-for": null }))).status).toBe(429);
    expect(m.getUser).not.toHaveBeenCalled();
  });
  it("a storage failure is a plain 500: no storage message is returned", async () => {
    m.upload.mockResolvedValue({ data: null, error: { message: "secret bucket detail" } });
    const res = await POST(await good());
    expect(res.status).toBe(500);
    const text = await res.text();
    expect(text).not.toContain("secret");
    expect(JSON.parse(text)).toEqual({ ok: false, code: "SERVER" });
  });
  it("503 when the server is not configured", async () => {
    delete process.env.SUPABASE_SERVICE_ROLE_KEY;
    expect((await POST(await good())).status).toBe(503);
  });
});
