-- Rollback of 0200: takes the exam_date lines out of the three grid functions again (each function otherwise stays exactly
-- as it is). Every line must be there exactly once, otherwise it stops with an error and changes nothing. Grants unchanged.

do $mig$
declare
  def text;
  n1 constant text := $t$    -- vsat_grid_exam_date: the start of the student's booked VSAT date (the same date the VSAT column names)
    when 'exam_date'              then '(select d.start_at from public.vsat_exam_dates d where d.id = am.exam_date_id)'
$t$;
  n2 constant text := $t$      -- vsat_grid_exam_date: the booked VSAT's date and start time (vsat_exam_dates.start_at), next to the VSAT column
      ('exam_date',                  'Exam',        'ts',    114),
$t$;
  a3 constant text := $t$, d.label vsat,$t$;
  n3 constant text := $t$, d.label vsat, d.start_at exam_start,$t$;
  a4 constant text := $t$'vsat', pj.vsat,$t$;
  n4 constant text := $t$'vsat', pj.vsat, 'exam_date', pj.exam_start,$t$;
begin
  def := pg_get_functiondef('public.vsat__grid_virt_expr(text)'::regprocedure);
  if (length(def) - length(replace(def, n1, ''))) / length(n1) <> 1 then raise exception '0200 down: vsat__grid_virt_expr lines not found exactly once'; end if;
  execute replace(def, n1, '');

  def := pg_get_functiondef('public.vsat__grid_catalog()'::regprocedure);
  if (length(def) - length(replace(def, n2, ''))) / length(n2) <> 1 then raise exception '0200 down: vsat__grid_catalog lines not found exactly once'; end if;
  execute replace(def, n2, '');

  def := pg_get_functiondef('public.vsat__grid(jsonb, integer, boolean, boolean)'::regprocedure);
  if (length(def) - length(replace(def, n3, ''))) / length(n3) <> 1 then raise exception '0200 down: vsat__grid row lines not found exactly once'; end if;
  if (length(def) - length(replace(def, n4, ''))) / length(n4) <> 1 then raise exception '0200 down: vsat__grid column lines not found exactly once'; end if;
  execute replace(replace(def, n3, a3), n4, a4);
end $mig$;

revoke all on function public.vsat__grid_virt_expr(text) from public, anon, authenticated;
revoke all on function public.vsat__grid_catalog() from public, anon, authenticated;
revoke all on function public.vsat__grid(jsonb, integer, boolean, boolean) from public, anon, authenticated;
