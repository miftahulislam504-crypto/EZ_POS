-- EZ POS - Phase 3 - 0017: advanced reports. Every figure follows docs/ACCOUNTING_RULES.md (Phase 3 section).
-- All functions need reports.view, use the business time zone, and force a restricted user's branch.

-- ---------------------------------------------------------------- profit and loss
-- p_group: none | product | category | brand | branch | day | month
-- Rows carry sales, returns, revenue (ex tax), cost of goods sold, gross profit, service charges, expenses and stock
-- write-offs. Expenses and service charges cannot be traced to a product, so product, category and brand rows stop
-- at gross profit less write-offs and show net_profit as null; the summary always has the full picture.
create or replace function public.report_profit_loss(p_from date, p_to date, p_branch uuid default null, p_group text default 'none')
returns jsonb language plpgsql stable security definer set search_path = public as $$
declare v_biz uuid; v_tz text; v_b uuid; v_res jsonb;
begin
  v_biz := app.require_perm('reports.view');
  v_b := app.scope_branch(p_branch);
  v_tz := app.tz(v_biz);
  if p_group not in ('none', 'product', 'category', 'brand', 'branch', 'day', 'month') then raise exception 'Invalid grouping.'; end if;
  if p_from is null or p_to is null or p_to < p_from then raise exception 'Choose a valid date range.'; end if;

  with facts as (
    -- sale lines
    select case p_group when 'product' then si.product_id::text when 'category' then coalesce(pr.category_id::text, '-')
             when 'brand' then coalesce(pr.brand_id::text, '-') when 'branch' then s.branch_id::text
             when 'day' then ((s.sale_date at time zone v_tz)::date)::text
             when 'month' then to_char(s.sale_date at time zone v_tz, 'YYYY-MM') else 'all' end as k,
           case p_group when 'product' then si.product_name when 'category' then coalesce(c.name, 'Uncategorised')
             when 'brand' then coalesce(br.name, 'No brand') when 'branch' then b.name
             when 'day' then ((s.sale_date at time zone v_tz)::date)::text
             when 'month' then to_char(s.sale_date at time zone v_tz, 'YYYY-MM') else 'All' end as label,
           si.line_total as sales, 0::numeric as returns, si.tax_amount as tax, si.net_amount as revenue,
           si.cost_amount as cogs, 0::numeric as service, 0::numeric as expenses, 0::numeric as writeoffs
    from sale_items si
    join sales s on s.id = si.sale_id
    join products pr on pr.id = si.product_id
    left join categories c on c.id = pr.category_id
    left join brands br on br.id = pr.brand_id
    left join branches b on b.id = s.branch_id
    where s.business_id = v_biz and s.status = 'completed' and (v_b is null or s.branch_id = v_b)
      and (s.sale_date at time zone v_tz)::date between p_from and p_to
    union all
    -- returned lines
    select case p_group when 'product' then ri.product_id::text when 'category' then coalesce(pr.category_id::text, '-')
             when 'brand' then coalesce(pr.brand_id::text, '-') when 'branch' then r.branch_id::text
             when 'day' then ((r.return_date at time zone v_tz)::date)::text
             when 'month' then to_char(r.return_date at time zone v_tz, 'YYYY-MM') else 'all' end,
           case p_group when 'product' then ri.product_name when 'category' then coalesce(c.name, 'Uncategorised')
             when 'brand' then coalesce(br.name, 'No brand') when 'branch' then b.name
             when 'day' then ((r.return_date at time zone v_tz)::date)::text
             when 'month' then to_char(r.return_date at time zone v_tz, 'YYYY-MM') else 'All' end,
           0, ri.line_total, -ri.tax_amount, -ri.net_amount, -ri.cost_amount, 0, 0, 0
    from sales_return_items ri
    join sales_returns r on r.id = ri.return_id
    join products pr on pr.id = ri.product_id
    left join categories c on c.id = pr.category_id
    left join brands br on br.id = pr.brand_id
    left join branches b on b.id = r.branch_id
    where r.business_id = v_biz and (v_b is null or r.branch_id = v_b)
      and (r.return_date at time zone v_tz)::date between p_from and p_to
    union all
    -- installment service charges (recognised at the sale)
    select case when p_group in ('product', 'category', 'brand') then '__x' when p_group = 'branch' then s.branch_id::text
             when 'day' = p_group then ((s.sale_date at time zone v_tz)::date)::text
             when 'month' = p_group then to_char(s.sale_date at time zone v_tz, 'YYYY-MM') else 'all' end,
           case when p_group = 'branch' then b.name when p_group = 'day' then ((s.sale_date at time zone v_tz)::date)::text
             when p_group = 'month' then to_char(s.sale_date at time zone v_tz, 'YYYY-MM') else 'All' end,
           0, 0, 0, 0, 0, s.finance_charge, 0, 0
    from sales s left join branches b on b.id = s.branch_id
    where s.business_id = v_biz and s.status = 'completed' and s.finance_charge > 0 and (v_b is null or s.branch_id = v_b)
      and (s.sale_date at time zone v_tz)::date between p_from and p_to
    union all
    -- operating expenses
    select case when p_group in ('product', 'category', 'brand') then '__x' when p_group = 'branch' then coalesce(e.branch_id::text, '-')
             when p_group = 'day' then e.expense_date::text when p_group = 'month' then to_char(e.expense_date, 'YYYY-MM') else 'all' end,
           case when p_group = 'branch' then coalesce(b.name, 'Unassigned') when p_group = 'day' then e.expense_date::text
             when p_group = 'month' then to_char(e.expense_date, 'YYYY-MM') else 'All' end,
           0, 0, 0, 0, 0, 0, e.amount, 0
    from expenses e left join branches b on b.id = e.branch_id
    where e.business_id = v_biz and e.status = 'approved' and (v_b is null or e.branch_id = v_b)
      and e.expense_date between p_from and p_to
    union all
    -- stock written off: damage, loss, expiry and downward corrections, at cost
    select case p_group when 'product' then m.product_id::text when 'category' then coalesce(pr.category_id::text, '-')
             when 'brand' then coalesce(pr.brand_id::text, '-') when 'branch' then m.branch_id::text
             when 'day' then ((m.created_at at time zone v_tz)::date)::text
             when 'month' then to_char(m.created_at at time zone v_tz, 'YYYY-MM') else 'all' end,
           case p_group when 'product' then pr.name when 'category' then coalesce(c.name, 'Uncategorised')
             when 'brand' then coalesce(br.name, 'No brand') when 'branch' then b.name
             when 'day' then ((m.created_at at time zone v_tz)::date)::text
             when 'month' then to_char(m.created_at at time zone v_tz, 'YYYY-MM') else 'All' end,
           0, 0, 0, 0, 0, 0, 0, -m.quantity * m.unit_cost
    from stock_movements m
    join products pr on pr.id = m.product_id
    left join categories c on c.id = pr.category_id
    left join brands br on br.id = pr.brand_id
    left join branches b on b.id = m.branch_id
    where m.business_id = v_biz and m.bucket = 'quantity' and m.quantity < 0
      and m.movement_type in ('adjust_damage', 'adjust_loss', 'adjust_expired', 'adjust_decrease')
      and (v_b is null or m.branch_id = v_b)
      and (m.created_at at time zone v_tz)::date between p_from and p_to
  ), agg as (
    select k, max(label) as label, sum(sales) as sales, sum(returns) as returns, sum(tax) as tax, sum(revenue) as revenue,
           sum(cogs) as cogs, sum(service) as service, sum(expenses) as expenses, sum(writeoffs) as writeoffs
    from facts group by k
  ), tot as (
    select coalesce(sum(sales), 0) as sales, coalesce(sum(returns), 0) as returns, coalesce(sum(tax), 0) as tax,
           coalesce(sum(revenue), 0) as revenue, coalesce(sum(cogs), 0) as cogs, coalesce(sum(service), 0) as service,
           coalesce(sum(expenses), 0) as expenses, coalesce(sum(writeoffs), 0) as writeoffs
    from facts
  )
  select jsonb_build_object(
    'from', p_from, 'to', p_to, 'group', p_group, 'branch_id', v_b,
    'summary', (select jsonb_build_object(
        'gross_sales', t.sales, 'sales_returns', t.returns, 'net_sales', t.sales - t.returns, 'tax', t.tax,
        'revenue', t.revenue, 'cogs', t.cogs, 'gross_profit', t.revenue - t.cogs,
        'margin_pct', case when t.revenue <> 0 then round((t.revenue - t.cogs) / t.revenue * 100, 2) else 0 end,
        'service_charges', t.service, 'expenses', t.expenses, 'write_offs', t.writeoffs,
        'net_profit', t.revenue - t.cogs + t.service - t.expenses - t.writeoffs) from tot t),
    'rows', coalesce((
      select jsonb_agg(jsonb_build_object(
        'key', a.k, 'label', a.label, 'sales', a.sales, 'returns', a.returns, 'net_sales', a.sales - a.returns,
        'revenue', a.revenue, 'cogs', a.cogs, 'gross_profit', a.revenue - a.cogs,
        'margin_pct', case when a.revenue <> 0 then round((a.revenue - a.cogs) / a.revenue * 100, 2) else 0 end,
        'service_charges', a.service, 'expenses', a.expenses, 'write_offs', a.writeoffs,
        'net_profit', case when p_group in ('product', 'category', 'brand') then null
                           else a.revenue - a.cogs + a.service - a.expenses - a.writeoffs end)
        order by case when p_group in ('day', 'month') then a.k end asc, (a.revenue - a.cogs) desc)
      from agg a where a.k <> '__x'), '[]'::jsonb))
  into v_res;
  return v_res;
