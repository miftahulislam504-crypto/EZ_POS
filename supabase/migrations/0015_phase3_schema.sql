-- EZ POS - Phase 3 - 0015: schema for multi-branch, branch restriction, pricing, approvals, notifications,
-- messaging, saved reports, dashboard layouts, recurring expenses, bulk import and data policy.
-- Applies on top of 0001 to 0014. Functions follow in 0016 and later. Nothing here rewrites a Phase 1 or 2 function
-- except app.has_perm (adds a one-transaction override used by approvals) and app.resolve_branch (branch restriction).

-- ---------------------------------------------------------------- permissions
-- activity.view      read the employee activity log
-- approvals.decide   approve or reject approval requests (owner always)
-- reports.export     export reports and lists to PDF, Excel and CSV
-- bulk.import        bulk import and bulk price update
-- pricing.manage     branch prices, promotional prices, discount limits
-- notifications.manage  alert rules, message templates, messaging settings
-- data.export        export all business data (owner by default)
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
      'activity.view','approvals.decide','reports.export','bulk.import','pricing.manage','notifications.manage']
    when 'cashier' then array[
      'dashboard.view','sales.view','sales.create','sales.due','customers.view','customers.manage',
      'customers.payment','products.view','inventory.view',
      'installments.view','installments.create','installments.collect','cash.view','cash.shift','customers.documents']
    when 'storekeeper' then array[
      'dashboard.view','products.view','products.manage','inventory.view','inventory.adjust',
      'purchases.view','suppliers.view','transfers.view','transfers.manage','inventory.count']
    else array[]::text[]
  end
$$;

insert into public.role_permissions(business_id, role, permission)
select b.id, 'manager', p
from public.businesses b
cross join unnest(array['activity.view','approvals.decide','reports.export','bulk.import','pricing.manage','notifications.manage']) as p
on conflict do nothing;

-- An approved request lets one action through for one transaction: the wrapper functions set app.perm_override
-- (transaction local) after they have checked and used up the approval. Nothing else sets it.
create or replace function app.has_perm(p text) returns boolean
language sql stable security definer set search_path = public as $$
  select (coalesce(current_setting('app.perm_override', true), '') = p
          and exists (select 1 from public.business_members m where m.user_id = auth.uid() and m.is_active))
    or exists (
    select 1 from public.business_members m
    where m.user_id = auth.uid() and m.is_active
      and (m.role = 'owner' or exists (
        select 1 from public.role_permissions rp
        where rp.business_id = m.business_id and rp.role = m.role and rp.permission = p))
  )
$$;

-- ---------------------------------------------------------------- branch restriction
alter table public.business_members add column if not exists branch_restricted boolean not null default false;
alter table public.business_members add column if not exists last_login_at timestamptz;

create or replace function app.members_branch_rule() returns trigger
language plpgsql as $$
begin
  if new.branch_restricted and new.branch_id is null then
    raise exception 'Choose a branch before limiting a user to it.';
  end if;
  return new;
end $$;
drop trigger if exists members_branch_rule on public.business_members;
create trigger members_branch_rule before insert or update on public.business_members
  for each row execute function app.members_branch_rule();

-- The branch a restricted user is locked to. Null for owners and for everyone who is not restricted.
create or replace function app.my_restricted_branch() returns uuid
language sql stable security definer set search_path = public as $$
  select case when m.branch_restricted and m.role <> 'owner' then m.branch_id end
  from public.business_members m
  where m.user_id = auth.uid() and m.is_active limit 1
$$;

create or replace function app.branch_ok(p_branch uuid) returns boolean
language sql stable security definer set search_path = public as $$
  select app.my_restricted_branch() is null or p_branch is null or p_branch = app.my_restricted_branch()
$$;

-- Restricted users always see their own branch. Asking for another one is an error, not a silent change.
create or replace function app.scope_branch(p_branch uuid) returns uuid
language plpgsql stable security definer set search_path = public as $$
declare r uuid := app.my_restricted_branch();
begin
  if r is null then return p_branch; end if;
  if p_branch is not null and p_branch <> r then
    raise exception 'You can only work in your assigned branch.';
  end if;
  return r;
