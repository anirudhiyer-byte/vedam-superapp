"use client";
import { useCallback, useEffect, useId, useMemo, useRef, useState, type FormEvent } from "react";
import Link from "next/link";
import Image from "next/image";
import { createClient } from "@/lib/supabase/client";
import { ArrowLeft, CheckCircle } from "@/components/vsat/icons";
import { Referrals } from "@/components/referral/referral-list";
import { RewardList } from "@/components/referral/reward-list";
import { RewardStream } from "@/components/referral/reward-stream";
import { SentTick } from "@/components/referral/celebrate";
import { EmailMark, WhatsAppMark } from "@/components/referral/via-icons";
import { CARD, H2 } from "@/components/referral/styles";
import { INVITE_API, REFERRALS_PATH } from "@/lib/referral/constants";
import { inviteField, inviteMessage, parseInviteResult, type InviteFailCode } from "@/lib/referral/invite-codes";
import { checkInviteForm } from "@/lib/referral/invite-request";
import { parseRewardMenu, seenBody, streamItems, type RewardMenu, type SeenSlab } from "@/lib/referral/reward-menu";
import { canRefer, invitesLeft, parseMyInvites, parseMyStatus, rupees, validityText, type MyInvites, type MyStatus } from "@/lib/referral/view";

/**
 * Refer a friend + My referrals (the referrer's page).
 *
 * Layout: a dark "reward stage" (headline + the reward stream), then the invite form, Your rewards,
 * My referrals and My rewards on the light page below it (no card overlaps the stage).
 *
 * Reads run as the logged-in user (referral_my_status, referral_my_invites, referral_my_reward_menu:
 * own rows only); referral_campus_claim links a listed campus student's account once (0250); referral_mark_rewards_seen marks
 * an earned reward as shown once its one-time animation starts (0253). The invite goes through /api/referral/invite. Everything shown here is plain text
 * from those answers; nothing is rendered as HTML. The form's own checks are only for a quick
 * answer: the database decides. The reward menu is an extra: if it cannot be read, the page works
 * without the stream and the rewards list.
 */