end $$;

-- ---------------------------------------------------------------- sales by dimension
-- p_dim: product | category | brand | customer | cashier | branch | payment_method | day | week | month | year
create or replace function public.report_sales_by(p_from date, p_to date, p_dim text, p_branch uuid default null, p_limit integer default 300)
returns jsonb language plpgsql stable security definer set search_path = public as $$
declare v_biz uuid; v_tz text; v_b uuid; v_rows jsonb; v_sum jsonb;
begin
  v_biz := app.require_perm('reports.view');
  v_b := app.scope_branch(p_branch);
  v_tz := app.tz(v_biz);
  if p_dim not in ('product', 'category', 'brand', 'customer', 'cashier', 'branch', 'payment_method', 'day', 'week', 'month', 'year') then
    raise exception 'Invalid report type.';
  end if;
  if p_from is null or p_to is null or p_to < p_from then raise exception 'Choose a valid date range.'; end if;

  if p_dim = 'payment_method' then
    select coalesce(jsonb_agg(jsonb_build_object('key', x.k, 'label', x.label, 'invoices', x.invoices, 'quantity', 0,
             'sales', x.amount, 'returns', 0, 'net_sales', x.amount, 'revenue', 0, 'cogs', 0, 'profit', 0) order by x.amount desc), '[]'::jsonb)
      into v_rows
    from (
      select a.id::text as k, a.name as label, count(distinct s.id) as invoices, sum(sp.amount) as amount
      from sale_payments sp join sales s on s.id = sp.sale_id join payment_accounts a on a.id = sp.account_id
      where s.business_id = v_biz and s.status = 'completed' and (v_b is null or s.branch_id = v_b)
        and (s.sale_date at time zone v_tz)::date between p_from and p_to
      group by a.id, a.name) x;
    select jsonb_build_object('sales', coalesce(sum((e->>'sales')::numeric), 0), 'invoices', coalesce(sum((e->>'invoices')::numeric), 0))
      into v_sum from jsonb_array_elements(v_rows) e;
    return jsonb_build_object('dim', p_dim, 'from', p_from, 'to', p_to, 'summary', v_sum, 'rows', v_rows,
                              'note', 'Money received at the counter by payment method. Later due collections are in the collection report.');
  end if;

  with parts as (
    select case p_dim when 'product' then si.product_id::text when 'category' then coalesce(pr.category_id::text, '-')
             when 'brand' then coalesce(pr.brand_id::text, '-') when 'customer' then coalesce(s.customer_id::text, '-')
             when 'cashier' then coalesce(s.cashier_id::text, '-') when 'branch' then s.branch_id::text
             when 'day' then ((s.sale_date at time zone v_tz)::date)::text
             when 'week' then (date_trunc('week', s.sale_date at time zone v_tz)::date)::text
             when 'month' then to_char(s.sale_date at time zone v_tz, 'YYYY-MM')
             else to_char(s.sale_date at time zone v_tz, 'YYYY') end as k,
           case p_dim when 'product' then si.product_name when 'category' then coalesce(c.name, 'Uncategorised')
             when 'brand' then coalesce(br.name, 'No brand') when 'customer' then coalesce(cu.name, 'Walk-in customer')
             when 'cashier' then coalesce(m.full_name, 'Unknown') when 'branch' then b.name
             when 'day' then ((s.sale_date at time zone v_tz)::date)::text
             when 'week' then 'Week of ' || (date_trunc('week', s.sale_date at time zone v_tz)::date)::text
             when 'month' then to_char(s.sale_date at time zone v_tz, 'YYYY-MM')
             else to_char(s.sale_date at time zone v_tz, 'YYYY') end as label,
           s.id as sale_id, si.quantity as qty, si.line_total as sales, 0::numeric as returns, si.net_amount as revenue, si.cost_amount as cogs
    from sale_items si
    join sales s on s.id = si.sale_id
    join products pr on pr.id = si.product_id
    left join categories c on c.id = pr.category_id
    left join brands br on br.id = pr.brand_id
    left join customers cu on cu.id = s.customer_id
    left join business_members m on m.user_id = s.cashier_id and m.business_id = s.business_id
    left join branches b on b.id = s.branch_id
    where s.business_id = v_biz and s.status = 'completed' and (v_b is null or s.branch_id = v_b)
      and (s.sale_date at time zone v_tz)::date between p_from and p_to
    union all
    select case p_dim when 'product' then ri.product_id::text when 'category' then coalesce(pr.category_id::text, '-')
             when 'brand' then coalesce(pr.brand_id::text, '-') when 'customer' then coalesce(r.customer_id::text, '-')
             when 'cashier' then coalesce(s.cashier_id::text, '-') when 'branch' then r.branch_id::text
             when 'day' then ((r.return_date at time zone v_tz)::date)::text
             when 'week' then (date_trunc('week', r.return_date at time zone v_tz)::date)::text
             when 'month' then to_char(r.return_date at time zone v_tz, 'YYYY-MM')
             else to_char(r.return_date at time zone v_tz, 'YYYY') end,
           case p_dim when 'product' then ri.product_name when 'category' then coalesce(c.name, 'Uncategorised')
             when 'brand' then coalesce(br.name, 'No brand') when 'customer' then coalesce(cu.name, 'Walk-in customer')
             when 'cashier' then coalesce(m.full_name, 'Unknown') when 'branch' then b.name
             when 'day' then ((r.return_date at time zone v_tz)::date)::text
             when 'week' then 'Week of ' || (date_trunc('week', r.return_date at time zone v_tz)::date)::text
             when 'month' then to_char(r.return_date at time zone v_tz, 'YYYY-MM')
             else to_char(r.return_date at time zone v_tz, 'YYYY') end,
           null::uuid, -ri.quantity, 0, ri.line_total, -ri.net_amount, -ri.cost_amount
    from sales_return_items ri
    join sales_returns r on r.id = ri.return_id
    join sales s on s.id = r.sale_id
    join products pr on pr.id = ri.product_id
    left join categories c on c.id = pr.category_id
    left join brands br on br.id = pr.brand_id
    left join customers cu on cu.id = r.customer_id
    left join business_members m on m.user_id = s.cashier_id and m.business_id = s.business_id
    left join branches b on b.id = r.branch_id
    where r.business_id = v_biz and (v_b is null or r.branch_id = v_b)
      and (r.return_date at time zone v_tz)::date between p_from and p_to
  ), agg as (
    select k, max(label) as label, count(distinct sale_id) as invoices, sum(qty) as qty, sum(sales) as sales,
           sum(returns) as returns, sum(revenue) as revenue, sum(cogs) as cogs
    from parts group by k
  )
  select coalesce(jsonb_agg(jsonb_build_object('key', a.k, 'label', a.label, 'invoices', a.invoices, 'quantity', a.qty,
           'sales', a.sales, 'returns', a.returns, 'net_sales', a.sales - a.returns, 'revenue', a.revenue, 'cogs', a.cogs,
           'profit', a.revenue - a.cogs)
           order by case when p_dim in ('day', 'week', 'month', 'year') then a.k end asc, a.sales desc)
           filter (where true), '[]'::jsonb),
         jsonb_build_object('sales', coalesce(sum(a.sales), 0), 'returns', coalesce(sum(a.returns), 0),
           'net_sales', coalesce(sum(a.sales - a.returns), 0), 'profit', coalesce(sum(a.revenue - a.cogs), 0),
           'invoices', coalesce(sum(a.invoices), 0), 'quantity', coalesce(sum(a.qty), 0), 'rows', count(*))
  into v_rows, v_sum
  from (select * from agg order by sales desc limit greatest(coalesce(p_limit, 300), 1)) a;

  return jsonb_build_object('dim', p_dim, 'from', p_from, 'to', p_to, 'summary', v_sum, 'rows', v_rows);
