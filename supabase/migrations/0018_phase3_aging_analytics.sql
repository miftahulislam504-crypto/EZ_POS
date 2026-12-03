-- EZ POS - Phase 3 - 0018: customer and supplier aging, supplier payable due dates, top customers, analytics, series.

-- ---------------------------------------------------------------- supplier payment terms
alter table public.suppliers add column if not exists credit_days integer check (credit_days is null or credit_days between 0 and 365);
alter table public.purchases add column if not exists payment_due_date date;

-- A purchase with a due amount gets its payment date from the supplier's credit days when none is given.
create or replace function app.purchase_due_date() returns trigger
language plpgsql security definer set search_path = public as $$
declare d integer;
begin
  if new.payment_due_date is null then
    select credit_days into d from suppliers where id = new.supplier_id;
    if d is not null then new.payment_due_date := new.purchase_date + d; end if;
  end if;
  return new;
end $$;
drop trigger if exists purchases_due_date on public.purchases;
create trigger purchases_due_date before insert on public.purchases for each row execute function app.purchase_due_date();

create or replace function public.set_purchase_due_date(p_purchase uuid, p_date date) returns void
language plpgsql security definer set search_path = public as $$
declare v_biz uuid; pu record;
begin
  if not (app.has_perm('purchases.create') or app.has_perm('suppliers.payment')) then
    raise exception 'You do not have permission for this action (purchases.create).';
  end if;
  v_biz := app.current_business_id();
  select id, purchase_no, payment_due_date, branch_id into pu from purchases where id = p_purchase and business_id = v_biz for update;
  if not found or not app.branch_ok(pu.branch_id) then raise exception 'Purchase not found.'; end if;
  update purchases set payment_due_date = p_date where id = p_purchase;
  perform app.log(v_biz, 'purchase.due_date', 'purchase', p_purchase,
                  jsonb_build_object('purchase_no', pu.purchase_no, 'old', pu.payment_due_date, 'new', p_date));
end $$;

