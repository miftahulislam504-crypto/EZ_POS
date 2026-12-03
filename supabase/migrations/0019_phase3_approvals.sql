-- EZ POS - Phase 3 - 0019: approval workflow (business rules 10), payment correction, notification helper.
--
-- How approvals work
--   1. The owner sets rules (Settings > Approvals): which actions need approval and above which amount.
--   2. A person who may not do the action alone (no approvals.decide permission) is stopped with APPROVAL_REQUIRED.
--      The app offers "Ask for approval": request_approval() records the request and tells the managers.
--   3. A manager approves or rejects (decide_approval). Approval is valid for one use, by the requester, for the same
--      record, up to the approved amount, for 24 hours (business setting approval_ttl_hours).
--   4. The requester repeats the action with the approval id. The function uses the approval up and, where the requester
--      lacks the permission itself, lets this one action through. Both people stay on record.
-- The Phase 1 and 2 functions are kept as they are, renamed into the app schema (name_raw). A function with the same
-- name sits in front of each and checks the approval first.

alter table public.customer_payments add column if not exists void_reason text;
alter table public.customer_payments add column if not exists voided_at timestamptz;
alter table public.customer_payments add column if not exists voided_by uuid;

-- ---------------------------------------------------------------- notification helper (rules and delivery in 0020)
create or replace function app.notify(
  p_biz uuid, p_branch uuid, p_event text, p_severity text, p_title text, p_body text,
  p_entity_type text, p_entity_id uuid, p_audience text, p_target uuid, p_dedupe text) returns void
language plpgsql security definer set search_path = public as $$
declare st record;
begin
  select enabled into st from notification_settings where business_id = p_biz and event_type = p_event;
  if found and not st.enabled then return; end if;
  insert into notifications(business_id, branch_id, event_type, severity, title, body, entity_type, entity_id, audience, target_user, dedupe_key)
  values (p_biz, p_branch, p_event, coalesce(p_severity, 'info'), p_title, p_body, p_entity_type, p_entity_id,
          coalesce(p_audience, 'managers'), p_target, p_dedupe)
  on conflict (business_id, dedupe_key) where dedupe_key is not null do nothing;
end $$;

-- ---------------------------------------------------------------- rules
-- Without a saved rule only payment corrections need approval (always). Everything else is off until the owner turns it on.
create or replace function app.approval_rule(p_biz uuid, p_type text) returns table(enabled boolean, threshold numeric)
language sql stable security definer set search_path = public as $$
  select coalesce(r.enabled, p_type = 'payment_correction'), case when r.business_id is null then 0 else coalesce(r.threshold, 0) end
  from (select 1) d left join approval_rules r on r.business_id = p_biz and r.action_type = p_type
$$;

-- Payload: {action_type, enabled, threshold?}   threshold: percent for sale_discount, money for the others, empty = always.
create or replace function public.save_approval_rule(p jsonb) returns void
language plpgsql security definer set search_path = public as $$
declare v_biz uuid; v_type text := p->>'action_type'; v_thr numeric := nullif(p->>'threshold', '')::numeric;
begin
  v_biz := app.require_perm('settings.manage');
  if v_type not in ('sale_discount', 'sale_void', 'sales_return', 'stock_adjustment', 'expense', 'payment_correction') then
    raise exception 'Unknown approval type.';
  end if;
  if v_thr is not null and v_thr < 0 then raise exception 'The limit cannot be negative.'; end if;
  if v_type = 'sale_discount' and v_thr is not null and v_thr > 100 then raise exception 'A discount limit is a percentage up to 100.'; end if;
  insert into approval_rules(business_id, action_type, enabled, threshold)
  values (v_biz, v_type, coalesce((p->>'enabled')::boolean, true), v_thr)
  on conflict (business_id, action_type) do update set enabled = excluded.enabled, threshold = excluded.threshold;
  perform app.log(v_biz, 'approval.rule', 'approval_rule', null, p);
end $$;