end $$;

-- ---------------------------------------------------------------- discount report
create or replace function public.report_discounts(p_from date, p_to date, p_branch uuid default null) returns jsonb
language plpgsql stable security definer set search_path = public as $$
declare v_biz uuid; v_tz text; v_b uuid;
begin
  v_biz := app.require_perm('reports.view');
  v_b := app.scope_branch(p_branch);
  v_tz := app.tz(v_biz);
  return (
    with d as (
      select s.id, s.invoice_no, s.sale_date, s.subtotal, s.item_discount, s.invoice_discount,
             s.item_discount + s.invoice_discount as discount, s.total, coalesce(cu.name, 'Walk-in customer') as customer,
             coalesce(m.full_name, 'Unknown') as cashier, s.cashier_id, b.name as branch
      from sales s
      left join customers cu on cu.id = s.customer_id
      left join business_members m on m.user_id = s.cashier_id and m.business_id = s.business_id
      left join branches b on b.id = s.branch_id
      where s.business_id = v_biz and s.status = 'completed' and (v_b is null or s.branch_id = v_b)
        and (s.sale_date at time zone v_tz)::date between p_from and p_to
        and s.item_discount + s.invoice_discount > 0
    )
    select jsonb_build_object(
      'from', p_from, 'to', p_to,
      'summary', jsonb_build_object('invoices', count(*), 'item_discount', coalesce(sum(item_discount), 0),
                 'invoice_discount', coalesce(sum(invoice_discount), 0), 'discount', coalesce(sum(discount), 0),
                 'avg_percent', case when coalesce(sum(subtotal), 0) > 0 then round(sum(discount) / sum(subtotal) * 100, 2) else 0 end),
      'by_cashier', coalesce((select jsonb_agg(jsonb_build_object('cashier', c.cashier, 'invoices', c.n, 'discount', c.disc) order by c.disc desc)
                              from (select cashier, count(*) as n, sum(discount) as disc from d group by cashier) c), '[]'::jsonb),
      'rows', coalesce((select jsonb_agg(jsonb_build_object('id', x.id, 'invoice_no', x.invoice_no, 'date', x.sale_date,
                 'customer', x.customer, 'cashier', x.cashier, 'branch', x.branch, 'subtotal', x.subtotal,
                 'item_discount', x.item_discount, 'invoice_discount', x.invoice_discount, 'discount', x.discount,
                 'percent', case when x.subtotal > 0 then round(x.discount / x.subtotal * 100, 2) else 0 end, 'total', x.total)
                 order by x.discount desc) from (select * from d order by discount desc limit 500) x), '[]'::jsonb))
    from d);
