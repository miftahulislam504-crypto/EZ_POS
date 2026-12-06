-- EZ POS - Gap pass - 0031: customer credit limit and credit approval, sales commission, reservations used up by sales.
-- Applies on top of 0030. One more thin layer sits in front of create_sale, void_sale and create_sales_return (the
-- Phase 4 versions become app.create_sale_programs, app.void_sale_programs and app.create_sales_return_programs).
-- No Phase 1 to 4 function body is rewritten. Two Phase 3 approval functions get their list of action types extended by a
-- text patch that fails loudly if the text is not found.

-- ---------------------------------------------------------------- credit limit
-- credit_limit: the most this customer may owe in total (sales on credit, installments, late fees). Empty = no limit saved;
-- the business default (setting credit_limit_default) applies when one is entered. credit_hold stops every credit sale.
alter table public.customers add column if not exists credit_limit numeric(14,2) check (credit_limit >= 0);
alter table public.customers add column if not exists credit_hold boolean not null default false;
alter table public.customers add column if not exists credit_note text;

-- the approval type for selling above the limit
alter table public.approval_rules drop constraint if exists approval_rules_action_type_check;
alter table public.approval_rules add constraint approval_rules_action_type_check check (action_type in
  ('sale_discount','sale_void','sales_return','stock_adjustment','expense','payment_correction','credit_limit'));
alter table public.approval_requests drop constraint if exists approval_requests_action_type_check;
alter table public.approval_requests add constraint approval_requests_action_type_check check (action_type in
  ('sale_discount','sale_void','sales_return','stock_adjustment','expense','payment_correction','credit_limit'));

do $$
declare d text; n text; fn text; found_n integer := 0;
begin
  for fn in select unnest(array['public.save_approval_rule(jsonb)', 'public.request_approval(jsonb)']) loop
    select pg_get_functiondef(fn::regprocedure) into d;
    n := replace(d, '''expense'', ''payment_correction'')', '''expense'', ''payment_correction'', ''credit_limit'')');
    if n = d then raise exception 'approval type patch did not apply to %', fn; end if;
    execute n; found_n := found_n + 1;
  end loop;
end $$;

create or replace function app.customer_balance(p_biz uuid, p_customer uuid) returns numeric
language sql stable security definer set search_path = public as $$
  select coalesce(sum(debit - credit), 0) from customer_ledger where business_id = p_biz and customer_id = p_customer
$$;

-- The limit that applies to a customer: their own, else the business default, else none (null).
create or replace function app.credit_limit_of(p_biz uuid, p_customer uuid) returns numeric
language sql stable security definer set search_path = public as $$
  select coalesce(c.credit_limit, nullif(b.settings->>'credit_limit_default', '')::numeric)
  from customers c join businesses b on b.id = c.business_id where c.id = p_customer and c.business_id = p_biz
$$;

-- Payload: {customer_id, credit_limit (empty = remove), credit_hold?, credit_note?}
create or replace function public.set_credit_limit(p jsonb) returns void
language plpgsql security definer set search_path = public as $$
declare v_biz uuid; v_lim numeric := nullif(p->>'credit_limit', '')::numeric;
begin
  v_biz := app.require_perm('credit.override');
  if v_lim is not null and v_lim < 0 then raise exception 'A credit limit cannot be negative.'; end if;
  update customers set credit_limit = v_lim, credit_hold = coalesce((p->>'credit_hold')::boolean, credit_hold),
         credit_note = case when p ? 'credit_note' then nullif(btrim(coalesce(p->>'credit_note', '')), '') else credit_note end
  where id = (p->>'customer_id')::uuid and business_id = v_biz;
  if not found then raise exception 'Customer not found.'; end if;
  perform app.log(v_biz, 'customer.credit_limit', 'customer', (p->>'customer_id')::uuid, p);
end $$;