-- ---------------------------------------------------------------- customer aging
-- Regular invoices age from the invoice date. Installments age from each unpaid installment's due date and sit in
-- "not due" until that date. Anything on the ledger that is not an open invoice or installment (opening balance,
-- adjustments, service charge not yet scheduled) is shown as "other" so the total always equals the ledger balance.
-- With a branch filter only that branch's invoices and installments are counted, so there is no "other".
create or replace function public.report_customer_aging(p_as_of date default null, p_branch uuid default null) returns jsonb
language plpgsql stable security definer set search_path = public as $$
declare v_biz uuid; v_tz text; v_b uuid; v_asof date;
begin
  v_biz := app.require_perm('reports.view');
  v_b := app.scope_branch(p_branch);
  v_tz := app.tz(v_biz);
  v_asof := coalesce(p_as_of, app.today(v_biz));
  return (
    with inv as (
      select s.customer_id, v_asof - (s.sale_date at time zone v_tz)::date as age, s.due_amount as amt, 'invoice' as kind
      from sales s
      where s.business_id = v_biz and s.status = 'completed' and s.sale_type = 'regular' and s.due_amount > 0
        and s.customer_id is not null and (v_b is null or s.branch_id = v_b) and (s.sale_date at time zone v_tz)::date <= v_asof
      union all
      select pl.customer_id, v_asof - it.due_date, it.amount - it.paid_amount, 'installment'
      from installment_items it join installment_plans pl on pl.id = it.plan_id
      where it.business_id = v_biz and it.status in ('pending', 'partial') and pl.status = 'active'
        and (v_b is null or pl.branch_id = v_b)
    ), bk as (
      select customer_id,
        coalesce(sum(amt) filter (where kind = 'installment' and age <= 0), 0) as not_due,
        coalesce(sum(amt) filter (where (kind = 'invoice' and age <= 30) or (kind = 'installment' and age between 1 and 30)), 0) as d0_30,
        coalesce(sum(amt) filter (where age between 31 and 60), 0) as d31_60,
        coalesce(sum(amt) filter (where age between 61 and 90), 0) as d61_90,
        coalesce(sum(amt) filter (where age > 90), 0) as d90_plus,
        coalesce(max(age) filter (where kind = 'invoice' or age > 0), 0) as oldest_days
      from inv group by customer_id
    ), led as (
      select customer_id, sum(debit - credit) as balance, max(entry_date) filter (where entry_type = 'payment') as last_payment
      from customer_ledger where business_id = v_biz and (entry_date at time zone v_tz)::date <= v_asof group by customer_id
    ), rows_ as (
      select c.id, c.code, c.name, c.phone, coalesce(l.balance, 0) as balance,
             coalesce(bk.not_due, 0) as not_due, coalesce(bk.d0_30, 0) as d0_30, coalesce(bk.d31_60, 0) as d31_60,
             coalesce(bk.d61_90, 0) as d61_90, coalesce(bk.d90_plus, 0) as d90_plus, coalesce(bk.oldest_days, 0) as oldest_days,
             l.last_payment
      from customers c
      left join bk on bk.customer_id = c.id
      left join led l on l.customer_id = c.id
      where c.business_id = v_biz
    ), r2 as (
      select *, not_due + d0_30 + d31_60 + d61_90 + d90_plus as bucketed,
             case when v_b is null then greatest(balance - (not_due + d0_30 + d31_60 + d61_90 + d90_plus), 0) else 0 end as other,
             case when v_b is null then greatest(-balance, 0) else 0 end as advance
      from rows_
      where (v_b is null and (balance > 0 or not_due + d0_30 + d31_60 + d61_90 + d90_plus > 0))
         or (v_b is not null and not_due + d0_30 + d31_60 + d61_90 + d90_plus > 0)
    )
    select jsonb_build_object(
      'as_of', v_asof, 'branch_id', v_b,
      'summary', jsonb_build_object('customers', count(*),
         'total_due', coalesce(sum(bucketed + other), 0), 'not_due', coalesce(sum(not_due), 0), 'd0_30', coalesce(sum(d0_30), 0),
         'd31_60', coalesce(sum(d31_60), 0), 'd61_90', coalesce(sum(d61_90), 0), 'd90_plus', coalesce(sum(d90_plus), 0),
         'other', coalesce(sum(other), 0), 'advance', coalesce(sum(advance), 0)),
      'rows', coalesce(jsonb_agg(jsonb_build_object('customer_id', id, 'code', code, 'name', name, 'phone', phone,
         'total', bucketed + other, 'not_due', not_due, 'd0_30', d0_30, 'd31_60', d31_60, 'd61_90', d61_90, 'd90_plus', d90_plus,
         'other', other, 'advance', advance, 'oldest_days', oldest_days, 'last_payment', last_payment)
         order by bucketed + other desc), '[]'::jsonb))
    from r2);
end $$;

-- Invoice by invoice list of what customers still owe (regular invoices).
create or replace function public.report_invoice_dues(p_as_of date default null, p_branch uuid default null) returns jsonb
language plpgsql stable security definer set search_path = public as $$
declare v_biz uuid; v_tz text; v_b uuid; v_asof date;
begin
  v_biz := app.require_perm('reports.view');
  v_b := app.scope_branch(p_branch);
  v_tz := app.tz(v_biz);
  v_asof := coalesce(p_as_of, app.today(v_biz));
  return (
    with d as (
      select s.id, s.invoice_no, s.sale_date, s.total, s.paid_amount, s.due_amount,
             v_asof - (s.sale_date at time zone v_tz)::date as age, coalesce(c.name, 'Walk-in customer') as customer, c.phone, b.name as branch
      from sales s left join customers c on c.id = s.customer_id left join branches b on b.id = s.branch_id
      where s.business_id = v_biz and s.status = 'completed' and s.sale_type = 'regular' and s.due_amount > 0
        and (v_b is null or s.branch_id = v_b) and (s.sale_date at time zone v_tz)::date <= v_asof
    )
    select jsonb_build_object('as_of', v_asof,
      'summary', jsonb_build_object('invoices', count(*), 'total_due', coalesce(sum(due_amount), 0)),
      'rows', coalesce(jsonb_agg(jsonb_build_object('id', id, 'invoice_no', invoice_no, 'date', sale_date, 'customer', customer,
         'phone', phone, 'branch', branch, 'total', total, 'paid', paid_amount, 'due', due_amount, 'age_days', age,
         'bucket', case when age <= 30 then '0-30' when age <= 60 then '31-60' when age <= 90 then '61-90' else '90+' end)
         order by age desc, due_amount desc), '[]'::jsonb))
    from d);