end $$;

-- ---------------------------------------------------------------- tax / VAT report
create or replace function public.report_tax(p_from date, p_to date, p_branch uuid default null) returns jsonb
language plpgsql stable security definer set search_path = public as $$
declare v_biz uuid; v_tz text; v_b uuid;
begin
  v_biz := app.require_perm('reports.view');
  v_b := app.scope_branch(p_branch);
  v_tz := app.tz(v_biz);
  return (
    with t as (
      select si.tax_rate as rate, si.net_amount as net, si.tax_amount as tax, 0::numeric as rnet, 0::numeric as rtax
      from sale_items si join sales s on s.id = si.sale_id
      where s.business_id = v_biz and s.status = 'completed' and (v_b is null or s.branch_id = v_b)
        and (s.sale_date at time zone v_tz)::date between p_from and p_to
      union all
      select si.tax_rate, 0, 0, ri.net_amount, ri.tax_amount
      from sales_return_items ri join sales_returns r on r.id = ri.return_id join sale_items si on si.id = ri.sale_item_id
      where r.business_id = v_biz and (v_b is null or r.branch_id = v_b)
        and (r.return_date at time zone v_tz)::date between p_from and p_to
    ), g as (
      select rate, sum(net) as net, sum(tax) as tax, sum(rnet) as rnet, sum(rtax) as rtax from t group by rate
    )
    select jsonb_build_object(
      'from', p_from, 'to', p_to,
      'summary', jsonb_build_object('taxable_sales', coalesce(sum(net - rnet), 0), 'tax_collected', coalesce(sum(tax), 0),
                 'tax_returned', coalesce(sum(rtax), 0), 'net_tax', coalesce(sum(tax - rtax), 0)),
      'rows', coalesce(jsonb_agg(jsonb_build_object('rate', rate, 'taxable', net, 'tax', tax, 'returned_taxable', rnet,
                 'returned_tax', rtax, 'net_tax', tax - rtax) order by rate), '[]'::jsonb))
    from g);
