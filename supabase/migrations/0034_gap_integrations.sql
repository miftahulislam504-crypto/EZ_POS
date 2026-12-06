-- EZ POS - Gap pass - 0034: e-commerce channels, accounting export and the push-notification hand-off.
-- Applies on top of 0033.
--
-- E-commerce  A "sales channel" is one online shop or marketplace (WooCommerce, Shopify, Facebook shop, a custom site).
--             It gets an API key. Through the ecommerce-api Edge Function the shop can read the catalogue with live available
--             stock, and send orders. An order becomes an ordinary EZ POS sale, so stock, the customer account, commission and
--             reports all stay right. The same order id sent twice never makes two sales.
-- Accounting  EZ POS keeps its own books for the shop. For a bookkeeper who uses accounting software, accounting_export turns
--             the shop's documents into balanced debit/credit voucher lines, using the account codes the owner maps.
-- Push        The database decides who gets a push; the send-push Edge Function sends it through Firebase Cloud Messaging.

-- ---------------------------------------------------------------- a new notification event: an online payment waiting for confirmation
do $$
declare d text; n text;
begin
  select pg_get_functiondef('app.event_default(text)'::regprocedure) into d;
  n := replace(d, E'    (''approval_decided'',      true,  null,           false, ''Approval decision'',                 null,       15)',
                  E'    (''approval_decided'',      true,  null,           false, ''Approval decision'',                 null,       15),\n    (''payment_claim'',         true,  null,           false, ''Online payment to confirm'',         null,       16)');
  if n = d then raise exception 'event_default patch did not apply'; end if;
  execute n;
end $$;

-- ---------------------------------------------------------------- e-commerce channels
create table if not exists public.sales_channels (
  id uuid primary key default gen_random_uuid(),
  business_id uuid not null references public.businesses(id) on delete cascade,
  name text not null,
  kind text not null default 'custom' check (kind in ('woocommerce', 'shopify', 'facebook', 'daraz', 'custom', 'other')),
  key_prefix text not null,
  key_hash text not null unique,
  branch_id uuid not null references public.branches(id),
  account_id uuid references public.payment_accounts(id),
  is_active boolean not null default true,
  last_used_at timestamptz,
  created_by uuid,
  created_at timestamptz not null default now(),
  unique (business_id, name)
);
create table if not exists public.channel_orders (
  id uuid primary key default gen_random_uuid(),
  business_id uuid not null references public.businesses(id) on delete cascade,
  channel_id uuid not null references public.sales_channels(id) on delete cascade,
  external_id text not null,
  status text not null default 'imported' check (status in ('imported', 'failed')),
  customer_name text,
  customer_phone text,
  total numeric(14,2),
  sale_id uuid references public.sales(id) on delete set null,
  error text,
  payload jsonb,
  created_at timestamptz not null default now(),
  unique (channel_id, external_id)
);
create index if not exists channel_orders_biz on public.channel_orders(business_id, created_at desc);
alter table public.sales_channels enable row level security;
alter table public.channel_orders enable row level security;
drop policy if exists sales_channels_sel on public.sales_channels;
create policy sales_channels_sel on public.sales_channels for select to authenticated
  using (business_id = app.current_business_id() and app.has_perm('integrations.manage'));
drop policy if exists channel_orders_sel on public.channel_orders;
create policy channel_orders_sel on public.channel_orders for select to authenticated
  using (business_id = app.current_business_id() and app.has_perm('integrations.manage'));

-- Payload: {name, kind, branch_id? (stock comes from this branch), account_id? (online orders marked paid are booked here)}
-- The key is shown once.
create or replace function public.create_sales_channel(p jsonb) returns jsonb
language plpgsql security definer set search_path = public as $$
declare v_biz uuid; v_key text := 'ezp_' || substr(app.new_token(), 1, 40); v_branch uuid; v_id uuid; v_name text := nullif(btrim(coalesce(p->>'name', '')), '');
begin
  v_biz := app.require_perm('integrations.manage');
  if v_name is null then raise exception 'Give the channel a name.'; end if;
  v_branch := app.resolve_branch(v_biz, nullif(p->>'branch_id', '')::uuid);
  if nullif(p->>'account_id', '') is not null then perform app.check_account(v_biz, (p->>'account_id')::uuid); end if;
  insert into sales_channels(business_id, name, kind, key_prefix, key_hash, branch_id, account_id, created_by)
  values (v_biz, v_name, coalesce(nullif(p->>'kind', ''), 'custom'), substr(v_key, 1, 8), app.token_hash(v_key), v_branch, nullif(p->>'account_id', '')::uuid, auth.uid())
  returning id into v_id;
  perform app.log(v_biz, 'channel.create', 'sales_channel', v_id, jsonb_build_object('name', v_name));
  return jsonb_build_object('id', v_id, 'api_key', v_key);
