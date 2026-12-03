-- EZ POS - Phase 4 - 0023: schema for advanced retail features.
-- Loyalty points, membership, gift cards, coupons and promotions, combo products, wholesale price lists, purchase
-- orders, supplier catalogue, warranty and service, exchange workflow, CRM and segmentation.
-- Applies on top of 0001 to 0022. Functions follow in 0024 and later. Nothing here rewrites a Phase 1 to 3 function
-- except app.default_permissions (new permissions are appended) and app.check_account (system accounts are refused).

-- ---------------------------------------------------------------- permissions
-- loyalty.view / loyalty.manage    see points; change program rules and adjust points
-- membership.manage                plans and enrolment
-- giftcards.view / sell / manage   look up cards; sell and reload; void, write off
-- promotions.manage                promotions and coupons
-- pricelists.manage                wholesale and group price lists
-- po.manage / po.approve           purchase orders: create and send; approve
-- service.view / manage / bill     warranty look-up and tickets; bill a ticket
-- warranty.manage                  extend or void a warranty
-- exchanges.request / decide       ask for an exchange; approve, receive, inspect and complete
-- crm.view / manage / campaigns    customer insight; notes, tags, segments; send campaigns
create or replace function app.default_permissions(p_role text) returns text[]
language sql immutable as $$
  select case p_role
    when 'manager' then array[
      'dashboard.view','sales.view','sales.create','sales.discount','sales.due','sales.void','returns.create',
      'returns.override_window',
      'customers.view','customers.manage','customers.payment','suppliers.view','suppliers.manage','suppliers.payment',
      'purchases.view','purchases.create','products.view','products.manage','inventory.view','inventory.adjust',
      'expenses.view','expenses.create','expenses.void','reports.view',
      'installments.view','installments.create','installments.collect','installments.reschedule','installments.manage',
      'transfers.view','transfers.manage','purchases.return','inventory.count',
      'cash.view','cash.shift','cash.close_day','accounts.view','accounts.manage','customers.documents',
      'activity.view','approvals.decide','reports.export','bulk.import','pricing.manage','notifications.manage',
      'loyalty.view','loyalty.manage','membership.manage','giftcards.view','giftcards.sell','giftcards.manage',
      'promotions.manage','pricelists.manage','po.manage','po.approve','service.view','service.manage','service.bill',
      'warranty.manage','exchanges.request','exchanges.decide','crm.view','crm.manage','crm.campaigns']
    when 'cashier' then array[
      'dashboard.view','sales.view','sales.create','sales.due','customers.view','customers.manage',
      'customers.payment','products.view','inventory.view',
      'installments.view','installments.create','installments.collect','cash.view','cash.shift','customers.documents',
      'loyalty.view','giftcards.view','giftcards.sell','service.view','exchanges.request','crm.view']
    when 'storekeeper' then array[
      'dashboard.view','products.view','products.manage','inventory.view','inventory.adjust',
      'purchases.view','suppliers.view','transfers.view','transfers.manage','inventory.count','service.view']
    else array[]::text[]
  end
$$;

insert into public.role_permissions(business_id, role, permission)
select b.id, 'manager', p
from public.businesses b
cross join unnest(array['loyalty.view','loyalty.manage','membership.manage','giftcards.view','giftcards.sell','giftcards.manage',
  'promotions.manage','pricelists.manage','po.manage','po.approve','service.view','service.manage','service.bill',
  'warranty.manage','exchanges.request','exchanges.decide','crm.view','crm.manage','crm.campaigns']) as p
on conflict do nothing;
insert into public.role_permissions(business_id, role, permission)
select b.id, 'cashier', p
from public.businesses b
cross join unnest(array['loyalty.view','giftcards.view','giftcards.sell','service.view','exchanges.request','crm.view']) as p
on conflict do nothing;
insert into public.role_permissions(business_id, role, permission)
select b.id, 'storekeeper', 'service.view' from public.businesses b
on conflict do nothing;

-- ---------------------------------------------------------------- columns on existing tables
-- A system account is created by the software (the gift card account). It cannot be picked as an ordinary payment method.
alter table public.payment_accounts add column if not exists is_system boolean not null default false;
alter table public.payment_accounts add column if not exists system_kind text;

-- accounts_view was created with "select a.*", so it is rebuilt to expose the system account columns.
drop view if exists public.accounts_view;
create view public.accounts_view with (security_invoker = true) as
select a.*,
       (a.opening_balance + coalesce(t.net, 0))::numeric(14,2) as balance
from public.payment_accounts a
left join (
  select account_id, sum(case when direction = 'in' then amount else -amount end) as net
  from public.account_transactions group by account_id
) t on t.account_id = a.id;
grant select on public.accounts_view to authenticated;

