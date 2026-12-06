-- EZ POS - Gap pass - 0032: automatic late fees on overdue installments, and the scheduled jobs.
-- Applies on top of 0031. Nothing is hard-coded: the late fee stays off until the owner saves the type, rate, grace days and
-- cap (Settings > Installments > Late fee). The jobs call the existing functions, so no rule is written twice.

-- ---------------------------------------------------------------- late fee settings (business settings, owner decides)
--   late_fee_enabled       true / false (default false)
--   late_fee_type          flat | percent     flat = a fixed amount per charge; percent = percent of the unpaid installment
--   late_fee_rate          the amount or the percent
--   late_fee_grace_days    days after the due date before the first fee (0 = the day after)
--   late_fee_period        once | weekly | monthly    how often a fee repeats while the installment stays unpaid
--   late_fee_cap           most that can be charged on one installment (money), empty = no cap
--   late_fee_cap_percent   most that can be charged on one installment as a percent of its amount, empty = no cap
-- When both caps are set the lower one applies.
-- Payload: the keys above.
create or replace function public.save_late_fee_settings(p jsonb) returns void
language plpgsql security definer set search_path = public as $$
declare v_biz uuid; v_on boolean := coalesce((p->>'late_fee_enabled')::boolean, false); v_type text := nullif(p->>'late_fee_type', '');
        v_rate numeric := nullif(p->>'late_fee_rate', '')::numeric; v_grace integer := coalesce(nullif(p->>'late_fee_grace_days', '')::integer, 0);
        v_per text := coalesce(nullif(p->>'late_fee_period', ''), 'once'); v_cap numeric := nullif(p->>'late_fee_cap', '')::numeric;
        v_capp numeric := nullif(p->>'late_fee_cap_percent', '')::numeric;
begin
  v_biz := app.require_perm('settings.manage');
  if v_on then
    if v_type is null or v_type not in ('flat', 'percent') then raise exception 'Choose flat amount or percent.'; end if;
    if v_rate is null or v_rate <= 0 then raise exception 'Enter the late fee rate.'; end if;
    if v_type = 'percent' and v_rate > 100 then raise exception 'A percent rate cannot be more than 100.'; end if;
  end if;
  if v_grace < 0 or v_grace > 365 then raise exception 'Grace days must be between 0 and 365.'; end if;
  if v_per not in ('once', 'weekly', 'monthly') then raise exception 'Unknown repeat period.'; end if;
  if v_cap is not null and v_cap <= 0 then raise exception 'The cap must be more than zero, or empty for no cap.'; end if;
  if v_capp is not null and (v_capp <= 0 or v_capp > 100) then raise exception 'The percent cap must be between 0 and 100, or empty.'; end if;
  update businesses set settings = settings || jsonb_build_object(
    'late_fee_enabled', v_on, 'late_fee_type', v_type, 'late_fee_rate', v_rate, 'late_fee_grace_days', v_grace,
    'late_fee_period', v_per, 'late_fee_cap', v_cap, 'late_fee_cap_percent', v_capp)
  where id = v_biz;
  perform app.log(v_biz, 'settings.late_fee', 'business', v_biz, p);
end $$;

-- ---------------------------------------------------------------- tables
alter table public.customer_ledger drop constraint if exists customer_ledger_entry_type_check;
alter table public.customer_ledger add constraint customer_ledger_entry_type_check
  check (entry_type in ('opening','sale','payment','return','refund','void','adjustment','finance_charge','late_fee'));
alter table public.installment_plans add column if not exists late_fee_exempt boolean not null default false;

create table if not exists public.installment_late_fees (
  id uuid primary key default gen_random_uuid(),
  business_id uuid not null references public.businesses(id) on delete cascade,
  branch_id uuid references public.branches(id) on delete set null,
  plan_id uuid not null references public.installment_plans(id) on delete cascade,
  item_id uuid not null references public.installment_items(id) on delete cascade,
  customer_id uuid not null references public.customers(id) on delete cascade,
  period_no integer not null check (period_no >= 1),
  charged_on date not null,
  base_amount numeric(14,2) not null,
  amount numeric(14,2) not null check (amount >= 0),
  paid_amount numeric(14,2) not null default 0 check (paid_amount >= 0),
  status text not null default 'open' check (status in ('open', 'paid', 'waived')),
  rule_snapshot jsonb,
  waive_reason text,
  waived_by uuid,
  waived_at timestamptz,
  created_at timestamptz not null default now(),
  unique (item_id, period_no)
);
create index if not exists late_fees_plan on public.installment_late_fees(plan_id);
create index if not exists late_fees_biz on public.installment_late_fees(business_id, status, charged_on desc);