-- What the POS screen reads before a credit sale: limit, what is owed now, what is left.
create or replace function public.customer_credit_status(p_customer uuid) returns jsonb
language plpgsql stable security definer set search_path = public as $$
declare v_biz uuid := app.current_business_id(); c record; v_lim numeric; v_bal numeric;
begin
  if v_biz is null or not (app.has_perm('sales.create') or app.has_perm('customers.view')) then raise exception 'You do not have permission for this action.'; end if;
  select * into c from customers where id = p_customer and business_id = v_biz;
  if not found then raise exception 'Customer not found.'; end if;
  v_lim := app.credit_limit_of(v_biz, p_customer); v_bal := app.customer_balance(v_biz, p_customer);
  return jsonb_build_object('limit', v_lim, 'own_limit', c.credit_limit, 'balance', v_bal, 'on_hold', c.credit_hold, 'note', c.credit_note,
    'available', case when v_lim is null then null else greatest(v_lim - greatest(v_bal, 0), 0) end,
    'can_override', app.has_perm('credit.override'));
end $$;

-- ---------------------------------------------------------------- sales commission
-- A rule gives a percentage of the line's net sales or of its gross profit. The most specific rule wins: a rule for the
-- product, then brand, then category, then all products; at the same level a rule for the person beats a rule for everyone.
create table if not exists public.commission_rules (
  id uuid primary key default gen_random_uuid(),
  business_id uuid not null references public.businesses(id) on delete cascade,
  name text not null,
  user_id uuid,
  scope text not null default 'all' check (scope in ('all', 'category', 'brand', 'product')),
  scope_id uuid,
  basis text not null default 'net_sales' check (basis in ('net_sales', 'gross_profit')),
  rate_percent numeric(6,3) not null check (rate_percent >= 0 and rate_percent <= 100),
  is_active boolean not null default true,
  created_at timestamptz not null default now(),
  check ((scope = 'all' and scope_id is null) or (scope <> 'all' and scope_id is not null))
);
create index if not exists commission_rules_biz on public.commission_rules(business_id, is_active);

create table if not exists public.commission_payouts (
  id uuid primary key default gen_random_uuid(),
  business_id uuid not null references public.businesses(id) on delete cascade,
  payout_no text not null,
  user_id uuid not null,
  amount numeric(14,2) not null check (amount > 0),
  account_id uuid references public.payment_accounts(id),
  expense_id uuid,
  note text,
  paid_at timestamptz not null default now(),
  created_by uuid,
  unique (business_id, payout_no)
);

create table if not exists public.commission_entries (
  id uuid primary key default gen_random_uuid(),
  business_id uuid not null references public.businesses(id) on delete cascade,
  branch_id uuid references public.branches(id) on delete set null,
  user_id uuid not null,
  sale_id uuid not null references public.sales(id) on delete cascade,
  return_id uuid,
  entry_type text not null check (entry_type in ('sale', 'return', 'void')),
  basis_amount numeric(14,2) not null default 0,
  amount numeric(14,2) not null,
  details jsonb not null default '[]'::jsonb,
  payout_id uuid references public.commission_payouts(id),
  created_at timestamptz not null default now()
);
create index if not exists commission_entries_user on public.commission_entries(business_id, user_id, created_at desc);
create index if not exists commission_entries_sale on public.commission_entries(sale_id);

alter table public.commission_rules enable row level security;
alter table public.commission_payouts enable row level security;
alter table public.commission_entries enable row level security;
drop policy if exists commission_rules_sel on public.commission_rules;
create policy commission_rules_sel on public.commission_rules for select to authenticated
  using (business_id = app.current_business_id() and (app.has_perm('commission.view') or app.has_perm('commission.manage')));
drop policy if exists commission_payouts_sel on public.commission_payouts;
create policy commission_payouts_sel on public.commission_payouts for select to authenticated
  using (business_id = app.current_business_id() and (app.has_perm('commission.view') or user_id = auth.uid()));
drop policy if exists commission_entries_sel on public.commission_entries;
create policy commission_entries_sel on public.commission_entries for select to authenticated
  using (business_id = app.current_business_id() and (app.has_perm('commission.view') or user_id = auth.uid()));