alter table public.sales add column if not exists program_discount numeric(14,2) not null default 0;
alter table public.sales add column if not exists loyalty_discount numeric(14,2) not null default 0;
alter table public.sales add column if not exists loyalty_points_earned integer not null default 0;
alter table public.sales add column if not exists loyalty_points_redeemed integer not null default 0;
alter table public.sales add column if not exists membership_plan_id uuid;

alter table public.sale_items add column if not exists bundle_id uuid;
alter table public.sale_items add column if not exists bundle_name text;
alter table public.sale_items add column if not exists bundle_qty numeric(14,3);
alter table public.sale_items add column if not exists program_discount numeric(14,2) not null default 0;

alter table public.customers add column if not exists marketing_opt_in boolean not null default false;
alter table public.customers add column if not exists assigned_to uuid;

-- The view was created with "select c.*", so it is rebuilt to expose the new columns.
drop view if exists public.customers_view;
create view public.customers_view with (security_invoker = true) as
select c.*,
       coalesce(l.balance, 0)::numeric(14,2) as balance,
       l.last_entry
from public.customers c
left join (
  select customer_id, sum(debit - credit) as balance, max(entry_date) as last_entry
  from public.customer_ledger group by customer_id
) l on l.customer_id = c.id;
grant select on public.customers_view to authenticated;

-- System accounts are refused as an ordinary payment method. The sale function sets app.allow_system_account for the
-- gift card payment it builds itself.
create or replace function app.check_account(p_biz uuid, p_account uuid) returns void
language plpgsql stable security definer set search_path = public as $$
begin
  if p_account is null or not exists (
    select 1 from payment_accounts
    where id = p_account and business_id = p_biz and is_active
      and (not is_system or coalesce(current_setting('app.allow_system_account', true), '') = '1')) then
    raise exception 'Payment method not found.';
  end if;
end $$;

-- ---------------------------------------------------------------- combo products
create table public.product_combo_items (
  id uuid primary key default gen_random_uuid(),
  business_id uuid not null references public.businesses(id) on delete cascade,
  combo_id uuid not null references public.products(id) on delete cascade,
  component_id uuid not null references public.products(id),
  quantity numeric(14,3) not null check (quantity > 0),
  unique (combo_id, component_id),
  check (combo_id <> component_id)
);
create index on public.product_combo_items(component_id);

-- ---------------------------------------------------------------- wholesale and group price lists
create table public.price_lists (
  id uuid primary key default gen_random_uuid(),
  business_id uuid not null references public.businesses(id) on delete cascade,
  name text not null,
  description text,
  kind text not null default 'wholesale' check (kind in ('wholesale','group','custom')),
  customer_groups text[] not null default '{}',
  discount_percent numeric(5,2) not null default 0 check (discount_percent >= 0 and discount_percent < 100),
  priority integer not null default 0,
  starts_on date,
  ends_on date,
  is_active boolean not null default true,
  created_by uuid,
  created_at timestamptz not null default now(),
  unique (business_id, name),
  check (ends_on is null or starts_on is null or ends_on >= starts_on)
);

create table public.price_list_items (
  id uuid primary key default gen_random_uuid(),
  business_id uuid not null references public.businesses(id) on delete cascade,
  price_list_id uuid not null references public.price_lists(id) on delete cascade,
  product_id uuid not null references public.products(id) on delete cascade,
  min_qty numeric(14,3) not null default 1 check (min_qty > 0),
  price numeric(14,2) not null check (price >= 0),
  unique (price_list_id, product_id, min_qty)
);
create index on public.price_list_items(product_id);

create table public.price_list_customers (
  price_list_id uuid not null references public.price_lists(id) on delete cascade,
  customer_id uuid not null references public.customers(id) on delete cascade,
  business_id uuid not null references public.businesses(id) on delete cascade,
  primary key (price_list_id, customer_id)
);
create index on public.price_list_customers(customer_id);

-- ---------------------------------------------------------------- supplier catalogue
create table public.supplier_products (
  id uuid primary key default gen_random_uuid(),
  business_id uuid not null references public.businesses(id) on delete cascade,
  supplier_id uuid not null references public.suppliers(id) on delete cascade,
  product_id uuid not null references public.products(id) on delete cascade,
  supplier_sku text,
  supplier_product_name text,
  unit_cost numeric(14,2) not null default 0 check (unit_cost >= 0),
  last_cost numeric(14,2),
  last_purchased_on date,
  min_order_qty numeric(14,3) not null default 1 check (min_order_qty > 0),
  pack_size numeric(14,3) check (pack_size > 0),
  lead_time_days integer check (lead_time_days >= 0),
  is_preferred boolean not null default false,
  is_active boolean not null default true,
  notes text,
  created_at timestamptz not null default now(),
  updated_at timestamptz not null default now(),
  unique (supplier_id, product_id)
);
create index on public.supplier_products(product_id);