end $$;

create or replace function app.resolve_branch(p_biz uuid, p_branch uuid) returns uuid
language plpgsql stable security definer set search_path = public as $$
declare v uuid; r uuid := app.my_restricted_branch();
begin
  if r is not null and p_branch is not null and p_branch <> r then
    raise exception 'You can only work in your assigned branch.';
  end if;
  v := coalesce(p_branch,
        (select branch_id from business_members where user_id = auth.uid() and business_id = p_biz),
        (select id from branches where business_id = p_biz and is_default limit 1));
  if not exists (select 1 from branches where id = v and business_id = p_biz and is_active) then
    raise exception 'Branch not found.';
  end if;
  return v;
end $$;

-- ---------------------------------------------------------------- branches and warehouses
alter table public.branches add column if not exists code text;
alter table public.branches add column if not exists manager_member_id uuid references public.business_members(id) on delete set null;
alter table public.branches add column if not exists allow_sales boolean not null default true;
alter table public.branches add column if not exists notes text;
update public.branches set allow_sales = false where kind = 'warehouse' and allow_sales;

-- ---------------------------------------------------------------- pricing
alter table public.products add column if not exists max_discount_percent numeric(5,2)
  check (max_discount_percent is null or (max_discount_percent >= 0 and max_discount_percent <= 100));

create table if not exists public.price_history (
  id uuid primary key default gen_random_uuid(),
  business_id uuid not null references public.businesses(id) on delete cascade,
  product_id uuid not null references public.products(id) on delete cascade,
  field text not null check (field in ('purchase_price','selling_price','wholesale_price','min_selling_price')),
  old_value numeric(14,2),
  new_value numeric(14,2),
  changed_by uuid,
  changed_at timestamptz not null default now()
);
create index if not exists price_history_product on public.price_history(product_id, changed_at desc);

create or replace function app.log_price_change() returns trigger
language plpgsql security definer set search_path = public as $$
begin
  if new.purchase_price is distinct from old.purchase_price then
    insert into price_history(business_id, product_id, field, old_value, new_value, changed_by)
    values (new.business_id, new.id, 'purchase_price', old.purchase_price, new.purchase_price, auth.uid());
  end if;
  if new.selling_price is distinct from old.selling_price then
    insert into price_history(business_id, product_id, field, old_value, new_value, changed_by)
    values (new.business_id, new.id, 'selling_price', old.selling_price, new.selling_price, auth.uid());
  end if;
  if new.wholesale_price is distinct from old.wholesale_price then
    insert into price_history(business_id, product_id, field, old_value, new_value, changed_by)
    values (new.business_id, new.id, 'wholesale_price', old.wholesale_price, new.wholesale_price, auth.uid());
  end if;
  if new.min_selling_price is distinct from old.min_selling_price then
    insert into price_history(business_id, product_id, field, old_value, new_value, changed_by)
    values (new.business_id, new.id, 'min_selling_price', old.min_selling_price, new.min_selling_price, auth.uid());
  end if;
  return new;
end $$;
drop trigger if exists products_price_history on public.products;
create trigger products_price_history after update on public.products
  for each row execute function app.log_price_change();

-- A branch price replaces the list price at one branch (or at every branch when branch_id is null and the type is promo).
-- A promo price applies between two dates. Promo beats branch price, a price for one branch beats a price for all.
create table if not exists public.product_prices (
  id uuid primary key default gen_random_uuid(),
  business_id uuid not null references public.businesses(id) on delete cascade,
  product_id uuid not null references public.products(id) on delete cascade,
  branch_id uuid references public.branches(id) on delete cascade,
  price_type text not null check (price_type in ('branch','promo')),
  label text,
  selling_price numeric(14,2) not null check (selling_price >= 0),
  wholesale_price numeric(14,2) check (wholesale_price >= 0),
  starts_on date,
  ends_on date,
  is_active boolean not null default true,
  created_by uuid,
  created_at timestamptz not null default now(),
  check (price_type = 'promo' or branch_id is not null),
  check (price_type = 'branch' or (starts_on is not null and ends_on is not null and ends_on >= starts_on))
);
create index if not exists product_prices_product on public.product_prices(product_id) where is_active;