create table if not exists public.late_fee_payments (
  id uuid primary key default gen_random_uuid(),
  business_id uuid not null references public.businesses(id) on delete cascade,
  branch_id uuid references public.branches(id) on delete set null,
  plan_id uuid references public.installment_plans(id) on delete set null,
  customer_id uuid not null references public.customers(id) on delete cascade,
  receipt_no text not null,
  amount numeric(14,2) not null check (amount > 0),
  account_id uuid not null references public.payment_accounts(id),
  payment_date timestamptz not null default now(),
  reference text,
  note text,
  client_ref uuid,
  created_by uuid,
  unique (business_id, receipt_no)
);
create unique index if not exists late_fee_payments_ref on public.late_fee_payments(business_id, client_ref) where client_ref is not null;

alter table public.installment_late_fees enable row level security;
alter table public.late_fee_payments enable row level security;
drop policy if exists late_fees_sel on public.installment_late_fees;
create policy late_fees_sel on public.installment_late_fees for select to authenticated
  using (business_id = app.current_business_id() and (app.has_perm('latefees.view') or app.has_perm('installments.view')) and app.branch_ok(branch_id));
drop policy if exists late_fee_payments_sel on public.late_fee_payments;
create policy late_fee_payments_sel on public.late_fee_payments for select to authenticated
  using (business_id = app.current_business_id() and (app.has_perm('latefees.view') or app.has_perm('installments.view')) and app.branch_ok(branch_id));

create or replace view public.installment_late_fees_view with (security_invoker = true) as
select f.*, pl.plan_no, c.name as customer_name, c.phone as customer_phone, i.seq as installment_no, i.due_date,
       (f.amount - f.paid_amount) as remaining
from public.installment_late_fees f
join public.installment_plans pl on pl.id = f.plan_id
join public.installment_items i on i.id = f.item_id
join public.customers c on c.id = f.customer_id;

-- ---------------------------------------------------------------- accrual
-- Charges every fee that has come due for one business as of p_today. Safe to run any number of times: a fee for an
-- installment and period is written once. Returns how many fees were added.
create or replace function app.accrue_late_fees(p_biz uuid, p_today date default null) returns integer
language plpgsql security definer set search_path = public as $$
declare
  s jsonb; v_today date; it record; v_type text; v_rate numeric; v_grace integer; v_per text; v_cap numeric; v_capp numeric; v_days integer;
  v_periods integer; v_k integer; v_unpaid numeric; v_amt numeric; v_charged numeric; v_cap_left numeric; v_n integer := 0; v_id uuid;
begin
  select settings into s from businesses where id = p_biz;
  if not coalesce((s->>'late_fee_enabled')::boolean, false) then return 0; end if;
  v_today := coalesce(p_today, app.today(p_biz));
  v_type := s->>'late_fee_type'; v_rate := (s->>'late_fee_rate')::numeric; v_grace := coalesce((s->>'late_fee_grace_days')::integer, 0);
  v_per := coalesce(s->>'late_fee_period', 'once'); v_cap := nullif(s->>'late_fee_cap', '')::numeric; v_capp := nullif(s->>'late_fee_cap_percent', '')::numeric;
  if v_type is null or v_rate is null or v_rate <= 0 then return 0; end if;

  for it in
    select i.*, pl.customer_id, pl.branch_id from installment_items i join installment_plans pl on pl.id = i.plan_id
    where i.business_id = p_biz and i.status in ('pending', 'partial') and pl.status = 'active' and not pl.late_fee_exempt
      and v_today - i.due_date > v_grace
    order by i.due_date for update of i
  loop
    v_days := v_today - it.due_date - v_grace;                     -- 1 on the first day a fee is due
    v_periods := case v_per when 'weekly' then 1 + (v_days - 1) / 7 when 'monthly' then 1 + (v_days - 1) / 30 else 1 end;
    for v_k in 1..v_periods loop
      continue when exists (select 1 from installment_late_fees where item_id = it.id and period_no = v_k);
      v_unpaid := it.amount - it.paid_amount;
      v_amt := case v_type when 'flat' then v_rate else round(v_unpaid * v_rate / 100, 2) end;
      select coalesce(sum(amount), 0) into v_charged from installment_late_fees where item_id = it.id and status <> 'waived';
      v_cap_left := least(coalesce(v_cap, 1e12), coalesce(round(it.amount * v_capp / 100, 2), 1e12)) - v_charged;
      v_amt := least(v_amt, greatest(v_cap_left, 0));
      continue when v_amt <= 0;
      insert into installment_late_fees(business_id, branch_id, plan_id, item_id, customer_id, period_no, charged_on, base_amount, amount, rule_snapshot)
      values (p_biz, it.branch_id, it.plan_id, it.id, it.customer_id, v_k, v_today, v_unpaid, v_amt,
              jsonb_build_object('type', v_type, 'rate', v_rate, 'grace_days', v_grace, 'period', v_per, 'cap', v_cap, 'cap_percent', v_capp))
      returning id into v_id;
      perform app.cust_ledger(p_biz, it.customer_id, 'late_fee', 'Late fee, installment ' || it.seq, v_amt, 0, 'late_fee', v_id, null);
      v_n := v_n + 1;
    end loop;
  end loop;
  return v_n;
