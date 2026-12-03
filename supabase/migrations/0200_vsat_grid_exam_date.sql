-- 0200 · VSAT Applications: an "Exam date" column — STAGING FIRST.
--
-- Asked by Archit (3 Dec 2026): the VSAT Applications table shows which VSAT a student booked ("VSAT" column) but not its
-- date. New grid column exam_date = the start of the booked VSAT date (vsat_exam_dates.start_at for am.exam_date_id), e.g.
-- 23 Dec 2026, 3:00 pm. It follows the booking, so it stays right when staff move a student to another date. Empty when the
-- student has no date. Filterable like the other date columns. On every pipeline panel's Columns list (Exam group); the VSAT
-- Applications panel shows it by default (front-end).
--
-- Why a patch and not a full restatement: on 3 Dec staging's vsat__grid also carries an unreleased staging-only change (the
-- "0196 sheet percentile" lines) that production does not have. Restating the whole body from 0193 would drop it from
-- staging; restating it from staging would ship it to production. So this migration reads each function's CURRENT
-- definition, inserts only the exam_date lines next to an exact anchor, and re-creates it. Every anchor must occur exactly
-- once and exam_date must not be there yet — otherwise it stops with an error and changes nothing.
--
--   vsat__grid_virt_expr   + when 'exam_date' → the booked date's start_at (for the column filter)
--   vsat__grid_catalog     + ('exam_date', 'Exam', 'ts')
--   vsat__grid             + d.start_at in the page rows, returned under 'exam_date'
-- Who sees which rows, every other column, filter and count are unchanged. create or replace keeps the grants (restated).
-- Rollback: supabase/rollback/0200_vsat_grid_exam_date_down.sql (takes exactly these lines out again)
-- Tests:    supabase/tests/vsat_grid_exam_date.test.sql (+ the existing grid suites)

do $mig$
declare
  def text;
  -- each anchor (aN) gets its new lines (nN); an anchor must occur exactly once
  a1 constant text := $t$    when 'cs_proposed_fee'        then '(public.vsat__counselling_notes_cols(am.application_id) ->> ''cs_proposed_fee'')::numeric'
$t$;
  n1 constant text := $t$    -- vsat_grid_exam_date: the start of the student's booked VSAT date (the same date the VSAT column names)
    when 'exam_date'              then '(select d.start_at from public.vsat_exam_dates d where d.id = am.exam_date_id)'
$t$;
  a2 constant text := $t$      ('vsat',                       'Exam',        'text',   16),
$t$;
  n2 constant text := $t$      -- vsat_grid_exam_date: the booked VSAT's date and start time (vsat_exam_dates.start_at), next to the VSAT column
      ('exam_date',                  'Exam',        'ts',    114),
$t$;
  a3 constant text := $t$, d.label vsat,$t$;
  n3 constant text := $t$, d.label vsat, d.start_at exam_start,$t$;
  a4 constant text := $t$'vsat', pj.vsat,$t$;
  n4 constant text := $t$'vsat', pj.vsat, 'exam_date', pj.exam_start,$t$;
begin
  -- 1. filter expression
  def := pg_get_functiondef('public.vsat__grid_virt_expr(text)'::regprocedure);
  if position('''exam_date''' in def) > 0 then raise exception '0200: vsat__grid_virt_expr already has exam_date'; end if;
  if (length(def) - length(replace(def, a1, ''))) / length(a1) <> 1 then raise exception '0200: vsat__grid_virt_expr anchor not found exactly once'; end if;
  execute replace(def, a1, a1 || n1);

  -- 2. catalogue
  def := pg_get_functiondef('public.vsat__grid_catalog()'::regprocedure);
  if position('''exam_date''' in def) > 0 then raise exception '0200: vsat__grid_catalog already has exam_date'; end if;
  if (length(def) - length(replace(def, a2, ''))) / length(a2) <> 1 then raise exception '0200: vsat__grid_catalog anchor not found exactly once'; end if;
  execute replace(def, a2, a2 || n2);

  -- 3. the grid rows
  def := pg_get_functiondef('public.vsat__grid(jsonb, integer, boolean, boolean)'::regprocedure);
  if position('d.start_at exam_start' in def) > 0 then raise exception '0200: vsat__grid already has exam_date'; end if;
  if (length(def) - length(replace(def, a3, ''))) / length(a3) <> 1 then raise exception '0200: vsat__grid row anchor not found exactly once'; end if;
  if (length(def) - length(replace(def, a4, ''))) / length(a4) <> 1 then raise exception '0200: vsat__grid column anchor not found exactly once'; end if;
  execute replace(replace(def, a3, n3), a4, n4);
end $mig$;

-- grants (unchanged; private helpers, no browser role)
revoke all on function public.vsat__grid_virt_expr(text) from public, anon, authenticated;
revoke all on function public.vsat__grid_catalog() from public, anon, authenticated;
revoke all on function public.vsat__grid(jsonb, integer, boolean, boolean) from public, anon, authenticated;