-- ---------------------------------------------------------------- approvals
create table if not exists public.approval_rules (
  business_id uuid not null references public.businesses(id) on delete cascade,
  action_type text not null check (action_type in
    ('sale_discount','sale_void','sales_return','stock_adjustment','expense','payment_correction')),
  enabled boolean not null default true,
  threshold numeric(14,2),
  primary key (business_id, action_type)
);

create table if not exists public.approval_requests (
  id uuid primary key default gen_random_uuid(),
  business_id uuid not null references public.businesses(id) on delete cascade,
  branch_id uuid references public.branches(id) on delete set null,
  request_no text not null,
  action_type text not null check (action_type in
    ('sale_discount','sale_void','sales_return','stock_adjustment','expense','payment_correction')),
  status text not null default 'pending' check (status in ('pending','approved','rejected','cancelled','used','expired')),
  entity_type text,
  entity_id uuid,
  amount numeric(14,2) not null default 0,
  summary text not null,
  reason text,
  requested_by uuid not null,
  requested_at timestamptz not null default now(),
  decided_by uuid,
  decided_at timestamptz,
  decision_note text,
  used_at timestamptz,
  expires_at timestamptz not null default (now() + interval '48 hours'),
  unique (business_id, request_no)
);
create index if not exists approval_requests_status on public.approval_requests(business_id, status, requested_at desc);

-- ---------------------------------------------------------------- notifications
create table if not exists public.notifications (
  id uuid primary key default gen_random_uuid(),
  business_id uuid not null references public.businesses(id) on delete cascade,
  branch_id uuid references public.branches(id) on delete set null,
  event_type text not null,
  severity text not null default 'info' check (severity in ('info','warning','critical')),
  title text not null,
  body text,
  entity_type text,
  entity_id uuid,
  audience text not null default 'managers' check (audience in ('all','managers','user')),
  target_user uuid,
  dedupe_key text,
  created_at timestamptz not null default now()
);
create index if not exists notifications_recent on public.notifications(business_id, created_at desc);
create unique index if not exists notifications_dedupe on public.notifications(business_id, dedupe_key) where dedupe_key is not null;

create table if not exists public.notification_reads (
  notification_id uuid not null references public.notifications(id) on delete cascade,
  user_id uuid not null,
  read_at timestamptz not null default now(),
  primary key (notification_id, user_id)
);

create table if not exists public.notification_settings (
  business_id uuid not null references public.businesses(id) on delete cascade,
  event_type text not null,
  enabled boolean not null default true,
  threshold numeric(14,2),
  push boolean not null default false,
  primary key (business_id, event_type)
);

create table if not exists public.device_tokens (
  id uuid primary key default gen_random_uuid(),
  business_id uuid not null references public.businesses(id) on delete cascade,
  user_id uuid not null,
  token text not null,
  platform text not null check (platform in ('android','ios','web')),
  last_seen timestamptz not null default now(),
  unique (user_id, token)
);

-- ---------------------------------------------------------------- customer messaging
create table if not exists public.messaging_settings (
  business_id uuid primary key references public.businesses(id) on delete cascade,
  sms_enabled boolean not null default false,
  whatsapp_enabled boolean not null default false,
  email_enabled boolean not null default false,
  sms_provider text,
  whatsapp_provider text,
  email_provider text,
  sender_name text,
  quiet_start time,
  quiet_end time,
  max_per_day integer not null default 2 check (max_per_day between 1 and 20),
  updated_at timestamptz not null default now()
);

create table if not exists public.message_templates (
  id uuid primary key default gen_random_uuid(),
  business_id uuid not null references public.businesses(id) on delete cascade,
  event_type text not null,
  channel text not null check (channel in ('sms','whatsapp','email')),
  subject text,
  body text not null,
  is_active boolean not null default true,
  unique (business_id, event_type, channel)
);

