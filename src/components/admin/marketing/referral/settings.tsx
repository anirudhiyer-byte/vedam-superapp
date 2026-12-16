"use client";

import { useEffect, useId, useState } from "react";
import {
  CAMPUS_IMPORT_MAX, LIVE_OPTIONS, READONLY_SETTINGS, SEND_OPTIONS, SLAB_KIND_LABEL, checkSetting, checkSlab, fmtInr, fmtInt, fmtWhen,
  parseCampusPaste, settingShown, slabRule, type CampusList, type CampusParse, type EditableKey, type Settings, type Slab, type SlabDraft, type SlabKind,
} from "@/lib/referral/admin";
import { REWARD_IMAGE_ACCEPT, REWARD_IMAGE_API, checkImageFile, parseUploadResult, rewardImageUrl, uploadMessage } from "@/lib/referral/reward-image";
import { rpc, type Client } from "./api";
import { Icon } from "../consultants/icons";
import { ErrBanner, Loading, Modal, ModalHead } from "../consultants/perf-ui";
import { ConfirmBox, OkBanner, Pill } from "./ui";

/**
 * Referral Settings (admin only): program switch, sending (off / test / live), WhatsApp template names and test
 * contacts (referral_admin_setting_set, which checks every value), the other settings shown read-only, the reward menu
 * (referral_admin_slabs / _slab_save) and the campus-student list (referral_admin_campus_list / _import / _remove).
 */

