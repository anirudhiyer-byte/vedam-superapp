"use client";
import { useCallback, useEffect, useId, useRef, useState, type FormEvent } from "react";
import Link from "next/link";
import Image from "next/image";
import { createClient } from "@/lib/supabase/client";
import { ArrowLeft, CheckCircle, Mail, Phone, Users } from "@/components/vsat/icons";
import { Referrals } from "@/components/referral/referral-list";
import { INVITE_API, REFERRALS_PATH } from "@/lib/referral/constants";
import { inviteField, inviteMessage, parseInviteResult, type InviteFailCode } from "@/lib/referral/invite-codes";
import { checkInviteForm } from "@/lib/referral/invite-request";
import { canRefer, invitesLeft, parseMyInvites, parseMyStatus, rupees, validityText, type MyInvites, type MyStatus } from "@/lib/referral/view";

/**
 * Refer a friend + My referrals (the referrer's page).
 *
 * Reads run as the logged-in user (referral_my_status, referral_my_invites: own rows only).
 * The invite goes through /api/referral/invite. Everything shown here is plain text from
 * those answers; nothing is rendered as HTML. The form's own checks are only for a quick
 * answer: the database decides.
 */

const card = "rounded-2xl border border-[#e9e4f2] bg-white p-5 shadow-[0_10px_30px_-22px_rgba(43,19,92,0.38)]";
const input = "mt-1.5 w-full rounded-[12px] border border-[#e0d9ee] bg-white px-3.5 py-2.5 text-[15px] text-[#1b1030] outline-none transition placeholder:text-[#a79fbd] focus:border-[#8a18ff] focus:ring-2 focus:ring-[#8a18ff]/20 aria-[invalid=true]:border-[#c53a3a]";
const btn = "inline-flex items-center justify-center gap-2 rounded-[12px] bg-[#8a18ff] px-5 py-2.5 text-sm font-semibold text-white transition hover:bg-[#7312e0] focus-visible:outline-none focus-visible:ring-2 focus-visible:ring-[#8a18ff]/40 focus-visible:ring-offset-2 disabled:cursor-not-allowed disabled:opacity-50";
const tab = "inline-flex flex-1 items-center justify-center gap-2 rounded-[10px] px-3 py-2 text-[13px] font-semibold transition focus-visible:outline-none focus-visible:ring-2 focus-visible:ring-[#8a18ff]/40";
const tabOn = "bg-white text-[#1b1030] shadow-[0_1px_2px_rgba(27,16,48,0.12)]";
const tabOff = "text-[#6c6485] hover:text-[#1b1030]";

type Via = "phone" | "email";
type Notice = { field: "name" | "contact" | null; text: string; login?: boolean };

/** A clock that ticks every 30 seconds, so countdowns stay honest without a reload. */
function useNow(): number {
  const [now, setNow] = useState(() => Date.now());
  useEffect(() => {
    const t = setInterval(() => setNow(Date.now()), 30_000);
    return () => clearInterval(t);
  }, []);
  return now;
}

export function MyReferrals() {
  const [supabase] = useState(() => createClient());
  const [status, setStatus] = useState<MyStatus | null>(null);
  const [list, setList] = useState<MyInvites | null>(null);
  const [loading, setLoading] = useState(true);
  const [loadError, setLoadError] = useState(false);
  const now = useNow();

  const load = useCallback(async () => {
    try {
      const { data: { session } } = await supabase.auth.getSession();
      if (!session) { setLoadError(true); return; }
      const [s, l] = await Promise.all([supabase.rpc("referral_my_status"), supabase.rpc("referral_my_invites")]);
      const st = s.error ? null : parseMyStatus(s.data);
      setStatus(st);
      setList(l.error ? null : parseMyInvites(l.data));
      setLoadError(!st);
    } catch {
      setLoadError(true);
    } finally {
      setLoading(false);
    }
  }, [supabase]);

  useEffect(() => { void load(); }, [load]);

  const back = status?.kind === "campus" ? "/dashboard" : "/apply/dashboard";
  const allowed = canRefer(status);

  return (
    <div className="min-h-screen bg-[#f6f4fa] text-[#1b1030]">
      <div className="mx-auto max-w-[760px] px-4 py-5">
        <div className="mb-4 flex items-center justify-between">
          <Image src="/vedam-logo.png" alt="Vedam School of Technology" width={200} height={70} className="h-8 w-auto" priority />
          <Link href={back} className="inline-flex items-center gap-2 rounded-[10px] border border-[#e9e4f2] bg-white px-3.5 py-2 text-sm font-semibold text-[#1b1030] transition hover:border-[#8a18ff]"><ArrowLeft size={16} />Dashboard</Link>
        </div>

        {loading ? (
          <section className={card} aria-busy="true"><div className="py-10 text-center text-[13px] text-[#a79fbd]">Loading…</div></section>
        ) : loadError || !status ? (
          <section className={card} role="alert">
            <h1 className="font-display text-[19px] font-extrabold">Refer a friend</h1>
            <p className="mt-2 text-sm text-[#6c6485]">We couldn&apos;t load this page just now. Please refresh, or log in again.</p>
          </section>
        ) : (
          <>
            {allowed ? (
              <InviteForm status={status} onDone={load} />
            ) : (
              <section className={card}>
                <h1 className="font-display text-[19px] font-extrabold">Refer a friend</h1>
                <p className="mt-2 text-sm text-[#6c6485]">Referrals are not available on your account right now.</p>
              </section>
            )}
            <Referrals list={list} now={now} />
          </>
        )}
      </div>
    </div>
  );
}