create table if not exists public.message_outbox (
  id uuid primary key default gen_random_uuid(),
  business_id uuid not null references public.businesses(id) on delete cascade,
  customer_id uuid references public.customers(id) on delete set null,
  channel text not null check (channel in ('sms','whatsapp','email')),
  event_type text not null,
  recipient text not null,
  subject text,
  body text not null,
  status text not null default 'queued' check (status in ('queued','sending','sent','delivered','failed','skipped','cancelled')),
  provider_ref text,
  error text,
  attempts integer not null default 0,
  scheduled_at timestamptz not null default now(),
  sent_at timestamptz,
  entity_type text,
  entity_id uuid,
  dedupe_key text,
  created_by uuid,
  created_at timestamptz not null default now()
);
create index if not exists message_outbox_queue on public.message_outbox(business_id, status, scheduled_at);
create unique index if not exists message_outbox_dedupe on public.message_outbox(business_id, dedupe_key) where dedupe_key is not null;

-- ---------------------------------------------------------------- saved reports, dashboard layouts
create table if not exists public.saved_reports (
  id uuid primary key default gen_random_uuid(),
  business_id uuid not null references public.businesses(id) on delete cascade,
  name text not null,
  kind text not null default 'builder' check (kind in ('builder','standard')),
  definition jsonb not null,
  is_shared boolean not null default false,
  created_by uuid not null,
  created_at timestamptz not null default now(),
  updated_at timestamptz not null default now(),
  last_run_at timestamptz
);
create index if not exists saved_reports_biz on public.saved_reports(business_id, updated_at desc);

create table if not exists public.saved_report_snapshots (
  id uuid primary key default gen_random_uuid(),
  business_id uuid not null references public.businesses(id) on delete cascade,
  saved_report_id uuid references public.saved_reports(id) on delete cascade,
  title text not null,
  period_from date,
  period_to date,
  columns jsonb not null default '[]'::jsonb,
  rows jsonb not null default '[]'::jsonb,
  totals jsonb not null default '{}'::jsonb,
  created_by uuid not null,
  created_at timestamptz not null default now()
);
create index if not exists saved_report_snapshots_biz on public.saved_report_snapshots(business_id, created_at desc);

create table if not exists public.dashboard_layouts (
  user_id uuid primary key,
  business_id uuid not null references public.businesses(id) on delete cascade,
  layout jsonb not null default '{}'::jsonb,
  updated_at timestamptz not null default now()
);

-- ---------------------------------------------------------------- recurring expenses
create table if not exists public.recurring_expenses (
  id uuid primary key default gen_random_uuid(),
  business_id uuid not null references public.businesses(id) on delete cascade,
  branch_id uuid references public.branches(id) on delete set null,
  category_id uuid references public.expense_categories(id) on delete set null,
  title text not null,
  amount numeric(14,2) not null check (amount > 0),
  account_id uuid not null references public.payment_accounts(id),
  paid_by text,
  note text,
  frequency text not null check (frequency in ('weekly','monthly','yearly')),
  next_run date not null,
  end_date date,
  is_active boolean not null default true,
  last_run_on date,
  created_by uuid,
  created_at timestamptz not null default now()
);

alter table public.expenses add column if not exists recurring_id uuid references public.recurring_expenses(id) on delete set null;
alter table public.expenses add column if not exists approval_id uuid;

-- ---------------------------------------------------------------- bulk import log
create table if not exists public.import_jobs (
  id uuid primary key default gen_random_uuid(),
  business_id uuid not null references public.businesses(id) on delete cascade,
  kind text not null check (kind in ('products','customers','suppliers','prices')),
  file_name text,
  dry_run boolean not null default false,
  total_rows integer not null default 0,
  ok_rows integer not null default 0,
  error_rows integer not null default 0,
  errors jsonb not null default '[]'::jsonb,
  created_by uuid,
  created_at timestamptz not null default now()
);
create index if not exists import_jobs_biz on public.import_jobs(business_id, created_at desc);

-- ---------------------------------------------------------------- data policy
alter table public.businesses add column if not exists closure_requested_at timestamptz;
alter table public.businesses add column if not exists closure_requested_by uuid;
alter table public.businesses add column if not exists closure_reason text;