create table public.supplier_cost_history (
  id uuid primary key default gen_random_uuid(),
  business_id uuid not null references public.businesses(id) on delete cascade,
  supplier_product_id uuid not null references public.supplier_products(id) on delete cascade,
  cost numeric(14,2) not null,
  source text not null check (source in ('manual','purchase','order')),
  reference text,
  changed_by uuid,
  changed_at timestamptz not null default now()
);
create index on public.supplier_cost_history(supplier_product_id, changed_at desc);

-- ---------------------------------------------------------------- purchase orders
create table public.purchase_orders (
  id uuid primary key default gen_random_uuid(),
  business_id uuid not null references public.businesses(id) on delete cascade,
  branch_id uuid not null references public.branches(id),
  po_no text not null,
  supplier_id uuid not null references public.suppliers(id),
  status text not null default 'draft'
    check (status in ('draft','pending_approval','approved','sent','partially_received','received','closed','cancelled')),
  order_date date not null,
  expected_date date,
  subtotal numeric(14,2) not null default 0,
  discount numeric(14,2) not null default 0,
  tax_amount numeric(14,2) not null default 0,
  other_charges numeric(14,2) not null default 0,
  total numeric(14,2) not null default 0,
  payment_terms text,
  ship_to text,
  note text,
  internal_note text,
  approved_by uuid,
  approved_at timestamptz,
  sent_at timestamptz,
  closed_at timestamptz,
  cancel_reason text,
  created_by uuid,
  created_at timestamptz not null default now(),
  updated_at timestamptz not null default now(),
  unique (business_id, po_no)
);
create index on public.purchase_orders(business_id, order_date desc);
create index on public.purchase_orders(supplier_id);

create table public.purchase_order_items (
  id uuid primary key default gen_random_uuid(),
  business_id uuid not null references public.businesses(id) on delete cascade,
  po_id uuid not null references public.purchase_orders(id) on delete cascade,
  line_no integer not null default 1,
  product_id uuid not null references public.products(id),
  product_name text not null,
  supplier_sku text,
  quantity numeric(14,3) not null check (quantity > 0),
  received_quantity numeric(14,3) not null default 0,
  unit_cost numeric(14,2) not null check (unit_cost >= 0),
  discount numeric(14,2) not null default 0 check (discount >= 0),
  line_total numeric(14,2) not null,
  note text
);
create index on public.purchase_order_items(po_id);

create table public.purchase_order_receipts (
  id uuid primary key default gen_random_uuid(),
  business_id uuid not null references public.businesses(id) on delete cascade,
  po_id uuid not null references public.purchase_orders(id) on delete cascade,
  purchase_id uuid not null references public.purchases(id),
  received_on date not null,
  received_by uuid,
  created_at timestamptz not null default now()
);
create index on public.purchase_order_receipts(po_id);

create table public.purchase_order_events (
  id uuid primary key default gen_random_uuid(),
  business_id uuid not null references public.businesses(id) on delete cascade,
  po_id uuid not null references public.purchase_orders(id) on delete cascade,
  event_type text not null,
  note text,
  user_id uuid,
  created_at timestamptz not null default now()
);
create index on public.purchase_order_events(po_id, created_at);

-- ---------------------------------------------------------------- promotions and coupons
create table public.promotions (
  id uuid primary key default gen_random_uuid(),
  business_id uuid not null references public.businesses(id) on delete cascade,
  name text not null,
  description text,
  kind text not null check (kind in ('percent','amount','buy_get')),
  trigger text not null default 'auto' check (trigger in ('auto','coupon')),
  percent_off numeric(5,2) check (percent_off > 0 and percent_off <= 100),
  amount_off numeric(14,2) check (amount_off > 0),
  buy_qty numeric(14,3) check (buy_qty > 0),
  get_qty numeric(14,3) check (get_qty > 0),
  get_percent numeric(5,2) check (get_percent > 0 and get_percent <= 100),
  min_subtotal numeric(14,2) not null default 0 check (min_subtotal >= 0),
  max_discount numeric(14,2) check (max_discount > 0),
  scope text not null default 'all' check (scope in ('all','products','categories','brands')),
  customer_groups text[] not null default '{}',
  plan_ids uuid[] not null default '{}',
  requires_customer boolean not null default false,
  branch_id uuid references public.branches(id) on delete cascade,
  weekdays smallint[] not null default '{}',
  starts_on date,
  ends_on date,
  stackable boolean not null default false,
  excludes_membership boolean not null default false,
  usage_limit integer check (usage_limit > 0),
  per_customer_limit integer check (per_customer_limit > 0),
  priority integer not null default 0,
  is_active boolean not null default true,
  created_by uuid,
  created_at timestamptz not null default now(),
  unique (business_id, name),
  check (ends_on is null or starts_on is null or ends_on >= starts_on),
  check ((kind = 'percent' and percent_off is not null)
      or (kind = 'amount' and amount_off is not null)
      or (kind = 'buy_get' and buy_qty is not null and get_qty is not null and get_percent is not null))
);