end $$;

-- ---------------------------------------------------------------- supplier aging and payables
create or replace function public.report_supplier_aging(p_as_of date default null, p_branch uuid default null) returns jsonb
language plpgsql stable security definer set search_path = public as $$
declare v_biz uuid; v_b uuid; v_asof date;
begin
  v_biz := app.require_perm('reports.view');
  v_b := app.scope_branch(p_branch);
  v_asof := coalesce(p_as_of, app.today(v_biz));
  return (
    with inv as (
      select pu.supplier_id, v_asof - pu.purchase_date as age, pu.due_amount as amt,
             (pu.payment_due_date is not null and pu.payment_due_date < v_asof) as late
      from purchases pu
      where pu.business_id = v_biz and pu.status = 'received' and pu.due_amount > 0 and pu.purchase_date <= v_asof
        and (v_b is null or pu.branch_id = v_b)
    ), bk as (
      select supplier_id, coalesce(sum(amt) filter (where age <= 30), 0) as d0_30, coalesce(sum(amt) filter (where age between 31 and 60), 0) as d31_60,
             coalesce(sum(amt) filter (where age between 61 and 90), 0) as d61_90, coalesce(sum(amt) filter (where age > 90), 0) as d90_plus,
             coalesce(sum(amt) filter (where late), 0) as past_due_date
      from inv group by supplier_id
    ), led as (
      select supplier_id, sum(credit - debit) as balance
      from supplier_ledger where business_id = v_biz and entry_date::date <= v_asof group by supplier_id
    ), r as (
      select s.id, s.code, s.name, s.phone, coalesce(l.balance, 0) as balance, coalesce(bk.d0_30, 0) as d0_30, coalesce(bk.d31_60, 0) as d31_60,
             coalesce(bk.d61_90, 0) as d61_90, coalesce(bk.d90_plus, 0) as d90_plus, coalesce(bk.past_due_date, 0) as past_due_date
      from suppliers s left join bk on bk.supplier_id = s.id left join led l on l.supplier_id = s.id
      where s.business_id = v_biz
    ), r2 as (
      select *, d0_30 + d31_60 + d61_90 + d90_plus as bucketed,
             case when v_b is null then greatest(balance - (d0_30 + d31_60 + d61_90 + d90_plus), 0) else 0 end as other,
             case when v_b is null then greatest(-balance, 0) else 0 end as advance
      from r
      where (v_b is null and (balance > 0 or d0_30 + d31_60 + d61_90 + d90_plus > 0)) or (v_b is not null and d0_30 + d31_60 + d61_90 + d90_plus > 0)
    )
    select jsonb_build_object('as_of', v_asof,
      'summary', jsonb_build_object('suppliers', count(*), 'total_payable', coalesce(sum(bucketed + other), 0),
         'd0_30', coalesce(sum(d0_30), 0), 'd31_60', coalesce(sum(d31_60), 0), 'd61_90', coalesce(sum(d61_90), 0),
         'd90_plus', coalesce(sum(d90_plus), 0), 'other', coalesce(sum(other), 0), 'advance', coalesce(sum(advance), 0),
         'past_due_date', coalesce(sum(past_due_date), 0)),
      'rows', coalesce(jsonb_agg(jsonb_build_object('supplier_id', id, 'code', code, 'name', name, 'phone', phone,
         'total', bucketed + other, 'd0_30', d0_30, 'd31_60', d31_60, 'd61_90', d61_90, 'd90_plus', d90_plus,
         'other', other, 'advance', advance, 'past_due_date', past_due_date) order by bucketed + other desc), '[]'::jsonb))
    from r2);
end $$;

