"use client";

import { useId, useState, type ReactNode } from "react";
import { Icon } from "../consultants/icons";
import { ErrBanner, Modal, ModalHead } from "../consultants/perf-ui";

/** Referral Channel styles (prefix vrf-), on top of the Consultants Channel look (vcn- / vcp-). */
export const REF_CSS = `
.vrf-pill{display:inline-flex;align-items:center;padding:2px 8px;border-radius:999px;font-size:12px;line-height:18px;font-weight:600;
  background:var(--surfh);color:var(--fg70);white-space:nowrap}
.vrf-pill.paid,.vrf-pill.enrolled,.vrf-pill.sent,.vrf-pill.active,.vrf-pill.approved{background:#00b85c26;color:#3ddc84}
.vrf-pill.earned,.vrf-pill.signed_up,.vrf-pill.opened{background:#f97d0326;color:var(--a)}
.vrf-pill.expired,.vrf-pill.cancelled,.vrf-pill.blocked,.vrf-pill.not_sent{background:#e8007426;color:#ff5ca8}
.vrf-pill.campus{background:#00cfe526;color:var(--cy)}.vrf-pill.applicant{background:#8a18ff33;color:#c79bff}
.vrf-mut{color:var(--fg60);font-size:12px;line-height:16px}
.vrf-cell2{display:flex;flex-direction:column;gap:2px}
.vrf-grid{display:grid;gap:16px}@media (min-width:1024px){.vrf-grid.two{grid-template-columns:1fr 1fr}}
.vrf-box{border:1px solid var(--bd);border-radius:16px;background:var(--surf);padding:20px}
.vrf-box h2{margin:0 0 4px;font-size:16px;line-height:24px;font-weight:700}
.vrf-box>p{margin:0 0 16px;font-size:13px;line-height:19px;color:var(--fg70)}
.vrf-opts{display:grid;gap:8px}@media (min-width:640px){.vrf-opts{grid-template-columns:repeat(3,1fr)}}
.vrf-opt{display:block;text-align:left;padding:12px 14px;border-radius:12px;border:1px solid var(--bd);background:none;color:var(--fg);cursor:pointer}
.vrf-opt b{display:block;font-size:14px;line-height:20px}.vrf-opt span{display:block;font-size:12px;line-height:17px;color:var(--fg60);margin-top:2px}
.vrf-opt[aria-pressed="true"]{border-color:var(--a);background:#f97d0314;cursor:default}.vrf-opt:disabled:not([aria-pressed="true"]){opacity:.6;cursor:default}
.vrf-cur{display:inline-block;margin-left:8px;padding:1px 6px;border-radius:999px;font-size:10px;line-height:14px;font-weight:700;letter-spacing:.04em;text-transform:uppercase;background:var(--a);color:#fff;vertical-align:middle}
.vrf-form{display:grid;gap:12px}@media (min-width:640px){.vrf-form.two{grid-template-columns:1fr 1fr}}
.vrf-form label{display:block}
.vrf-in{width:100%;height:auto;padding:8px 12px;border-radius:10px;border:1px solid var(--bd);background:var(--inp);color:var(--fg);font:400 14px/20px var(--ui);outline:none}
.vrf-in:focus{border-color:var(--bds)}.vrf-in::placeholder{color:var(--fg40)}
select.vrf-in{color-scheme:dark;cursor:pointer}
textarea.vrf-in{min-height:120px;resize:vertical;font-family:var(--code);font-size:12px;line-height:18px}
.vrf-row{display:flex;flex-wrap:wrap;align-items:center;gap:8px}
.vrf-kv{display:grid;grid-template-columns:1fr auto;gap:8px 16px;font-size:14px;line-height:20px}
.vrf-kv dt{color:var(--fg70)}.vrf-kv dd{margin:0;font-weight:600;text-align:right}
.vrf-pad{padding:20px 24px}
.vrf-bar{height:8px;border-radius:999px;background:var(--surfh);overflow:hidden;min-width:80px}
.vrf-bar i{display:block;height:100%;background:var(--a);border-radius:999px}
.vrf-t td,.vrf-t th{white-space:nowrap}
`;

export function Pill({ k, children }: { k: string; children: ReactNode }) {
  return <span className={`vrf-pill ${k}`}>{children}</span>;
}

export function OkBanner({ msg, onClose }: { msg: string; onClose: () => void }) {
  return (
    <div className="vcn-banner ok" role="status"><Icon n="check" /><div>{msg}</div>
      <button type="button" className="vcn-x" onClick={onClose} aria-label="Dismiss"><Icon n="x" size="s" /></button>
    </div>
  );
}

/**
 * A confirm dialog with an optional text field (reason / note). onConfirm returns an error sentence, or null when done.
 * The text is sent as typed; the database trims it and cuts it to its limit.
 */
export function ConfirmBox({ title, body, confirm, dismiss = "Cancel", danger, field, onClose, onConfirm }: {
  title: string; body: ReactNode; confirm: string; dismiss?: string; danger?: boolean;
  field?: { label: string; placeholder?: string; required?: boolean; max: number };
  onClose: () => void; onConfirm: (text: string) => Promise<string | null>;
}) {
  const [text, setText] = useState("");
  const [busy, setBusy] = useState(false);
  const [err, setErr] = useState("");
  const id = useId();
  const missing = !!field?.required && text.trim() === "";
  async function go() {
    if (missing) { setErr(`Please fill in “${field!.label}”.`); return; }
    setBusy(true); setErr("");
    const e = await onConfirm(text.trim());
    setBusy(false);
    if (e) setErr(e);
  }
  return (
    <Modal size="mid" label={title} onClose={busy ? () => undefined : onClose}>
      <ModalHead eyebrow="Referral Channel" title={title} onClose={busy ? () => undefined : onClose} color={danger ? "var(--pink)" : undefined} />
      <div className="vcp-mb vrf-pad">
        {err && <ErrBanner msg={err} onClose={() => setErr("")} />}
        <div style={{ fontSize: 14, lineHeight: "21px", color: "var(--fg80)" }}>{body}</div>
        {field && (
          <label htmlFor={id} style={{ display: "block", marginTop: 16 }}>
            <span className="vcn-fl">{field.label}{field.required ? " *" : " (optional)"}</span>
            <input id={id} className="vrf-in" value={text} maxLength={field.max} placeholder={field.placeholder}
              onChange={(e) => setText(e.target.value)} onKeyDown={(e) => { if (e.key === "Enter") void go(); }} autoFocus />
          </label>
        )}
      </div>
      <div className="vcn-df">
        <button type="button" className="vcn-cancel s" onClick={onClose} disabled={busy}>{dismiss}</button>
        <button type="button" className={`vcn-go${danger ? " dan" : ""}`} onClick={() => void go()} disabled={busy}>
          {busy ? <><Icon n="loader" spin size="s" /> Saving…</> : confirm}
        </button>
      </div>
    </Modal>
  );
}