create table public.promotion_targets (
  promotion_id uuid not null references public.promotions(id) on delete cascade,
  target_type text not null check (target_type in ('product','category','brand')),
  target_id uuid not null,
  business_id uuid not null references public.businesses(id) on delete cascade,
  primary key (promotion_id, target_type, target_id)
);

create table public.coupons (
  id uuid primary key default gen_random_uuid(),
  business_id uuid not null references public.businesses(id) on delete cascade,
  promotion_id uuid not null references public.promotions(id) on delete cascade,
  code text not null,
  customer_id uuid references public.customers(id) on delete set null,
  usage_limit integer check (usage_limit > 0),
  per_customer_limit integer check (per_customer_limit > 0),
  starts_on date,
  ends_on date,
  note text,
  is_active boolean not null default true,
  created_by uuid,
  created_at timestamptz not null default now(),
  unique (business_id, code)
);
create index on public.coupons(promotion_id);

create table public.promotion_applications (
  id uuid primary key default gen_random_uuid(),
  business_id uuid not null references public.businesses(id) on delete cascade,
  sale_id uuid not null references public.sales(id) on delete cascade,
  promotion_id uuid not null references public.promotions(id),
  coupon_id uuid references public.coupons(id),
  customer_id uuid references public.customers(id),
  label text,
  amount numeric(14,2) not null,
  status text not null default 'applied' check (status in ('applied','reversed')),
  created_at timestamptz not null default now()
);
create index on public.promotion_applications(promotion_id) where status = 'applied';
create index on public.promotion_applications(coupon_id) where status = 'applied';
create index on public.promotion_applications(sale_id);

-- ---------------------------------------------------------------- membership
create table public.membership_plans (
  id uuid primary key default gen_random_uuid(),
  business_id uuid not null references public.businesses(id) on delete cascade,
  name text not null,
  description text,
  fee numeric(14,2) not null default 0 check (fee >= 0),
  duration_months integer check (duration_months > 0),
  discount_percent numeric(5,2) not null default 0 check (discount_percent >= 0 and discount_percent < 100),
  points_multiplier numeric(5,2) not null default 1 check (points_multiplier >= 0),
  auto_spend_threshold numeric(14,2) check (auto_spend_threshold > 0),
  benefits text,
  color text,
  rank integer not null default 1,
  is_active boolean not null default true,
  created_at timestamptz not null default now(),
  unique (business_id, name)
);

create table public.customer_memberships (
  id uuid primary key default gen_random_uuid(),
  business_id uuid not null references public.businesses(id) on delete cascade,
  customer_id uuid not null references public.customers(id) on delete cascade,
  plan_id uuid not null references public.membership_plans(id),
  status text not null default 'active' check (status in ('active','expired','cancelled','replaced')),
  source text not null default 'manual' check (source in ('manual','auto','purchase')),
  starts_on date not null,
  ends_on date,
  fee_paid numeric(14,2) not null default 0,
  fee_sale_id uuid references public.sales(id),
  note text,
  ended_reason text,
  created_by uuid,
  created_at timestamptz not null default now()
);
create unique index customer_memberships_one_active on public.customer_memberships(customer_id) where status = 'active';
create index on public.customer_memberships(business_id, status);

-- ---------------------------------------------------------------- loyalty
-- The owner enters every rate. Nothing is assumed: the program stays off until it is switched on.
create table public.loyalty_settings (
  business_id uuid primary key references public.businesses(id) on delete cascade,
  is_enabled boolean not null default false,
  earn_amount numeric(14,2) check (earn_amount > 0),
  earn_points numeric(10,2) check (earn_points > 0),
  earn_basis text not null default 'net' check (earn_basis in ('net','total')),
  redeem_value numeric(10,4) check (redeem_value > 0),
  min_redeem_points integer not null default 0 check (min_redeem_points >= 0),
  max_redeem_percent numeric(5,2) not null default 100 check (max_redeem_percent > 0 and max_redeem_percent <= 100),
  expiry_months integer check (expiry_months > 0),
  welcome_bonus_points integer not null default 0 check (welcome_bonus_points >= 0),
  birthday_bonus_points integer not null default 0 check (birthday_bonus_points >= 0),
  updated_at timestamptz not null default now()
);