end $$;

create or replace function public.rotate_channel_key(p_id uuid) returns text
language plpgsql security definer set search_path = public as $$
declare v_biz uuid; v_key text := 'ezp_' || substr(app.new_token(), 1, 40);
begin
  v_biz := app.require_perm('integrations.manage');
  update sales_channels set key_prefix = substr(v_key, 1, 8), key_hash = app.token_hash(v_key) where id = p_id and business_id = v_biz;
  if not found then raise exception 'Channel not found.'; end if;
  perform app.log(v_biz, 'channel.rotate_key', 'sales_channel', p_id);
  return v_key;
end $$;

create or replace function public.set_channel_active(p_id uuid, p_active boolean) returns void
language plpgsql security definer set search_path = public as $$
declare v_biz uuid;
begin
  v_biz := app.require_perm('integrations.manage');
  update sales_channels set is_active = coalesce(p_active, false) where id = p_id and business_id = v_biz;
  if not found then raise exception 'Channel not found.'; end if;
  perform app.log(v_biz, 'channel.active', 'sales_channel', p_id, jsonb_build_object('active', p_active));
end $$;

create or replace function app.channel_by_key(p_key text) returns sales_channels
language plpgsql security definer set search_path = public as $$
declare c sales_channels;
begin
  select * into c from sales_channels where key_hash = app.token_hash(p_key) and is_active;
  if not found then raise exception 'Invalid API key.'; end if;
  update sales_channels set last_used_at = now() where id = c.id;
  return c;
end $$;

-- Service role only. The catalogue with live available stock (on hand minus reserved) at the channel's branch.
-- p_since: only products changed since then (by product edit; stock changes are read by asking again).
create or replace function public.channel_catalog(p_key text, p_limit integer default 500, p_offset integer default 0) returns jsonb
language plpgsql security definer set search_path = public as $$
declare c sales_channels; v_lim integer := least(greatest(coalesce(p_limit, 500), 1), 1000);
begin
  c := app.channel_by_key(p_key);
  return coalesce((select jsonb_agg(row_to_json(x)::jsonb order by x.name) from (
    select p.id, p.sku, p.barcode, p.name, p.product_type as type, p.parent_id, p.variant_attributes as attributes, p.selling_price as price,
           p.wholesale_price, p.tax_rate, p.image_url, p.description, ct.name as category, br.name as brand,
           case when p.product_type in ('variable', 'service') or not p.track_stock then null
                else greatest(coalesce((select sl.quantity from stock_levels sl where sl.product_id = p.id and sl.branch_id = c.branch_id), 0)
                              - app.reserved_qty(c.branch_id, p.id, null), 0) end as available
    from products p left join categories ct on ct.id = p.category_id left join brands br on br.id = p.brand_id
    where p.business_id = c.business_id and p.is_active order by p.name limit v_lim offset greatest(coalesce(p_offset, 0), 0)) x), '[]'::jsonb);
end $$;

-- Service role only. Payload: {external_id, customer: {name, phone, email?, address?}, items: [{sku | barcode | product_id, quantity, unit_price?}],
--   paid?: bool, payment_reference?, note?}
-- Returns {ok, sale_id?, invoice_no?, total?, duplicate?, error?}. A failed order is kept (status failed) so it can be seen and retried.
create or replace function public.channel_import_order(p_key text, p jsonb) returns jsonb
language plpgsql security definer set search_path = public as $$
declare
  c sales_channels; v_ext text := nullif(btrim(coalesce(p->>'external_id', '')), ''); o channel_orders; v_prev text[]; v_cust uuid; v_phone text;
  v_name text; it record; v_pid uuid; v_items jsonb := '[]'::jsonb; v_res jsonb; v_pay jsonb; v_ref uuid; v_sale record;