-- ---------------------------------------------------------------- activity log indexes for the viewer
create index if not exists activity_log_user on public.activity_log(business_id, user_id, created_at desc);
create index if not exists activity_log_action on public.activity_log(business_id, action, created_at desc);

-- ---------------------------------------------------------------- block sales at a location that does not sell
create or replace function app.sales_location_rule() returns trigger
language plpgsql security definer set search_path = public as $$
declare b record;
begin
  select kind, allow_sales, name into b from branches where id = new.branch_id;
  if b.kind = 'warehouse' or not b.allow_sales then
    raise exception '% does not take sales. Use a selling branch.', b.name;
  end if;
  return new;
end $$;
drop trigger if exists sales_location_rule on public.sales;
create trigger sales_location_rule before insert on public.sales
  for each row execute function app.sales_location_rule();

-- Restricted users may only create or move transfers that touch their own branch.
create or replace function app.transfer_branch_rule() returns trigger
language plpgsql security definer set search_path = public as $$
declare r uuid := app.my_restricted_branch();
begin
  if r is not null and r <> new.from_branch_id and r <> new.to_branch_id then
    raise exception 'You can only work with transfers of your assigned branch.';
  end if;
  return new;
end $$;
drop trigger if exists transfers_branch_rule on public.stock_transfers;
create trigger transfers_branch_rule before insert or update on public.stock_transfers
  for each row execute function app.transfer_branch_rule();

-- ---------------------------------------------------------------- row level security for the new tables
do $$
declare t text;
begin
  for t in select unnest(array['price_history','product_prices','approval_rules','approval_requests','notifications',
    'notification_reads','notification_settings','device_tokens','messaging_settings','message_templates',
    'message_outbox','saved_reports','saved_report_snapshots','dashboard_layouts','recurring_expenses','import_jobs'])
  loop
    execute format('alter table public.%I enable row level security', t);
  end loop;
end $$;

create policy price_history_sel on public.price_history for select to authenticated
  using (business_id = app.current_business_id() and app.has_perm('products.view'));
create policy product_prices_sel on public.product_prices for select to authenticated
  using (business_id = app.current_business_id() and app.has_perm('products.view') and app.branch_ok(branch_id));
create policy approval_rules_sel on public.approval_rules for select to authenticated
  using (business_id = app.current_business_id());
create policy approval_requests_sel on public.approval_requests for select to authenticated
  using (business_id = app.current_business_id() and (requested_by = auth.uid() or app.has_perm('approvals.decide')));
create policy notifications_sel on public.notifications for select to authenticated
  using (business_id = app.current_business_id() and app.branch_ok(branch_id)
         and (audience = 'all' or (audience = 'managers' and app.has_perm('approvals.decide'))
              or (audience = 'user' and target_user = auth.uid())));
create policy notification_reads_sel on public.notification_reads for select to authenticated
  using (user_id = auth.uid());
create policy notification_settings_sel on public.notification_settings for select to authenticated
  using (business_id = app.current_business_id());
create policy device_tokens_sel on public.device_tokens for select to authenticated
  using (user_id = auth.uid());
create policy messaging_settings_sel on public.messaging_settings for select to authenticated
  using (business_id = app.current_business_id() and app.has_perm('notifications.manage'));
create policy message_templates_sel on public.message_templates for select to authenticated
  using (business_id = app.current_business_id() and (app.has_perm('notifications.manage') or app.has_perm('installments.manage')));
create policy message_outbox_sel on public.message_outbox for select to authenticated
  using (business_id = app.current_business_id() and app.has_perm('customers.view'));
create policy saved_reports_sel on public.saved_reports for select to authenticated
  using (business_id = app.current_business_id() and app.has_perm('reports.view') and (created_by = auth.uid() or is_shared));
create policy saved_report_snapshots_sel on public.saved_report_snapshots for select to authenticated
  using (business_id = app.current_business_id() and app.has_perm('reports.view')
         and (created_by = auth.uid() or exists (select 1 from public.saved_reports r where r.id = saved_report_id and r.is_shared)));
create policy dashboard_layouts_sel on public.dashboard_layouts for select to authenticated
  using (user_id = auth.uid());