create table public.loyalty_ledger (
  id uuid primary key default gen_random_uuid(),
  business_id uuid not null references public.businesses(id) on delete cascade,
  customer_id uuid not null references public.customers(id) on delete cascade,
  entry_type text not null check (entry_type in ('earn','redeem','reverse_earn','reverse_redeem','expire','adjust','bonus')),
  points integer not null check (points <> 0),
  remaining integer not null default 0 check (remaining >= 0),
  expires_on date,
  sale_id uuid references public.sales(id),
  reference text,
  note text,
  created_by uuid,
  created_at timestamptz not null default now()
);
create index on public.loyalty_ledger(customer_id, created_at);
create index on public.loyalty_ledger(business_id, entry_type, created_at desc);
create index on public.loyalty_ledger(customer_id, expires_on) where remaining > 0;
create index on public.loyalty_ledger(sale_id) where sale_id is not null;

-- ---------------------------------------------------------------- gift cards
create table public.gift_cards (
  id uuid primary key default gen_random_uuid(),
  business_id uuid not null references public.businesses(id) on delete cascade,
  branch_id uuid references public.branches(id),
  code text not null,
  receipt_no text,
  initial_amount numeric(14,2) not null check (initial_amount > 0),
  balance numeric(14,2) not null check (balance >= 0),
  status text not null default 'active' check (status in ('active','used','expired','void')),
  issued_on date not null,
  expires_on date,
  buyer_customer_id uuid references public.customers(id),
  recipient_name text,
  recipient_phone text,
  message text,
  issue_account_id uuid references public.payment_accounts(id),
  note text,
  created_by uuid,
  created_at timestamptz not null default now(),
  unique (business_id, code)
);
create index on public.gift_cards(business_id, status);

create table public.gift_card_txns (
  id uuid primary key default gen_random_uuid(),
  business_id uuid not null references public.businesses(id) on delete cascade,
  card_id uuid not null references public.gift_cards(id) on delete cascade,
  txn_type text not null check (txn_type in ('issue','redeem','refund','topup','void','expire')),
  amount numeric(14,2) not null,
  balance_after numeric(14,2) not null,
  sale_id uuid references public.sales(id),
  account_id uuid references public.payment_accounts(id),
  note text,
  created_by uuid,
  created_at timestamptz not null default now()
);
create index on public.gift_card_txns(card_id, created_at);
create index on public.gift_card_txns(sale_id) where sale_id is not null;

-- ---------------------------------------------------------------- warranty and service
create table public.warranties (
  id uuid primary key default gen_random_uuid(),
  business_id uuid not null references public.businesses(id) on delete cascade,
  branch_id uuid references public.branches(id),
  customer_id uuid references public.customers(id),
  sale_id uuid references public.sales(id),
  sale_item_id uuid references public.sale_items(id),
  product_id uuid not null references public.products(id),
  product_name text not null,
  stock_unit_id uuid references public.stock_units(id),
  serial_no text,
  quantity numeric(14,3) not null default 1,
  starts_on date not null,
  ends_on date not null,
  status text not null default 'active' check (status in ('active','void')),
  terms text,
  created_at timestamptz not null default now(),
  check (ends_on >= starts_on)
);
create unique index warranties_item_unit_uq on public.warranties(sale_item_id, coalesce(stock_unit_id, '00000000-0000-0000-0000-000000000000'::uuid))
  where sale_item_id is not null;
create index on public.warranties(business_id, ends_on);
create index on public.warranties(customer_id) where customer_id is not null;
create index on public.warranties(serial_no) where serial_no is not null;

create table public.warranty_events (
  id uuid primary key default gen_random_uuid(),
  business_id uuid not null references public.businesses(id) on delete cascade,
  warranty_id uuid not null references public.warranties(id) on delete cascade,
  event_type text not null,
  note text,
  user_id uuid,
  created_at timestamptz not null default now()
);
create index on public.warranty_events(warranty_id, created_at);