-- ---------------------------------------------------------------- the gate
-- Called first thing by every gated function. Returns quietly when no approval is needed.
create or replace function app.gate(p_type text, p_entity uuid, p_amount numeric, p_base_perm text, p_approval uuid, p_force boolean default false)
returns void language plpgsql security definer set search_path = public as $$
declare v_biz uuid := app.current_business_id(); rl record; v_decider boolean; v_base boolean; r record; v_ttl_needed boolean;
begin
  if v_biz is null then return; end if;
  if coalesce(current_setting('app.gate_inner', true), '') = p_type then return; end if;
  select * into rl from app.approval_rule(v_biz, p_type);
  if not rl.enabled and not p_force then return; end if;
  v_decider := app.has_perm('approvals.decide');
  v_base := app.has_perm(p_base_perm);
  if v_decider and v_base then return; end if;
  v_ttl_needed := (not v_base) or p_force or coalesce(p_amount, 0) >= coalesce(rl.threshold, 0);
  if not v_ttl_needed then return; end if;

  if p_approval is null then
    raise exception 'APPROVAL_REQUIRED|%|%|Manager approval is needed for this action.', p_type, round(coalesce(p_amount, 0), 2);
  end if;
  select * into r from approval_requests where id = p_approval and business_id = v_biz for update;
  if not found or r.action_type <> p_type then raise exception 'This approval does not match the action.'; end if;
  if r.requested_by is distinct from auth.uid() then raise exception 'This approval was given to someone else.'; end if;
  if r.status = 'pending' then raise exception 'This request is still waiting for a decision.'; end if;
  if r.status = 'rejected' then raise exception 'This request was rejected.'; end if;
  if r.status = 'used' then raise exception 'This approval has already been used.'; end if;
  if r.status <> 'approved' then raise exception 'This approval is no longer valid.'; end if;
  if r.expires_at < now() then raise exception 'This approval has expired. Ask again.'; end if;
  if r.entity_id is not null and p_entity is distinct from r.entity_id then raise exception 'This approval is for a different record.'; end if;
  if coalesce(p_amount, 0) > r.amount + 0.004 then raise exception 'The amount is more than what was approved.'; end if;

  update approval_requests set status = 'used', used_at = now() where id = r.id;
  perform app.log(v_biz, 'approval.used', 'approval', r.id,
                  jsonb_build_object('request_no', r.request_no, 'action', p_type, 'approved_by', r.decided_by, 'amount', p_amount));
  if not v_base then perform set_config('app.perm_override', p_base_perm, true); end if;
end $$;

-- ---------------------------------------------------------------- request, decide, cancel
-- Payload: {action_type, summary, amount?, reason?, entity_type?, entity_id?, branch_id?}
create or replace function public.request_approval(p jsonb) returns jsonb
language plpgsql security definer set search_path = public as $$
declare
  v_biz uuid := app.current_business_id(); v_type text := p->>'action_type'; v_id uuid; v_no text; v_ent uuid := nullif(p->>'entity_id', '')::uuid;
  v_amt numeric := round(coalesce((p->>'amount')::numeric, 0), 2); v_branch uuid; v_sum text := nullif(trim(coalesce(p->>'summary', '')), '');
  ex record; v_ttl integer;
begin
  if v_biz is null then raise exception 'You are not part of a business yet.'; end if;
  if v_type not in ('sale_discount', 'sale_void', 'sales_return', 'stock_adjustment', 'expense', 'payment_correction') then
    raise exception 'Unknown approval type.';
  end if;
  if v_sum is null then raise exception 'Describe what you need approved.'; end if;
  update approval_requests set status = 'expired' where business_id = v_biz and status in ('pending', 'approved') and expires_at < now();
  -- the same open request is returned instead of creating a second one
  select id, request_no, status into ex from approval_requests
  where business_id = v_biz and requested_by = auth.uid() and action_type = v_type and status in ('pending', 'approved')
    and entity_id is not distinct from v_ent and amount >= v_amt - 0.004 order by requested_at desc limit 1;
  if found then return jsonb_build_object('id', ex.id, 'request_no', ex.request_no, 'status', ex.status, 'duplicate', true); end if;

  v_branch := nullif(p->>'branch_id', '')::uuid;
  if v_branch is null then
    select branch_id into v_branch from business_members where user_id = auth.uid() and business_id = v_biz;
  end if;
  v_no := app.doc_no(v_biz, 'approval', 'APR');
  select coalesce(nullif(settings->>'approval_request_hours', '')::integer, 48) into v_ttl from businesses where id = v_biz;
  insert into approval_requests(business_id, branch_id, request_no, action_type, entity_type, entity_id, amount, summary, reason,
                                requested_by, expires_at)
  values (v_biz, v_branch, v_no, v_type, nullif(p->>'entity_type', ''), v_ent, v_amt, v_sum, nullif(trim(coalesce(p->>'reason', '')), ''),
          auth.uid(), now() + make_interval(hours => v_ttl))
  returning id into v_id;
  perform app.notify(v_biz, v_branch, 'approval_requested', 'warning', 'Approval needed: ' || v_sum,
                     (select full_name from business_members where user_id = auth.uid() and business_id = v_biz) || ' asked for approval (' || v_no || ').',
                     'approval', v_id, 'managers', null, null);
  perform app.log(v_biz, 'approval.request', 'approval', v_id, jsonb_build_object('request_no', v_no, 'action', v_type, 'amount', v_amt, 'summary', v_sum));
  return jsonb_build_object('id', v_id, 'request_no', v_no, 'status', 'pending', 'duplicate', false);