end $$;

-- A person with installment rights can run it for their own business (it is also done by the daily job).
create or replace function public.run_late_fees() returns integer
language plpgsql security definer set search_path = public as $$
declare v_biz uuid;
begin
  v_biz := app.require_perm('installments.manage');
  return app.accrue_late_fees(v_biz, null);
end $$;

-- Exempt (or include again) one plan.
create or replace function public.set_plan_late_fee_exempt(p_plan uuid, p_exempt boolean) returns void
language plpgsql security definer set search_path = public as $$
declare v_biz uuid;
begin
  v_biz := app.require_perm('latefees.manage');
  update installment_plans set late_fee_exempt = coalesce(p_exempt, false) where id = p_plan and business_id = v_biz;
  if not found then raise exception 'Installment plan not found.'; end if;
  perform app.log(v_biz, 'latefee.exempt', 'installment_plan', p_plan, jsonb_build_object('exempt', p_exempt));
end $$;

-- Waive what is still unpaid on a fee. A part already paid stays as it is. The customer account gets the matching credit.
create or replace function public.waive_late_fee(p_id uuid, p_reason text) returns void
language plpgsql security definer set search_path = public as $$
declare v_biz uuid; f record; v_left numeric;
begin
  v_biz := app.require_perm('latefees.manage');
  if nullif(btrim(coalesce(p_reason, '')), '') is null then raise exception 'A reason is required to waive a fee.'; end if;
  select * into f from installment_late_fees where id = p_id and business_id = v_biz and app.branch_ok(branch_id) for update;
  if not found then raise exception 'Late fee not found.'; end if;
  if f.status <> 'open' then raise exception 'This fee is already %.', f.status; end if;
  v_left := f.amount - f.paid_amount;
  update installment_late_fees set amount = f.paid_amount, status = case when f.paid_amount > 0 then 'paid' else 'waived' end,
         waive_reason = btrim(p_reason), waived_by = auth.uid(), waived_at = now() where id = p_id;
  perform app.cust_ledger(v_biz, f.customer_id, 'adjustment', 'Late fee waived: ' || btrim(p_reason), 0, v_left, 'late_fee', p_id, null);
  perform app.log(v_biz, 'latefee.waive', 'late_fee', p_id, jsonb_build_object('waived', v_left, 'reason', p_reason));
end $$;

-- Payload: {plan_id | customer_id, amount, account_id, fee_ids?, reference?, note?, client_ref?}  Oldest fees first.
create or replace function public.collect_late_fee(p jsonb) returns jsonb
language plpgsql security definer set search_path = public as $$
declare
  v_biz uuid; v_ref uuid := nullif(p->>'client_ref', '')::uuid; ex record; v_plan uuid := nullif(p->>'plan_id', '')::uuid; v_cust uuid := nullif(p->>'customer_id', '')::uuid;
  v_amt numeric := round(coalesce(nullif(p->>'amount', '')::numeric, 0), 2); v_acc uuid := nullif(p->>'account_id', '')::uuid; f record;
  v_ids uuid[]; v_left numeric; v_take numeric; v_done numeric := 0; v_id uuid; v_no text; v_branch uuid; v_open numeric;
