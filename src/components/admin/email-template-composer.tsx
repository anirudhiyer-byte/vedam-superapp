"use client";
import { useMemo, useRef, useState } from "react";
import { createClient } from "@/lib/supabase/client";
import { renderEmailTemplateHtml } from "@/lib/email/render";
import { EMAIL_TEMPLATES } from "@/lib/email/shell";
import { MERGE_FIELDS, SAMPLE_VALUES, applyFields, checkTemplate } from "@/lib/email/merge-fields";

type Btn = { label: string; url: string };
type Product = "events" | "codesprint" | "college_predictor" | "general";

export function EmailTemplateComposer({ product, onSaved }: { product: Product; onSaved?: () => void }) {
  const [supabase] = useState(() => createClient());
  const [name, setName] = useState("");
  const [subject, setSubject] = useState("");
  const [style, setStyle] = useState("brand");
  const [image, setImage] = useState("");
  const [uploading, setUploading] = useState(false);
  const [message, setMessage] = useState("");
  const [buttons, setButtons] = useState<Btn[]>([]);
  const [bgColor, setBgColor] = useState("");
  const [testing, setTesting] = useState(false);
  const [saving, setSaving] = useState(false);
  const [msg, setMsg] = useState<string | null>(null);

  const msgRef = useRef<HTMLTextAreaElement>(null);
  // personal fields (0202): the preview and the test email use sample values; real sends fill each student's own
  const fieldCheck = useMemo(() => checkTemplate({ subject, message, buttons }), [subject, message, buttons]);
  const filled = useMemo(() => (fieldCheck.fields.length ? applyFields({ subject, message, buttons }, SAMPLE_VALUES) : { subject, message, buttons }), [fieldCheck.fields.length, subject, message, buttons]);
  const html = useMemo(() => renderEmailTemplateHtml({ subject: filled.subject, message: filled.message, template_style: style, image, buttons: filled.buttons, ...(bgColor ? { bg_color: bgColor } : {}) } as Parameters<typeof renderEmailTemplateHtml>[0]), [filled, style, image, bgColor]);
  function insertField(key: string) {
    const tag = `{{${key}}}`; const el = msgRef.current;
    const at = el ? el.selectionStart : message.length; const end = el ? el.selectionEnd : message.length;
    setMessage(message.slice(0, at) + tag + message.slice(end));
    requestAnimationFrame(() => { if (el) { el.focus(); el.setSelectionRange(at + tag.length, at + tag.length); } });
  }

  async function upload(file: File) {
    setUploading(true);
    try {
      const ext = (file.name.split(".").pop() || "png").toLowerCase();
      const path = `email-tpl/${Date.now()}.${ext}`;
      const { error } = await supabase.storage.from("email-images").upload(path, file, { upsert: false });
      if (error) throw error;
      const { data } = supabase.storage.from("email-images").getPublicUrl(path); setImage(data.publicUrl);
    } catch { /* */ } finally { setUploading(false); }
  }
  async function save() {
    setMsg(null);
    if (!name.trim() || !subject.trim() || !message.trim()) return setMsg("Name, subject and message are required.");
    if (fieldCheck.unknown.length) return setMsg(`Unknown field${fieldCheck.unknown.length === 1 ? "" : "s"}: ${fieldCheck.unknown.map((k) => `{{${k}}}`).join(", ")}. Use only the fields listed under the message.`);
    setSaving(true);
    const { error } = await supabase.from("email_templates").insert({ name: name.trim(), subject: subject.trim(), message, template_style: style, image: image || null, buttons, bg_color: bgColor || null, product: product === "general" ? "general" : product });
    setSaving(false);
    if (error) return setMsg(error.message);
    setMsg("Email template saved."); setName(""); setSubject(""); setMessage(""); setImage(""); setButtons([]); onSaved?.();
  }

  async function sendTest() {
    setTesting(true); setMsg(null);
    const { data: { session } } = await supabase.auth.getSession();
    const res = await fetch("/api/email/send-test", { method: "POST", headers: { "Content-Type": "application/json" }, body: JSON.stringify({ html, subject: filled.subject, accessToken: session?.access_token }) });
    const j = await res.json();
    setTesting(false);
    setMsg(j.ok ? `Test sent to ${j.to} — check your inbox.` : (j.error || "Test send failed."));
  }

  const field = "w-full rounded-lg border border-border-strong bg-background px-3 py-2.5 text-sm text-foreground outline-none";
  return (
    <div className="grid gap-4 lg:grid-cols-[1fr_340px] lg:items-start">
      <div className="space-y-3">
        <div className="grid grid-cols-2 gap-3">
          <label className="block"><span className="mb-1 block font-body text-xs font-semibold">Template name</span><input value={name} onChange={(e) => setName(e.target.value)} placeholder="Recording follow-up" className={field} /></label>
          <label className="block"><span className="mb-1 block font-body text-xs font-semibold">Background style</span><select value={style} onChange={(e) => setStyle(e.target.value)} className={field}>{EMAIL_TEMPLATES.map((t) => <option key={t.key} value={t.key}>{t.label}</option>)}</select></label>
          <label className="block"><span className="mb-1 block font-body text-xs font-semibold">Custom bg (optional)</span><div className="flex items-center gap-2"><input type="color" value={bgColor || "#ffffff"} onChange={(e) => setBgColor(e.target.value)} className="h-9 w-10 rounded border border-border-strong bg-background" /><input value={bgColor} onChange={(e) => setBgColor(e.target.value)} placeholder="#hex or blank" className={field + " flex-1"} />{bgColor && <button onClick={() => setBgColor("")} className="text-xs text-muted">clear</button>}</div></label>
        </div>
        <label className="block"><span className="mb-1 block font-body text-xs font-semibold">Subject</span><input value={subject} onChange={(e) => setSubject(e.target.value)} className={field} /></label>
        <div>
          <span className="mb-1 block font-body text-xs font-semibold">Top image (optional)</span>
          <div className="flex flex-wrap items-center gap-2">
            <label className="cursor-pointer rounded-lg border border-border-strong bg-surface px-3 py-2 text-sm font-semibold hover:bg-surface-warm">{uploading ? "Uploading…" : "Upload"}<input type="file" accept="image/*" className="hidden" onChange={(e) => { const f = e.target.files?.[0]; if (f) upload(f); }} /></label>
            <input value={image} onChange={(e) => setImage(e.target.value)} placeholder="or paste URL" className={field + " flex-1"} />
          </div>
        </div>
        <label className="block"><span className="mb-1 block font-body text-xs font-semibold">Message</span><textarea ref={msgRef} value={message} onChange={(e) => setMessage(e.target.value)} rows={6} placeholder={"Hi {{first_name}},\n\n…"} className={field + " font-mono"} /></label>
        <div>
          <span className="mb-1 block font-body text-xs font-semibold">Personal fields <span className="font-normal text-muted">— click to add; each student gets their own value (VSAT students)</span></span>
          <div className="flex flex-wrap gap-1.5">
            {MERGE_FIELDS.map((f) => (
              <button key={f.key} type="button" onClick={() => insertField(f.key)} title={`e.g. ${f.sample}`}
                className="rounded-full border border-border-strong bg-surface px-2.5 py-1 font-mono text-[11px] text-foreground hover:bg-surface-warm">{`{{${f.key}}}`}</button>
            ))}
          </div>
          {fieldCheck.unknown.length > 0 && <p className="mt-1.5 font-body text-xs text-red-500">Unknown: {fieldCheck.unknown.map((k) => `{{${k}}}`).join(", ")} — use only the fields above.</p>}
          {fieldCheck.fields.length > 0 && <p className="mt-1.5 font-body text-xs text-muted">Preview and test email use sample values. When you send, a student with no value for a field (e.g. no VPS yet) is skipped and listed.</p>}
        </div>
        <div>
          <div className="mb-1 flex items-center justify-between"><span className="font-body text-xs font-semibold">Buttons</span><button onClick={() => setButtons((b) => [...b, { label: "", url: "" }])} className="font-mono text-xs text-accent">+ add</button></div>
          {buttons.map((b, i) => (
            <div key={i} className="mb-2 flex gap-2">
              <input value={b.label} onChange={(e) => setButtons((bs) => bs.map((x, j) => j === i ? { ...x, label: e.target.value } : x))} placeholder="Label" className={field} />
              <input value={b.url} onChange={(e) => setButtons((bs) => bs.map((x, j) => j === i ? { ...x, url: e.target.value } : x))} placeholder="https://…" className={field} />
              <button onClick={() => setButtons((bs) => bs.filter((_, j) => j !== i))} className="rounded-lg border border-border px-3 font-mono text-xs text-muted">✕</button>
            </div>
          ))}
        </div>
        {msg && <p className="font-body text-sm text-foreground">{msg}</p>}
        <button onClick={save} disabled={saving} className="rounded-xl bg-brand-gradient px-6 py-3 text-sm font-semibold text-white disabled:opacity-60">{saving ? "Saving…" : `Save email template (${product})`}</button>
        <button onClick={sendTest} disabled={testing} className="ml-2 rounded-xl border border-border-strong px-5 py-3 text-sm font-semibold hover:bg-surface-warm disabled:opacity-60">{testing ? "Sending…" : "Send test to myself"}</button>
      </div>
      <div className="lg:sticky lg:top-20">
        <span className="mb-1.5 block font-mono text-xs font-semibold uppercase tracking-wide text-muted">Live preview (branded)</span>
        <iframe title="Email preview" srcDoc={html} className="h-[520px] w-full rounded-2xl border border-border bg-white" />
      </div>
    </div>
  );
}