-- Open supplier bills ordered by payment date, with days late. Bills without a date come last.
create or replace function public.report_supplier_payables(p_as_of date default null, p_branch uuid default null) returns jsonb
language plpgsql stable security definer set search_path = public as $$
declare v_biz uuid; v_b uuid; v_asof date;
begin
  v_biz := app.require_perm('reports.view');
  v_b := app.scope_branch(p_branch);
  v_asof := coalesce(p_as_of, app.today(v_biz));
  return (
    with d as (
      select pu.id, pu.purchase_no, pu.supplier_invoice_no, pu.purchase_date, pu.payment_due_date, pu.total, pu.paid_amount, pu.due_amount,
             s.id as supplier_id, s.name as supplier, s.phone, v_asof - pu.payment_due_date as days_late
      from purchases pu join suppliers s on s.id = pu.supplier_id
      where pu.business_id = v_biz and pu.status = 'received' and pu.due_amount > 0 and (v_b is null or pu.branch_id = v_b)
    )
    select jsonb_build_object('as_of', v_asof,
      'summary', jsonb_build_object('bills', count(*), 'total_due', coalesce(sum(due_amount), 0),
         'overdue', coalesce(sum(due_amount) filter (where days_late > 0), 0),
         'due_in_7_days', coalesce(sum(due_amount) filter (where days_late between -7 and 0), 0),
         'no_date', coalesce(sum(due_amount) filter (where payment_due_date is null), 0)),
      'rows', coalesce(jsonb_agg(jsonb_build_object('id', id, 'purchase_no', purchase_no, 'supplier_invoice_no', supplier_invoice_no,
         'supplier_id', supplier_id, 'supplier', supplier, 'phone', phone, 'purchase_date', purchase_date,
         'due_date', payment_due_date, 'total', total, 'paid', paid_amount, 'due', due_amount, 'days_late', days_late)
         order by payment_due_date asc nulls last, purchase_date), '[]'::jsonb))
    from d);
end $$;

-- ---------------------------------------------------------------- top customers
create or replace function public.report_top_customers(p_from date, p_to date, p_branch uuid default null, p_limit integer default 20)
returns jsonb language plpgsql stable security definer set search_path = public as $$
declare v_biz uuid; v_tz text; v_b uuid;
begin
  v_biz := app.require_perm('reports.view');
  v_b := app.scope_branch(p_branch);
  v_tz := app.tz(v_biz);
  return (
    with s as (
      select sa.customer_id, count(*) as invoices, sum(sa.total) as sales, max(sa.sale_date) as last_sale,
             sum(sa.total) / nullif(count(*), 0) as avg_ticket
      from sales sa
      where sa.business_id = v_biz and sa.status = 'completed' and sa.customer_id is not null and (v_b is null or sa.branch_id = v_b)
        and (sa.sale_date at time zone v_tz)::date between p_from and p_to
      group by sa.customer_id
    ), p as (
      select sa.customer_id, sum(si.net_amount - si.cost_amount) as profit
      from sale_items si join sales sa on sa.id = si.sale_id
      where sa.business_id = v_biz and sa.status = 'completed' and sa.customer_id is not null and (v_b is null or sa.branch_id = v_b)
        and (sa.sale_date at time zone v_tz)::date between p_from and p_to
      group by sa.customer_id
    ), r as (
      select rt.customer_id, sum(rt.total) as returns,
             sum((select coalesce(sum(ri.net_amount - ri.cost_amount), 0) from sales_return_items ri where ri.return_id = rt.id)) as return_profit
      from sales_returns rt
      where rt.business_id = v_biz and rt.customer_id is not null and (v_b is null or rt.branch_id = v_b)
        and (rt.return_date at time zone v_tz)::date between p_from and p_to
      group by rt.customer_id
    ), l as (
      select customer_id, sum(debit - credit) as balance from customer_ledger where business_id = v_biz group by customer_id
    ), t as (
      select c.id, c.code, c.name, c.phone, s.invoices, s.sales, coalesce(r.returns, 0) as returns, s.sales - coalesce(r.returns, 0) as net_sales,
             coalesce(p.profit, 0) - coalesce(r.return_profit, 0) as profit, s.avg_ticket, s.last_sale, coalesce(l.balance, 0) as balance
      from s join customers c on c.id = s.customer_id
      left join p on p.customer_id = s.customer_id left join r on r.customer_id = s.customer_id left join l on l.customer_id = s.customer_id
    ), tot as (select coalesce(sum(net_sales), 0) as all_net from t)
    select jsonb_build_object('from', p_from, 'to', p_to,
      'summary', jsonb_build_object('customers', (select count(*) from t), 'net_sales', (select all_net from tot)),
      'rows', coalesce((select jsonb_agg(jsonb_build_object('customer_id', x.id, 'code', x.code, 'name', x.name, 'phone', x.phone,
         'invoices', x.invoices, 'sales', x.sales, 'returns', x.returns, 'net_sales', x.net_sales, 'profit', x.profit,
         'avg_ticket', round(x.avg_ticket, 2), 'last_sale', x.last_sale, 'balance', x.balance,
         'share_pct', case when (select all_net from tot) > 0 then round(x.net_sales / (select all_net from tot) * 100, 2) else 0 end)
         order by x.net_sales desc)
         from (select * from t order by net_sales desc limit greatest(coalesce(p_limit, 20), 1)) x), '[]'::jsonb)));