-- Payload: {id?, name, user_id?, scope, scope_id?, basis, rate_percent, is_active?}
create or replace function public.save_commission_rule(p jsonb) returns uuid
language plpgsql security definer set search_path = public as $$
declare v_biz uuid; v_id uuid := nullif(p->>'id', '')::uuid; v_scope text := coalesce(nullif(p->>'scope', ''), 'all'); v_sid uuid := nullif(p->>'scope_id', '')::uuid;
        v_user uuid := nullif(p->>'user_id', '')::uuid;
begin
  v_biz := app.require_perm('commission.manage');
  if nullif(btrim(coalesce(p->>'name', '')), '') is null then raise exception 'Give the rule a name.'; end if;
  if v_scope not in ('all', 'category', 'brand', 'product') then raise exception 'Unknown scope.'; end if;
  if v_scope = 'all' then v_sid := null; end if;
  if v_scope <> 'all' and v_sid is null then raise exception 'Choose the % this rule is for.', v_scope; end if;
  if v_scope = 'category' and not exists (select 1 from categories where id = v_sid and business_id = v_biz) then raise exception 'Category not found.'; end if;
  if v_scope = 'brand' and not exists (select 1 from brands where id = v_sid and business_id = v_biz) then raise exception 'Brand not found.'; end if;
  if v_scope = 'product' and not exists (select 1 from products where id = v_sid and business_id = v_biz) then raise exception 'Product not found.'; end if;
  if v_user is not null and not exists (select 1 from business_members where user_id = v_user and business_id = v_biz) then raise exception 'Team member not found.'; end if;
  if coalesce((p->>'rate_percent')::numeric, -1) < 0 or (p->>'rate_percent')::numeric > 100 then raise exception 'The rate is a percentage from 0 to 100.'; end if;
  if coalesce(p->>'basis', 'net_sales') not in ('net_sales', 'gross_profit') then raise exception 'Unknown basis.'; end if;
  if v_id is null then
    insert into commission_rules(business_id, name, user_id, scope, scope_id, basis, rate_percent, is_active)
    values (v_biz, btrim(p->>'name'), v_user, v_scope, v_sid, coalesce(p->>'basis', 'net_sales'), (p->>'rate_percent')::numeric, coalesce((p->>'is_active')::boolean, true))
    returning id into v_id;
  else
    update commission_rules set name = btrim(p->>'name'), user_id = v_user, scope = v_scope, scope_id = v_sid, basis = coalesce(p->>'basis', 'net_sales'),
           rate_percent = (p->>'rate_percent')::numeric, is_active = coalesce((p->>'is_active')::boolean, is_active)
    where id = v_id and business_id = v_biz;
    if not found then raise exception 'Rule not found.'; end if;
  end if;
  perform app.log(v_biz, 'commission.rule', 'commission_rule', v_id, p);
  return v_id;
end $$;

create or replace function public.delete_commission_rule(p_id uuid) returns void
language plpgsql security definer set search_path = public as $$
declare v_biz uuid;
begin
  v_biz := app.require_perm('commission.manage');
  delete from commission_rules where id = p_id and business_id = v_biz;
  if not found then raise exception 'Rule not found.'; end if;
  perform app.log(v_biz, 'commission.rule.delete', 'commission_rule', p_id);
end $$;

-- The rule that applies to one product for one person: returns rate and basis (no row when no rule applies).
create or replace function app.commission_rule_for(p_biz uuid, p_user uuid, p_product uuid) returns table(rule_id uuid, rate numeric, basis text)
language sql stable security definer set search_path = public as $$
  select r.id, r.rate_percent, r.basis
  from commission_rules r join products p on p.id = p_product
  where r.business_id = p_biz and r.is_active and (r.user_id is null or r.user_id = p_user)
    and (r.scope = 'all' or (r.scope = 'product' and r.scope_id = p.id) or (r.scope = 'product' and r.scope_id = p.parent_id)
         or (r.scope = 'brand' and r.scope_id = p.brand_id) or (r.scope = 'category' and r.scope_id = p.category_id))
  order by case r.scope when 'product' then 4 when 'brand' then 3 when 'category' then 2 else 1 end desc, (r.user_id is not null) desc, r.created_at
  limit 1