export function ReferralSettings({ sb }: { sb: Client }) {
  const [s, setS] = useState<Settings | null>(null);
  const [err, setErr] = useState("");
  const [ok, setOk] = useState("");
  const [tick, setTick] = useState(0);
  const [confirm, setConfirm] = useState<{ key: "referral_live" | "referral_send"; v: string } | null>(null);

  useEffect(() => {
    let on = true;
    void rpc<Settings>(sb, "referral_admin_settings").then((r) => {
      if (!on) return;
      if (r.error || !r.data) setErr(r.error ?? "Could not load the settings."); else { setErr(""); setS(r.data); }
    });
    return () => { on = false; };
  }, [sb, tick]);
  useEffect(() => { if (!ok) return; const t = setTimeout(() => setOk(""), 4000); return () => clearTimeout(t); }, [ok]);

  async function save(key: EditableKey, raw: string): Promise<string | null> {
    const c = checkSetting(key, raw);
    if (!c.ok) return c.error;
    const r = await rpc<{ value: string }>(sb, "referral_admin_setting_set", { key, value: c.value });
    if (r.error) return r.error;
    setS((cur) => (cur ? { ...cur, [key]: r.data?.value ?? c.value } : cur));
    setOk("Saved.");
    return null;
  }

  const live = s?.referral_live ?? "off";
  const send = s?.referral_send ?? "off";
  const liveOpt = (v: string) => LIVE_OPTIONS.find((o) => o.v === v);
  const sendOpt = (v: string) => SEND_OPTIONS.find((o) => o.v === v);

  return (
    <div className="vcn-page">
      <div className="vcn-head">
        <div>
          <h1 className="vcn-h1">Referral Settings</h1>
          <p className="vcn-sub"><span>Switch the program on or off, control message sending, edit the rewards and the campus-student list.</span></p>
        </div>
        <div className="vcn-tools">
          <button type="button" className="vcn-tb" onClick={() => setTick((t) => t + 1)}><Icon n="refresh" /> Refresh</button>
        </div>
      </div>
      {err && <ErrBanner msg={err} onClose={() => setErr("")} />}
      {ok && <OkBanner msg={ok} onClose={() => setOk("")} />}
      {!s && !err && <Loading text="Loading settings…" />}

      {s && <>
        <div className="vrf-grid two" style={{ marginBottom: 16 }}>
          <section className="vrf-box" aria-labelledby="vrf-live">
            <h2 id="vrf-live">Program switch</h2>
            <p>Who can send invites now. Switching off is the instant stop; no deploy needed.</p>
            <div className="vrf-opts" role="group" aria-labelledby="vrf-live">
              {LIVE_OPTIONS.map((o) => (
                <button key={o.v} type="button" className="vrf-opt" aria-pressed={live === o.v} disabled={live === o.v}
                  onClick={() => setConfirm({ key: "referral_live", v: o.v })}><b>{o.label}{live === o.v && <i className="vrf-cur">Current</i>}</b><span>{o.hint}</span></button>
              ))}
            </div>
          </section>
          <section className="vrf-box" aria-labelledby="vrf-send">
            <h2 id="vrf-send">Sending messages</h2>
            <p>WhatsApp and e-mail for invites and &quot;your friend paid&quot; notices.</p>
            <div className="vrf-opts" role="group" aria-labelledby="vrf-send">
              {SEND_OPTIONS.map((o) => (
                <button key={o.v} type="button" className="vrf-opt" aria-pressed={send === o.v} disabled={send === o.v}
                  onClick={() => setConfirm({ key: "referral_send", v: o.v })}><b>{o.label}{send === o.v && <i className="vrf-cur">Current</i>}</b><span>{o.hint}</span></button>
              ))}
            </div>
          </section>
        </div>

        <div className="vrf-grid two" style={{ marginBottom: 16 }}>
          <section className="vrf-box" aria-labelledby="vrf-tpl">
            <h2 id="vrf-tpl">WhatsApp templates and test contacts</h2>
            <p>Use only templates approved in TrustSignal. Leave a template empty to send e-mail only. Test contacts are used when sending is set to Test.</p>
            <div className="vrf-form two">
              <TextSetting label="Invite template" k="referral_wa_template" value={s.referral_wa_template} placeholder="e.g. ref_15dec" onSave={save} />
              <TextSetting label="Friend-paid template" k="referral_paid_wa_template" value={s.referral_paid_wa_template} placeholder="e.g. vedam_referral_friend_paid" onSave={save} />
              <TextSetting label="Test e-mail" k="referral_test_email" value={s.referral_test_email} placeholder="e.g. you@vedam.org" onSave={save} />
              <TextSetting label="Test phone" k="referral_test_phone" value={s.referral_test_phone} placeholder="10-digit mobile" onSave={save} />
            </div>
          </section>
          <section className="vrf-box" aria-labelledby="vrf-ro">
            <h2 id="vrf-ro">Program rules</h2>
            <p>Ma&apos;am&apos;s decisions and the agreed defaults. They are changed in the database only, with the owner&apos;s OK.</p>
            <dl className="vrf-kv">
              {READONLY_SETTINGS.map((r) => <FragmentKV key={r.key} dt={r.label} dd={r.show(s[r.key] ?? "—")} />)}
            </dl>
          </section>
        </div>

        <Slabs sb={sb} />
        <Campus sb={sb} />
      </>}

      {confirm && (
        <ConfirmBox
          title={confirm.key === "referral_live" ? `Set the program to “${liveOpt(confirm.v)?.label}”?` : `Set sending to “${sendOpt(confirm.v)?.label}”?`}
          confirm="Change" danger={confirm.v === "off" || confirm.v === "live" || confirm.v === "on"} onClose={() => setConfirm(null)}
          body={<>{confirm.key === "referral_live" ? liveOpt(confirm.v)?.hint : sendOpt(confirm.v)?.hint}
            {confirm.key === "referral_send" && confirm.v === "test" && !settingShown(s?.referral_test_email) && !settingShown(s?.referral_test_phone) &&
              <><br /><b>No test e-mail or phone is set, so nothing will be sent.</b></>}
            {confirm.key === "referral_send" && confirm.v === "live" && <><br /><b>Real friends and referrers will get messages.</b></>}</>}
          onConfirm={async () => { const e = await save(confirm.key, confirm.v); if (!e) setConfirm(null); return e; }} />
      )}
    </div>
  );
}

function FragmentKV({ dt, dd }: { dt: string; dd: string }) {
  return <><dt>{dt}</dt><dd>{dd}</dd></>;
}