create policy recurring_expenses_sel on public.recurring_expenses for select to authenticated
  using (business_id = app.current_business_id() and app.has_perm('expenses.view') and app.branch_ok(branch_id));
create policy import_jobs_sel on public.import_jobs for select to authenticated
  using (business_id = app.current_business_id() and app.has_perm('bulk.import'));

-- ---------------------------------------------------------------- branch scoped reads
-- A user limited to one branch only reads rows of that branch. The existing read policies are kept and the branch
-- condition is added to them, so permissions keep working exactly as before. Customers and suppliers stay shared.
do $$
declare
  r record;
  cond text;
  direct text[] := array['sales','sales_returns','purchases','purchase_returns','expenses','customer_payments',
    'supplier_payments','stock_levels','stock_movements','stock_batches','stock_units','stock_counts',
    'account_transactions','account_entries','cash_registers','register_shifts','day_closings',
    'installment_plans','installment_payments','payment_accounts'];
  child text[] := array['sale_items:sale_id:sales','sale_payments:sale_id:sales','sales_return_items:return_id:sales_returns',
    'purchase_items:purchase_id:purchases','purchase_payments:purchase_id:purchases',
    'purchase_return_items:return_id:purchase_returns','stock_transfer_items:transfer_id:stock_transfers',
    'stock_count_items:count_id:stock_counts','installment_items:plan_id:installment_plans'];
  c text;
begin
  for r in select tablename, policyname, qual from pg_policies
           where schemaname = 'public' and cmd = 'SELECT' and qual not like '%my_restricted_branch%'
  loop
    cond := null;
    if r.tablename = any (direct) then
      cond := format('((select app.my_restricted_branch()) is null or branch_id is null or branch_id = (select app.my_restricted_branch()))');
    elsif r.tablename = 'stock_transfers' then
      cond := '((select app.my_restricted_branch()) is null or from_branch_id = (select app.my_restricted_branch()) or to_branch_id = (select app.my_restricted_branch()))';
    else
      foreach c in array child loop
        if split_part(c, ':', 1) = r.tablename then
          cond := format('((select app.my_restricted_branch()) is null or exists (select 1 from public.%I x where x.id = %I.%I))',
                         split_part(c, ':', 3), r.tablename, split_part(c, ':', 2));
        end if;
      end loop;
    end if;
    if cond is not null then
      execute format('alter policy %I on public.%I using ((%s) and %s)', r.policyname, r.tablename, r.qual, cond);
    end if;
  end loop;
end $$;

-- ---------------------------------------------------------------- report functions respect the branch limit
-- The Phase 1 and 2 report functions are kept as they are, renamed into the app schema, and a thin function with the
-- same name and arguments takes their place. It forces a restricted user's branch and then calls the original.
do $$
declare
  f text;
  r record;
  args text; names text; res text;
begin
  foreach f in array array['dashboard_summary','day_closing_preview','expiry_report','installment_report',
                           'installment_summary','report_daily_sales','sales_trend','stock_report','top_categories','top_products']
  loop
    select p.oid, pg_get_function_arguments(p.oid) as a, pg_get_function_result(p.oid) as r
      into r from pg_proc p where p.pronamespace = 'public'::regnamespace and p.proname = f;
    args := r.a; res := r.r;
    select string_agg(case when split_part(trim(x), ' ', 1) = 'p_branch' then 'app.scope_branch(p_branch)' else split_part(trim(x), ' ', 1) end,
                      ', ' order by n)
      into names from unnest(string_to_array(regexp_replace(args, ' DEFAULT [^,]*', '', 'g'), ',')) with ordinality as u(x, n);
    execute format('alter function public.%I(%s) set schema app', f,
                   (select pg_get_function_identity_arguments(r.oid)));
    execute format('alter function app.%I(%s) rename to %I', f,
                   (select pg_get_function_identity_arguments(r.oid)), f || '_raw');
    execute format('create function public.%I(%s) returns %s language plpgsql stable security definer set search_path = public as $f$ begin return app.%I(%s); end $f$',
                   f, args, res, f || '_raw', names);
  end loop;
end $$;