begin
  v_biz := app.require_perm('installments.collect');
  if v_ref is not null then
    select id, receipt_no, amount into ex from late_fee_payments where business_id = v_biz and client_ref = v_ref;
    if found then return jsonb_build_object('id', ex.id, 'receipt_no', ex.receipt_no, 'amount', ex.amount, 'duplicate', true); end if;
  end if;
  if v_amt <= 0 then raise exception 'Enter an amount greater than zero.'; end if;
  perform app.check_account(v_biz, v_acc);
  if v_plan is not null then select customer_id into v_cust from installment_plans where id = v_plan and business_id = v_biz; end if;
  if v_cust is null then raise exception 'Choose the installment plan or customer.'; end if;
  v_ids := case when jsonb_typeof(p->'fee_ids') = 'array' and jsonb_array_length(p->'fee_ids') > 0 then array(select jsonb_array_elements_text(p->'fee_ids')::uuid) end;
  select coalesce(sum(amount - paid_amount), 0) into v_open from installment_late_fees
  where business_id = v_biz and customer_id = v_cust and status = 'open' and (v_plan is null or plan_id = v_plan) and (v_ids is null or id = any (v_ids));
  if v_open <= 0 then raise exception 'There is no late fee to collect.'; end if;
  if v_amt > v_open + 0.004 then raise exception 'The late fee due is only %.', v_open; end if;
  v_branch := app.resolve_branch(v_biz, null);
  v_no := app.doc_no(v_biz, 'late_fee_receipt', 'LFR');
  insert into late_fee_payments(business_id, branch_id, plan_id, customer_id, receipt_no, amount, account_id, reference, note, client_ref, created_by)
  values (v_biz, v_branch, v_plan, v_cust, v_no, v_amt, v_acc, nullif(p->>'reference', ''), nullif(p->>'note', ''), v_ref, auth.uid()) returning id into v_id;
  v_left := v_amt;
  for f in select * from installment_late_fees where business_id = v_biz and customer_id = v_cust and status = 'open'
             and (v_plan is null or plan_id = v_plan) and (v_ids is null or id = any (v_ids)) order by charged_on, period_no for update loop
    exit when v_left <= 0;
    v_take := least(f.amount - f.paid_amount, v_left);
    update installment_late_fees set paid_amount = paid_amount + v_take, status = case when paid_amount + v_take >= amount - 0.004 then 'paid' else 'open' end where id = f.id;
    v_left := v_left - v_take; v_done := v_done + v_take;
  end loop;
  perform app.cust_ledger(v_biz, v_cust, 'payment', 'Late fee receipt ' || v_no, 0, v_amt, 'late_fee_payment', v_id, v_no);
  perform app.acct_txn(v_biz, v_branch, v_acc, 'in', v_amt, 'late_fee_payment', v_id, 'Late fee ' || v_no, now());
  perform app.log(v_biz, 'latefee.collect', 'late_fee_payment', v_id, jsonb_build_object('receipt_no', v_no, 'amount', v_amt));
  return jsonb_build_object('id', v_id, 'receipt_no', v_no, 'amount', v_amt, 'duplicate', false);
end $$;

-- What the plan screen shows: open fees and the total due.
create or replace function public.plan_late_fees(p_plan uuid) returns jsonb
language plpgsql stable security definer set search_path = public as $$
declare v_biz uuid := app.current_business_id();
begin
  if v_biz is null or not (app.has_perm('latefees.view') or app.has_perm('installments.view')) then raise exception 'You do not have permission for this action.'; end if;
  return jsonb_build_object(
    'open', coalesce((select sum(amount - paid_amount) from installment_late_fees where plan_id = p_plan and business_id = v_biz and status = 'open'), 0),
    'charged', coalesce((select sum(amount) from installment_late_fees where plan_id = p_plan and business_id = v_biz), 0),
    'exempt', coalesce((select late_fee_exempt from installment_plans where id = p_plan and business_id = v_biz), false),
    'fees', coalesce((select jsonb_agg(jsonb_build_object('id', f.id, 'installment_no', f.installment_no, 'due_date', f.due_date, 'charged_on', f.charged_on,
        'period_no', f.period_no, 'amount', f.amount, 'paid', f.paid_amount, 'status', f.status, 'reason', f.waive_reason) order by f.charged_on, f.period_no)
        from installment_late_fees_view f where f.plan_id = p_plan and f.business_id = v_biz), '[]'::jsonb));
end $$;