end $$;

-- ---------------------------------------------------------------- analytics
create or replace function app.kpi_block(p_biz uuid, p_tz text, p_from date, p_to date, p_branch uuid) returns jsonb
language sql stable security definer set search_path = public as $$
  with s as (
    select sa.id, sa.total, sa.customer_id, sa.item_discount + sa.invoice_discount as disc
    from sales sa
    where sa.business_id = p_biz and sa.status = 'completed' and (p_branch is null or sa.branch_id = p_branch)
      and (sa.sale_date at time zone p_tz)::date between p_from and p_to
  ), li as (
    select coalesce(sum(si.quantity), 0) as qty, coalesce(sum(si.net_amount - si.cost_amount), 0) as gp, coalesce(sum(si.net_amount), 0) as rev
    from sale_items si where si.sale_id in (select id from s)
  ), rt as (
    select coalesce(sum(r.total), 0) as total,
           coalesce(sum((select sum(ri.net_amount - ri.cost_amount) from sales_return_items ri where ri.return_id = r.id)), 0) as gp,
           coalesce(sum((select sum(ri.net_amount) from sales_return_items ri where ri.return_id = r.id)), 0) as rev
    from sales_returns r
    where r.business_id = p_biz and (p_branch is null or r.branch_id = p_branch) and (r.return_date at time zone p_tz)::date between p_from and p_to
  ), cu as (
    select count(distinct customer_id) as active, count(*) filter (where n >= 2) as repeat_c
    from (select customer_id, count(*) as n from s where customer_id is not null group by customer_id) x
  )
  select jsonb_build_object(
    'invoices', (select count(*) from s), 'sales', (select coalesce(sum(total), 0) from s), 'returns', (select total from rt),
    'net_sales', (select coalesce(sum(total), 0) from s) - (select total from rt),
    'items', (select qty from li),
    'avg_basket', (select round(coalesce(sum(total), 0) / nullif(count(*), 0), 2) from s),
    'gross_profit', (select gp from li) - (select gp from rt),
    'margin_pct', case when (select rev from li) - (select rev from rt) <> 0
                       then round(((select gp from li) - (select gp from rt)) / ((select rev from li) - (select rev from rt)) * 100, 2) else 0 end,
    'discount', (select coalesce(sum(disc), 0) from s),
    'new_customers', (select count(*) from customers c where c.business_id = p_biz and (c.created_at at time zone p_tz)::date between p_from and p_to),
    'active_customers', (select active from cu), 'repeat_customers', (select repeat_c from cu))
$$;