end $$;

-- ---------------------------------------------------------------- sales return and refund report
create or replace function public.report_returns(p_from date, p_to date, p_branch uuid default null) returns jsonb
language plpgsql stable security definer set search_path = public as $$
declare v_biz uuid; v_tz text; v_b uuid;
begin
  v_biz := app.require_perm('reports.view');
  v_b := app.scope_branch(p_branch);
  v_tz := app.tz(v_biz);
  return (
    with r as (
      select rt.id, rt.return_no, rt.return_date, rt.total, rt.refund_amount, rt.due_adjusted, rt.refund_mode, rt.reason,
             s.invoice_no, coalesce(cu.name, 'Walk-in customer') as customer, coalesce(m.full_name, 'Unknown') as by_user, b.name as branch
      from sales_returns rt
      join sales s on s.id = rt.sale_id
      left join customers cu on cu.id = rt.customer_id
      left join business_members m on m.user_id = rt.created_by and m.business_id = rt.business_id
      left join branches b on b.id = rt.branch_id
      where rt.business_id = v_biz and (v_b is null or rt.branch_id = v_b)
        and (rt.return_date at time zone v_tz)::date between p_from and p_to
    )
    select jsonb_build_object(
      'from', p_from, 'to', p_to,
      'summary', jsonb_build_object('returns', count(*), 'total', coalesce(sum(total), 0), 'refunded', coalesce(sum(refund_amount), 0),
                 'adjusted_against_due', coalesce(sum(due_adjusted), 0),
                 'kept_as_credit', coalesce(sum(total - refund_amount - due_adjusted), 0)),
      'rows', coalesce(jsonb_agg(jsonb_build_object('id', id, 'return_no', return_no, 'date', return_date, 'invoice_no', invoice_no,
                 'customer', customer, 'by', by_user, 'branch', branch, 'total', total, 'refund_amount', refund_amount,
                 'mode', refund_mode, 'reason', reason) order by return_date desc), '[]'::jsonb))
    from r);