const STAGE_BG = "radial-gradient(900px 420px at 50% -90px, rgba(138,24,255,.5), rgba(138,24,255,0) 70%), linear-gradient(180deg, #2b135c 0%, #160a30 100%)";
const input = "w-full min-h-[48px] rounded-[12px] border border-[#d9d1ea] bg-white px-3.5 py-2.5 text-[15px] text-[#1b1030] outline-none transition placeholder:text-[#756d8f] focus:border-[#8a18ff] focus:ring-2 focus:ring-[#8a18ff]/20 aria-[invalid=true]:border-[#c53a3a]";
const label = "block text-[13.5px] font-bold text-[#1b1030]";
const btn = "inline-flex min-h-[48px] w-full items-center justify-center gap-2 whitespace-nowrap rounded-[12px] bg-[#8a18ff] px-6 text-[15px] font-bold text-white transition hover:bg-[#7312e0] focus-visible:outline-none focus-visible:ring-2 focus-visible:ring-[#8a18ff]/40 focus-visible:ring-offset-2 disabled:cursor-not-allowed disabled:opacity-50 sm:w-auto";
const tab = "inline-flex min-h-[40px] flex-1 items-center justify-center gap-2 rounded-[9px] px-3 text-[13.5px] font-bold transition focus-visible:outline-none focus-visible:ring-2 focus-visible:ring-[#8a18ff]/40";
const tabOn = "bg-white text-[#1b1030] shadow-[0_1px_2px_rgba(27,16,48,0.16)]";
const tabOff = "text-[#5f5778] hover:text-[#1b1030]";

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
  const [menu, setMenu] = useState<RewardMenu | null>(null);
  const [loading, setLoading] = useState(true);
  const [loadError, setLoadError] = useState(false);
  const now = useNow();

  const load = useCallback(async () => {
    try {
      const { data: { session } } = await supabase.auth.getSession();
      if (!session) { setLoadError(true); return; }
      // referral_campus_claim (0250) pins a listed campus student's row to this account once; it runs alongside the
      // reads and its answer is not needed here (eligibility already matches by verified e-mail or mobile).
      const [s, l, m] = await Promise.all([supabase.rpc("referral_my_status"), supabase.rpc("referral_my_invites"), supabase.rpc("referral_my_reward_menu"),
        supabase.rpc("referral_campus_claim").then(() => undefined, () => undefined)]);
      const st = s.error ? null : parseMyStatus(s.data);
      setStatus(st);
      setList(l.error ? null : parseMyInvites(l.data));
      setMenu(m.error ? null : parseRewardMenu(m.data));
      setLoadError(!st);
    } catch {
      setLoadError(true);
    } finally {
      setLoading(false);
    }
  }, [supabase]);

  // 0253: once an earned reward's celebration starts, mark it as shown for this account (best effort: if the call fails,
  // the celebration plays once more next time, nothing else changes). Runs as the user; the database checks ownership.
  const markSeen = useCallback((slab: SeenSlab) => {
    const p = seenBody(slab);
    if (p) void supabase.rpc("referral_mark_rewards_seen", { p }).then(() => undefined, () => undefined);
  }, [supabase]);

  useEffect(() => { void load(); }, [load]);

  const back = status?.kind === "campus" ? "/dashboard" : "/apply/dashboard";
  const allowed = canRefer(status);
  const discount = allowed && status ? status.friendDiscount : 0;
  const shownMenu = allowed ? menu : null;
  const chips = useMemo(() => streamItems(shownMenu, discount), [shownMenu, discount]);
  const perFriend = !!shownMenu?.slabs.some((s) => s.kind === "each_paid");

  return (
    <div className="min-h-screen bg-[#f6f4fa] text-[#1b1030]">
      {/* The dark stage ends 24px under the reward stream. The cards start below it on the light page: nothing
          is drawn over the stage (owner, 16 Dec 2026). The stage is kept short (about half a laptop screen: one-line
          heading, one stream row) so the invite form shows on the first screen (owner, 16 Dec 2026). */}
      <section className="relative bg-[#160a30] pb-6 text-white" style={{ backgroundImage: STAGE_BG }}>
        <div className="mx-auto flex max-w-[1080px] items-center justify-between gap-3 px-5 pt-5">
          <Image src="/vedam-logo-dark.png" alt="Vedam School of Technology" width={700} height={247} className="h-9 w-auto" priority />
          <Link href={back} className="inline-flex min-h-[44px] items-center gap-2 rounded-[12px] border border-white/30 px-4 text-sm font-bold text-white transition hover:border-white/70 focus-visible:outline-none focus-visible:ring-2 focus-visible:ring-white/60"><ArrowLeft size={16} />Dashboard</Link>
        </div>
        <div className="mx-auto max-w-[900px] px-5 pt-5 text-center sm:pt-3">
          <p className="text-[12px] font-bold uppercase tracking-[0.14em] text-[#dcc6ff]">Refer and earn</p>
          <h1 className="mt-2 font-display text-[28px] font-bold leading-[1.15] tracking-[-0.02em] [text-wrap:balance] sm:text-[40px]">Refer a friend. Unlock real rewards.</h1>
          <p className="mx-auto mt-2.5 max-w-[640px] text-[15px] leading-[1.5] text-[#ddd3f2] [text-wrap:pretty] sm:text-[16px]">
            {discount > 0
              ? <>Your friend gets <strong className="font-bold text-white">{rupees(discount)} off</strong> the VSAT fee.{perFriend ? " You earn a reward for every friend who pays." : chips.length > 0 ? " You earn rewards as your friends pay." : ""}</>
              : <>Invite a friend to take the VSAT with a personal offer.</>}
          </p>
        </div>
        <RewardStream items={chips} />
      </section>

      <div className="relative mx-auto flex max-w-[760px] flex-col gap-6 px-4 pb-[72px] pt-6">
        {loading ? (
          <section className={CARD} aria-busy="true"><div className="py-10 text-center text-[14px] text-[#5f5778]">Loading…</div></section>
        ) : loadError || !status ? (
          <section className={CARD} role="alert">
            <h2 className={H2}>Invite a friend</h2>
            <p className="mt-2 text-sm text-[#5f5778]">We couldn&apos;t load this page just now. Please refresh, or log in again.</p>
          </section>
        ) : (
          <>
            {allowed ? (
              <InviteForm status={status} onDone={load} />
            ) : (
              <section className={CARD}>
                <h2 className={H2}>Invite a friend</h2>
                <p className="mt-2 text-sm text-[#5f5778]">Referrals are not available on your account right now.</p>
              </section>
            )}
            <RewardList menu={shownMenu} onSeen={markSeen} />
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
    <section className={CARD} aria-labelledby={`${ids}-title`}>
      <h2 id={`${ids}-title`} className={H2}>Invite a friend</h2>
      <p className="mt-1.5 text-[14.5px] leading-normal text-[#5f5778]">
        {offer
          ? <>The offer is only for them and is valid for <strong className="font-bold text-[#1b1030]">{validityText(status.validHours)}</strong>.</>
          : <>Invite a friend to take the VSAT with a personal offer.</>}
      </p>

      <form onSubmit={submit} noValidate className="mt-[22px]">
        <div className="grid gap-x-5 gap-y-[18px] sm:grid-cols-2">
          <div className="min-w-0">
            <label htmlFor={`${ids}-name`} className={label}>Friend&apos;s name</label>
            <input
              id={`${ids}-name`} name="friend-name" type="text" value={name} maxLength={60} autoComplete="off" autoCapitalize="words" spellCheck={false}
              placeholder="e.g. Rahul Sharma" className={`mt-1.5 ${input}`} disabled={busy}
              aria-invalid={nameErr ? true : undefined} aria-describedby={nameErr ? `${ids}-name-err` : undefined}
              onChange={(e) => { setName(e.target.value); if (notice?.field === "name") setNotice(null); }}
            />
            {nameErr && <p id={`${ids}-name-err`} role="alert" className="mt-1.5 text-[13px] text-[#b42c2c]">{nameErr}</p>}
          </div>

          <div className="min-w-0">
            <div className={label} id={`${ids}-via`}>Send the invite by</div>
            <div role="radiogroup" aria-labelledby={`${ids}-via`} className="mt-1.5 flex gap-1 rounded-[12px] bg-[#f1eef6] p-1">
              <button type="button" role="radio" aria-checked={via === "phone"} disabled={busy} className={`${tab} ${via === "phone" ? tabOn : tabOff}`}
                onClick={() => { if (via !== "phone") { setVia("phone"); setContact(""); setNotice(null); } }}><WhatsAppMark />WhatsApp</button>
              <button type="button" role="radio" aria-checked={via === "email"} disabled={busy} className={`${tab} ${via === "email" ? tabOn : tabOff}`}
                onClick={() => { if (via !== "email") { setVia("email"); setContact(""); setNotice(null); } }}><EmailMark />Email</button>
            </div>
          </div>

          <div className="min-w-0 sm:col-span-2">
            <label htmlFor={`${ids}-contact`} className={label}>{via === "phone" ? "Friend's WhatsApp number" : "Friend's email"}</label>
            <div className="mt-1.5 flex flex-col gap-3 sm:flex-row sm:gap-5">
              <input
                id={`${ids}-contact`} name="friend-contact" value={contact} autoComplete="off" spellCheck={false} disabled={busy} className={`min-w-0 sm:flex-1 ${input}`}
                {...(via === "phone"
                  ? { type: "tel", inputMode: "numeric" as const, maxLength: 20, placeholder: "10-digit mobile number" }
                  : { type: "email", inputMode: "email" as const, maxLength: 254, placeholder: "name@example.com", autoCapitalize: "none" })}
                aria-invalid={contactErr ? true : undefined} aria-describedby={contactErr ? `${ids}-contact-err` : `${ids}-contact-hint`}
                onChange={(e) => { setContact(e.target.value); if (notice?.field === "contact") setNotice(null); }}
              />
              <button type="submit" className={btn} disabled={busy || left <= 0}>{busy ? "Sending…" : "Send invite"}</button>
            </div>
            {contactErr
              ? <p id={`${ids}-contact-err`} role="alert" className="mt-1.5 text-[13px] text-[#b42c2c]">{contactErr}</p>
              : <p id={`${ids}-contact-hint`} className="mt-2 text-[13px] leading-normal text-[#5f5778]">Only invite a friend who is happy to hear from Vedam. We message them once about this offer.</p>}
          </div>
        </div>

        {formErr && (
          <p role="alert" className="mt-4 rounded-[12px] border border-[#f3d2d2] bg-[#fdf3f3] px-3.5 py-2.5 text-[14px] text-[#a12f2f]">
            {formErr.text}{formErr.login && <> <Link href={`/login?next=${encodeURIComponent(REFERRALS_PATH)}`} className="font-semibold underline">Log in</Link></>}
          </p>
        )}
        {sentTo && (
          <p role="status" className="mt-4 flex items-start gap-2 rounded-[12px] bg-[#eef9f3] px-3.5 py-2.5 text-[14px] leading-normal text-[#136339]">
            <SentTick className="mt-0.5"><CheckCircle size={17} /></SentTick><span>Invite created for <strong className="font-bold">{sentTo}</strong>. We are sending it now{offer ? <> — they have {validityText(status.validHours)} to use it</> : null}.</span>
          </p>
        )}

        <p className="mt-3.5 text-[13px] text-[#5f5778]" aria-live="polite">
          {left > 0 ? `You can send ${left} more ${left === 1 ? "invite" : "invites"} right now.` : "You have reached your invite limit for now. Please come back later."}
        </p>
      </form>
    </section>
  );
}