end $$;

create or replace function public.decide_approval(p_id uuid, p_approve boolean, p_note text default null) returns jsonb
language plpgsql security definer set search_path = public as $$
declare v_biz uuid; r record; v_ttl integer;
begin
  v_biz := app.require_perm('approvals.decide');
  select * into r from approval_requests where id = p_id and business_id = v_biz for update;
  if not found then raise exception 'Request not found.'; end if;
  if r.status <> 'pending' then raise exception 'This request is already %.', r.status; end if;
  if r.expires_at < now() then
    update approval_requests set status = 'expired' where id = r.id;
    raise exception 'This request has expired. Ask the person to send it again.';
  end if;
  if r.requested_by = auth.uid() and app.current_role() <> 'owner' then
    raise exception 'You cannot approve your own request.';
  end if;
  if not coalesce(p_approve, false) and nullif(trim(coalesce(p_note, '')), '') is null then
    raise exception 'Write a short reason for rejecting.';
  end if;
  select coalesce(nullif(settings->>'approval_ttl_hours', '')::integer, 24) into v_ttl from businesses where id = v_biz;
  update approval_requests set status = case when p_approve then 'approved' else 'rejected' end, decided_by = auth.uid(), decided_at = now(),
         decision_note = nullif(trim(coalesce(p_note, '')), ''),
         expires_at = case when p_approve then now() + make_interval(hours => v_ttl) else expires_at end
  where id = r.id;
  perform app.notify(v_biz, r.branch_id, 'approval_decided', case when p_approve then 'info' else 'warning' end,
                     case when p_approve then 'Approved: ' else 'Rejected: ' end || r.summary,
                     coalesce(nullif(trim(coalesce(p_note, '')), ''), r.request_no), 'approval', r.id, 'user', r.requested_by, null);
  perform app.log(v_biz, case when p_approve then 'approval.approve' else 'approval.reject' end, 'approval', r.id,
                  jsonb_build_object('request_no', r.request_no, 'action', r.action_type, 'amount', r.amount, 'note', p_note,
                                     'requested_by', r.requested_by));
  return jsonb_build_object('id', r.id, 'status', case when p_approve then 'approved' else 'rejected' end);
end $$;

create or replace function public.cancel_approval(p_id uuid) returns void
language plpgsql security definer set search_path = public as $$
declare v_biz uuid := app.current_business_id(); r record;
begin
  select * into r from approval_requests where id = p_id and business_id = v_biz and requested_by = auth.uid() for update;
  if not found then raise exception 'Request not found.'; end if;
  if r.status not in ('pending', 'approved') then raise exception 'This request is already %.', r.status; end if;
  update approval_requests set status = 'cancelled' where id = r.id;
  perform app.log(v_biz, 'approval.cancel', 'approval', r.id, jsonb_build_object('request_no', r.request_no));
end $$;