function TextSetting({ label, k, value, placeholder, onSave }: {
  label: string; k: EditableKey; value: string | undefined; placeholder: string; onSave: (k: EditableKey, v: string) => Promise<string | null>;
}) {
  const id = useId();
  const saved = settingShown(value);
  const [v, setV] = useState(saved);
  const [busy, setBusy] = useState(false);
  const [err, setErr] = useState("");
  useEffect(() => setV(saved), [saved]);
  const changed = v.trim() !== saved;
  async function go() {
    setBusy(true); setErr("");
    const e = await onSave(k, v);
    setBusy(false);
    if (e) setErr(e);
  }
  return (
    <label htmlFor={id}>
      <span className="vcn-fl">{label}</span>
      <span className="vrf-row" style={{ flexWrap: "nowrap" }}>
        <input id={id} className="vrf-in" value={v} placeholder={placeholder} maxLength={254} onChange={(e) => { setV(e.target.value); if (err) setErr(""); }}
          onKeyDown={(e) => { if (e.key === "Enter" && changed) void go(); }} aria-invalid={!!err} />
        <button type="button" className="vcn-b acc" onClick={() => void go()} disabled={!changed || busy}>{busy ? <Icon n="loader" spin size="s" /> : "Save"}</button>
      </span>
      {err ? <span className="vcn-fe" role="alert">{err}</span> : <span className="vcn-fh">{saved ? "Set" : "Not set"}</span>}
    </label>
  );
}

// ───────────────────────────── reward menu ─────────────────────────────

const EMPTY: SlabDraft = { kind: "each_paid", threshold: "", reward_label: "", reward_value: "", active: true };

function Slabs({ sb }: { sb: Client }) {
  const [rows, setRows] = useState<Slab[] | null>(null);
  const [err, setErr] = useState("");
  const [tick, setTick] = useState(0);
  const [edit, setEdit] = useState<{ d: SlabDraft; image: string | null } | null>(null);
  useEffect(() => {
    let on = true;
    void rpc<Slab[]>(sb, "referral_admin_slabs").then((r) => {
      if (!on) return;
      if (r.error || !r.data) setErr(r.error ?? "Could not load the rewards."); else { setErr(""); setRows(r.data); }
    });
    return () => { on = false; };
  }, [sb, tick]);
  async function toggle(x: Slab) {
    setErr("");
    const c = checkSlab({ id: x.id, kind: x.kind, threshold: x.threshold === null ? "" : String(x.threshold), reward_label: x.reward_label,
      reward_value: x.reward_value === null ? "" : String(x.reward_value), active: !x.active });
    if (!c.ok) return setErr(c.error);
    const r = await rpc(sb, "referral_admin_slab_save", c.body);
    if (r.error) return setErr(r.error);
    setTick((t) => t + 1);
  }
  return (
    <section className="vrf-box" style={{ marginBottom: 16 }} aria-labelledby="vrf-slabs">
      <div className="vrf-row" style={{ justifyContent: "space-between" }}>
        <div><h2 id="vrf-slabs">Rewards for referrers</h2>
          <p style={{ margin: "0 0 12px", fontSize: 13, color: "var(--fg70)" }}>Only switched-on rewards are earned. A change applies to friends who pay from now on; rewards already earned stay as they are.</p></div>
        <button type="button" className="vcn-b acc" onClick={() => setEdit({ d: { ...EMPTY }, image: null })}><Icon n="plus" size="s" /> Add reward</button>
      </div>
      {err && <ErrBanner msg={err} onClose={() => setErr("")} />}
      {!rows && !err && <Loading text="Loading rewards…" />}
      {rows && rows.length === 0 && <div className="vcn-empty"><b>No rewards yet.</b><span>Add the reward menu before switching the program on.</span></div>}
      {rows && rows.length > 0 && (
        <div className="vcn-scroll">
          <table className="vcn-t vrf-t" style={{ minWidth: 640 }} aria-label="Rewards for referrers">
            <thead><tr><th scope="col">When</th><th scope="col">Reward</th><th scope="col" className="r">Value</th><th scope="col">Status</th><th scope="col">Updated</th><th scope="col" className="r">Actions</th></tr></thead>
            <tbody>
              {rows.map((x) => (
                <tr key={x.id}>
                  <td>{slabRule(x)}</td>
                  <td><span className="vrf-row" style={{ flexWrap: "nowrap" }}><Thumb path={x.image_path ?? null} size={32} /><b>{x.reward_label}</b></span></td>
                  <td className="r vcn-num">{fmtInr(x.reward_value)}</td>
                  <td><Pill k={x.active ? "active" : "cancelled"}>{x.active ? "On" : "Off"}</Pill></td>
                  <td>{fmtWhen(x.updated_at)}</td>
                  <td className="act"><div className="vcn-acts">
                    <button type="button" className="vcn-ab" onClick={() => setEdit({ d: { id: x.id, kind: x.kind, threshold: x.threshold === null ? "" : String(x.threshold),
                      reward_label: x.reward_label, reward_value: x.reward_value === null ? "" : String(x.reward_value), active: x.active }, image: x.image_path ?? null })} aria-label={`Edit ${x.reward_label}`}>
                      <Icon n="pencil" size="s" /> Edit</button>
                    <button type="button" className={`vcn-ab${x.active ? " dan" : " res"}`} onClick={() => void toggle(x)} aria-label={`${x.active ? "Switch off" : "Switch on"} ${x.reward_label}`}>
                      {x.active ? "Switch off" : "Switch on"}</button>
                  </div></td>
                </tr>
              ))}
            </tbody>
          </table>
        </div>
      )}
      {edit && <SlabDialog sb={sb} draft={edit.d} image={edit.image} onClose={() => setEdit(null)} onSaved={() => { setEdit(null); setTick((t) => t + 1); }} />}
    </section>
  );
}