create table public.service_tickets (
  id uuid primary key default gen_random_uuid(),
  business_id uuid not null references public.businesses(id) on delete cascade,
  branch_id uuid not null references public.branches(id),
  ticket_no text not null,
  kind text not null default 'repair' check (kind in ('repair','warranty_claim','replacement','installation','inspection')),
  priority text not null default 'normal' check (priority in ('low','normal','high','urgent')),
  status text not null default 'received'
    check (status in ('received','diagnosing','waiting_approval','waiting_parts','in_repair','sent_to_supplier','ready','delivered','rejected','cancelled')),
  customer_id uuid references public.customers(id),
  customer_name text,
  customer_phone text,
  sale_id uuid references public.sales(id),
  warranty_id uuid references public.warranties(id),
  product_id uuid references public.products(id),
  product_name text not null,
  serial_no text,
  accessories text,
  issue text not null,
  diagnosis text,
  resolution text,
  received_on date not null,
  promised_on date,
  completed_on date,
  delivered_on date,
  technician_id uuid,
  warranty_decision text not null default 'pending' check (warranty_decision in ('pending','covered','not_covered','not_applicable')),
  estimate_amount numeric(14,2) not null default 0,
  labour_charge numeric(14,2) not null default 0 check (labour_charge >= 0),
  discount numeric(14,2) not null default 0 check (discount >= 0),
  supplier_id uuid references public.suppliers(id),
  supplier_ref text,
  exchange_request_id uuid,
  bill_sale_id uuid references public.sales(id),
  billed_at timestamptz,
  cancel_reason text,
  created_by uuid,
  created_at timestamptz not null default now(),
  updated_at timestamptz not null default now(),
  unique (business_id, ticket_no),
  check (customer_id is not null or (customer_name is not null and customer_phone is not null))
);
create index on public.service_tickets(business_id, status);
create index on public.service_tickets(customer_id) where customer_id is not null;
create index on public.service_tickets(serial_no) where serial_no is not null;

create table public.service_ticket_parts (
  id uuid primary key default gen_random_uuid(),
  business_id uuid not null references public.businesses(id) on delete cascade,
  ticket_id uuid not null references public.service_tickets(id) on delete cascade,
  product_id uuid not null references public.products(id),
  product_name text not null,
  quantity numeric(14,3) not null check (quantity > 0),
  unit_price numeric(14,2) not null check (unit_price >= 0),
  covered boolean not null default false,
  serials text[] not null default '{}',
  added_by uuid,
  created_at timestamptz not null default now()
);
create index on public.service_ticket_parts(ticket_id);

create table public.service_ticket_events (
  id uuid primary key default gen_random_uuid(),
  business_id uuid not null references public.businesses(id) on delete cascade,
  ticket_id uuid not null references public.service_tickets(id) on delete cascade,
  event_type text not null,
  from_status text,
  to_status text,
  note text,
  user_id uuid,
  created_at timestamptz not null default now()
);
create index on public.service_ticket_events(ticket_id, created_at);

-- ---------------------------------------------------------------- exchange workflow
create table public.exchange_requests (
  id uuid primary key default gen_random_uuid(),
  business_id uuid not null references public.businesses(id) on delete cascade,
  branch_id uuid not null references public.branches(id),
  request_no text not null,
  sale_id uuid not null references public.sales(id),
  customer_id uuid references public.customers(id),
  reason_code text not null default 'other'
    check (reason_code in ('defective','wrong_item','not_needed','size_fit','warranty_replacement','other')),
  reason text,
  status text not null default 'requested'
    check (status in ('requested','approved','rejected','received','inspected','completed','cancelled')),
  requested_by uuid,
  requested_at timestamptz not null default now(),
  decided_by uuid,
  decided_at timestamptz,
  decision_note text,
  received_by uuid,
  received_at timestamptz,
  inspected_by uuid,
  inspected_at timestamptz,
  inspection_note text,
  completed_at timestamptz,
  return_id uuid references public.sales_returns(id),
  new_sale_id uuid references public.sales(id),
  service_ticket_id uuid,
  unique (business_id, request_no)
);
create index on public.exchange_requests(business_id, status);
create index on public.exchange_requests(sale_id);

create table public.exchange_request_items (
  id uuid primary key default gen_random_uuid(),
  business_id uuid not null references public.businesses(id) on delete cascade,
  request_id uuid not null references public.exchange_requests(id) on delete cascade,
  sale_item_id uuid not null references public.sale_items(id),
  product_id uuid not null references public.products(id),
  product_name text not null,
  quantity numeric(14,3) not null check (quantity > 0),
  serials text[] not null default '{}',
  inspected_condition text check (inspected_condition in ('resellable','damaged','inspection'))
);
create index on public.exchange_request_items(request_id);

create table public.exchange_request_new_items (
  id uuid primary key default gen_random_uuid(),
  business_id uuid not null references public.businesses(id) on delete cascade,
  request_id uuid not null references public.exchange_requests(id) on delete cascade,
  product_id uuid not null references public.products(id),
  product_name text not null,
  quantity numeric(14,3) not null check (quantity > 0),
  unit_price numeric(14,2),
  serials text[] not null default '{}'
);
create index on public.exchange_request_new_items(request_id);