end $$;

-- ---------------------------------------------------------------- collection report
-- Money received from customers: at the counter, later due payments and installments, less refunds paid back on voids.
-- p_group: day | method | user | source | branch
create or replace function public.report_collections(p_from date, p_to date, p_group text default 'day', p_branch uuid default null)
returns jsonb language plpgsql stable security definer set search_path = public as $$
declare v_biz uuid; v_tz text; v_b uuid;
begin
  v_biz := app.require_perm('reports.view');
  v_b := app.scope_branch(p_branch);
  v_tz := app.tz(v_biz);
  if p_group not in ('day', 'method', 'user', 'source', 'branch') then raise exception 'Invalid grouping.'; end if;
  return (
    with t as (
      select case p_group when 'day' then ((x.txn_date at time zone v_tz)::date)::text when 'method' then a.id::text
               when 'user' then coalesce(x.created_by::text, '-') when 'source' then x.source_type else coalesce(x.branch_id::text, '-') end as k,
             case p_group when 'day' then ((x.txn_date at time zone v_tz)::date)::text when 'method' then a.name
               when 'user' then coalesce(m.full_name, 'Unknown')
               when 'source' then case x.source_type when 'sale_payment' then 'At the counter' when 'customer_payment' then 'Due collections'
                                   when 'installment_payment' then 'Installments' when 'customer_payment_void' then 'Payment reversal' else 'Refund on void' end
               else coalesce(b.name, 'Unassigned') end as label,
             case when x.direction = 'in' then x.amount else -x.amount end as amt
      from account_transactions x
      join payment_accounts a on a.id = x.account_id
      left join business_members m on m.user_id = x.created_by and m.business_id = x.business_id
      left join branches b on b.id = x.branch_id
      where x.business_id = v_biz and x.source_type in ('sale_payment', 'customer_payment', 'installment_payment', 'sale_void', 'customer_payment_void')
        and (v_b is null or x.branch_id = v_b)
        and (x.txn_date at time zone v_tz)::date between p_from and p_to
    ), g as (select k, max(label) as label, sum(amt) as amount, count(*) as n from t group by k)
    select jsonb_build_object('from', p_from, 'to', p_to, 'group', p_group,
      'summary', jsonb_build_object('collected', coalesce(sum(amount), 0), 'transactions', coalesce(sum(n), 0)),
      'rows', coalesce(jsonb_agg(jsonb_build_object('key', k, 'label', label, 'amount', amount, 'transactions', n)
                order by case when p_group = 'day' then k end asc, amount desc), '[]'::jsonb))
    from g);