$$;

-- Written by the sale layer. details keeps the rate and basis of each line so a later return uses the same rate.
create or replace function app.accrue_commission(p_biz uuid, p_sale uuid, p_user uuid) returns numeric
language plpgsql security definer set search_path = public as $$
declare s record; it record; rl record; v_total numeric := 0; v_basis_total numeric := 0; v_amt numeric; v_base numeric; v_det jsonb := '[]'::jsonb;
begin
  select * into s from sales where id = p_sale;
  for it in select * from sale_items where sale_id = p_sale loop
    select * into rl from app.commission_rule_for(p_biz, p_user, it.product_id);
    continue when not found;
    v_base := case when rl.basis = 'gross_profit' then greatest(it.net_amount - it.cost_amount, 0) else it.net_amount end;
    v_amt := round(v_base * rl.rate / 100, 2);
    v_total := v_total + v_amt; v_basis_total := v_basis_total + v_base;
    v_det := v_det || jsonb_build_array(jsonb_build_object('sale_item_id', it.id, 'rule_id', rl.rule_id, 'rate', rl.rate, 'basis', rl.basis, 'amount', v_amt));
  end loop;
  if jsonb_array_length(v_det) = 0 then return 0; end if;
  insert into commission_entries(business_id, branch_id, user_id, sale_id, entry_type, basis_amount, amount, details)
  values (p_biz, s.branch_id, p_user, p_sale, 'sale', v_basis_total, v_total, v_det);
  return v_total;
end $$;

-- A return takes back commission at the rate each line earned.
create or replace function app.reverse_commission_for_return(p_biz uuid, p_return uuid) returns numeric
language plpgsql security definer set search_path = public as $$
declare r record; ri record; e record; d jsonb; v_base numeric; v_amt numeric; v_total numeric := 0; v_basis numeric := 0; v_det jsonb := '[]'::jsonb;
begin
  select * into r from sales_returns where id = p_return;
  select * into e from commission_entries where sale_id = r.sale_id and entry_type = 'sale' limit 1;
  if not found then return 0; end if;
  for ri in select * from sales_return_items where return_id = p_return loop
    select x into d from jsonb_array_elements(e.details) x where (x->>'sale_item_id')::uuid = ri.sale_item_id limit 1;
    continue when d is null;
    v_base := case when d->>'basis' = 'gross_profit' then greatest(ri.net_amount - ri.cost_amount, 0) else ri.net_amount end;
    v_amt := round(v_base * (d->>'rate')::numeric / 100, 2);
    v_total := v_total + v_amt; v_basis := v_basis + v_base;
    v_det := v_det || jsonb_build_array(jsonb_build_object('sale_item_id', ri.sale_item_id, 'rate', d->'rate', 'basis', d->>'basis', 'amount', -v_amt));
  end loop;
  if v_total <= 0 then return 0; end if;
  insert into commission_entries(business_id, branch_id, user_id, sale_id, return_id, entry_type, basis_amount, amount, details)
  values (p_biz, e.branch_id, e.user_id, r.sale_id, p_return, 'return', -v_basis, -v_total, v_det);
  return v_total;
end $$;

create or replace function app.reverse_commission_for_void(p_biz uuid, p_sale uuid) returns numeric
language plpgsql security definer set search_path = public as $$
declare e record; v_net numeric; v_basis numeric;
begin
  select * into e from commission_entries where sale_id = p_sale and entry_type = 'sale' limit 1;
  if not found then return 0; end if;
  select coalesce(sum(amount), 0), coalesce(sum(basis_amount), 0) into v_net, v_basis from commission_entries where sale_id = p_sale;
  if v_net = 0 then return 0; end if;
  insert into commission_entries(business_id, branch_id, user_id, sale_id, entry_type, basis_amount, amount, details)
  values (p_biz, e.branch_id, e.user_id, p_sale, 'void', -v_basis, -v_net, '[]'::jsonb);
  return v_net;
