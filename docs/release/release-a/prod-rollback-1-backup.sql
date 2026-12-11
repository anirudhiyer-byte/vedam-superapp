-- Release A · PRODUCTION ROLLBACK, step 1 of 3: keep the saved "Likeliness to pay" answers (0227) before 0184's rollback
-- drops the column. Step 3 puts them back. Only ids and the answer; no names or contacts.
create table if not exists public.rel_a_rb_feedback as
  select id, counsellor_feedback from public.counselling_assignments where counsellor_feedback is not null;
alter table public.rel_a_rb_feedback enable row level security;
revoke all on table public.rel_a_rb_feedback from public, anon, authenticated;
select count(*) as feedback_rows_kept from public.rel_a_rb_feedback;