create table public.exchange_request_events (
  id uuid primary key default gen_random_uuid(),
  business_id uuid not null references public.businesses(id) on delete cascade,
  request_id uuid not null references public.exchange_requests(id) on delete cascade,
  event_type text not null,
  note text,
  user_id uuid,
  created_at timestamptz not null default now()
);
create index on public.exchange_request_events(request_id, created_at);

-- ---------------------------------------------------------------- CRM
create table public.customer_tags (
  id uuid primary key default gen_random_uuid(),
  business_id uuid not null references public.businesses(id) on delete cascade,
  customer_id uuid not null references public.customers(id) on delete cascade,
  tag text not null check (length(trim(tag)) between 1 and 40),
  created_by uuid,
  created_at timestamptz not null default now()
);
create unique index customer_tags_uq on public.customer_tags(customer_id, lower(tag));
create index on public.customer_tags(business_id, lower(tag));

create table public.crm_activities (
  id uuid primary key default gen_random_uuid(),
  business_id uuid not null references public.businesses(id) on delete cascade,
  customer_id uuid not null references public.customers(id) on delete cascade,
  kind text not null default 'note' check (kind in ('note','call','visit','message','task','complaint')),
  subject text not null,
  body text,
  status text not null default 'done' check (status in ('open','done','cancelled')),
  due_on date,
  assigned_to uuid,
  outcome text,
  created_by uuid,
  created_at timestamptz not null default now(),
  completed_at timestamptz
);
create index on public.crm_activities(customer_id, created_at desc);
create index on public.crm_activities(business_id, status, due_on) where status = 'open';

create table public.customer_segments (
  id uuid primary key default gen_random_uuid(),
  business_id uuid not null references public.businesses(id) on delete cascade,
  name text not null,
  description text,
  rules jsonb not null default '{}'::jsonb,
  color text,
  created_by uuid,
  created_at timestamptz not null default now(),
  unique (business_id, name)
);

create table public.crm_campaigns (
  id uuid primary key default gen_random_uuid(),
  business_id uuid not null references public.businesses(id) on delete cascade,
  name text not null,
  segment_id uuid references public.customer_segments(id) on delete set null,
  rules jsonb not null default '{}'::jsonb,
  body text not null,
  status text not null default 'done' check (status in ('queued','done','cancelled')),
  audience_count integer not null default 0,
  queued_count integer not null default 0,
  skipped_optout integer not null default 0,
  skipped_other integer not null default 0,
  created_by uuid,
  created_at timestamptz not null default now()
);
create index on public.crm_campaigns(business_id, created_at desc);

-- ---------------------------------------------------------------- row level security
-- Reads only. Every write goes through a function that checks the permission and writes the audit entry.
do $$
declare t text;
begin
  for t in select unnest(array['product_combo_items','price_lists','price_list_items','price_list_customers',
    'supplier_products','supplier_cost_history','purchase_orders','purchase_order_items','purchase_order_receipts',
    'purchase_order_events','promotions','promotion_targets','coupons','promotion_applications','membership_plans',
    'customer_memberships','loyalty_settings','loyalty_ledger','gift_cards','gift_card_txns','warranties',
    'warranty_events','service_tickets','service_ticket_parts','service_ticket_events','exchange_requests',
    'exchange_request_items','exchange_request_new_items','exchange_request_events','customer_tags','crm_activities',
    'customer_segments','crm_campaigns'])
  loop
    execute format('alter table public.%I enable row level security', t);
  end loop;
end $$;

create policy product_combo_items_sel on public.product_combo_items for select to authenticated
  using (business_id = app.current_business_id() and (app.has_perm('products.view') or app.has_perm('sales.create')));
create policy price_lists_sel on public.price_lists for select to authenticated
  using (business_id = app.current_business_id() and (app.has_perm('pricelists.manage') or app.has_perm('sales.create')));
create policy price_list_items_sel on public.price_list_items for select to authenticated
  using (business_id = app.current_business_id() and (app.has_perm('pricelists.manage') or app.has_perm('sales.create')));
create policy price_list_customers_sel on public.price_list_customers for select to authenticated
  using (business_id = app.current_business_id() and app.has_perm('pricelists.manage'));
create policy supplier_products_sel on public.supplier_products for select to authenticated
  using (business_id = app.current_business_id() and app.has_perm('suppliers.view'));
create policy supplier_cost_history_sel on public.supplier_cost_history for select to authenticated
  using (business_id = app.current_business_id() and app.has_perm('suppliers.view'));
