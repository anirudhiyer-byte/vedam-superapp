-- paid_lead_stage · STAGING ONLY. Rolls itself back; one row per test (test | pass | detail).
-- 1) the conditional update /api/vsat/application now sends  2) scripts/vsat/paid-lead-stage-fix.sql and its rollback.
-- Fake data only: ZZPLS / zzpls-*@example.invalid. The two functions are copied from the script: keep them the same.

create or replace function pg_temp.paid_stage_fix(p_expect int, p_dry boolean default true)
returns jsonb language plpgsql as $$
declare n int;
begin
  update public.lead_manager l set lead_stage = 'applicant_paid'
   where l.lead_stage = 'applicant_unpaid'
     and exists (select 1 from public.vsat_payments p where p.lead_id = l.lead_id);
  get diagnostics n = row_count;
  if n <> p_expect then raise exception 'STOP: % rows match, % expected. Nothing changed.', n, p_expect; end if;
  if p_dry then raise exception 'ZDRY0 dry run ok: % rows would change. Nothing changed.', n; end if;
  return jsonb_build_object('changed', n, 'tag', now()::text);
end $$;

-- puts back only the rows that run changed (audit_log has them, stamped with the tag) and that nobody moved since
create or replace function pg_temp.paid_stage_rollback(p_tag timestamptz, p_expect int, p_dry boolean default true)
returns jsonb language plpgsql as $$
declare n int;
begin
  update public.lead_manager l set lead_stage = 'applicant_unpaid'
   where l.lead_stage = 'applicant_paid'
     and l.lead_id in (select (a.new_data->>'lead_id')::uuid from public.audit_log a
                        where a.created_at = p_tag and a.table_name = 'lead_manager' and a.action = 'UPDATE'
                          and a.old_data->>'lead_stage' = 'applicant_unpaid' and a.new_data->>'lead_stage' = 'applicant_paid');
  get diagnostics n = row_count;
  if n <> p_expect then raise exception 'STOP: % rows to put back, % expected. Nothing changed.', n, p_expect; end if;
  if p_dry then raise exception 'ZDRY0 dry run ok: % rows would go back. Nothing changed.', n; end if;
  return jsonb_build_object('put_back', n);
end $$;


create or replace function pg_temp.run_paid_stage_tests()
returns table (test text, pass boolean, detail text) language plpgsql as $$
declare
  tn text[] := '{}'; tp boolean[] := '{}'; td text[] := '{}';
  u uuid[] := '{}'; id uuid; k text; r jsonb; s text; base int; i int;
  stages text[] := array['applicant_unpaid', 'applicant_unpaid', 'applicant_paid', 'enrolled', 'lead'];
  paid boolean[] := array[true, false, true, true, false];