/** A reward's product photo (or an empty box). The path is checked again before it becomes a URL. */
function Thumb({ path, size }: { path: string | null; size: number }) {
  const url = rewardImageUrl(path);
  const box = { width: size, height: size, flex: "none", borderRadius: 8, border: "1px solid var(--bd)", background: "#ffffff", overflow: "hidden" } as const;
  if (!url) return <span aria-hidden="true" style={{ ...box, background: "var(--surfh)" }} />;
  // eslint-disable-next-line @next/next/no-img-element
  return <img src={url} alt="" width={size} height={size} style={{ ...box, objectFit: "contain", padding: 2 }} />;
}

function SlabDialog({ sb, draft, image, onClose, onSaved }: { sb: Client; draft: SlabDraft; image: string | null; onClose: () => void; onSaved: () => void }) {
  const [d, setD] = useState<SlabDraft>(draft);
  const [busy, setBusy] = useState(false);
  const [uploading, setUploading] = useState(false);
  const [err, setErr] = useState("");
  // the photo shown in the form; `changed` decides whether the save sends image_path at all (left out = keep it)
  const [img, setImg] = useState<{ path: string | null; changed: boolean }>({ path: image, changed: false });
  const id = useId();
  async function upload(file: File | undefined) {
    if (!file) return;
    const bad = checkImageFile(file);
    if (bad) return setErr(bad);
    setUploading(true); setErr("");
    try {
      const { data: { session } } = await sb.auth.getSession();
      if (!session) return setErr(uploadMessage("NOT_LOGGED_IN"));
      const body = new FormData();
      body.append("file", file);
      const res = await fetch(REWARD_IMAGE_API, { method: "POST", body, cache: "no-store", headers: { Authorization: `Bearer ${session.access_token}` } });
      const out = parseUploadResult(await res.json().catch(() => null));
      if (!out.ok) return setErr(uploadMessage(out.code));
      setImg({ path: out.path, changed: true });
    } catch {
      setErr(uploadMessage("SERVER"));
    } finally {
      setUploading(false);
    }
  }
  async function go() {
    const c = checkSlab(img.changed ? { ...d, image_path: img.path } : d);
    if (!c.ok) return setErr(c.error);
    setBusy(true); setErr("");
    const r = await rpc(sb, "referral_admin_slab_save", c.body);
    setBusy(false);
    if (r.error) return setErr(r.error);
    onSaved();
  }
  const close = busy || uploading ? () => undefined : onClose;
  return (
    <Modal size="mid" label={d.id ? "Edit reward" : "Add reward"} onClose={close}>
      <ModalHead eyebrow="Rewards for referrers" title={d.id ? "Edit reward" : "Add reward"} onClose={close} />
      <div className="vcp-mb vrf-pad">
        {err && <ErrBanner msg={err} onClose={() => setErr("")} />}
        <div className="vrf-form two">
          <label htmlFor={`${id}-k`}><span className="vcn-fl">When is it earned</span>
            <select id={`${id}-k`} className="vrf-in" value={d.kind} onChange={(e) => setD({ ...d, kind: e.target.value as SlabKind })}>
              {(Object.keys(SLAB_KIND_LABEL) as SlabKind[]).map((k) => <option key={k} value={k}>{SLAB_KIND_LABEL[k]}{k === "paid_milestone" ? " …" : ""}</option>)}
            </select></label>
          {d.kind === "paid_milestone" && (
            <label htmlFor={`${id}-t`}><span className="vcn-fl">Paid friends</span>
              <input id={`${id}-t`} className="vrf-in" inputMode="numeric" value={d.threshold} maxLength={4} placeholder="e.g. 5" onChange={(e) => setD({ ...d, threshold: e.target.value })} /></label>
          )}
          <label htmlFor={`${id}-l`}><span className="vcn-fl">Reward</span>
            <input id={`${id}-l`} className="vrf-in" value={d.reward_label} maxLength={120} placeholder="e.g. ₹500 Amazon voucher" onChange={(e) => setD({ ...d, reward_label: e.target.value })} /></label>
          <label htmlFor={`${id}-v`}><span className="vcn-fl">Value in ₹ (for cost reports)</span>
            <input id={`${id}-v`} className="vrf-in" inputMode="decimal" value={d.reward_value} maxLength={12} placeholder="e.g. 500" onChange={(e) => setD({ ...d, reward_value: e.target.value })} /></label>
          <label style={{ display: "flex", alignItems: "center", gap: 8 }}>
            <input type="checkbox" className="vcn-chk" checked={d.active} onChange={(e) => setD({ ...d, active: e.target.checked })} /> <span>Switched on</span></label>
        </div>
        <div style={{ marginTop: 16 }}>
          <span className="vcn-fl" id={`${id}-p`}>Product photo (optional)</span>
          <div className="vrf-row" style={{ marginTop: 6, alignItems: "center", gap: 12 }} aria-labelledby={`${id}-p`}>
            <Thumb path={img.path} size={72} />
            <label className={`vcn-b${uploading ? "" : " acc"}`} style={{ position: "relative", cursor: uploading || busy ? "default" : "pointer" }}>
              {uploading ? <><Icon n="loader" spin size="s" /> Uploading…</> : <><Icon n="upload" size="s" /> {img.path ? "Change photo" : "Upload photo"}</>}
              <input type="file" accept={REWARD_IMAGE_ACCEPT} disabled={uploading || busy} style={{ position: "absolute", width: 1, height: 1, opacity: 0 }}
                onChange={(e) => { const f = e.target.files?.[0]; e.target.value = ""; void upload(f); }} />
            </label>
            {img.path && (
              <button type="button" className="vcn-ab dan" disabled={uploading || busy} onClick={() => setImg({ path: null, changed: true })}>
                <Icon n="trash" size="s" /> Remove photo</button>
            )}
          </div>
          <p className="vrf-mut" style={{ margin: "8px 0 0" }}>PNG, JPG or WebP, up to 2 MB. A product photo on a plain or see-through background looks best. Use only photos Vedam may use (our own, or from the brand&apos;s press kit). No brand logos.</p>
        </div>
      </div>
      <div className="vcn-df">
        <button type="button" className="vcn-cancel s" onClick={onClose} disabled={busy || uploading}>Cancel</button>
        <button type="button" className="vcn-go" onClick={() => void go()} disabled={busy || uploading}>{busy ? <><Icon n="loader" spin size="s" /> Saving…</> : <><Icon n="save" size="s" /> Save</>}</button>
      </div>
    </Modal>
  );
}

