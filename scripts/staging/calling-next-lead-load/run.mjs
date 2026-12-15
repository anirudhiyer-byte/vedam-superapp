// STAGING ONLY · Next Lead concurrency test (migration 0243).
//
//   STAGING_SUPABASE_URL=https://kyhakenhbgcissmaacws.supabase.co \
//   ANON_KEY=<staging anon key> STAGING_JWT_SECRET=<staging JWT secret> \
//   node scripts/staging/calling-next-lead-load/run.mjs
//
// 10 callers (cnl-load-01 … 10, from create-test-data.sql) each fire PARALLEL (default 20) calls to
// calling_next_lead at the same time — 200 requests in flight — then save "connected" on the lead
// they got, for ROUNDS rounds (default 5). Pass = every caller gets exactly one lead per round
// (all its parallel calls agree), no lead goes to two callers, no lead comes back in a later round,
// no errors. Keys come from the environment and are never printed; tokens live in memory only and
// expire in 30 minutes. Exit code 1 on any failure.
import { createHash, createHmac } from "node:crypto";

const STAGING_REF = "kyhakenhbgcissmaacws";
const url = (process.env.STAGING_SUPABASE_URL ?? "").replace(/\/$/, "");
const anon = process.env.ANON_KEY ?? "";
const secret = process.env.STAGING_JWT_SECRET ?? "";
const CALLERS = 10;
const PARALLEL = Number(process.env.PARALLEL ?? 20);
const ROUNDS = Number(process.env.ROUNDS ?? 5);

if (!url.includes(STAGING_REF)) { console.error(`Refusing: STAGING_SUPABASE_URL must be the staging project (${STAGING_REF}).`); process.exit(1); }
if (!anon) { console.error("Missing ANON_KEY."); process.exit(1); }
if (secret.length < 32) { console.error("Missing STAGING_JWT_SECRET (set it as an environment variable)."); process.exit(1); }
if (!Number.isInteger(PARALLEL) || PARALLEL < 1 || PARALLEL > 50) { console.error("PARALLEL must be 1..50"); process.exit(1); }
if (!Number.isInteger(ROUNDS) || ROUNDS < 1 || ROUNDS > 25) { console.error("ROUNDS must be 1..25 (300 test leads)"); process.exit(1); }

const uid = (tag) => {
  const h = createHash("md5").update(tag).digest("hex");
  return `${h.slice(0, 8)}-${h.slice(8, 12)}-4${h.slice(13, 16)}-8${h.slice(17, 20)}-${h.slice(20, 32)}`;
};
const b64 = (v) => Buffer.from(JSON.stringify(v)).toString("base64url");
const now = Math.floor(Date.now() / 1000);
const head = b64({ alg: "HS256", typ: "JWT" });
const callers = Array.from({ length: CALLERS }, (_, i) => {
  const tag = `cnl-load-${String(i + 1).padStart(2, "0")}`;
  const body = b64({ iss: `${url}/auth/v1`, sub: uid(tag), aud: "authenticated", role: "authenticated",
                     email: `${tag}@example.invalid`, iat: now, exp: now + 1800 });
  return { tag, token: `${head}.${body}.${createHmac("sha256", secret).update(`${head}.${body}`).digest("base64url")}` };
});

const times = [];
async function rpc(c, fn, p) {
  const t0 = performance.now();
  const res = await fetch(`${url}/rest/v1/rpc/${fn}`, {
    method: "POST",
    headers: { apikey: anon, authorization: `Bearer ${c.token}`, "content-type": "application/json" },
    body: JSON.stringify({ p }),
  });
  times.push(performance.now() - t0);
  const data = await res.json().catch(() => null);
  return { status: res.status, data };
}

const fails = [];
const seen = new Map(); // lead id → "round/caller"
let served = 0;

for (let round = 1; round <= ROUNDS; round++) {
  const got = await Promise.all(callers.map(async (c) => {
    const rs = await Promise.all(Array.from({ length: PARALLEL }, () => rpc(c, "calling_next_lead", {})));
    const bad = rs.filter((r) => r.status !== 200 || !r.data?.ok);
    if (bad.length) { fails.push(`round ${round} ${c.tag}: ${bad.length} failed (${JSON.stringify(bad[0].data ?? bad[0].status).slice(0, 160)})`); return null; }
    const ids = new Set(rs.map((r) => r.data.lead?.id ?? null));
    if (ids.size !== 1) { fails.push(`round ${round} ${c.tag}: parallel calls returned ${ids.size} different leads`); return null; }
    const id = [...ids][0];
    if (!id) { fails.push(`round ${round} ${c.tag}: no lead (queue empty?)`); return null; }
    const fresh = rs.filter((r) => r.data.pending === false).length;
    if (fresh !== 1) fails.push(`round ${round} ${c.tag}: ${fresh} calls claimed a new lead (expected exactly 1)`);
    return { c, id };
  }));
  for (const g of got) {
    if (!g) continue;
    served++;
    if (seen.has(g.id)) fails.push(`DUPLICATE lead ${g.id}: ${seen.get(g.id)} and ${round}/${g.c.tag}`);
    else seen.set(g.id, `${round}/${g.c.tag}`);
  }
  const saved = await Promise.all(got.filter(Boolean).map((g) =>
    rpc(g.c, "calling_dispose", { lead_id: g.id, outcome: "connected", note: "load test" })));
  saved.forEach((r, i) => { if (r.status !== 200 || !r.data?.ok) fails.push(`round ${round} dispose ${i}: ${JSON.stringify(r.data ?? r.status).slice(0, 160)}`); });
  console.log(`round ${round}: ${got.filter(Boolean).length}/${CALLERS} callers got a lead, ${CALLERS * PARALLEL} parallel calls`);
}

times.sort((a, b) => a - b);
const pct = (p) => Math.round(times[Math.min(times.length - 1, Math.floor((p / 100) * times.length))]);
const dupes = fails.filter((f) => f.startsWith("DUPLICATE")).length;
console.log(JSON.stringify({
  requests: times.length, leads_served: served, distinct_leads: seen.size, duplicate_leads: dupes,
  ms: { p50: pct(50), p95: pct(95), max: Math.round(times[times.length - 1] ?? 0) }, failures: fails.length,
}, null, 2));
if (fails.length) { console.error(fails.slice(0, 30).join("\n")); process.exit(1); }
console.log("PASS — zero duplicate leads. Now run check-results.sql, then cleanup-test-data.sql.");