-- ---------------------------------------------------------------- gated functions
-- Sale void
alter function public.void_sale(uuid, text) set schema app;
alter function app.void_sale(uuid, text) rename to void_sale_raw;
create or replace function public.void_sale(p_sale uuid, p_reason text, p_approval uuid default null) returns void
language plpgsql security definer set search_path = public as $$
declare v_biz uuid; s record;
begin
  v_biz := app.current_business_id();
  select id, total, branch_id into s from sales where id = p_sale and business_id = v_biz;
  if not found or not app.branch_ok(s.branch_id) then raise exception 'Sale not found.'; end if;
  perform app.gate('sale_void', s.id, s.total, 'sales.void', p_approval);
  perform app.void_sale_raw(p_sale, p_reason);
end $$;

-- Sales return (the exchange wrapper below gates the return part of an exchange itself)
alter function public.create_sales_return(jsonb) set schema app;
alter function app.create_sales_return(jsonb) rename to create_sales_return_raw;
create or replace function public.create_sales_return(p jsonb) returns jsonb
language plpgsql security definer set search_path = public as $$
declare v_biz uuid; s record; v_amt numeric;
begin
  v_biz := app.current_business_id();
  select id, branch_id into s from sales where id = nullif(p->>'sale_id', '')::uuid and business_id = v_biz;
  if not found or not app.branch_ok(s.branch_id) then raise exception 'Sale not found.'; end if;
  select coalesce(sum(round(least(coalesce((i.value->>'quantity')::numeric, 0), si.quantity - si.returned_quantity) / si.quantity * si.line_total, 2)), 0)
    into v_amt
  from jsonb_array_elements(coalesce(p->'items', '[]'::jsonb)) as i(value)
  join sale_items si on si.id = nullif(i.value->>'sale_item_id', '')::uuid and si.sale_id = s.id;
  perform app.gate('sales_return', s.id, v_amt, 'returns.create', nullif(p->>'approval_id', '')::uuid);
  return app.create_sales_return_raw(p);
end $$;

-- Exchange: one approval covers the return part and the new sale
alter function public.create_exchange(jsonb) set schema app;
alter function app.create_exchange(jsonb) rename to create_exchange_raw;
create or replace function public.create_exchange(p jsonb) returns jsonb
language plpgsql security definer set search_path = public as $$
declare v_biz uuid; s record; v_amt numeric;
begin
  v_biz := app.current_business_id();
  select id, branch_id into s from sales where id = nullif(p->>'sale_id', '')::uuid and business_id = v_biz;
  if not found or not app.branch_ok(s.branch_id) then raise exception 'Sale not found.'; end if;
  select coalesce(sum(round(least(coalesce((i.value->>'quantity')::numeric, 0), si.quantity - si.returned_quantity) / si.quantity * si.line_total, 2)), 0)
    into v_amt
  from jsonb_array_elements(coalesce(p->'return_items', '[]'::jsonb)) as i(value)
  join sale_items si on si.id = nullif(i.value->>'sale_item_id', '')::uuid and si.sale_id = s.id;
  perform app.gate('sales_return', s.id, v_amt, 'returns.create', nullif(p->>'approval_id', '')::uuid);
  perform set_config('app.gate_inner', 'sales_return', true);
  return app.create_exchange_raw(p);
end $$;

-- Stock adjustment (opening stock is exempt). Product, branch and quantity are checked against the approval.
alter function public.adjust_stock(uuid, uuid, numeric, text, text, text[], text, date) set schema app;
alter function app.adjust_stock(uuid, uuid, numeric, text, text, text[], text, date) rename to adjust_stock_raw;
create or replace function public.adjust_stock(
  p_product uuid, p_branch uuid, p_qty numeric, p_kind text, p_note text,
  p_serials text[] default null, p_batch_no text default null, p_expiry date default null, p_approval uuid default null)
returns jsonb language plpgsql security definer set search_path = public as $$
declare v_biz uuid; v_cost numeric;
begin
  v_biz := app.current_business_id();
  if p_kind is distinct from 'opening' and p_qty > 0 then
    select avg_cost into v_cost from products where id = p_product and business_id = v_biz;
    if found then
      perform app.gate('stock_adjustment', p_product, round(p_qty * v_cost, 2), 'inventory.adjust', p_approval);
    end if;
  end if;
  return app.adjust_stock_raw(p_product, p_branch, p_qty, p_kind, p_note, p_serials, p_batch_no, p_expiry);