// ───────────────────────────── campus-student list ─────────────────────────────

const CAMPUS_PAGE = 200;

function Campus({ sb }: { sb: Client }) {
  const [q, setQ] = useState("");
  const [search, setSearch] = useState("");
  const [page, setPage] = useState(0);
  const [data, setData] = useState<CampusList | null>(null);
  const [err, setErr] = useState("");
  const [ok, setOk] = useState("");
  const [tick, setTick] = useState(0);
  const [importing, setImporting] = useState(false);
  const [remove, setRemove] = useState<{ id: string; label: string } | null>(null);
  useEffect(() => { const t = setTimeout(() => setSearch(q.trim()), 300); return () => clearTimeout(t); }, [q]);
  useEffect(() => setPage(0), [search]);
  useEffect(() => {
    let on = true;
    void rpc<CampusList>(sb, "referral_admin_campus_list", { search, limit: CAMPUS_PAGE, offset: page * CAMPUS_PAGE }).then((r) => {
      if (!on) return;
      if (r.error || !r.data) setErr(r.error ?? "Could not load the campus list."); else { setErr(""); setData(r.data); }
    });
    return () => { on = false; };
  }, [sb, search, page, tick]);
  const rows = data?.rows ?? [];
  const total = data?.total ?? 0;
  const pages = Math.max(1, Math.ceil(total / CAMPUS_PAGE));
  return (
    <section className="vrf-box" aria-labelledby="vrf-campus">
      <div className="vrf-row" style={{ justifyContent: "space-between" }}>
        <div><h2 id="vrf-campus">Campus students who may refer</h2>
          <p style={{ margin: "0 0 12px", fontSize: 13, color: "var(--fg70)" }}>
            Matched with the student&apos;s verified login e-mail or mobile; their account is linked the first time they open the referral page. Removing a student stops new invites; invites already sent stay valid.{data ? ` ${fmtInt(total)} on the list.` : ""}</p></div>
        <button type="button" className="vcn-b acc" onClick={() => setImporting(true)}><Icon n="upload" size="s" /> Add students</button>
      </div>
      {err && <ErrBanner msg={err} onClose={() => setErr("")} />}
      {ok && <OkBanner msg={ok} onClose={() => setOk("")} />}
      <div className="vcn-search" style={{ marginBottom: 12, maxWidth: 420 }}>
        <Icon n="search" />
        <input className="vcn-in" type="search" placeholder="Search e-mail, mobile or name" aria-label="Search campus students" value={q} onChange={(e) => setQ(e.target.value)} maxLength={120} />
      </div>
      {!data && !err && <Loading text="Loading campus list…" />}
      {data && rows.length === 0 && <div className="vcn-empty"><b>{search ? "No student matches." : "The list is empty."}</b><span>{search ? "" : "Add students so the campus pilot can start."}</span></div>}
      {rows.length > 0 && (
        <div className="vcn-scroll">
          <table className="vcn-t vrf-t" style={{ minWidth: 820 }} aria-label="Campus students">
            <thead><tr><th scope="col">E-mail</th><th scope="col">Mobile</th><th scope="col">Name</th><th scope="col">Campus</th><th scope="col">Account</th><th scope="col">Added</th><th scope="col" className="r">Actions</th></tr></thead>
            <tbody>
              {rows.map((c) => (
                <tr key={c.id}><td>{c.email || "—"}</td><td>{c.mobile || "—"}</td><td>{c.full_name || "—"}</td><td>{c.campus || "—"}</td>
                  <td title={c.linked && c.linked_at ? `Linked ${fmtWhen(c.linked_at)}` : "Not linked to an account yet"}>{c.linked ? "Linked" : "Not yet"}</td><td>{fmtWhen(c.added_at)}</td>
                  <td className="act"><div className="vcn-acts"><button type="button" className="vcn-ab dan" onClick={() => setRemove({ id: c.id, label: c.email || c.mobile || "this student" })} aria-label={`Remove ${c.email || c.mobile || "student"}`}>
                    <Icon n="trash" size="s" /> Remove</button></div></td></tr>
              ))}
            </tbody>
          </table>
        </div>
      )}
      {total > CAMPUS_PAGE && (
        <div className="vcn-pg">
          <div className="vcn-pg-l"><span className="vcn-pg-n">Showing {page * CAMPUS_PAGE + 1}–{Math.min((page + 1) * CAMPUS_PAGE, total)} of {fmtInt(total)}</span></div>
          <div className="vcn-pg-r">
            <button type="button" className="vcn-pb" onClick={() => setPage((p) => Math.max(0, p - 1))} disabled={page === 0} aria-label="Previous page"><Icon n="left" size="s" /></button>
            <span className="vcn-pg-n">Page {page + 1} of {pages}</span>
            <button type="button" className="vcn-pb" onClick={() => setPage((p) => Math.min(pages - 1, p + 1))} disabled={page >= pages - 1} aria-label="Next page"><Icon n="right" size="s" /></button>
          </div>
        </div>
      )}
      {importing && <CampusImport sb={sb} onClose={() => setImporting(false)} onDone={(msg) => { setImporting(false); setOk(msg); setTick((t) => t + 1); }} />}
      {remove && (
        <ConfirmBox title={`Remove ${remove.label}?`} confirm="Remove" danger onClose={() => setRemove(null)}
          body="This student can no longer send new invites. Invites they already sent stay valid until they end."
          onConfirm={async () => {
            const r = await rpc<{ removed: number }>(sb, "referral_admin_campus_remove", { ids: [remove.id] });
            if (r.error) return r.error;
            setRemove(null); setOk("Removed."); setTick((t) => t + 1);
            return null;
          }} />
      )}
    </section>
  );
}