create policy purchase_orders_sel on public.purchase_orders for select to authenticated
  using (business_id = app.current_business_id() and app.has_perm('purchases.view') and app.branch_ok(branch_id));
create policy purchase_order_items_sel on public.purchase_order_items for select to authenticated
  using (business_id = app.current_business_id() and app.has_perm('purchases.view')
         and exists (select 1 from public.purchase_orders o where o.id = po_id and app.branch_ok(o.branch_id)));
create policy purchase_order_receipts_sel on public.purchase_order_receipts for select to authenticated
  using (business_id = app.current_business_id() and app.has_perm('purchases.view'));
create policy purchase_order_events_sel on public.purchase_order_events for select to authenticated
  using (business_id = app.current_business_id() and app.has_perm('purchases.view'));
create policy promotions_sel on public.promotions for select to authenticated
  using (business_id = app.current_business_id() and (app.has_perm('promotions.manage') or app.has_perm('sales.create')));
create policy promotion_targets_sel on public.promotion_targets for select to authenticated
  using (business_id = app.current_business_id() and (app.has_perm('promotions.manage') or app.has_perm('sales.create')));
create policy coupons_sel on public.coupons for select to authenticated
  using (business_id = app.current_business_id() and app.has_perm('promotions.manage'));
create policy promotion_applications_sel on public.promotion_applications for select to authenticated
  using (business_id = app.current_business_id() and (app.has_perm('promotions.manage') or app.has_perm('sales.view')));
create policy membership_plans_sel on public.membership_plans for select to authenticated
  using (business_id = app.current_business_id() and (app.has_perm('membership.manage') or app.has_perm('customers.view')));
create policy customer_memberships_sel on public.customer_memberships for select to authenticated
  using (business_id = app.current_business_id() and app.has_perm('customers.view'));
create policy loyalty_settings_sel on public.loyalty_settings for select to authenticated
  using (business_id = app.current_business_id() and (app.has_perm('loyalty.view') or app.has_perm('sales.create')));
create policy loyalty_ledger_sel on public.loyalty_ledger for select to authenticated
  using (business_id = app.current_business_id() and app.has_perm('loyalty.view'));
create policy gift_cards_sel on public.gift_cards for select to authenticated
  using (business_id = app.current_business_id() and app.has_perm('giftcards.view') and app.branch_ok(branch_id));
create policy gift_card_txns_sel on public.gift_card_txns for select to authenticated
  using (business_id = app.current_business_id() and app.has_perm('giftcards.view'));
create policy warranties_sel on public.warranties for select to authenticated
  using (business_id = app.current_business_id() and app.has_perm('service.view') and app.branch_ok(branch_id));
create policy warranty_events_sel on public.warranty_events for select to authenticated
  using (business_id = app.current_business_id() and app.has_perm('service.view'));
create policy service_tickets_sel on public.service_tickets for select to authenticated
  using (business_id = app.current_business_id() and app.has_perm('service.view') and app.branch_ok(branch_id));
create policy service_ticket_parts_sel on public.service_ticket_parts for select to authenticated
  using (business_id = app.current_business_id() and app.has_perm('service.view'));
create policy service_ticket_events_sel on public.service_ticket_events for select to authenticated
  using (business_id = app.current_business_id() and app.has_perm('service.view'));
create policy exchange_requests_sel on public.exchange_requests for select to authenticated
  using (business_id = app.current_business_id() and app.branch_ok(branch_id)
         and (app.has_perm('exchanges.decide') or (app.has_perm('exchanges.request') and requested_by = auth.uid())));
create policy exchange_request_items_sel on public.exchange_request_items for select to authenticated
  using (business_id = app.current_business_id()
         and exists (select 1 from public.exchange_requests r where r.id = request_id));
create policy exchange_request_new_items_sel on public.exchange_request_new_items for select to authenticated
  using (business_id = app.current_business_id()
         and exists (select 1 from public.exchange_requests r where r.id = request_id));
create policy exchange_request_events_sel on public.exchange_request_events for select to authenticated
  using (business_id = app.current_business_id()
         and exists (select 1 from public.exchange_requests r where r.id = request_id));
create policy customer_tags_sel on public.customer_tags for select to authenticated
  using (business_id = app.current_business_id() and app.has_perm('customers.view'));
create policy crm_activities_sel on public.crm_activities for select to authenticated
  using (business_id = app.current_business_id() and app.has_perm('crm.view'));
create policy customer_segments_sel on public.customer_segments for select to authenticated
  using (business_id = app.current_business_id() and app.has_perm('crm.view'));
create policy crm_campaigns_sel on public.crm_campaigns for select to authenticated
  using (business_id = app.current_business_id() and app.has_perm('crm.view'));