function InviteForm({ status, onDone }: { status: MyStatus; onDone: () => Promise<void> }) {
  const [name, setName] = useState("");
  const [via, setVia] = useState<Via>("phone");
  const [contact, setContact] = useState("");
  const [busy, setBusy] = useState(false);
  const [notice, setNotice] = useState<Notice | null>(null);
  const [sentTo, setSentTo] = useState<string | null>(null);
  const sending = useRef(false); // a second click before React re-renders must not send twice
  const ids = useId();
  const left = invitesLeft(status);

  const refuse = (code: InviteFailCode) => setNotice({ field: inviteField(code), text: inviteMessage(code), login: code === "NOT_LOGGED_IN" });

  async function submit(e: FormEvent) {
    e.preventDefault();
    if (sending.current || left <= 0) return;
    setNotice(null); setSentTo(null);
    const check = checkInviteForm(name, via, contact);
    if (!check.ok) { setNotice({ field: check.field, text: inviteMessage(check.code) }); return; }

    sending.current = true; setBusy(true);
    try {
      const res = await fetch(INVITE_API, {
        method: "POST", credentials: "same-origin", cache: "no-store",
        headers: { "Content-Type": "application/json" },
        body: JSON.stringify(check.body),
      });
      const out = parseInviteResult(await res.json().catch(() => null));
      if (out.ok) {
        setSentTo(check.body.friend_name ?? "your friend");
        setName(""); setContact("");
        await onDone();
      } else {
        refuse(out.code);
        if (out.code === "DAILY_LIMIT" || out.code === "LIVE_LIMIT") await onDone();
      }
    } catch {
      refuse("SERVER");
    } finally {
      sending.current = false; setBusy(false);
    }
  }

  const nameErr = notice?.field === "name" ? notice.text : "";
  const contactErr = notice?.field === "contact" ? notice.text : "";
  const formErr = notice && notice.field === null ? notice : null;
  const offer = status.friendDiscount > 0 && status.validHours > 0;

  return (
    <section className={card} aria-labelledby={`${ids}-title`}>
      <div className="flex items-start gap-3">
        <span className="grid h-10 w-10 shrink-0 place-items-center rounded-[11px] bg-[#f3ecfe] text-[#8a18ff]"><Users size={20} /></span>
        <div className="min-w-0">
          <h1 id={`${ids}-title`} className="font-display text-[19px] font-extrabold">Refer a friend</h1>
          <p className="mt-1 text-sm text-[#6c6485]">
            {offer
              ? <>Your friend gets <strong className="font-semibold text-[#1b1030]">{rupees(status.friendDiscount)} off</strong> the VSAT fee. The offer is only for them and is valid for <strong className="font-semibold text-[#1b1030]">{validityText(status.validHours)}</strong>.</>
              : <>Invite a friend to take the VSAT with a personal offer.</>}
          </p>
        </div>
      </div>

      <form onSubmit={submit} noValidate className="mt-5">
        <label htmlFor={`${ids}-name`} className="block text-[13px] font-semibold text-[#1b1030]">Friend&apos;s name</label>
        <input
          id={`${ids}-name`} name="friend-name" type="text" value={name} maxLength={60} autoComplete="off" autoCapitalize="words" spellCheck={false}
          placeholder="e.g. Rahul Sharma" className={input} disabled={busy}
          aria-invalid={nameErr ? true : undefined} aria-describedby={nameErr ? `${ids}-name-err` : undefined}
          onChange={(e) => { setName(e.target.value); if (notice?.field === "name") setNotice(null); }}
        />
        {nameErr && <p id={`${ids}-name-err`} role="alert" className="mt-1.5 text-[12.5px] text-[#c53a3a]">{nameErr}</p>}

        <div className="mt-4 text-[13px] font-semibold text-[#1b1030]" id={`${ids}-via`}>Send the invite by</div>
        <div role="radiogroup" aria-labelledby={`${ids}-via`} className="mt-1.5 flex gap-1 rounded-[12px] bg-[#f1eef6] p-1">
          <button type="button" role="radio" aria-checked={via === "phone"} disabled={busy} className={`${tab} ${via === "phone" ? tabOn : tabOff}`}
            onClick={() => { if (via !== "phone") { setVia("phone"); setContact(""); setNotice(null); } }}><Phone size={15} />WhatsApp</button>
          <button type="button" role="radio" aria-checked={via === "email"} disabled={busy} className={`${tab} ${via === "email" ? tabOn : tabOff}`}
            onClick={() => { if (via !== "email") { setVia("email"); setContact(""); setNotice(null); } }}><Mail size={15} />Email</button>
        </div>

        <label htmlFor={`${ids}-contact`} className="mt-4 block text-[13px] font-semibold text-[#1b1030]">{via === "phone" ? "Friend's WhatsApp number" : "Friend's email"}</label>
        <input
          id={`${ids}-contact`} name="friend-contact" value={contact} autoComplete="off" spellCheck={false} disabled={busy} className={input}
          {...(via === "phone"
            ? { type: "tel", inputMode: "numeric" as const, maxLength: 20, placeholder: "10-digit mobile number" }
            : { type: "email", inputMode: "email" as const, maxLength: 254, placeholder: "name@example.com", autoCapitalize: "none" })}
          aria-invalid={contactErr ? true : undefined} aria-describedby={contactErr ? `${ids}-contact-err` : `${ids}-contact-hint`}
          onChange={(e) => { setContact(e.target.value); if (notice?.field === "contact") setNotice(null); }}
        />
        {contactErr
          ? <p id={`${ids}-contact-err`} role="alert" className="mt-1.5 text-[12.5px] text-[#c53a3a]">{contactErr}</p>
          : <p id={`${ids}-contact-hint`} className="mt-1.5 text-[12.5px] text-[#7a7291]">Only invite a friend who is happy to hear from Vedam. We message them once about this offer.</p>}

        {formErr && (
          <p role="alert" className="mt-4 rounded-[12px] border border-[#f3d2d2] bg-[#fdf3f3] px-3.5 py-2.5 text-[13px] text-[#a12f2f]">
            {formErr.text}{formErr.login && <> <Link href={`/login?next=${encodeURIComponent(REFERRALS_PATH)}`} className="font-semibold underline">Log in</Link></>}
          </p>
        )}
        {sentTo && (
          <p role="status" className="mt-4 flex items-start gap-2 rounded-[12px] border border-[#cfeedd] bg-[#f1fbf5] px-3.5 py-2.5 text-[13px] text-[#177a46]">
            <CheckCircle size={17} className="mt-px" /><span>Invite created for <strong className="font-semibold">{sentTo}</strong>. We are sending it now{offer ? <> — they have {validityText(status.validHours)} to use it</> : null}.</span>
          </p>
        )}

        <div className="mt-5 flex flex-wrap items-center justify-between gap-3">
          <p className="text-[12.5px] text-[#7a7291]" aria-live="polite">
            {left > 0 ? `You can send ${left} more ${left === 1 ? "invite" : "invites"} right now.` : "You have reached your invite limit for now. Please come back later."}
          </p>
          <button type="submit" className={btn} disabled={busy || left <= 0}>{busy ? "Sending…" : "Send invite"}</button>
        </div>
      </form>
    </section>
  );
}