end $$;

-- Totals per person for a period. Open = earned and not yet paid out. A person without commission.view sees only themselves.
create or replace function public.commission_summary(p_from date default null, p_to date default null, p_user uuid default null)
returns table(user_id uuid, full_name text, role text, sales_commission numeric, returned_commission numeric, net_commission numeric,
              paid_commission numeric, open_commission numeric, sale_count bigint)
language plpgsql stable security definer set search_path = public as $$
declare v_biz uuid := app.current_business_id(); v_all boolean; v_tz text;
begin
  if v_biz is null then raise exception 'You are not part of a business yet.'; end if;
  v_all := app.has_perm('commission.view'); v_tz := app.tz(v_biz);
  return query
  select e.user_id, coalesce(m.full_name, 'Unknown'), m.role,
         coalesce(sum(e.amount) filter (where e.entry_type = 'sale'), 0),
         coalesce(-sum(e.amount) filter (where e.entry_type in ('return', 'void')), 0),
         coalesce(sum(e.amount), 0),
         coalesce(sum(e.amount) filter (where e.payout_id is not null), 0),
         coalesce(sum(e.amount) filter (where e.payout_id is null), 0),
         count(distinct e.sale_id) filter (where e.entry_type = 'sale')
  from commission_entries e left join business_members m on m.user_id = e.user_id and m.business_id = e.business_id
  where e.business_id = v_biz and (v_all or e.user_id = auth.uid()) and (p_user is null or e.user_id = p_user)
    and (p_from is null or (e.created_at at time zone v_tz)::date >= p_from) and (p_to is null or (e.created_at at time zone v_tz)::date <= p_to)
  group by e.user_id, m.full_name, m.role order by 6 desc;
end $$;

-- Pay out what is open for one person up to a date. The payment is an expense (category "Sales commission") so it reaches the
-- cash book and the profit and loss statement. Payload: {user_id, up_to?, account_id, note?}
create or replace function public.pay_commission(p jsonb) returns jsonb
language plpgsql security definer set search_path = public as $$
declare v_biz uuid; v_user uuid := nullif(p->>'user_id', '')::uuid; v_up date; v_tz text; v_amt numeric; v_cat uuid; v_exp uuid; v_no text; v_id uuid; v_name text;
begin
  v_biz := app.require_perm('commission.manage');
  v_tz := app.tz(v_biz); v_up := coalesce(nullif(p->>'up_to', '')::date, app.today(v_biz));
  select full_name into v_name from business_members where user_id = v_user and business_id = v_biz;
  if v_name is null then raise exception 'Team member not found.'; end if;
  select coalesce(sum(amount), 0) into v_amt from commission_entries
  where business_id = v_biz and user_id = v_user and payout_id is null and (created_at at time zone v_tz)::date <= v_up;
  if v_amt <= 0 then raise exception 'Nothing is open to pay out for % up to that date.', v_name; end if;
  select id into v_cat from expense_categories where business_id = v_biz and name = 'Sales commission';
  if v_cat is null then insert into expense_categories(business_id, name) values (v_biz, 'Sales commission') returning id into v_cat; end if;
  v_exp := app.create_expense_raw(jsonb_build_object('title', 'Sales commission - ' || v_name, 'amount', v_amt, 'account_id', p->>'account_id',
            'category_id', v_cat, 'paid_by', v_user, 'note', coalesce(p->>'note', 'Commission payout up to ' || v_up)));
  v_no := app.doc_no(v_biz, 'commission_payout', 'COM');
  insert into commission_payouts(business_id, payout_no, user_id, amount, account_id, expense_id, note, created_by)
  values (v_biz, v_no, v_user, v_amt, nullif(p->>'account_id', '')::uuid, v_exp, nullif(p->>'note', ''), auth.uid()) returning id into v_id;
  update commission_entries set payout_id = v_id
  where business_id = v_biz and user_id = v_user and payout_id is null and (created_at at time zone v_tz)::date <= v_up;
  perform app.log(v_biz, 'commission.payout', 'commission_payout', v_id, jsonb_build_object('payout_no', v_no, 'user', v_name, 'amount', v_amt));
  return jsonb_build_object('id', v_id, 'payout_no', v_no, 'amount', v_amt);