begin
  c := app.channel_by_key(p_key);
  if v_ext is null then raise exception 'external_id is required.'; end if;
  select * into o from channel_orders where channel_id = c.id and external_id = v_ext;
  if found then
    if o.status = 'imported' then return jsonb_build_object('ok', true, 'duplicate', true, 'sale_id', o.sale_id, 'total', o.total); end if;
    delete from channel_orders where id = o.id;       -- a failed order is retried from scratch
  end if;
  v_name := nullif(btrim(coalesce(p#>>'{customer,name}', '')), '');
  v_phone := nullif(regexp_replace(coalesce(p#>>'{customer,phone}', ''), '[^0-9+]', '', 'g'), '');
  insert into channel_orders(business_id, channel_id, external_id, customer_name, customer_phone, payload) values (c.business_id, c.id, v_ext, v_name, v_phone, p) returning * into o;

  begin
    if jsonb_typeof(p->'items') is distinct from 'array' or jsonb_array_length(p->'items') = 0 then raise exception 'The order has no items.'; end if;
    if v_name is null and v_phone is null then raise exception 'The order needs a customer name or phone.'; end if;
    for it in select e.value as j from jsonb_array_elements(p->'items') as e(value) loop
      v_pid := coalesce(nullif(it.j->>'product_id', '')::uuid,
                        (select id from products where business_id = c.business_id and sku = it.j->>'sku' and is_active limit 1),
                        (select id from products where business_id = c.business_id and barcode = it.j->>'barcode' and is_active limit 1));
      if v_pid is null or not exists (select 1 from products where id = v_pid and business_id = c.business_id) then
        raise exception 'Unknown product: %.', coalesce(it.j->>'sku', it.j->>'barcode', it.j->>'product_id', '(none)');
      end if;
      v_items := v_items || jsonb_build_array(jsonb_strip_nulls(jsonb_build_object('product_id', v_pid, 'quantity', it.j->>'quantity', 'unit_price', it.j->>'unit_price')));
    end loop;

    v_prev := app.impersonate_owner(c.business_id);
    -- the customer: found by phone, otherwise created
    if v_phone is not null then select id into v_cust from customers where business_id = c.business_id and regexp_replace(coalesce(phone, ''), '[^0-9+]', '', 'g') = v_phone limit 1; end if;
    if v_cust is null then
      v_cust := public.create_customer(jsonb_strip_nulls(jsonb_build_object('name', coalesce(v_name, 'Online customer ' || v_ext), 'phone', v_phone,
                 'email', p#>>'{customer,email}', 'present_address', p#>>'{customer,address}')));
    end if;
    v_ref := md5(c.id::text || ':' || v_ext)::uuid;
    v_res := public.create_sale(jsonb_build_object('client_ref', v_ref, 'customer_id', v_cust, 'branch_id', c.branch_id, 'items', v_items,
              'note', 'Online order ' || v_ext || ' (' || c.name || ')' || coalesce(' - ' || (p->>'note'), ''), 'payments', '[]'::jsonb));
    select id, invoice_no, total, due_amount into v_sale from sales where id = (v_res->>'id')::uuid;
    if coalesce((p->>'paid')::boolean, false) and v_sale.due_amount > 0 then
      if c.account_id is null then raise exception 'This channel has no account for paid orders. Set one, or send the order unpaid.'; end if;
      perform public.record_customer_payment(jsonb_build_object('customer_id', v_cust, 'amount', v_sale.due_amount, 'account_id', c.account_id,
              'reference', coalesce(p->>'payment_reference', v_ext), 'note', 'Online order ' || v_ext, 'client_ref', md5('pay:' || c.id::text || ':' || v_ext)::uuid,
              'allocations', jsonb_build_array(jsonb_build_object('sale_id', v_sale.id, 'amount', v_sale.due_amount))));
    end if;
    perform app.restore_identity(v_prev);
    update channel_orders set status = 'imported', sale_id = v_sale.id, total = v_sale.total, error = null where id = o.id;
    return jsonb_build_object('ok', true, 'sale_id', v_sale.id, 'invoice_no', v_sale.invoice_no, 'total', v_sale.total);
  exception when others then
    -- everything done inside the block, including the sale, is undone; the failure is kept for the owner to see
    update channel_orders set status = 'failed', error = left(sqlerrm, 300) where id = o.id;
    return jsonb_build_object('ok', false, 'error', left(sqlerrm, 300));
  end;
end $$;

-- ---------------------------------------------------------------- accounting export
-- Maps what EZ POS posts to the account codes of the bookkeeper's software. Keys:
--   sales_revenue, sales_returns, vat_payable, vat_input, cogs, inventory, receivable, payable, finance_income, late_fee_income,
--   customer_advance, sales_adjustment, general_expense, cash:<payment account id>, expense_cat:<expense category id>
create table if not exists public.accounting_map (
  business_id uuid not null references public.businesses(id) on delete cascade,
  key text not null,
  code text,
  name text,
  primary key (business_id, key)
);
create table if not exists public.accounting_export_log (
  id uuid primary key default gen_random_uuid(),
  business_id uuid not null references public.businesses(id) on delete cascade,
  date_from date not null,
  date_to date not null,
  line_count integer not null,
  voucher_count integer not null,
  created_by uuid,
  created_at timestamptz not null default now()
);
alter table public.accounting_map enable row level security;
alter table public.accounting_export_log enable row level security;
drop policy if exists accounting_map_sel on public.accounting_map;
create policy accounting_map_sel on public.accounting_map for select to authenticated
  using (business_id = app.current_business_id() and (app.has_perm('accounting.export') or app.has_perm('integrations.manage')));
drop policy if exists accounting_export_log_sel on public.accounting_export_log;
create policy accounting_export_log_sel on public.accounting_export_log for select to authenticated
  using (business_id = app.current_business_id() and (app.has_perm('accounting.export') or app.has_perm('integrations.manage')));

-- Payload: {items: [{key, code, name}]}. An empty code removes the mapping.
create or replace function public.save_accounting_map(p jsonb) returns integer
language plpgsql security definer set search_path = public as $$
declare v_biz uuid; it record; n integer := 0; v_key text;
begin
  v_biz := app.require_perm('integrations.manage');
  if jsonb_typeof(p->'items') is distinct from 'array' then raise exception 'Send a list of items.'; end if;
  for it in select e.value as j from jsonb_array_elements(p->'items') as e(value) loop
    v_key := nullif(btrim(coalesce(it.j->>'key', '')), '');
    if v_key is null or not (v_key in ('sales_revenue', 'sales_returns', 'vat_payable', 'vat_input', 'cogs', 'inventory', 'receivable', 'payable', 'finance_income',
        'late_fee_income', 'customer_advance', 'sales_adjustment', 'general_expense') or v_key like 'cash:%' or v_key like 'expense_cat:%') then
      raise exception 'Unknown account key: %.', coalesce(v_key, '(empty)');
    end if;
    if nullif(btrim(coalesce(it.j->>'code', '')), '') is null then
      delete from accounting_map where business_id = v_biz and key = v_key;
    else
      insert into accounting_map(business_id, key, code, name) values (v_biz, v_key, btrim(it.j->>'code'), nullif(btrim(coalesce(it.j->>'name', '')), ''))
      on conflict (business_id, key) do update set code = excluded.code, name = excluded.name;
    end if;
    n := n + 1;
  end loop;
  perform app.log(v_biz, 'accounting.map', 'business', v_biz, jsonb_build_object('items', n));
  return n;
end $$;

-- Every posting line of the shop's documents in a period, before account codes are attached. One voucher per document;
-- each voucher balances by construction (the receivable, payable and inventory lines are what is left after the other lines).
-- A sale voucher uses the amounts at the time of the sale: total, tax and service charge, the payments taken then, the rest on account.
-- Included: sales (and cost of sales), sales returns, purchases (received), purchase returns, expenses, customer receipts,
-- installment receipts, supplier payments, late fees (charge, receipt, waiver).
-- Not included: stock adjustments and transfers, account transfers, deposits and withdrawals, opening balances, gift cards,
-- loyalty points, cash-register differences, voided documents. Their effect needs a journal entry made by the bookkeeper.
create or replace function app.voucher_lines(p_biz uuid, p_from date, p_to date)
returns table(vdate date, vno text, vtype text, ref_id uuid, account_key text, debit numeric, credit numeric, narration text)
language plpgsql stable security definer set search_path = public as $$
declare v_tz text := app.tz(p_biz);
begin
  return query
  -- sales: money received by method, the rest on account; revenue is what balances against VAT and finance charge
  with s as (
    select x.*, (x.sale_date at time zone v_tz)::date as d,
           coalesce((select sum(sp.amount) from sale_payments sp where sp.sale_id = x.id), 0) as pay
    from sales x where x.business_id = p_biz and x.status = 'completed' and (x.sale_date at time zone v_tz)::date between p_from and p_to
  )
  select s.d, s.invoice_no, 'Sales'::text, s.id, 'cash:' || sp.account_id, sp.amount, 0::numeric, 'Sale ' || s.invoice_no from s join sale_payments sp on sp.sale_id = s.id
  -- what was owed when the sale was made (a later customer payment does not change a sale voucher)
  union all select s.d, s.invoice_no, 'Sales', s.id, 'receivable', s.total + s.finance_charge - s.pay - s.exchange_credit, 0, 'Sale ' || s.invoice_no from s where s.total + s.finance_charge - s.pay - s.exchange_credit > 0.004
  union all select s.d, s.invoice_no, 'Sales', s.id, 'receivable', 0, -(s.total + s.finance_charge - s.pay - s.exchange_credit), 'Paid ahead, ' || s.invoice_no from s where s.total + s.finance_charge - s.pay - s.exchange_credit < -0.004
  union all select s.d, s.invoice_no, 'Sales', s.id, 'sales_adjustment', s.exchange_credit, 0, 'Credit applied to ' || s.invoice_no from s where s.exchange_credit > 0
  union all select s.d, s.invoice_no, 'Sales', s.id, 'vat_payable', 0, s.tax_amount, 'VAT ' || s.invoice_no from s where s.tax_amount > 0
  union all select s.d, s.invoice_no, 'Sales', s.id, 'finance_income', 0, s.finance_charge, 'Service charge ' || s.invoice_no from s where s.finance_charge > 0
  union all select s.d, s.invoice_no, 'Sales', s.id, 'sales_revenue', 0, s.total - s.tax_amount, 'Sale ' || s.invoice_no from s
  -- cost of sales
  union all select s.d, s.invoice_no, 'Cost of Sales', s.id, 'cogs', sum(i.cost_amount), 0, 'Cost of ' || s.invoice_no from s join sale_items i on i.sale_id = s.id group by s.d, s.invoice_no, s.id having sum(i.cost_amount) > 0
  union all select s.d, s.invoice_no, 'Cost of Sales', s.id, 'inventory', 0, sum(i.cost_amount), 'Cost of ' || s.invoice_no from s join sale_items i on i.sale_id = s.id group by s.d, s.invoice_no, s.id having sum(i.cost_amount) > 0;

  -- sales returns
  return query
  with r as (
    select x.*, (x.return_date at time zone v_tz)::date as d, coalesce((select sum(i.tax_amount) from sales_return_items i where i.return_id = x.id), 0) as tax,
           coalesce((select sum(i.cost_amount) from sales_return_items i where i.return_id = x.id and i.condition = 'resellable'), 0) as back
    from sales_returns x where x.business_id = p_biz and (x.return_date at time zone v_tz)::date between p_from and p_to
  )
  select r.d, r.return_no, 'Sales Return'::text, r.id, 'sales_returns', r.total - r.tax, 0::numeric, 'Return ' || r.return_no from r
  union all select r.d, r.return_no, 'Sales Return', r.id, 'vat_payable', r.tax, 0, 'VAT on ' || r.return_no from r where r.tax > 0
  union all select r.d, r.return_no, 'Sales Return', r.id, 'cash:' || r.refund_account_id, 0, r.refund_amount, 'Refund ' || r.return_no from r where r.refund_amount > 0 and r.refund_account_id is not null
  union all select r.d, r.return_no, 'Sales Return', r.id, 'receivable', 0, r.due_adjusted, 'Against due, ' || r.return_no from r where r.due_adjusted > 0
  union all select r.d, r.return_no, 'Sales Return', r.id, 'customer_advance', 0, r.total - r.refund_amount - r.due_adjusted, 'Held for the customer, ' || r.return_no from r where r.total - r.refund_amount - r.due_adjusted > 0.004
  union all select r.d, r.return_no, 'Sales Return', r.id, 'customer_advance', -(r.total - r.refund_amount - r.due_adjusted), 0, 'Held for the customer, ' || r.return_no from r where r.total - r.refund_amount - r.due_adjusted < -0.004
  union all select r.d, r.return_no, 'Return to Stock', r.id, 'inventory', r.back, 0, 'Goods back in stock, ' || r.return_no from r where r.back > 0
  union all select r.d, r.return_no, 'Return to Stock', r.id, 'cogs', 0, r.back, 'Goods back in stock, ' || r.return_no from r where r.back > 0;

  -- purchases (received) and purchase returns
  return query
  with pu as (
    select x.*, coalesce((select sum(pp.amount) from purchase_payments pp where pp.purchase_id = x.id), 0) as pay
    from purchases x where x.business_id = p_biz and x.status = 'received' and x.purchase_date between p_from and p_to
  )
  select pu.purchase_date, pu.purchase_no, 'Purchase'::text, pu.id, 'inventory', pu.total - pu.tax_amount, 0::numeric, 'Purchase ' || pu.purchase_no from pu
  union all select pu.purchase_date, pu.purchase_no, 'Purchase', pu.id, 'vat_input', pu.tax_amount, 0, 'VAT ' || pu.purchase_no from pu where pu.tax_amount > 0
  union all select pu.purchase_date, pu.purchase_no, 'Purchase', pu.id, 'cash:' || pp.account_id, 0, pp.amount, 'Paid ' || pu.purchase_no from pu join purchase_payments pp on pp.purchase_id = pu.id
  union all select pu.purchase_date, pu.purchase_no, 'Purchase', pu.id, 'payable', 0, pu.total - pu.pay, 'Owed on ' || pu.purchase_no from pu where pu.total - pu.pay > 0.004
  union all select pu.purchase_date, pu.purchase_no, 'Purchase', pu.id, 'payable', -(pu.total - pu.pay), 0, 'Paid ahead on ' || pu.purchase_no from pu where pu.total - pu.pay < -0.004;

  return query
  select (x.return_date at time zone v_tz)::date, x.return_no, 'Purchase Return'::text, x.id, 'payable', x.total - x.refund_amount, 0::numeric, 'Return ' || x.return_no
  from purchase_returns x where x.business_id = p_biz and (x.return_date at time zone v_tz)::date between p_from and p_to and x.total - x.refund_amount > 0
  union all select (x.return_date at time zone v_tz)::date, x.return_no, 'Purchase Return', x.id, 'cash:' || x.refund_account_id, x.refund_amount, 0, 'Refund ' || x.return_no
  from purchase_returns x where x.business_id = p_biz and (x.return_date at time zone v_tz)::date between p_from and p_to and x.refund_amount > 0 and x.refund_account_id is not null
  union all select (x.return_date at time zone v_tz)::date, x.return_no, 'Purchase Return', x.id, 'inventory', 0, x.total, 'Return ' || x.return_no
  from purchase_returns x where x.business_id = p_biz and (x.return_date at time zone v_tz)::date between p_from and p_to;

  -- expenses
  return query
  select e.expense_date, 'EXP-' || upper(substr(e.id::text, 1, 8)), 'Expense'::text, e.id,
         case when e.category_id is not null then 'expense_cat:' || e.category_id else 'general_expense' end, e.amount, 0::numeric, e.title
  from expenses e where e.business_id = p_biz and e.status = 'active' and e.expense_date between p_from and p_to
  union all select e.expense_date, 'EXP-' || upper(substr(e.id::text, 1, 8)), 'Expense', e.id, 'cash:' || e.account_id, 0, e.amount, e.title
  from expenses e where e.business_id = p_biz and e.status = 'active' and e.expense_date between p_from and p_to;

  -- receipts and payments
  return query
  select (x.payment_date at time zone v_tz)::date, x.receipt_no, 'Customer Receipt'::text, x.id, 'cash:' || x.account_id, x.amount, 0::numeric, 'Receipt ' || x.receipt_no
  from customer_payments x where x.business_id = p_biz and x.status = 'active' and (x.payment_date at time zone v_tz)::date between p_from and p_to
  union all select (x.payment_date at time zone v_tz)::date, x.receipt_no, 'Customer Receipt', x.id, 'receivable', 0, x.amount, 'Receipt ' || x.receipt_no
  from customer_payments x where x.business_id = p_biz and x.status = 'active' and (x.payment_date at time zone v_tz)::date between p_from and p_to
  union all select (x.payment_date at time zone v_tz)::date, x.receipt_no, 'Installment Receipt', x.id, 'cash:' || x.account_id, x.amount, 0, 'Installment ' || x.receipt_no
  from installment_payments x where x.business_id = p_biz and (x.payment_date at time zone v_tz)::date between p_from and p_to
  union all select (x.payment_date at time zone v_tz)::date, x.receipt_no, 'Installment Receipt', x.id, 'receivable', 0, x.amount, 'Installment ' || x.receipt_no
  from installment_payments x where x.business_id = p_biz and (x.payment_date at time zone v_tz)::date between p_from and p_to
  union all select (x.payment_date at time zone v_tz)::date, x.payment_no, 'Supplier Payment', x.id, 'payable', x.amount, 0, 'Payment ' || x.payment_no
  from supplier_payments x where x.business_id = p_biz and x.status = 'active' and (x.payment_date at time zone v_tz)::date between p_from and p_to
  union all select (x.payment_date at time zone v_tz)::date, x.payment_no, 'Supplier Payment', x.id, 'cash:' || x.account_id, 0, x.amount, 'Payment ' || x.payment_no
  from supplier_payments x where x.business_id = p_biz and x.status = 'active' and (x.payment_date at time zone v_tz)::date between p_from and p_to;

  -- late fees: the charge and the waiver come from the customer account; the receipt from the receipt table
  return query
  select (l.entry_date at time zone v_tz)::date, 'LF-' || upper(substr(l.id::text, 1, 8)), 'Late Fee'::text, l.id, 'receivable', l.debit, 0::numeric, l.description
  from customer_ledger l where l.business_id = p_biz and l.entry_type = 'late_fee' and (l.entry_date at time zone v_tz)::date between p_from and p_to
  union all select (l.entry_date at time zone v_tz)::date, 'LF-' || upper(substr(l.id::text, 1, 8)), 'Late Fee', l.id, 'late_fee_income', 0, l.debit, l.description
  from customer_ledger l where l.business_id = p_biz and l.entry_type = 'late_fee' and (l.entry_date at time zone v_tz)::date between p_from and p_to
  union all select (l.entry_date at time zone v_tz)::date, 'LFW-' || upper(substr(l.id::text, 1, 8)), 'Late Fee Waiver', l.id, 'late_fee_income', l.credit, 0, l.description
  from customer_ledger l where l.business_id = p_biz and l.entry_type = 'adjustment' and l.reference_type = 'late_fee' and (l.entry_date at time zone v_tz)::date between p_from and p_to
  union all select (l.entry_date at time zone v_tz)::date, 'LFW-' || upper(substr(l.id::text, 1, 8)), 'Late Fee Waiver', l.id, 'receivable', 0, l.credit, l.description
  from customer_ledger l where l.business_id = p_biz and l.entry_type = 'adjustment' and l.reference_type = 'late_fee' and (l.entry_date at time zone v_tz)::date between p_from and p_to
  union all select (x.payment_date at time zone v_tz)::date, x.receipt_no, 'Late Fee Receipt', x.id, 'cash:' || x.account_id, x.amount, 0, 'Late fee ' || x.receipt_no
  from late_fee_payments x where x.business_id = p_biz and (x.payment_date at time zone v_tz)::date between p_from and p_to
  union all select (x.payment_date at time zone v_tz)::date, x.receipt_no, 'Late Fee Receipt', x.id, 'receivable', 0, x.amount, 'Late fee ' || x.receipt_no
  from late_fee_payments x where x.business_id = p_biz and (x.payment_date at time zone v_tz)::date between p_from and p_to;
end $$;

-- The export: voucher lines with the account code and name the owner mapped (or a plain default name when nothing is mapped).
-- Every call is written to the export log and the activity log.
create or replace function public.accounting_export(p_from date, p_to date) returns table(
  voucher_date date, voucher_no text, voucher_type text, line_no integer, account_key text, account_code text, account_name text,
  debit numeric, credit numeric, narration text, mapped boolean)
language plpgsql security definer set search_path = public as $$
declare v_biz uuid; v_lines integer; v_vouchers integer;
begin
  v_biz := app.require_perm('accounting.export');
  if p_from is null or p_to is null or p_to < p_from then raise exception 'Choose a valid date range.'; end if;
  if p_to - p_from > 366 then raise exception 'Export at most one year at a time.'; end if;
  return query
  with l as (
    select v.*, row_number() over (partition by v.vtype, v.vno, v.ref_id order by v.debit desc, v.account_key) as rn
    from app.voucher_lines(v_biz, p_from, p_to) v where v.debit <> 0 or v.credit <> 0
  )
  select l.vdate, l.vno, l.vtype, l.rn::integer, l.account_key, m.code,
         coalesce(m.name, case
           when l.account_key like 'cash:%' then coalesce((select pa.name from payment_accounts pa where pa.id = nullif(substr(l.account_key, 6), '')::uuid), 'Cash or bank')
           when l.account_key like 'expense_cat:%' then coalesce((select ec.name from expense_categories ec where ec.id = nullif(substr(l.account_key, 13), '')::uuid), 'Expense')
           else case l.account_key when 'sales_revenue' then 'Sales Revenue' when 'sales_returns' then 'Sales Returns' when 'vat_payable' then 'VAT Payable'
             when 'vat_input' then 'VAT Input' when 'cogs' then 'Cost of Goods Sold' when 'inventory' then 'Inventory' when 'receivable' then 'Accounts Receivable'
             when 'payable' then 'Accounts Payable' when 'finance_income' then 'Service Charge Income' when 'late_fee_income' then 'Late Fee Income'
             when 'customer_advance' then 'Customer Advances' when 'sales_adjustment' then 'Sales Adjustment' when 'general_expense' then 'General Expense'
             else l.account_key end end),
         l.debit, l.credit, l.narration, m.code is not null
  from l left join accounting_map m on m.business_id = v_biz and m.key = l.account_key
  order by l.vdate, l.vtype, l.vno, l.rn;
  select count(*), count(distinct (v.vtype, v.vno, v.ref_id)) into v_lines, v_vouchers from app.voucher_lines(v_biz, p_from, p_to) v where v.debit <> 0 or v.credit <> 0;
  insert into accounting_export_log(business_id, date_from, date_to, line_count, voucher_count, created_by) values (v_biz, p_from, p_to, v_lines, v_vouchers, auth.uid());
  perform app.log(v_biz, 'accounting.export', 'business', v_biz, jsonb_build_object('from', p_from, 'to', p_to, 'lines', v_lines, 'vouchers', v_vouchers));
end $$;

-- A check before exporting: totals, vouchers that do not balance, and the keys that still have no account code.
create or replace function public.accounting_export_check(p_from date, p_to date) returns jsonb
language plpgsql stable security definer set search_path = public as $$
declare v_biz uuid; v_unbal integer; v_dr numeric; v_cr numeric; v_vouch integer; v_unmapped jsonb;
begin
  v_biz := app.require_perm('accounting.export');
  if p_from is null or p_to is null or p_to < p_from then raise exception 'Choose a valid date range.'; end if;
  if p_to - p_from > 366 then raise exception 'Check at most one year at a time.'; end if;
  select count(*), coalesce(sum(d), 0), coalesce(sum(c), 0) into v_vouch, v_dr, v_cr from (
    select v.vtype, v.vno, v.ref_id, sum(v.debit) d, sum(v.credit) c from app.voucher_lines(v_biz, p_from, p_to) v group by 1, 2, 3) t;
  select count(*) into v_unbal from (
    select v.vtype, v.vno, v.ref_id from app.voucher_lines(v_biz, p_from, p_to) v group by 1, 2, 3 having abs(sum(v.debit) - sum(v.credit)) > 0.009) t;
  select coalesce(jsonb_agg(k order by k), '[]'::jsonb) into v_unmapped from (
    select distinct v.account_key as k from app.voucher_lines(v_biz, p_from, p_to) v
    where (v.debit <> 0 or v.credit <> 0) and not exists (select 1 from accounting_map m where m.business_id = v_biz and m.key = v.account_key and m.code is not null)) u;
  return jsonb_build_object('vouchers', v_vouch, 'total_debit', v_dr, 'total_credit', v_cr, 'unbalanced_vouchers', v_unbal, 'unmapped_keys', v_unmapped);
end $$;

-- ---------------------------------------------------------------- push notifications
create table if not exists public.push_log (
  id bigint generated always as identity primary key,
  business_id uuid not null,
  notification_id uuid not null references public.notifications(id) on delete cascade,
  token_id uuid not null,
  status text not null check (status in ('sent', 'failed', 'invalid_token')),
  error text,
  sent_at timestamptz not null default now(),
  unique (notification_id, token_id)
);
alter table public.push_log enable row level security;

-- Service role only. Who should get this notification as a push: the event must have push switched on in the business settings;
-- the audience decides the people ('all', 'managers' = those who can decide approvals, or one named user); a person tied to one
-- branch only gets what concerns that branch; a device that already got it is left out.
create or replace function public.push_targets(p_notification uuid) returns table(
  token_id uuid, token text, platform text, user_id uuid, title text, body text, entity_type text, entity_id uuid, event_type text, severity text)
language plpgsql stable security definer set search_path = public as $$
declare n record;
begin
  select * into n from notifications where id = p_notification;
  if not found then return; end if;
  if not coalesce((select c.push from app.event_cfg(n.business_id, n.event_type) c), false) then return; end if;
  return query
  select d.id, d.token, d.platform, d.user_id, n.title, n.body, n.entity_type, n.entity_id, n.event_type, n.severity
  from device_tokens d join business_members m on m.user_id = d.user_id and m.business_id = d.business_id and m.is_active
  where d.business_id = n.business_id
    and (n.audience = 'all'
         or (n.audience = 'user' and d.user_id = n.target_user)
         or (n.audience = 'managers' and (m.role = 'owner' or exists (select 1 from role_permissions rp where rp.business_id = m.business_id and rp.role = m.role and rp.permission = 'approvals.decide'))))
    and (n.branch_id is null or not m.branch_restricted or m.branch_id = n.branch_id)
    and not exists (select 1 from push_log l where l.notification_id = n.id and l.token_id = d.id);
end $$;

create or replace function public.push_record(p_notification uuid, p_token_id uuid, p_status text, p_error text default null) returns void
language plpgsql security definer set search_path = public as $$
declare v_biz uuid;
begin
  select business_id into v_biz from notifications where id = p_notification;
  if v_biz is null then return; end if;
  insert into push_log(business_id, notification_id, token_id, status, error) values (v_biz, p_notification, p_token_id, p_status, left(p_error, 300))
  on conflict (notification_id, token_id) do update set status = excluded.status, error = excluded.error, sent_at = now();
  if p_status = 'invalid_token' then delete from device_tokens where id = p_token_id; end if;
end $$;

-- Notifications from the last 30 minutes that have push switched on and a device still waiting. For the sweep that backs up the webhook.
create or replace function public.push_pending(p_limit integer default 50) returns table(notification_id uuid)
language sql stable security definer set search_path = public as $$
  select n.id from notifications n
  where n.created_at > now() - interval '30 minutes' and coalesce((select c.push from app.event_cfg(n.business_id, n.event_type) c), false)
    and exists (select 1 from public.push_targets(n.id))
  order by n.created_at limit least(greatest(coalesce(p_limit, 50), 1), 200)
$$;