-- Report. Late fee income is shown here and is not part of the profit and loss statement of Phase 3.
create or replace function public.late_fee_report(p_from date default null, p_to date default null) returns jsonb
language plpgsql stable security definer set search_path = public as $$
declare v_biz uuid := app.current_business_id(); v_tz text;
begin
  if v_biz is null or not (app.has_perm('latefees.view') or app.has_perm('reports.view')) then raise exception 'You do not have permission for this action.'; end if;
  v_tz := app.tz(v_biz);
  return jsonb_build_object(
    'charged', coalesce((select sum(amount) from installment_late_fees
                         where business_id = v_biz and app.branch_ok(branch_id) and (p_from is null or charged_on >= p_from) and (p_to is null or charged_on <= p_to)), 0),
    'collected', coalesce((select sum(amount) from late_fee_payments where business_id = v_biz and app.branch_ok(branch_id)
                           and (p_from is null or (payment_date at time zone v_tz)::date >= p_from) and (p_to is null or (payment_date at time zone v_tz)::date <= p_to)), 0),
    'waived', coalesce((select sum(l.credit) from customer_ledger l where l.business_id = v_biz and l.reference_type = 'late_fee' and l.entry_type = 'adjustment'
                        and (p_from is null or (l.entry_date at time zone v_tz)::date >= p_from) and (p_to is null or (l.entry_date at time zone v_tz)::date <= p_to)), 0),
    'open', coalesce((select sum(amount - paid_amount) from installment_late_fees where business_id = v_biz and status = 'open' and app.branch_ok(branch_id)), 0),
    'by_customer', coalesce((select jsonb_agg(x order by x->>'open' desc) from (
        select jsonb_build_object('customer_id', customer_id, 'customer_name', customer_name, 'charged', sum(amount), 'paid', sum(paid_amount), 'open', sum(amount - paid_amount)) as x
        from installment_late_fees_view where business_id = v_biz and app.branch_ok(branch_id)
          and (p_from is null or charged_on >= p_from) and (p_to is null or charged_on <= p_to) group by customer_id, customer_name) t), '[]'::jsonb));
end $$;

-- ---------------------------------------------------------------- scheduled jobs
create table if not exists public.scheduled_job_log (
  id bigint generated always as identity primary key,
  business_id uuid not null references public.businesses(id) on delete cascade,
  job text not null,
  ran_at timestamptz not null default now(),
  ok boolean not null,
  message text
);
create index if not exists scheduled_job_log_biz on public.scheduled_job_log(business_id, ran_at desc);
alter table public.scheduled_job_log enable row level security;
drop policy if exists scheduled_job_log_sel on public.scheduled_job_log;
create policy scheduled_job_log_sel on public.scheduled_job_log for select to authenticated
  using (business_id = app.current_business_id() and app.has_perm('settings.manage'));

-- Runs the existing per-person functions as the business owner for the length of one transaction.
create or replace function app.run_as_owner(p_biz uuid, p_job text) returns text
language plpgsql security definer set search_path = public as $$
declare v_owner uuid; v_prev text := coalesce(current_setting('request.jwt.claim.sub', true), ''); v_prev_c text := coalesce(current_setting('request.jwt.claims', true), ''); v_res text;
begin
  select user_id into v_owner from business_members where business_id = p_biz and role = 'owner' and is_active order by created_at limit 1;
  if v_owner is null then return 'no owner'; end if;
  perform set_config('request.jwt.claim.sub', v_owner::text, true);
  perform set_config('request.jwt.claims', jsonb_build_object('sub', v_owner, 'role', 'authenticated')::text, true);
  if p_job = 'recurring_expenses' then v_res := (public.run_recurring_expenses())::text;
  elsif p_job = 'alerts' then v_res := (public.refresh_alerts())::text;
  else raise exception 'Unknown job %', p_job; end if;
  perform set_config('request.jwt.claim.sub', v_prev, true);
  perform set_config('request.jwt.claims', v_prev_c, true);
  return v_res;
end $$;

create or replace function app.log_job(p_biz uuid, p_job text, p_ok boolean, p_msg text) returns void
language sql security definer set search_path = public as $$
  insert into scheduled_job_log(business_id, job, ok, message) values (p_biz, p_job, p_ok, left(p_msg, 500))
$$;

