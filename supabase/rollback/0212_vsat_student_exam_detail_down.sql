-- Rollback of 0212: removes the drawer's exam-detail function. The drawer then shows "—" for "Time taken" and the
-- section marks without their maximums (it falls back to the marks vsat_student already returns).
-- The index vsat_exam_results_app_idx is left on purpose: on staging it belongs to 0172; elsewhere it only speeds reads.
drop function if exists public.vsat_student_exam_detail(text);