end $$;

-- Physical stock count: finishing a count is approved as a whole, by the value of the differences
alter function public.save_stock_count(jsonb) set schema app;
alter function app.save_stock_count(jsonb) rename to save_stock_count_raw;
create or replace function public.save_stock_count(p jsonb) returns jsonb
language plpgsql security definer set search_path = public as $$
declare v_biz uuid; v_id uuid := nullif(p->>'id', '')::uuid; v_branch uuid; v_amt numeric;
begin
  v_biz := app.current_business_id();
  if coalesce((p->>'finalize')::boolean, false) then
    if v_id is not null then
      select branch_id into v_branch from stock_counts where id = v_id and business_id = v_biz;
    else
      v_branch := app.resolve_branch(v_biz, nullif(p->>'branch_id', '')::uuid);
    end if;
    select coalesce(sum(abs(c.q - coalesce(sl.quantity, 0)) * pr.avg_cost), 0) into v_amt
    from (
      select (e.value->>'product_id')::uuid as pid, (e.value->>'counted_quantity')::numeric as q
      from jsonb_array_elements(coalesce(p->'items', '[]'::jsonb)) as e(value)
      union
      select i.product_id, i.counted_quantity from stock_count_items i
      where i.count_id = v_id and i.product_id not in (
        select (e.value->>'product_id')::uuid from jsonb_array_elements(coalesce(p->'items', '[]'::jsonb)) as e(value))
    ) c
    join products pr on pr.id = c.pid and pr.business_id = v_biz
    left join stock_levels sl on sl.product_id = c.pid and sl.branch_id = v_branch;
    perform app.gate('stock_adjustment', v_id, round(v_amt, 2), 'inventory.adjust', nullif(p->>'approval_id', '')::uuid);
    perform set_config('app.gate_inner', 'stock_adjustment', true);
  end if;
  return app.save_stock_count_raw(p);
end $$;

-- Expense
alter function public.create_expense(jsonb) set schema app;
alter function app.create_expense(jsonb) rename to create_expense_raw;
create or replace function public.create_expense(p jsonb) returns uuid
language plpgsql security definer set search_path = public as $$
declare v_amt numeric := round(coalesce(nullif(p->>'amount', '')::numeric, 0), 2); v_id uuid;
begin
  perform app.gate('expense', null, v_amt, 'expenses.create', nullif(p->>'approval_id', '')::uuid);
  v_id := app.create_expense_raw(p);
  update expenses set approval_id = nullif(p->>'approval_id', '')::uuid where id = v_id and nullif(p->>'approval_id', '') is not null;
  return v_id;
end $$;

-- Sale: a discount above the rule limit, or above the product's own limit, needs approval.
-- A price below the list price is not a discount here (it needs the discount permission as before).
alter function public.create_sale(jsonb) set schema app;
alter function app.create_sale(jsonb) rename to create_sale_raw;
create or replace function public.create_sale(p jsonb) returns jsonb
language plpgsql security definer set search_path = public as $$
declare
  v_biz uuid := app.current_business_id(); it record; pr record; v_qty numeric; v_price numeric; v_gross_line numeric; v_ld numeric;
  v_gross numeric := 0; v_disc numeric := 0; v_inv numeric; v_pct numeric := 0; v_over boolean := false;
begin
  if nullif(p->>'client_ref', '') is not null and exists (
       select 1 from sales where business_id = v_biz and client_ref = (p->>'client_ref')::uuid) then
    return app.create_sale_raw(p);
  end if;
  if v_biz is not null and jsonb_typeof(p->'items') = 'array' then
    for it in select e.value as j from jsonb_array_elements(p->'items') as e(value) loop
      select selling_price, max_discount_percent into pr from products where id = nullif(it.j->>'product_id', '')::uuid and business_id = v_biz;
      continue when not found;
      v_qty := coalesce((it.j->>'quantity')::numeric, 0);
      v_price := coalesce(nullif(it.j->>'unit_price', '')::numeric, pr.selling_price);
      v_gross_line := round(v_qty * v_price, 2);
      v_ld := least(greatest(coalesce(nullif(it.j->>'discount', '')::numeric, 0), 0), v_gross_line);
      v_gross := v_gross + v_gross_line;
      v_disc := v_disc + v_ld;
      if pr.max_discount_percent is not null and v_gross_line > 0 and v_ld / v_gross_line * 100 > pr.max_discount_percent + 0.0001 then
        v_over := true;
      end if;
    end loop;
    v_inv := least(greatest(coalesce(nullif(p->>'invoice_discount', '')::numeric, 0), 0), greatest(v_gross - v_disc, 0));
    v_pct := case when v_gross > 0 then (v_disc + v_inv) / v_gross * 100 else 0 end;
    if v_pct > 0 then
      perform app.gate('sale_discount', null, round(v_pct, 2), 'sales.discount', nullif(p->>'approval_id', '')::uuid, v_over);
    end if;
  end if;
  return app.create_sale_raw(p);