-- Current period against the period of the same length just before it, plus when the shop sells.
create or replace function public.analytics_overview(p_from date, p_to date, p_branch uuid default null) returns jsonb
language plpgsql stable security definer set search_path = public as $$
declare v_biz uuid; v_tz text; v_b uuid; v_days integer; v_pf date; v_pt date; cur jsonb; prev jsonb;
begin
  v_biz := app.require_perm('reports.view');
  v_b := app.scope_branch(p_branch);
  v_tz := app.tz(v_biz);
  if p_from is null or p_to is null or p_to < p_from then raise exception 'Choose a valid date range.'; end if;
  v_days := p_to - p_from + 1;
  v_pt := p_from - 1; v_pf := v_pt - (v_days - 1);
  cur := app.kpi_block(v_biz, v_tz, p_from, p_to, v_b);
  prev := app.kpi_block(v_biz, v_tz, v_pf, v_pt, v_b);
  return jsonb_build_object(
    'from', p_from, 'to', p_to, 'previous_from', v_pf, 'previous_to', v_pt, 'current', cur, 'previous', prev,
    'by_weekday', coalesce((
      select jsonb_agg(jsonb_build_object('dow', d.dow, 'label', d.label, 'sales', coalesce(x.sales, 0), 'invoices', coalesce(x.n, 0)) order by d.dow)
      from (values (1, 'Mon'), (2, 'Tue'), (3, 'Wed'), (4, 'Thu'), (5, 'Fri'), (6, 'Sat'), (7, 'Sun')) as d(dow, label)
      left join (select extract(isodow from sale_date at time zone v_tz)::int as dow, sum(total) as sales, count(*) as n
                 from sales where business_id = v_biz and status = 'completed' and (v_b is null or branch_id = v_b)
                   and (sale_date at time zone v_tz)::date between p_from and p_to group by 1) x on x.dow = d.dow), '[]'::jsonb),
    'by_hour', coalesce((
      select jsonb_agg(jsonb_build_object('hour', h.hr, 'sales', coalesce(x.sales, 0), 'invoices', coalesce(x.n, 0)) order by h.hr)
      from generate_series(0, 23) as h(hr)
      left join (select extract(hour from sale_date at time zone v_tz)::int as hr, sum(total) as sales, count(*) as n
                 from sales where business_id = v_biz and status = 'completed' and (v_b is null or branch_id = v_b)
                   and (sale_date at time zone v_tz)::date between p_from and p_to group by 1) x on x.hr = h.hr), '[]'::jsonb),
    'category_share', coalesce((
      select jsonb_agg(jsonb_build_object('label', y.label, 'sales', y.sales,
               'pct', case when t.total > 0 then round(y.sales / t.total * 100, 2) else 0 end) order by y.sales desc)
      from (select coalesce(c.name, 'Uncategorised') as label, sum(si.line_total) as sales
            from sale_items si join sales s on s.id = si.sale_id join products pr on pr.id = si.product_id left join categories c on c.id = pr.category_id
            where s.business_id = v_biz and s.status = 'completed' and (v_b is null or s.branch_id = v_b)
              and (s.sale_date at time zone v_tz)::date between p_from and p_to group by 1) y
      cross join (select coalesce(sum(si.line_total), 0) as total from sale_items si join sales s on s.id = si.sale_id
                  where s.business_id = v_biz and s.status = 'completed' and (v_b is null or s.branch_id = v_b)
                    and (s.sale_date at time zone v_tz)::date between p_from and p_to) t), '[]'::jsonb));
end $$;