function CampusImport({ sb, onClose, onDone }: { sb: Client; onClose: () => void; onDone: (msg: string) => void }) {
  const [text, setText] = useState("");
  const [busy, setBusy] = useState(false);
  const [err, setErr] = useState("");
  const id = useId();
  const parsed: CampusParse | null = text.trim() ? parseCampusPaste(text) : null;
  async function go() {
    if (!parsed || parsed.rows.length === 0) return setErr("Paste at least one student with a valid e-mail or mobile.");
    if (parsed.tooMany) return setErr(`Too many rows: import up to ${fmtInt(CAMPUS_IMPORT_MAX)} at a time.`);
    setBusy(true); setErr("");
    const r = await rpc<{ inserted: number; updated: number; invalid: unknown[] }>(sb, "referral_admin_campus_import", { rows: parsed.rows });
    setBusy(false);
    if (r.error || !r.data) return setErr(r.error ?? "Could not import.");
    const bad = (r.data.invalid?.length ?? 0) + parsed.bad.length;
    onDone(`${fmtInt(r.data.inserted)} added, ${fmtInt(r.data.updated)} updated${bad ? `, ${fmtInt(bad)} skipped (no valid e-mail or mobile, or the e-mail and mobile belong to two different students)` : ""}.`);
  }
  const close = busy ? () => undefined : onClose;
  return (
    <Modal size="mid" label="Add campus students" onClose={close}>
      <ModalHead eyebrow="Campus students" title="Add campus students" onClose={close} />
      <div className="vcp-mb vrf-pad">
        {err && <ErrBanner msg={err} onClose={() => setErr("")} />}
        <label htmlFor={id}>
          <span className="vcn-fl">Paste from a sheet or CSV</span>
          <textarea id={id} className="vrf-in" value={text} onChange={(e) => setText(e.target.value)} rows={10}
            placeholder={"email, name, campus, mobile\nriya.sharma@example.com, Riya Sharma, Pune, 9876543210\n, Aman Gupta, Gurugram, 9123456780"} />
        </label>
        <p className="vcn-fh">One student per line: e-mail, name, campus, mobile. Each line needs an e-mail or a mobile (10 digits); name and campus are optional.
          A first line with column names is understood. A student already on the list (same e-mail or mobile) keeps their place; new values replace the old ones.</p>
        {parsed && (
          <p style={{ fontSize: 14, marginTop: 12 }}>
            <b>{fmtInt(parsed.rows.length)}</b> {parsed.rows.length === 1 ? "student" : "students"} ready
            {parsed.dupes > 0 && <> · {fmtInt(parsed.dupes)} repeated {parsed.dupes === 1 ? "line" : "lines"} merged</>}
            {parsed.bad.length > 0 && <> · <span style={{ color: "#ff5ca8" }}>{fmtInt(parsed.bad.length)} not valid (line {parsed.bad.slice(0, 5).map((b) => b.line).join(", ")}{parsed.bad.length > 5 ? "…" : ""})</span></>}
            {parsed.tooMany && <> · <span style={{ color: "#ff5ca8" }}>more than {fmtInt(CAMPUS_IMPORT_MAX)}</span></>}
          </p>
        )}
      </div>
      <div className="vcn-df">
        <button type="button" className="vcn-cancel s" onClick={onClose} disabled={busy}>Cancel</button>
        <button type="button" className="vcn-go" onClick={() => void go()} disabled={busy || !parsed || parsed.rows.length === 0 || parsed.tooMany}>
          {busy ? <><Icon n="loader" spin size="s" /> Adding…</> : <><Icon n="upload" size="s" /> Add {parsed ? fmtInt(parsed.rows.length) : ""}</>}
        </button>
      </div>
    </Modal>
  );
}