end $$;

-- ---------------------------------------------------------------- payment correction (reverse a customer payment)
-- The payment stays on record as void. Invoices it paid become due again, the customer ledger gets a reversing entry and
-- the money leaves the account it went into. Installment collections are corrected on the installment plan, not here.
create or replace function public.reverse_customer_payment(p_payment uuid, p_reason text, p_approval uuid default null) returns jsonb
language plpgsql security definer set search_path = public as $$
declare v_biz uuid; pm record; a record; v_no text;
begin
  v_biz := app.current_business_id();
  if v_biz is null then raise exception 'You are not part of a business yet.'; end if;
  select * into pm from customer_payments where id = p_payment and business_id = v_biz for update;
  if not found or not app.branch_ok(pm.branch_id) then raise exception 'Payment not found.'; end if;
  perform app.gate('payment_correction', pm.id, pm.amount, 'customers.payment', p_approval);
  perform app.require_perm('customers.payment');
  if nullif(trim(coalesce(p_reason, '')), '') is null then raise exception 'A reason is required to correct a payment.'; end if;
  if pm.status = 'void' then raise exception 'This payment is already reversed.'; end if;

  for a in select sale_id, amount from customer_payment_allocations where payment_id = pm.id loop
    update sales set paid_amount = greatest(paid_amount - a.amount, 0), due_amount = due_amount + a.amount,
           payment_status = case when paid_amount - a.amount <= 0.004 then 'due' else 'partial' end
    where id = a.sale_id and status = 'completed';
  end loop;
  update customer_payments set status = 'void', void_reason = trim(p_reason), voided_at = now(), voided_by = auth.uid() where id = pm.id;
  perform app.cust_ledger(v_biz, pm.customer_id, 'void', 'Payment reversed ' || pm.receipt_no || ': ' || trim(p_reason),
                          pm.amount, 0, 'customer_payment', pm.id, pm.receipt_no);
  perform app.acct_txn(v_biz, pm.branch_id, pm.account_id, 'out', pm.amount, 'customer_payment_void', pm.id, 'Reversed ' || pm.receipt_no);
  perform app.log(v_biz, 'customer.payment_reverse', 'customer_payment', pm.id,
                  jsonb_build_object('receipt_no', pm.receipt_no, 'amount', pm.amount, 'reason', p_reason, 'customer_id', pm.customer_id));
  return jsonb_build_object('id', pm.id, 'receipt_no', pm.receipt_no, 'amount', pm.amount);
end $$;

-- ---------------------------------------------------------------- reversals count as collections
do $$
declare d text; n text; f text;
begin
  foreach f in array array['app.dashboard_summary_raw(uuid)', 'app.report_daily_sales_raw(date,date,uuid)'] loop
    select pg_get_functiondef(f::regprocedure) into d;
    n := replace(d, '''installment_payment'', ''sale_void''', '''installment_payment'', ''sale_void'', ''customer_payment_void''');
    if n = d then raise exception 'collection patch did not apply to %', f; end if;
    execute n;
  end loop;
  select pg_get_functiondef('app.day_summary(uuid,uuid,date)'::regprocedure) into d;
  n := replace(d, '''sales_return_refund'', ''sale_void'') and direction = ''out''', '''sales_return_refund'', ''sale_void'', ''customer_payment_void'') and direction = ''out''');
  if n = d then raise exception 'day summary patch did not apply'; end if;
  execute n;
end $$;