-- Which products carry the business (ABC), which sit unsold, and how fast stock turns.
-- A = products making the first 80 percent of revenue, B = the next 15, C = the rest.
create or replace function public.analytics_products(p_from date, p_to date, p_branch uuid default null, p_dead_days integer default 60)
returns jsonb language plpgsql stable security definer set search_path = public as $$
declare v_biz uuid; v_tz text; v_b uuid; v_today date; v_cogs numeric; v_stock numeric; v_days integer;
begin
  v_biz := app.require_perm('reports.view');
  v_b := app.scope_branch(p_branch);
  v_tz := app.tz(v_biz);
  v_today := app.today(v_biz);
  v_days := greatest(p_to - p_from + 1, 1);
  select coalesce(sum(si.cost_amount), 0) into v_cogs from sale_items si join sales s on s.id = si.sale_id
  where s.business_id = v_biz and s.status = 'completed' and (v_b is null or s.branch_id = v_b)
    and (s.sale_date at time zone v_tz)::date between p_from and p_to;
  select coalesce(sum(greatest(sl.quantity, 0) * pr.avg_cost), 0) into v_stock from stock_levels sl join products pr on pr.id = sl.product_id
  where sl.business_id = v_biz and (v_b is null or sl.branch_id = v_b);
  return jsonb_build_object(
    'from', p_from, 'to', p_to,
    'turnover', jsonb_build_object('cogs', v_cogs, 'stock_value', v_stock,
       'turns', case when v_stock > 0 then round(v_cogs / v_stock, 2) end,
       'days_of_stock', case when v_cogs > 0 then round(v_stock / (v_cogs / v_days), 1) end),
    'abc', coalesce((
      select jsonb_agg(jsonb_build_object('product_id', q.pid, 'name', q.name, 'quantity', q.qty, 'revenue', q.rev, 'profit', q.profit,
               'share_pct', q.share, 'cumulative_pct', q.cum, 'class', case when q.cum - q.share < 80 then 'A' when q.cum - q.share < 95 then 'B' else 'C' end)
               order by q.rev desc)
      from (
        select z.*, round(z.rev / nullif(sum(z.rev) over (), 0) * 100, 2) as share,
               round(sum(z.rev) over (order by z.rev desc, z.pid) / nullif(sum(z.rev) over (), 0) * 100, 2) as cum
        from (select si.product_id as pid, max(si.product_name) as name, sum(si.quantity) as qty, sum(si.net_amount) as rev,
                     sum(si.net_amount - si.cost_amount) as profit
              from sale_items si join sales s on s.id = si.sale_id
              where s.business_id = v_biz and s.status = 'completed' and (v_b is null or s.branch_id = v_b)
                and (s.sale_date at time zone v_tz)::date between p_from and p_to
              group by si.product_id) z where z.rev > 0
        order by z.rev desc limit 150) q), '[]'::jsonb),
    'dead_stock', coalesce((
      select jsonb_agg(jsonb_build_object('product_id', d.id, 'name', d.name, 'sku', d.sku, 'quantity', d.qty, 'stock_value', d.val,
               'last_sale', d.last_sale, 'days_since_sale', case when d.last_sale is null then null else v_today - d.last_sale end) order by d.val desc)
      from (
        select pr.id, pr.name, pr.sku, sum(sl.quantity) as qty, sum(greatest(sl.quantity, 0)) * pr.avg_cost as val,
               (select max((s.sale_date at time zone v_tz)::date) from sale_items si join sales s on s.id = si.sale_id
                where si.product_id = pr.id and s.status = 'completed' and (v_b is null or s.branch_id = v_b)) as last_sale
        from products pr join stock_levels sl on sl.product_id = pr.id and (v_b is null or sl.branch_id = v_b)
        where pr.business_id = v_biz and pr.is_active and pr.track_stock
        group by pr.id, pr.name, pr.sku, pr.avg_cost
        having sum(sl.quantity) > 0
      ) d where d.last_sale is null or v_today - d.last_sale >= greatest(p_dead_days, 1)), '[]'::jsonb));
end $$;

-- ---------------------------------------------------------------- sales series (day, week, month, year)
create or replace function public.sales_series(p_from date, p_to date, p_granularity text default 'day', p_branch uuid default null)
returns jsonb language plpgsql stable security definer set search_path = public as $$
declare v_biz uuid; v_tz text; v_b uuid; v_can boolean;
begin
  v_biz := app.require_perm('dashboard.view');
  v_can := app.has_perm('reports.view');
  v_b := app.scope_branch(p_branch);
  v_tz := app.tz(v_biz);
  if p_granularity not in ('day', 'week', 'month', 'year') then raise exception 'Invalid period.'; end if;
  return coalesce((
    with s as (
      select date_trunc(p_granularity, sa.sale_date at time zone v_tz)::date as k, sum(sa.total) as sales, count(*) as invoices
      from sales sa where sa.business_id = v_biz and sa.status = 'completed' and (v_b is null or sa.branch_id = v_b)
        and (sa.sale_date at time zone v_tz)::date between p_from and p_to group by 1
    ), p as (
      select date_trunc(p_granularity, sa.sale_date at time zone v_tz)::date as k, sum(si.net_amount - si.cost_amount) as profit
      from sale_items si join sales sa on sa.id = si.sale_id
      where sa.business_id = v_biz and sa.status = 'completed' and (v_b is null or sa.branch_id = v_b)
        and (sa.sale_date at time zone v_tz)::date between p_from and p_to group by 1
    ), r as (
      select date_trunc(p_granularity, rt.return_date at time zone v_tz)::date as k, sum(rt.total) as returns
      from sales_returns rt where rt.business_id = v_biz and (v_b is null or rt.branch_id = v_b)
        and (rt.return_date at time zone v_tz)::date between p_from and p_to group by 1
    ), ks as (select k from s union select k from r)
    select jsonb_agg(jsonb_build_object('period', ks.k, 'sales', coalesce(s.sales, 0), 'invoices', coalesce(s.invoices, 0),
             'returns', coalesce(r.returns, 0), 'profit', case when v_can then coalesce(p.profit, 0) end) order by ks.k)
    from ks left join s on s.k = ks.k left join p on p.k = ks.k left join r on r.k = ks.k), '[]'::jsonb);
end $$;