begin
  begin
    if coalesce((select value from public.app_flags where key = 'environment'), '') <> 'staging' then raise exception 'not staging'; end if;
    select count(*) into base from public.lead_manager l join public.vsat_payments p using (lead_id) where l.lead_stage = 'applicant_unpaid';
    for i in 1..5 loop
      id := gen_random_uuid(); u := u || id;
      insert into auth.users (id, email, aud, role, email_confirmed_at, raw_user_meta_data)
        values (id, 'zzpls-' || i || '@example.invalid', 'authenticated', 'authenticated', now(), '{}'::jsonb);
      insert into public.profiles (id, email, full_name) values (id, 'zzpls-' || i || '@example.invalid', 'ZZPLS ' || i) on conflict on constraint profiles_pkey do nothing;
      insert into public.lead_manager (lead_id, registered_name, registered_email, lead_stage)
        values (id, 'ZZPLS ' || i, 'zzpls-' || i || '@example.invalid', stages[i]::public.vm_lead_stage)
        on conflict (lead_id) do update set lead_stage = excluded.lead_stage;
      if paid[i] then insert into public.vsat_payments (lead_id, paid_at, payment_ref, provider, amount, currency) values (id, now(), 'ZZPLS-' || i, 'partner', 250, 'INR'); end if;
      update public.lead_manager set lead_stage = stages[i]::public.vm_lead_stage where lead_id = id;
    end loop;

    -- 1) the route's update: only a lead that has not moved on changes
    for i in 1..5 loop
      update public.lead_manager set lead_stage = 'applicant_unpaid' where lead_id = u[i] and lead_stage = 'lead';
    end loop;
    select string_agg(l.lead_stage::text, ',' order by array_position(u, l.lead_id)) into s from public.lead_manager l where l.lead_id = any(u);
    tn := tn || text 'route update: paid and enrolled stay, only the plain lead becomes unpaid'; td := td || s;
    tp := tp || (s = 'applicant_unpaid,applicant_unpaid,applicant_paid,enrolled,applicant_unpaid');

    -- 2) the data fix
    begin perform pg_temp.paid_stage_fix(base + 99, false); k := 'no error'; exception when others then k := sqlerrm; end;
    tn := tn || text 'fix stops when the count is not the expected one'; td := td || k; tp := tp || (k like 'STOP:%');
    begin perform pg_temp.paid_stage_fix(base + 1, true); k := 'no error'; exception when others then k := sqlerrm; end;
    tn := tn || text 'dry run says ZDRY0'; td := td || k; tp := tp || (k like 'ZDRY0%');
    tn := tn || text 'nothing changed by the stop or the dry run'; td := td || (select lead_stage::text from public.lead_manager where lead_id = u[1]);
    tp := tp || ((select lead_stage from public.lead_manager where lead_id = u[1]) = 'applicant_unpaid');
    r := pg_temp.paid_stage_fix(base + 1, false);
    tn := tn || text 'apply changes the paid one'; td := td || r::text; tp := tp || ((select lead_stage from public.lead_manager where lead_id = u[1]) = 'applicant_paid');
    tn := tn || text 'an unpaid student stays applicant_unpaid'; td := td || text '-'; tp := tp || ((select lead_stage from public.lead_manager where lead_id = u[2]) = 'applicant_unpaid');
    tn := tn || text 'enrolled stays enrolled'; td := td || text '-'; tp := tp || ((select lead_stage from public.lead_manager where lead_id = u[4]) = 'enrolled');
    tn := tn || text 'no paid lead says unpaid any more'; td := td || text '-';
    tp := tp || (not exists (select 1 from public.lead_manager l join public.vsat_payments p using (lead_id) where l.lead_stage = 'applicant_unpaid'));
    begin perform pg_temp.paid_stage_fix(0, false); k := 'ok'; exception when others then k := sqlerrm; end;
    tn := tn || text 'running it again changes nothing'; td := td || k; tp := tp || (k = 'ok');
    tn := tn || text 'payments are untouched'; td := td || text '-'; tp := tp || ((select count(*) from public.vsat_payments where payment_ref like 'ZZPLS-%') = 3);

    -- 3) rollback by the tag (the test reads the audit rows of this same transaction)
    begin perform pg_temp.paid_stage_rollback((r->>'tag')::timestamptz - interval '1 day', 1, false); k := 'no error'; exception when others then k := sqlerrm; end;
    tn := tn || text 'rollback with a wrong tag stops'; td := td || k; tp := tp || (k like 'STOP:%');
    r := pg_temp.paid_stage_rollback((r->>'tag')::timestamptz, base + 1, false);
    tn := tn || text 'rollback puts back exactly the changed rows'; td := td || r::text;
    tp := tp || ((select lead_stage from public.lead_manager where lead_id = u[1]) = 'applicant_unpaid' and (select lead_stage from public.lead_manager where lead_id = u[3]) = 'applicant_paid');
    raise exception using errcode = 'ZDONE';
  exception when sqlstate 'ZDONE' then null;
  end;
  return query select * from unnest(tn, tp, td);
end $$;

select test, pass, detail from pg_temp.run_paid_stage_tests();