end $$;

-- ---------------------------------------------------------------- purchase report
-- p_dim: supplier | product | day | month | branch
create or replace function public.report_purchases(p_from date, p_to date, p_dim text default 'supplier', p_branch uuid default null)
returns jsonb language plpgsql stable security definer set search_path = public as $$
declare v_biz uuid; v_b uuid; v_sum jsonb; v_rows jsonb; v_ret numeric;
begin
  v_biz := app.require_perm('reports.view');
  v_b := app.scope_branch(p_branch);
  if p_dim not in ('supplier', 'product', 'day', 'month', 'branch') then raise exception 'Invalid grouping.'; end if;

  select coalesce(sum(total), 0) into v_ret from purchase_returns
  where business_id = v_biz and (v_b is null or branch_id = v_b)
    and (return_date at time zone app.tz(v_biz))::date between p_from and p_to;

  if p_dim = 'product' then
    select coalesce(jsonb_agg(jsonb_build_object('key', x.k, 'label', x.label, 'purchases', x.n, 'quantity', x.qty, 'total', x.amount,
             'paid', null, 'due', null) order by x.amount desc), '[]'::jsonb)
      into v_rows
    from (select pi.product_id::text as k, max(pr.name) as label, count(distinct pu.id) as n, sum(pi.quantity) as qty, sum(pi.line_total) as amount
          from purchase_items pi join purchases pu on pu.id = pi.purchase_id join products pr on pr.id = pi.product_id
          where pu.business_id = v_biz and pu.status = 'received' and (v_b is null or pu.branch_id = v_b)
            and pu.purchase_date between p_from and p_to
          group by pi.product_id) x;
  else
    select coalesce(jsonb_agg(jsonb_build_object('key', x.k, 'label', x.label, 'purchases', x.n, 'quantity', null, 'total', x.total,
             'paid', x.paid, 'due', x.due) order by case when p_dim in ('day', 'month') then x.k end asc, x.total desc), '[]'::jsonb)
      into v_rows
    from (select y.k, max(y.label) as label, count(*) as n, sum(y.total) as total, sum(y.paid) as paid, sum(y.due) as due
          from (select case p_dim when 'supplier' then pu.supplier_id::text when 'day' then pu.purchase_date::text
                         when 'month' then to_char(pu.purchase_date, 'YYYY-MM') else pu.branch_id::text end as k,
                       case p_dim when 'supplier' then su.name when 'day' then pu.purchase_date::text
                         when 'month' then to_char(pu.purchase_date, 'YYYY-MM') else b.name end as label,
                       pu.total, pu.paid_amount as paid, pu.due_amount as due
                from purchases pu join suppliers su on su.id = pu.supplier_id join branches b on b.id = pu.branch_id
                where pu.business_id = v_biz and pu.status = 'received' and (v_b is null or pu.branch_id = v_b)
                  and pu.purchase_date between p_from and p_to) y
          group by y.k) x;
  end if;

  select jsonb_build_object('purchases', count(*), 'total', coalesce(sum(total), 0), 'paid', coalesce(sum(paid_amount), 0),
           'due', coalesce(sum(due_amount), 0), 'returns', v_ret)
    into v_sum from purchases
  where business_id = v_biz and status = 'received' and (v_b is null or branch_id = v_b) and purchase_date between p_from and p_to;

  return jsonb_build_object('dim', p_dim, 'from', p_from, 'to', p_to, 'summary', v_sum, 'rows', v_rows);