end $$;

-- ---------------------------------------------------------------- the sale layer
alter function public.create_sale(jsonb) set schema app;
alter function app.create_sale(jsonb) rename to create_sale_programs;

-- Extra payload keys (all optional): salesperson_id (credited with the commission, default the person who rings up the sale),
-- credit_approval_id (an approved request for selling above the credit limit).
create or replace function public.create_sale(p jsonb) returns jsonb
language plpgsql security definer set search_path = public as $$
declare
  v_biz uuid := app.current_business_id(); v_res jsonb; v_sale uuid; v_cust uuid := nullif(p->>'customer_id', '')::uuid; v_due numeric;
  v_lim numeric; v_bal numeric; v_sp uuid; c record;
begin
  v_res := app.create_sale_programs(p);
  if coalesce((v_res->>'duplicate')::boolean, false) or v_biz is null then return v_res; end if;
  v_sale := (v_res->>'id')::uuid;

  -- credit limit: the new balance is checked after the sale is written; an error here undoes the whole sale
  if v_cust is not null then
    v_due := coalesce((v_res->>'due')::numeric, 0);
    select * into c from customers where id = v_cust;
    if v_due > 0.004 then
      if c.credit_hold and not app.has_perm('credit.override') then
        raise exception 'This customer is on credit hold. Take full payment, or ask a manager.';
      end if;
      v_lim := app.credit_limit_of(v_biz, v_cust);
      if v_lim is not null then
        v_bal := app.customer_balance(v_biz, v_cust);
        if v_bal > v_lim + 0.004 then
          perform app.gate('credit_limit', v_cust, round(v_bal, 2), 'credit.override', nullif(p->>'credit_approval_id', '')::uuid, true);
        end if;
      end if;
    end if;
  end if;

  perform app.fulfil_reservations(v_biz, v_sale);

  v_sp := coalesce(nullif(p->>'salesperson_id', '')::uuid, auth.uid());
  if v_sp is not null and exists (select 1 from business_members where user_id = v_sp and business_id = v_biz) then
    perform app.accrue_commission(v_biz, v_sale, v_sp);
  end if;
  return v_res;
end $$;

alter function public.void_sale(uuid, text, uuid) set schema app;
alter function app.void_sale(uuid, text, uuid) rename to void_sale_programs;
create or replace function public.void_sale(p_sale uuid, p_reason text, p_approval uuid default null) returns void
language plpgsql security definer set search_path = public as $$
declare v_biz uuid := app.current_business_id();
begin
  perform app.void_sale_programs(p_sale, p_reason, p_approval);
  if v_biz is not null then perform app.reverse_commission_for_void(v_biz, p_sale); end if;
end $$;

alter function public.create_sales_return(jsonb) set schema app;
alter function app.create_sales_return(jsonb) rename to create_sales_return_programs;
create or replace function public.create_sales_return(p jsonb) returns jsonb
language plpgsql security definer set search_path = public as $$
declare v_biz uuid := app.current_business_id(); v_res jsonb;
begin
  v_res := app.create_sales_return_programs(p);
  if v_biz is not null and nullif(v_res->>'id', '') is not null and not coalesce((v_res->>'duplicate')::boolean, false) then
    perform app.reverse_commission_for_return(v_biz, (v_res->>'id')::uuid);
  end if;
  return v_res;
end $$;
