# VSAT profile analysis v2 — the counselling-call briefing (0228, staging, 11 Dec 2026)

## Why
The v1 briefing (the "Profile Analyzer" prompt from sir's VSAT Student Details sheet) reads like an academic audit.
A counsellor needs a call briefing: the decision, the money, why the student may say yes or no, what to ask, and how to
close. v2 gives that, using only the student's data and a fixed list of true facts about Vedam.

## The switch (rollback to the current structure)
`app_flags.vsat_profile_version` = `v1` (default everywhere) or `v2`. No deploy needed either way:

```sql
update public.app_flags set value = 'v2', updated_at = now(), updated_by = '<name>' where key = 'vsat_profile_version';  -- try v2
update public.app_flags set value = 'v1', updated_at = now(), updated_by = '<name>' where key = 'vsat_profile_version';  -- back to v1
```
v1 is unchanged: same fields (`vsat__profile_fields`), same prompt (`profileInstructions`), same save (`vsat_profile_save`).
Full removal: `supabase/rollback/0228_vsat_profile_v2_down.sql`.

## What v2 sends to the AI (`vsat__profile_fields_v2`)
| Group | Fields |
|---|---|
| Student & context | name, campus, city / state, counselling mode and slot, lead source, how they heard of Vedam, Class 12 school / board |
| Academics | Class 10 / 11 / 12 (with Maths), PCM, CS studied / experience, JEE (registered, percentiles, expected), drop year, other exams |
| VSAT | score out of the maximum, %, **percentile**, section marks, VPS, attempt, mock |
| Interview | score and verdict, the five parts with remarks, cheating seen, coding talent, certificate asked, "why should Vedam accept you" |
| Family & money | parents' occupations, financial capability and the reason, **programme fee, the system's scholarship % (case / score / category / range), fee after it, offer days**, scholarship already given |
| Journey | registered on, VSAT fee paid on (days after registering), VSAT date, current stage |

Left out on purpose: gender, date of birth, interviewer's name (not needed for the call; avoid bias). Never sent: email,
phone, address.

## What v2 asks for (`profileInstructionsV2`)
Decision (admit fit, conversion chance, scholarship view) · Money · Why they may say yes · Why they may say no ·
Ask in the call · Academic risk · Close the call · Data to check — 300–380 words, every point from the data, facts
about Vedam only from `src/lib/vsat/profile-facts.ts` (owned by the admissions team). The last line
`<decision>{"fit","conversion","scholarship"}</decision>` is taken off the text and saved in
`profile_analysis.decision` (`vsat_profile_save_v2`) so it can later be compared with what happened (seat blocked or not).

## Production
Needs Release A (it builds on 0191's `vsat__profile_fields`; 0228 stops otherwise) and sir's OK on v2.
Release A's post-check fingerprints must be regenerated when the cut is rebuilt (0228 changes `vsat_profile_start`).