end $$;

-- ---------------------------------------------------------------- expense report
-- p_dim: category | branch | employee | month | day | account
create or replace function public.report_expenses(p_from date, p_to date, p_dim text default 'category', p_branch uuid default null)
returns jsonb language plpgsql stable security definer set search_path = public as $$
declare v_biz uuid; v_b uuid;
begin
  v_biz := app.require_perm('reports.view');
  v_b := app.scope_branch(p_branch);
  if p_dim not in ('category', 'branch', 'employee', 'month', 'day', 'account') then raise exception 'Invalid grouping.'; end if;
  return (
    with e as (
      select case p_dim when 'category' then coalesce(x.category_id::text, '-') when 'branch' then coalesce(x.branch_id::text, '-')
               when 'employee' then coalesce(x.created_by::text, '-') when 'month' then to_char(x.expense_date, 'YYYY-MM')
               when 'day' then x.expense_date::text else x.account_id::text end as k,
             case p_dim when 'category' then coalesce(c.name, 'Uncategorised') when 'branch' then coalesce(b.name, 'Unassigned')
               when 'employee' then coalesce(m.full_name, 'Unknown') when 'month' then to_char(x.expense_date, 'YYYY-MM')
               when 'day' then x.expense_date::text else a.name end as label,
             x.amount, x.status
      from expenses x
      left join expense_categories c on c.id = x.category_id
      left join branches b on b.id = x.branch_id
      left join business_members m on m.user_id = x.created_by and m.business_id = x.business_id
      left join payment_accounts a on a.id = x.account_id
      where x.business_id = v_biz and (v_b is null or x.branch_id = v_b) and x.expense_date between p_from and p_to
    ), g as (
      select k, max(label) as label, count(*) as n, sum(amount) as amount from e where status = 'approved' group by k
    )
    select jsonb_build_object('dim', p_dim, 'from', p_from, 'to', p_to,
      'summary', jsonb_build_object('total', coalesce((select sum(amount) from g), 0), 'count', coalesce((select sum(n) from g), 0),
                 'pending', coalesce((select sum(amount) from e where status = 'pending'), 0),
                 'void', coalesce((select sum(amount) from e where status = 'void'), 0)),
      'rows', coalesce((select jsonb_agg(jsonb_build_object('key', k, 'label', label, 'count', n, 'amount', amount)
                order by case when p_dim in ('day', 'month') then k end asc, amount desc) from g), '[]'::jsonb)));
end $$;