-- Each job runs on its own so one failure does not stop the others or the next business. Failures are logged.
create or replace function app.run_business_jobs(p_biz uuid, p_which text) returns void
language plpgsql security definer set search_path = public as $$
declare r text; n integer;
begin
  if p_which = 'hourly' then
    begin r := app.run_as_owner(p_biz, 'alerts'); perform app.log_job(p_biz, 'alerts', true, r);
    exception when others then perform app.log_job(p_biz, 'alerts', false, sqlerrm); end;
    return;
  end if;
  begin r := app.run_as_owner(p_biz, 'recurring_expenses'); perform app.log_job(p_biz, 'recurring_expenses', true, r);
  exception when others then perform app.log_job(p_biz, 'recurring_expenses', false, sqlerrm); end;
  begin n := app.accrue_late_fees(p_biz, null); perform app.log_job(p_biz, 'late_fees', true, n || ' fee(s) charged');
  exception when others then perform app.log_job(p_biz, 'late_fees', false, sqlerrm); end;
  begin n := app.expire_reservations(p_biz); perform app.log_job(p_biz, 'reservations', true, n || ' hold(s) ended');
  exception when others then perform app.log_job(p_biz, 'reservations', false, sqlerrm); end;
  begin perform app.daily_programs(p_biz); perform app.log_job(p_biz, 'loyalty_membership', true, 'done');
  exception when others then perform app.log_job(p_biz, 'loyalty_membership', false, sqlerrm); end;
  begin r := app.run_as_owner(p_biz, 'alerts'); perform app.log_job(p_biz, 'alerts', true, r);
  exception when others then perform app.log_job(p_biz, 'alerts', false, sqlerrm); end;
end $$;

-- for the scheduler: every business
create or replace function app.run_daily_all() returns integer
language plpgsql security definer set search_path = public as $$
declare b record; n integer := 0;
begin
  for b in select id from businesses loop perform app.run_business_jobs(b.id, 'daily'); n := n + 1; end loop;
  perform app.prune_job_log();
  return n;
end $$;
create or replace function app.run_hourly_all() returns integer
language plpgsql security definer set search_path = public as $$
declare b record; n integer := 0;
begin
  for b in select id from businesses loop perform app.run_business_jobs(b.id, 'hourly'); n := n + 1; end loop;
  return n;
end $$;
create or replace function app.prune_job_log() returns void
language sql security definer set search_path = public as $$
  delete from scheduled_job_log where ran_at < now() - interval '30 days'
$$;

-- Without pg_cron the owner or a manager can run the same daily jobs from Settings.
create or replace function public.run_scheduled_now() returns jsonb
language plpgsql security definer set search_path = public as $$
declare v_biz uuid;
begin
  v_biz := app.require_perm('settings.manage');
  perform app.run_business_jobs(v_biz, 'daily');
  return jsonb_build_object('ran', true, 'log', coalesce((select jsonb_agg(jsonb_build_object('job', job, 'ok', ok, 'message', message) order by id)
          from (select * from scheduled_job_log where business_id = v_biz order by id desc limit 6) x), '[]'::jsonb));
end $$;

create or replace function public.scheduler_status() returns jsonb
language plpgsql stable security definer set search_path = public as $$
declare v_biz uuid;
begin
  v_biz := app.require_perm('settings.manage');
  return jsonb_build_object(
    'pg_cron_installed', exists (select 1 from pg_extension where extname = 'pg_cron'),
    'last_daily', (select max(ran_at) from scheduled_job_log where business_id = v_biz and job = 'recurring_expenses'),
    'last_hourly', (select max(ran_at) from scheduled_job_log where business_id = v_biz and job = 'alerts'),
    'failures', coalesce((select jsonb_agg(jsonb_build_object('job', job, 'ran_at', ran_at, 'message', message) order by ran_at desc)
          from (select * from scheduled_job_log where business_id = v_biz and not ok order by ran_at desc limit 5) f), '[]'::jsonb));
end $$;

-- pg_cron (only when the extension is switched on): the daily jobs at 00:20 UTC (06:20 in Dhaka), alerts every hour.
-- The older 00:10 job of 0029 is replaced, because the daily jobs now include loyalty and membership upkeep.
do $$ begin
  if exists (select 1 from pg_extension where extname = 'pg_cron') then
    perform cron.unschedule(jobid) from cron.job where jobname = 'ezpos-daily-programs';
    perform cron.schedule('ezpos-daily-jobs', '20 0 * * *', 'select app.run_daily_all()');
    perform cron.schedule('ezpos-hourly-alerts', '5 * * * *', 'select app.run_hourly_all()');
  end if;
end $$;
