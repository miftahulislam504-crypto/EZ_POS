-- EZ POS - Phase 3 - 0021: recurring expenses, activity log viewer, bulk import and export, custom report builder,
-- saved reports, dashboard layout, data retention and account closure.

-- ---------------------------------------------------------------- recurring expenses
-- Payload: {id?, title, amount, account_id, frequency: weekly|monthly|yearly, next_run, end_date?, category_id?, branch_id?,
--           paid_by?, note?, is_active?}
create or replace function public.save_recurring_expense(p jsonb) returns uuid
language plpgsql security definer set search_path = public as $$
declare v_biz uuid; v_id uuid := nullif(p->>'id', '')::uuid; v_title text; v_amt numeric; v_branch uuid; v_next date; v_end date;
begin
  v_biz := app.require_perm('expenses.create');
  v_title := nullif(trim(coalesce(p->>'title', '')), '');
  if v_title is null then raise exception 'Expense name is required.'; end if;
  v_amt := round(coalesce(nullif(p->>'amount', '')::numeric, 0), 2);
  if v_amt <= 0 then raise exception 'Enter an amount greater than zero.'; end if;
  if p->>'frequency' not in ('weekly', 'monthly', 'yearly') then raise exception 'Choose how often it repeats.'; end if;
  perform app.check_account(v_biz, (p->>'account_id')::uuid);
  v_next := nullif(p->>'next_run', '')::date;
  if v_next is null then raise exception 'Choose the first date.'; end if;
  v_end := nullif(p->>'end_date', '')::date;
  if v_end is not null and v_end < v_next then raise exception 'The end date is before the first date.'; end if;
  if nullif(p->>'category_id', '') is not null and not exists (
       select 1 from expense_categories where id = (p->>'category_id')::uuid and business_id = v_biz) then
    raise exception 'Expense category not found.';
  end if;
  v_branch := app.resolve_branch(v_biz, nullif(p->>'branch_id', '')::uuid);
  if v_id is null then
    insert into recurring_expenses(business_id, branch_id, category_id, title, amount, account_id, paid_by, note, frequency, next_run, end_date, is_active, created_by)
    values (v_biz, v_branch, nullif(p->>'category_id', '')::uuid, v_title, v_amt, (p->>'account_id')::uuid, nullif(p->>'paid_by', ''),
            nullif(p->>'note', ''), p->>'frequency', v_next, v_end, coalesce((p->>'is_active')::boolean, true), auth.uid())
    returning id into v_id;
  else
    update recurring_expenses set branch_id = v_branch, category_id = nullif(p->>'category_id', '')::uuid, title = v_title, amount = v_amt,
           account_id = (p->>'account_id')::uuid, paid_by = nullif(p->>'paid_by', ''), note = nullif(p->>'note', ''),
           frequency = p->>'frequency', next_run = v_next, end_date = v_end, is_active = coalesce((p->>'is_active')::boolean, is_active)
    where id = v_id and business_id = v_biz;
    if not found then raise exception 'Recurring expense not found.'; end if;
  end if;
  perform app.log(v_biz, 'expense.recurring_save', 'recurring_expense', v_id, jsonb_build_object('title', v_title, 'amount', v_amt, 'frequency', p->>'frequency'));
  return v_id;
end $$;

create or replace function public.delete_recurring_expense(p_id uuid) returns void
language plpgsql security definer set search_path = public as $$
declare v_biz uuid; t record;
begin
  v_biz := app.require_perm('expenses.create');
  delete from recurring_expenses where id = p_id and business_id = v_biz returning title into t;
  if not found then raise exception 'Recurring expense not found.'; end if;
  perform app.log(v_biz, 'expense.recurring_delete', 'recurring_expense', p_id, jsonb_build_object('title', t.title));
end $$;

create or replace function app.advance_recurrence(p_date date, p_freq text) returns date
language sql immutable as $$
  select case p_freq when 'weekly' then p_date + 7 when 'monthly' then (p_date + interval '1 month')::date else (p_date + interval '1 year')::date end
$$;

-- Posts every occurrence that has come due (up to 12 per template in one call, so a long absence catches up in steps).
-- A template is pre-approved by the person who saved it, so approval rules do not apply to its occurrences.
create or replace function public.run_recurring_expenses() returns jsonb
language plpgsql security definer set search_path = public as $$
declare v_biz uuid; v_today date; t record; v_n integer := 0; v_loops integer; v_id uuid;
begin
  v_biz := app.require_perm('expenses.create');
  v_today := app.today(v_biz);
  for t in select * from recurring_expenses where business_id = v_biz and is_active and next_run <= v_today and app.branch_ok(branch_id) order by next_run for update loop
    v_loops := 0;
    while t.next_run <= v_today and (t.end_date is null or t.next_run <= t.end_date) and v_loops < 12 loop
      v_id := app.create_expense_raw(jsonb_build_object('title', t.title, 'amount', t.amount, 'account_id', t.account_id, 'category_id', t.category_id,
                'branch_id', t.branch_id, 'paid_by', t.paid_by, 'note', coalesce(t.note, '') || case when t.note is null then '' else ' ' end || '(recurring)',
                'expense_date', t.next_run, 'is_recurring', true, 'recurrence', t.frequency));
      update expenses set recurring_id = t.id where id = v_id;
      t.last_run_on := t.next_run;
      t.next_run := app.advance_recurrence(t.next_run, t.frequency);
      v_loops := v_loops + 1; v_n := v_n + 1;
    end loop;
    update recurring_expenses set next_run = t.next_run, last_run_on = t.last_run_on,
           is_active = case when t.end_date is not null and t.next_run > t.end_date then false else is_active end where id = t.id;
  end loop;
  return jsonb_build_object('posted', v_n);
end $$;

-- ---------------------------------------------------------------- activity log viewer
-- Payload: {from?, to?, user_id?, action?, entity_type?, search?, limit?, offset?}   action may end with * for a prefix
create or replace function public.activity_feed(p jsonb default '{}'::jsonb) returns jsonb
language plpgsql stable security definer set search_path = public as $$
declare v_biz uuid; v_tz text; v_from date := nullif(p->>'from', '')::date; v_to date := nullif(p->>'to', '')::date;
        v_limit integer := least(greatest(coalesce(nullif(p->>'limit', '')::integer, 50), 1), 200);
        v_off integer := greatest(coalesce(nullif(p->>'offset', '')::integer, 0), 0);
        v_act text := nullif(p->>'action', ''); v_user uuid := nullif(p->>'user_id', '')::uuid; v_ent text := nullif(p->>'entity_type', '');
        v_q text := nullif(trim(coalesce(p->>'search', '')), ''); v_total integer; v_rows jsonb;
begin
  if not (app.has_perm('activity.view') or app.has_perm('users.manage')) then
    raise exception 'You do not have permission for this action (activity.view).';
  end if;
  v_biz := app.current_business_id();
  v_tz := app.tz(v_biz);
  with f as (
    select a.* from activity_log a
    where a.business_id = v_biz
      and (v_from is null or (a.created_at at time zone v_tz)::date >= v_from)
      and (v_to is null or (a.created_at at time zone v_tz)::date <= v_to)
      and (v_user is null or a.user_id = v_user)
      and (v_ent is null or a.entity_type = v_ent)
      and (v_act is null or (case when right(v_act, 1) = '*' then a.action like left(v_act, length(v_act) - 1) || '%' else a.action = v_act end))
      and (v_q is null or a.details::text ilike '%' || v_q || '%' or a.action ilike '%' || v_q || '%')
  )
  select (select count(*) from f), coalesce(jsonb_agg(jsonb_build_object('id', x.id, 'created_at', x.created_at, 'user_id', x.user_id,
           'user_name', coalesce(m.full_name, 'System'), 'role', m.role, 'action', x.action, 'entity_type', x.entity_type,
           'entity_id', x.entity_id, 'details', x.details) order by x.created_at desc), '[]'::jsonb)
    into v_total, v_rows
  from (select * from f order by created_at desc limit v_limit offset v_off) x
  left join business_members m on m.user_id = x.user_id and m.business_id = v_biz;
  return jsonb_build_object('total', v_total, 'rows', v_rows);
end $$;

create or replace function public.activity_filters() returns jsonb
language plpgsql stable security definer set search_path = public as $$
declare v_biz uuid;
begin
  if not (app.has_perm('activity.view') or app.has_perm('users.manage')) then
    raise exception 'You do not have permission for this action (activity.view).';
  end if;
  v_biz := app.current_business_id();
  return jsonb_build_object(
    'actions', coalesce((select jsonb_agg(action order by action) from (select distinct action from activity_log where business_id = v_biz) x), '[]'::jsonb),
    'users', coalesce((select jsonb_agg(jsonb_build_object('user_id', user_id, 'name', full_name, 'role', role) order by full_name)
                       from business_members where business_id = v_biz), '[]'::jsonb));
end $$;

-- Recorded by the app after a successful sign-in; one entry per ten minutes at most.
create or replace function public.log_login() returns void
language plpgsql security definer set search_path = public as $$
declare v_biz uuid := app.current_business_id();
begin
  if v_biz is null then return; end if;
  update business_members set last_login_at = now() where user_id = auth.uid() and business_id = v_biz;
  if not exists (select 1 from activity_log where business_id = v_biz and user_id = auth.uid() and action = 'auth.login' and created_at > now() - interval '10 minutes') then
    perform app.log(v_biz, 'auth.login', 'member', null, '{}'::jsonb);
  end if;
end $$;

create or replace function public.log_export(p_report text, p_format text, p_rows integer default null) returns void
language plpgsql security definer set search_path = public as $$
declare v_biz uuid;
begin
  if not (app.has_perm('reports.export') or app.has_perm('data.export')) then
    raise exception 'You do not have permission for this action (reports.export).';
  end if;
  v_biz := app.current_business_id();
  perform app.log(v_biz, 'report.export', 'report', null, jsonb_build_object('report', left(p_report, 80), 'format', left(p_format, 10), 'rows', p_rows));
end $$;

-- ---------------------------------------------------------------- bulk import
-- Every import function takes {rows: [...], dry_run?: bool, update_existing?: bool, file_name?: text} and returns
-- {total, ok, created, updated, errors: [{row, message}], dry_run, job_id}. A dry run checks every row and keeps nothing.
-- Rows are numbered from 1 in the order sent. One bad row does not stop the others.
create or replace function app.import_result(p_biz uuid, p_kind text, p_file text, p_dry boolean, p_total integer, p_ok integer,
                                             p_created integer, p_updated integer, p_errors jsonb) returns jsonb
language plpgsql security definer set search_path = public as $$
declare v_job uuid;
begin
  insert into import_jobs(business_id, kind, file_name, dry_run, total_rows, ok_rows, error_rows, errors, created_by)
  values (p_biz, p_kind, left(p_file, 200), p_dry, p_total, p_ok, jsonb_array_length(p_errors), p_errors, auth.uid())
  returning id into v_job;
  if not p_dry then
    perform app.log(p_biz, 'import.' || p_kind, 'import', v_job,
                    jsonb_build_object('rows', p_total, 'created', p_created, 'updated', p_updated, 'errors', jsonb_array_length(p_errors), 'file', left(p_file, 200)));
  end if;
  return jsonb_build_object('total', p_total, 'ok', p_ok, 'created', p_created, 'updated', p_updated, 'errors', p_errors, 'dry_run', p_dry, 'job_id', v_job);
end $$;

create or replace function app.num(p text, p_label text, p_min numeric default 0) returns numeric
language plpgsql immutable as $$
declare v numeric;
begin
  if p is null or trim(p) = '' then return null; end if;
  begin v := replace(trim(p), ',', '')::numeric; exception when others then raise exception '% "%" is not a number.', p_label, p; end;
  if p_min is not null and v < p_min then raise exception '% cannot be below %.', p_label, p_min; end if;
  return v;
end $$;

-- Row keys: name, sku, barcode, category, brand, unit, model, purchase_price, selling_price, wholesale_price,
--           min_selling_price, tax_rate, warranty_months, low_stock_limit, description, opening_stock, active
-- Matching an existing product: SKU, else barcode, else exact name. With update_existing only the cells that are filled change.
create or replace function public.bulk_import_products(p jsonb) returns jsonb
language plpgsql security definer set search_path = public as $$
declare
  v_biz uuid; v_dry boolean := coalesce((p->>'dry_run')::boolean, false); v_upd boolean := coalesce((p->>'update_existing')::boolean, false);
  v_branch uuid; rw record; j jsonb; v_idx integer := 0; v_ok integer := 0; v_cr integer := 0; v_up integer := 0; v_err jsonb := '[]'::jsonb;
  v_name text; v_sku text; v_bar text; v_unit uuid; v_cat uuid; v_brand uuid; v_id uuid; v_pp numeric; v_sp numeric; v_wp numeric; v_mp numeric;
  v_tax numeric; v_wm numeric; v_low numeric; v_open numeric; v_can_open boolean; ex record; v_total integer;
begin
  v_biz := app.require_perm('bulk.import');
  if jsonb_typeof(p->'rows') is distinct from 'array' then raise exception 'There are no rows to import.'; end if;
  v_total := jsonb_array_length(p->'rows');
  if v_total = 0 then raise exception 'There are no rows to import.'; end if;
  if v_total > 5000 then raise exception 'Import up to 5000 rows at a time.'; end if;
  v_branch := app.resolve_branch(v_biz, nullif(p->>'branch_id', '')::uuid);
  v_can_open := app.has_perm('inventory.adjust');
  begin
    for rw in select e.value as j from jsonb_array_elements(p->'rows') as e(value) loop
      v_idx := v_idx + 1; j := rw.j;
      begin
        v_name := nullif(trim(coalesce(j->>'name', '')), '');
        if v_name is null then raise exception 'Product name is required.'; end if;
        v_sku := nullif(trim(coalesce(j->>'sku', '')), ''); v_bar := nullif(trim(coalesce(j->>'barcode', '')), '');
        v_pp := app.num(j->>'purchase_price', 'Purchase price'); v_sp := app.num(j->>'selling_price', 'Selling price');
        v_wp := app.num(j->>'wholesale_price', 'Wholesale price'); v_mp := app.num(j->>'min_selling_price', 'Minimum selling price');
        v_tax := app.num(j->>'tax_rate', 'Tax rate'); v_wm := app.num(j->>'warranty_months', 'Warranty months');
        v_low := app.num(j->>'low_stock_limit', 'Low stock limit'); v_open := app.num(j->>'opening_stock', 'Opening stock');
        if v_tax is not null and v_tax > 100 then raise exception 'Tax rate cannot be above 100.'; end if;

        select * into ex from products where business_id = v_biz and (
          (v_sku is not null and sku = v_sku) or (v_sku is null and v_bar is not null and barcode = v_bar)
          or (v_sku is null and v_bar is null and lower(name) = lower(v_name))) limit 1;

        v_unit := null;
        if nullif(trim(coalesce(j->>'unit', '')), '') is not null then
          select id into v_unit from units where business_id = v_biz and (lower(name) = lower(trim(j->>'unit')) or lower(short_name) = lower(trim(j->>'unit'))) limit 1;
          if v_unit is null then raise exception 'Unit "%" does not exist. Add it under Settings > Units first.', j->>'unit'; end if;
        end if;
        v_cat := null;
        if nullif(trim(coalesce(j->>'category', '')), '') is not null then
          select id into v_cat from categories where business_id = v_biz and lower(name) = lower(trim(j->>'category')) and parent_id is null limit 1;
          if v_cat is null then insert into categories(business_id, name) values (v_biz, trim(j->>'category')) returning id into v_cat; end if;
        end if;
        v_brand := null;
        if nullif(trim(coalesce(j->>'brand', '')), '') is not null then
          select id into v_brand from brands where business_id = v_biz and lower(name) = lower(trim(j->>'brand')) limit 1;
          if v_brand is null then insert into brands(business_id, name) values (v_biz, trim(j->>'brand')) returning id into v_brand; end if;
        end if;

        if ex.id is not null then
          if not v_upd then raise exception 'A product with this % already exists.', case when v_sku is not null then 'SKU' when v_bar is not null then 'barcode' else 'name' end; end if;
          if v_mp is not null or v_sp is not null then
            if coalesce(v_mp, ex.min_selling_price) is not null and coalesce(v_sp, ex.selling_price) < coalesce(v_mp, ex.min_selling_price) then
              raise exception 'Selling price cannot be below the minimum selling price.';
            end if;
          end if;
          update products set name = v_name, sku = coalesce(v_sku, sku), barcode = coalesce(v_bar, barcode), category_id = coalesce(v_cat, category_id),
                 brand_id = coalesce(v_brand, brand_id), unit_id = coalesce(v_unit, unit_id), model = coalesce(nullif(j->>'model', ''), model),
                 purchase_price = coalesce(v_pp, purchase_price), selling_price = coalesce(v_sp, selling_price), wholesale_price = coalesce(v_wp, wholesale_price),
                 min_selling_price = coalesce(v_mp, min_selling_price), tax_rate = coalesce(v_tax, tax_rate), warranty_months = coalesce(v_wm::integer, warranty_months),
                 low_stock_limit = coalesce(v_low, low_stock_limit), description = coalesce(nullif(j->>'description', ''), description),
                 is_active = coalesce((nullif(j->>'active', ''))::boolean, is_active), updated_at = now()
          where id = ex.id;
          v_up := v_up + 1;
        else
          if v_sp is null then raise exception 'Selling price is required.'; end if;
          if v_unit is null then select id into v_unit from units where business_id = v_biz order by (short_name = 'pcs') desc, name limit 1; end if;
          if v_mp is not null and v_sp < v_mp then raise exception 'Selling price cannot be below the minimum selling price.'; end if;
          insert into products(business_id, name, sku, barcode, category_id, brand_id, unit_id, model, purchase_price, selling_price, wholesale_price,
                               min_selling_price, tax_rate, warranty_months, low_stock_limit, description, is_active)
          values (v_biz, v_name, v_sku, v_bar, v_cat, v_brand, v_unit, nullif(j->>'model', ''), coalesce(v_pp, 0), v_sp, v_wp, v_mp, coalesce(v_tax, 0),
                  v_wm::integer, coalesce(v_low, 0), nullif(j->>'description', ''), coalesce((nullif(j->>'active', ''))::boolean, true))
          returning id into v_id;
          if v_open is not null and v_open > 0 then
            if not v_can_open then raise exception 'You do not have permission to set opening stock.'; end if;
            perform app.adjust_stock_raw(v_id, v_branch, v_open, 'opening', 'Opening stock (bulk import)');
          end if;
          v_cr := v_cr + 1;
        end if;
        v_ok := v_ok + 1;
      exception when others then
        v_err := v_err || jsonb_build_object('row', v_idx, 'name', left(coalesce(j->>'name', ''), 80),
                  'message', case when sqlerrm like '%products_sku_uq%' then 'This SKU is used more than once.'
                                  when sqlerrm like '%products_barcode_uq%' then 'This barcode is used more than once.' else sqlerrm end);
      end;
    end loop;
    if v_dry then raise exception using errcode = 'P0099', message = 'dry run'; end if;
  exception when sqlstate 'P0099' then null;
  end;
  return app.import_result(v_biz, 'products', p->>'file_name', v_dry, v_total, v_ok, v_cr, v_up, v_err);
end $$;

-- Row keys: name, phone, alt_phone, email, present_address, permanent_address, customer_group, occupation, workplace, birth_date,
--           nid_number, notes, opening_balance (positive = customer owes, negative = advance)
-- Matching an existing customer: phone.
create or replace function public.bulk_import_customers(p jsonb) returns jsonb
language plpgsql security definer set search_path = public as $$
declare
  v_biz uuid; v_dry boolean := coalesce((p->>'dry_run')::boolean, false); v_upd boolean := coalesce((p->>'update_existing')::boolean, false);
  rw record; j jsonb; v_idx integer := 0; v_ok integer := 0; v_cr integer := 0; v_up integer := 0; v_err jsonb := '[]'::jsonb; v_phone text; ex record; v_total integer;
begin
  v_biz := app.require_perm('bulk.import');
  perform app.require_perm('customers.manage');
  if jsonb_typeof(p->'rows') is distinct from 'array' or jsonb_array_length(p->'rows') = 0 then raise exception 'There are no rows to import.'; end if;
  v_total := jsonb_array_length(p->'rows');
  if v_total > 5000 then raise exception 'Import up to 5000 rows at a time.'; end if;
  begin
    for rw in select e.value as j from jsonb_array_elements(p->'rows') as e(value) loop
      v_idx := v_idx + 1; j := rw.j;
      begin
        if nullif(trim(coalesce(j->>'name', '')), '') is null then raise exception 'Customer name is required.'; end if;
        if nullif(trim(coalesce(j->>'nid_number', '')), '') is not null and not app.has_perm('customers.documents') then
          raise exception 'You do not have permission to import NID numbers.';
        end if;
        if nullif(j->>'birth_date', '') is not null then
          begin perform (j->>'birth_date')::date; exception when others then raise exception 'Birth date "%" is not a date (use YYYY-MM-DD).', j->>'birth_date'; end;
        end if;
        perform app.num(j->>'opening_balance', 'Opening balance', null);
        v_phone := nullif(trim(coalesce(j->>'phone', '')), '');
        select * into ex from customers where business_id = v_biz and v_phone is not null and phone = v_phone limit 1;
        if ex.id is not null then
          if not v_upd then raise exception 'A customer with this phone number already exists.'; end if;
          update customers set name = trim(j->>'name'), alt_phone = coalesce(nullif(j->>'alt_phone', ''), alt_phone), email = coalesce(nullif(j->>'email', ''), email),
                 present_address = coalesce(nullif(j->>'present_address', ''), present_address), permanent_address = coalesce(nullif(j->>'permanent_address', ''), permanent_address),
                 customer_group = coalesce(nullif(j->>'customer_group', ''), customer_group), occupation = coalesce(nullif(j->>'occupation', ''), occupation),
                 workplace = coalesce(nullif(j->>'workplace', ''), workplace), birth_date = coalesce(nullif(j->>'birth_date', '')::date, birth_date),
                 nid_number = coalesce(nullif(j->>'nid_number', ''), nid_number), notes = coalesce(nullif(j->>'notes', ''), notes)
          where id = ex.id;
          v_up := v_up + 1;
        else
          perform public.create_customer(j);
          v_cr := v_cr + 1;
        end if;
        v_ok := v_ok + 1;
      exception when others then
        v_err := v_err || jsonb_build_object('row', v_idx, 'name', left(coalesce(j->>'name', ''), 80), 'message', sqlerrm);
      end;
    end loop;
    if v_dry then raise exception using errcode = 'P0099', message = 'dry run'; end if;
  exception when sqlstate 'P0099' then null;
  end;
  return app.import_result(v_biz, 'customers', p->>'file_name', v_dry, v_total, v_ok, v_cr, v_up, v_err);
end $$;

-- Row keys: name, contact_person, phone, alt_phone, email, address, business_type, credit_days, notes, opening_balance
-- (positive = we owe the supplier). Matching an existing supplier: exact name.
create or replace function public.bulk_import_suppliers(p jsonb) returns jsonb
language plpgsql security definer set search_path = public as $$
declare
  v_biz uuid; v_dry boolean := coalesce((p->>'dry_run')::boolean, false); v_upd boolean := coalesce((p->>'update_existing')::boolean, false);
  rw record; j jsonb; v_idx integer := 0; v_ok integer := 0; v_cr integer := 0; v_up integer := 0; v_err jsonb := '[]'::jsonb; ex record; v_total integer;
  v_days numeric; v_id uuid;
begin
  v_biz := app.require_perm('bulk.import');
  perform app.require_perm('suppliers.manage');
  if jsonb_typeof(p->'rows') is distinct from 'array' or jsonb_array_length(p->'rows') = 0 then raise exception 'There are no rows to import.'; end if;
  v_total := jsonb_array_length(p->'rows');
  if v_total > 5000 then raise exception 'Import up to 5000 rows at a time.'; end if;
  begin
    for rw in select e.value as j from jsonb_array_elements(p->'rows') as e(value) loop
      v_idx := v_idx + 1; j := rw.j;
      begin
        if nullif(trim(coalesce(j->>'name', '')), '') is null then raise exception 'Supplier name is required.'; end if;
        v_days := app.num(j->>'credit_days', 'Credit days');
        if v_days is not null and v_days > 365 then raise exception 'Credit days cannot be above 365.'; end if;
        perform app.num(j->>'opening_balance', 'Opening balance', null);
        select * into ex from suppliers where business_id = v_biz and lower(name) = lower(trim(j->>'name')) limit 1;
        if ex.id is not null then
          if not v_upd then raise exception 'A supplier with this name already exists.'; end if;
          update suppliers set contact_person = coalesce(nullif(j->>'contact_person', ''), contact_person), phone = coalesce(nullif(j->>'phone', ''), phone),
                 alt_phone = coalesce(nullif(j->>'alt_phone', ''), alt_phone), email = coalesce(nullif(j->>'email', ''), email),
                 address = coalesce(nullif(j->>'address', ''), address), business_type = coalesce(nullif(j->>'business_type', ''), business_type),
                 notes = coalesce(nullif(j->>'notes', ''), notes), credit_days = coalesce(v_days::integer, credit_days)
          where id = ex.id;
          v_up := v_up + 1;
        else
          v_id := public.create_supplier(j);
          if v_days is not null then update suppliers set credit_days = v_days::integer where id = v_id; end if;
          v_cr := v_cr + 1;
        end if;
        v_ok := v_ok + 1;
      exception when others then
        v_err := v_err || jsonb_build_object('row', v_idx, 'name', left(coalesce(j->>'name', ''), 80), 'message', sqlerrm);
      end;
    end loop;
    if v_dry then raise exception using errcode = 'P0099', message = 'dry run'; end if;
  exception when sqlstate 'P0099' then null;
  end;
  return app.import_result(v_biz, 'suppliers', p->>'file_name', v_dry, v_total, v_ok, v_cr, v_up, v_err);
end $$;

-- Price update from a sheet. Row keys: sku or barcode (one of them), selling_price, wholesale_price, purchase_price,
-- min_selling_price, max_discount_percent. Only filled cells change. Every change is kept in the price history.
create or replace function public.bulk_update_prices(p jsonb) returns jsonb
language plpgsql security definer set search_path = public as $$
declare
  v_biz uuid; v_dry boolean := coalesce((p->>'dry_run')::boolean, false); rw record; j jsonb; v_idx integer := 0; v_ok integer := 0; v_up integer := 0;
  v_err jsonb := '[]'::jsonb; ex record; v_total integer; v_sp numeric; v_wp numeric; v_pp numeric; v_mp numeric; v_md numeric; v_key text;
begin
  v_biz := app.require_perm('pricing.manage');
  if jsonb_typeof(p->'rows') is distinct from 'array' or jsonb_array_length(p->'rows') = 0 then raise exception 'There are no rows to import.'; end if;
  v_total := jsonb_array_length(p->'rows');
  if v_total > 5000 then raise exception 'Import up to 5000 rows at a time.'; end if;
  begin
    for rw in select e.value as j from jsonb_array_elements(p->'rows') as e(value) loop
      v_idx := v_idx + 1; j := rw.j;
      begin
        v_key := coalesce(nullif(trim(coalesce(j->>'sku', '')), ''), nullif(trim(coalesce(j->>'barcode', '')), ''));
        if v_key is null then raise exception 'Give the SKU or barcode of the product.'; end if;
        select * into ex from products where business_id = v_biz and (sku = v_key or barcode = v_key) limit 1;
        if ex.id is null then raise exception 'No product has SKU or barcode "%".', v_key; end if;
        v_sp := app.num(j->>'selling_price', 'Selling price'); v_wp := app.num(j->>'wholesale_price', 'Wholesale price');
        v_pp := app.num(j->>'purchase_price', 'Purchase price'); v_mp := app.num(j->>'min_selling_price', 'Minimum selling price');
        v_md := app.num(j->>'max_discount_percent', 'Maximum discount percent');
        if v_md is not null and v_md > 100 then raise exception 'Maximum discount percent cannot be above 100.'; end if;
        if v_sp is null and v_wp is null and v_pp is null and v_mp is null and v_md is null then raise exception 'There is no price to change in this row.'; end if;
        if coalesce(v_sp, ex.selling_price) < coalesce(v_mp, ex.min_selling_price, 0) then raise exception 'Selling price cannot be below the minimum selling price.'; end if;
        update products set selling_price = coalesce(v_sp, selling_price), wholesale_price = coalesce(v_wp, wholesale_price),
               purchase_price = coalesce(v_pp, purchase_price), min_selling_price = coalesce(v_mp, min_selling_price),
               max_discount_percent = coalesce(v_md, max_discount_percent), updated_at = now()
        where id = ex.id;
        v_up := v_up + 1; v_ok := v_ok + 1;
      exception when others then
        v_err := v_err || jsonb_build_object('row', v_idx, 'name', left(coalesce(j->>'sku', j->>'barcode', ''), 80), 'message', sqlerrm);
      end;
    end loop;
    if v_dry then raise exception using errcode = 'P0099', message = 'dry run'; end if;
  exception when sqlstate 'P0099' then null;
  end;
  return app.import_result(v_biz, 'prices', p->>'file_name', v_dry, v_total, v_ok, 0, v_up, v_err);
end $$;

-- ---------------------------------------------------------------- export
create or replace function public.export_products() returns jsonb
language plpgsql security definer set search_path = public as $$
declare v_biz uuid; v_rows jsonb;
begin
  if not (app.has_perm('data.export') or app.has_perm('bulk.import')) then raise exception 'You do not have permission for this action (data.export).'; end if;
  v_biz := app.current_business_id();
  select coalesce(jsonb_agg(jsonb_build_object('name', p.name, 'sku', p.sku, 'barcode', p.barcode, 'category', c.name, 'brand', b.name, 'unit', u.short_name,
           'model', p.model, 'purchase_price', p.purchase_price, 'selling_price', p.selling_price, 'wholesale_price', p.wholesale_price,
           'min_selling_price', p.min_selling_price, 'tax_rate', p.tax_rate, 'warranty_months', p.warranty_months, 'low_stock_limit', p.low_stock_limit,
           'max_discount_percent', p.max_discount_percent, 'active', p.is_active, 'description', p.description,
           'stock', coalesce((select sum(quantity) from stock_levels where product_id = p.id), 0)) order by p.name), '[]'::jsonb)
    into v_rows
  from products p left join categories c on c.id = p.category_id left join brands b on b.id = p.brand_id left join units u on u.id = p.unit_id
  where p.business_id = v_biz;
  perform app.log(v_biz, 'data.export', 'export', null, jsonb_build_object('what', 'products', 'rows', jsonb_array_length(v_rows)));
  return v_rows;
end $$;

create or replace function public.export_customers() returns jsonb
language plpgsql security definer set search_path = public as $$
declare v_biz uuid; v_rows jsonb; v_nid boolean;
begin
  v_biz := app.require_perm('data.export');
  v_nid := app.has_perm('customers.documents');
  select coalesce(jsonb_agg(jsonb_build_object('code', c.code, 'name', c.name, 'phone', c.phone, 'alt_phone', c.alt_phone, 'email', c.email,
           'present_address', c.present_address, 'permanent_address', c.permanent_address, 'customer_group', c.customer_group,
           'occupation', c.occupation, 'workplace', c.workplace, 'birth_date', c.birth_date, 'nid_number', case when v_nid then c.nid_number end,
           'notes', c.notes, 'balance', coalesce((select sum(debit - credit) from customer_ledger l where l.customer_id = c.id), 0)) order by c.name), '[]'::jsonb)
    into v_rows
  from customers c where c.business_id = v_biz;
  perform app.log(v_biz, 'data.export', 'export', null, jsonb_build_object('what', 'customers', 'rows', jsonb_array_length(v_rows)));
  return v_rows;
end $$;

create or replace function public.export_suppliers() returns jsonb
language plpgsql security definer set search_path = public as $$
declare v_biz uuid; v_rows jsonb;
begin
  if not (app.has_perm('data.export') or app.has_perm('bulk.import')) then raise exception 'You do not have permission for this action (data.export).'; end if;
  v_biz := app.current_business_id();
  select coalesce(jsonb_agg(jsonb_build_object('code', s.code, 'name', s.name, 'contact_person', s.contact_person, 'phone', s.phone, 'alt_phone', s.alt_phone,
           'email', s.email, 'address', s.address, 'business_type', s.business_type, 'credit_days', s.credit_days, 'notes', s.notes,
           'balance', coalesce((select sum(credit - debit) from supplier_ledger l where l.supplier_id = s.id), 0)) order by s.name), '[]'::jsonb)
    into v_rows
  from suppliers s where s.business_id = v_biz;
  perform app.log(v_biz, 'data.export', 'export', null, jsonb_build_object('what', 'suppliers', 'rows', jsonb_array_length(v_rows)));
  return v_rows;
end $$;

-- Full data export, one table per call, in pages. Owner only by default (data.export).
create or replace function public.export_table(p_table text, p_offset integer default 0, p_limit integer default 1000) returns jsonb
language plpgsql security definer set search_path = public as $$
declare v_biz uuid; v_rows jsonb; v_n integer; v_lim integer := least(greatest(coalesce(p_limit, 1000), 1), 2000); v_off integer := greatest(coalesce(p_offset, 0), 0);
begin
  v_biz := app.require_perm('data.export');
  if p_table not in ('customers', 'suppliers', 'products', 'categories', 'brands', 'units', 'sales', 'sale_items', 'sale_payments', 'sales_returns',
      'sales_return_items', 'purchases', 'purchase_items', 'purchase_payments', 'purchase_returns', 'expenses', 'customer_ledger', 'supplier_ledger',
      'customer_payments', 'supplier_payments', 'installment_plans', 'installment_items', 'installment_payments', 'payment_accounts',
      'account_transactions', 'stock_levels', 'stock_movements', 'branches', 'price_history', 'approval_requests', 'activity_log') then
    raise exception 'This table cannot be exported.';
  end if;
  execute format('select count(*) from public.%I where business_id = %L', p_table, v_biz) into v_n;
  execute format('select coalesce(jsonb_agg(%s), ''[]''::jsonb) from (select * from public.%I where business_id = %L order by 1 limit %s offset %s) t',
                 case when p_table = 'customers' and not app.has_perm('customers.documents') then 'to_jsonb(t) - ''nid_number''' else 'to_jsonb(t)' end,
                 p_table, v_biz, v_lim, v_off) into v_rows;
  if v_off = 0 then perform app.log(v_biz, 'data.export', 'export', null, jsonb_build_object('what', p_table, 'rows', v_n)); end if;
  return jsonb_build_object('table', p_table, 'total', v_n, 'offset', v_off, 'rows', v_rows, 'has_more', v_off + v_lim < v_n);
end $$;

-- ---------------------------------------------------------------- custom report builder
-- Payload: {dataset: sales|sale_items|purchases|expenses|stock, dims: [..up to 3], measures: [..], from?, to?, branch_id?,
--           filters: [{dim, op: eq|ne|contains|starts, value}], sort: {key, dir: asc|desc}, limit?}
-- Only the names listed here are accepted; nothing the caller sends is ever placed into the query as code.
create or replace function app.report_catalog(p_dataset text, p_tz text) returns jsonb
language plpgsql immutable as $$
declare v_day text; begin
  if p_dataset = 'sale_items' then
    v_day := format('(s.sale_date at time zone %L)::date', p_tz);
    return jsonb_build_object('label', 'Sales by item', 'dated', true,
      'from', 'sale_items si join sales s on s.id = si.sale_id join products pr on pr.id = si.product_id left join categories c on c.id = pr.category_id left join brands br on br.id = pr.brand_id left join customers cu on cu.id = s.customer_id left join business_members m on m.user_id = s.cashier_id and m.business_id = s.business_id left join branches b on b.id = s.branch_id',
      'where', 's.business_id = %biz% and s.status = ''completed''', 'date', v_day, 'branch', 's.branch_id',
      'dims', jsonb_build_object(
        'day', jsonb_build_array(v_day || '::text', 'Day'), 'month', jsonb_build_array(format('to_char(s.sale_date at time zone %L, ''YYYY-MM'')', p_tz), 'Month'),
        'year', jsonb_build_array(format('to_char(s.sale_date at time zone %L, ''YYYY'')', p_tz), 'Year'), 'weekday', jsonb_build_array(format('to_char(s.sale_date at time zone %L, ''Dy'')', p_tz), 'Weekday'),
        'product', jsonb_build_array('si.product_name', 'Product'), 'sku', jsonb_build_array('coalesce(si.sku, ''-'')', 'SKU'),
        'category', jsonb_build_array('coalesce(c.name, ''Uncategorised'')', 'Category'), 'brand', jsonb_build_array('coalesce(br.name, ''No brand'')', 'Brand'),
        'customer', jsonb_build_array('coalesce(cu.name, ''Walk-in customer'')', 'Customer'), 'cashier', jsonb_build_array('coalesce(m.full_name, ''Unknown'')', 'Cashier'),
        'branch', jsonb_build_array('b.name', 'Branch'), 'payment_status', jsonb_build_array('s.payment_status', 'Payment status')),
      'measures', jsonb_build_object(
        'quantity', jsonb_build_array('sum(si.quantity)', 'Quantity', 'number'), 'invoices', jsonb_build_array('count(distinct s.id)', 'Invoices', 'number'),
        'sales', jsonb_build_array('sum(si.line_total)', 'Sales', 'money'), 'discount', jsonb_build_array('sum(si.discount)', 'Line discount', 'money'),
        'net', jsonb_build_array('sum(si.net_amount)', 'Net (ex tax)', 'money'), 'tax', jsonb_build_array('sum(si.tax_amount)', 'Tax', 'money'),
        'cost', jsonb_build_array('sum(si.cost_amount)', 'Cost', 'money'), 'profit', jsonb_build_array('sum(si.net_amount - si.cost_amount)', 'Gross profit', 'money'),
        'margin_pct', jsonb_build_array('case when sum(si.net_amount) <> 0 then round(sum(si.net_amount - si.cost_amount) / sum(si.net_amount) * 100, 2) else 0 end', 'Margin %', 'percent'),
        'avg_price', jsonb_build_array('round(sum(si.line_total) / nullif(sum(si.quantity), 0), 2)', 'Average price', 'money')));
  elsif p_dataset = 'sales' then
    v_day := format('(s.sale_date at time zone %L)::date', p_tz);
    return jsonb_build_object('label', 'Invoices', 'dated', true,
      'from', 'sales s left join customers cu on cu.id = s.customer_id left join business_members m on m.user_id = s.cashier_id and m.business_id = s.business_id left join branches b on b.id = s.branch_id',
      'where', 's.business_id = %biz% and s.status = ''completed''', 'date', v_day, 'branch', 's.branch_id',
      'dims', jsonb_build_object(
        'day', jsonb_build_array(v_day || '::text', 'Day'), 'month', jsonb_build_array(format('to_char(s.sale_date at time zone %L, ''YYYY-MM'')', p_tz), 'Month'),
        'year', jsonb_build_array(format('to_char(s.sale_date at time zone %L, ''YYYY'')', p_tz), 'Year'), 'weekday', jsonb_build_array(format('to_char(s.sale_date at time zone %L, ''Dy'')', p_tz), 'Weekday'),
        'customer', jsonb_build_array('coalesce(cu.name, ''Walk-in customer'')', 'Customer'), 'cashier', jsonb_build_array('coalesce(m.full_name, ''Unknown'')', 'Cashier'),
        'branch', jsonb_build_array('b.name', 'Branch'), 'payment_status', jsonb_build_array('s.payment_status', 'Payment status'),
        'sale_type', jsonb_build_array('s.sale_type', 'Sale type')),
      'measures', jsonb_build_object(
        'invoices', jsonb_build_array('count(*)', 'Invoices', 'number'), 'subtotal', jsonb_build_array('sum(s.subtotal)', 'Subtotal', 'money'),
        'discount', jsonb_build_array('sum(s.item_discount + s.invoice_discount)', 'Discount', 'money'), 'tax', jsonb_build_array('sum(s.tax_amount)', 'Tax', 'money'),
        'total', jsonb_build_array('sum(s.total)', 'Total', 'money'), 'paid', jsonb_build_array('sum(s.paid_amount)', 'Paid', 'money'),
        'due', jsonb_build_array('sum(s.due_amount)', 'Due', 'money'), 'avg_ticket', jsonb_build_array('round(sum(s.total) / nullif(count(*), 0), 2)', 'Average invoice', 'money')));
  elsif p_dataset = 'purchases' then
    return jsonb_build_object('label', 'Purchases', 'dated', true,
      'from', 'purchases pu join suppliers su on su.id = pu.supplier_id join branches b on b.id = pu.branch_id',
      'where', 'pu.business_id = %biz% and pu.status <> ''cancelled''', 'date', 'pu.purchase_date', 'branch', 'pu.branch_id',
      'dims', jsonb_build_object(
        'day', jsonb_build_array('pu.purchase_date::text', 'Day'), 'month', jsonb_build_array('to_char(pu.purchase_date, ''YYYY-MM'')', 'Month'),
        'year', jsonb_build_array('to_char(pu.purchase_date, ''YYYY'')', 'Year'), 'supplier', jsonb_build_array('su.name', 'Supplier'),
        'branch', jsonb_build_array('b.name', 'Branch'), 'status', jsonb_build_array('pu.status', 'Status')),
      'measures', jsonb_build_object(
        'purchases', jsonb_build_array('count(*)', 'Purchases', 'number'), 'subtotal', jsonb_build_array('sum(pu.subtotal)', 'Subtotal', 'money'),
        'discount', jsonb_build_array('sum(pu.discount)', 'Discount', 'money'), 'total', jsonb_build_array('sum(pu.total)', 'Total', 'money'),
        'paid', jsonb_build_array('sum(pu.paid_amount)', 'Paid', 'money'), 'due', jsonb_build_array('sum(pu.due_amount)', 'Due', 'money')));
  elsif p_dataset = 'expenses' then
    return jsonb_build_object('label', 'Expenses', 'dated', true,
      'from', 'expenses e left join expense_categories c on c.id = e.category_id left join branches b on b.id = e.branch_id left join business_members m on m.user_id = e.created_by and m.business_id = e.business_id left join payment_accounts a on a.id = e.account_id',
      'where', 'e.business_id = %biz% and e.status = ''approved''', 'date', 'e.expense_date', 'branch', 'e.branch_id',
      'dims', jsonb_build_object(
        'day', jsonb_build_array('e.expense_date::text', 'Day'), 'month', jsonb_build_array('to_char(e.expense_date, ''YYYY-MM'')', 'Month'),
        'year', jsonb_build_array('to_char(e.expense_date, ''YYYY'')', 'Year'), 'category', jsonb_build_array('coalesce(c.name, ''Uncategorised'')', 'Category'),
        'branch', jsonb_build_array('coalesce(b.name, ''Unassigned'')', 'Branch'), 'employee', jsonb_build_array('coalesce(m.full_name, ''Unknown'')', 'Entered by'),
        'account', jsonb_build_array('a.name', 'Paid from'), 'title', jsonb_build_array('e.title', 'Expense')),
      'measures', jsonb_build_object('count', jsonb_build_array('count(*)', 'Entries', 'number'), 'amount', jsonb_build_array('sum(e.amount)', 'Amount', 'money'),
        'average', jsonb_build_array('round(avg(e.amount), 2)', 'Average', 'money')));
  elsif p_dataset = 'stock' then
    return jsonb_build_object('label', 'Stock on hand', 'dated', false,
      'from', 'stock_levels sl join products pr on pr.id = sl.product_id join branches b on b.id = sl.branch_id left join categories c on c.id = pr.category_id left join brands br on br.id = pr.brand_id',
      'where', 'sl.business_id = %biz% and pr.is_active', 'date', null, 'branch', 'sl.branch_id',
      'dims', jsonb_build_object(
        'product', jsonb_build_array('pr.name', 'Product'), 'sku', jsonb_build_array('coalesce(pr.sku, ''-'')', 'SKU'),
        'category', jsonb_build_array('coalesce(c.name, ''Uncategorised'')', 'Category'), 'brand', jsonb_build_array('coalesce(br.name, ''No brand'')', 'Brand'),
        'branch', jsonb_build_array('b.name', 'Location')),
      'measures', jsonb_build_object(
        'quantity', jsonb_build_array('sum(sl.quantity)', 'Quantity', 'number'), 'damaged', jsonb_build_array('sum(sl.damaged_quantity)', 'Damaged', 'number'),
        'cost_value', jsonb_build_array('sum(greatest(sl.quantity, 0) * pr.avg_cost)', 'Stock value (cost)', 'money'),
        'retail_value', jsonb_build_array('sum(greatest(sl.quantity, 0) * pr.selling_price)', 'Stock value (retail)', 'money'),
        'products', jsonb_build_array('count(distinct pr.id)', 'Products', 'number')));
  end if;
  return null;
end $$;

create or replace function public.report_builder_catalog() returns jsonb
language plpgsql stable security definer set search_path = public as $$
declare v_biz uuid; d text; cat jsonb; k text; v jsonb := '[]'::jsonb;
begin
  v_biz := app.require_perm('reports.view');
  foreach d in array array['sales', 'sale_items', 'purchases', 'expenses', 'stock'] loop
    cat := app.report_catalog(d, app.tz(v_biz));
    v := v || jsonb_build_object('dataset', d, 'label', cat->>'label', 'dated', (cat->>'dated')::boolean,
      'dims', (select jsonb_agg(jsonb_build_object('key', key, 'label', value->>1) order by key) from jsonb_each(cat->'dims')),
      'measures', (select jsonb_agg(jsonb_build_object('key', key, 'label', value->>1, 'type', value->>2) order by key) from jsonb_each(cat->'measures')));
  end loop;
  return v;
end $$;

create or replace function public.run_custom_report(p jsonb) returns jsonb
language plpgsql stable security definer set search_path = public as $$
declare
  v_biz uuid; v_tz text; v_b uuid; cat jsonb; v_ds text := p->>'dataset'; v_dims text[] := '{}'; v_meas text[] := '{}'; k text; f jsonb; v_sql text; v_where text;
  v_sel text := ''; v_grp text := ''; v_cols jsonb := '[]'::jsonb; v_from date; v_to date; v_sort text; v_dir text; v_limit integer; v_rows jsonb; v_tot jsonb;
  v_msel text := ''; i integer := 0; v_expr text; v_op text; v_val text;
begin
  v_biz := app.require_perm('reports.view');
  v_tz := app.tz(v_biz);
  cat := app.report_catalog(v_ds, v_tz);
  if cat is null then raise exception 'Choose what to report on.'; end if;
  if jsonb_typeof(p->'dims') = 'array' then v_dims := array(select jsonb_array_elements_text(p->'dims')); end if;
  if jsonb_typeof(p->'measures') = 'array' then v_meas := array(select jsonb_array_elements_text(p->'measures')); end if;
  if coalesce(array_length(v_dims, 1), 0) > 3 then raise exception 'Group by at most three columns.'; end if;
  if coalesce(array_length(v_meas, 1), 0) = 0 then raise exception 'Choose at least one number to show.'; end if;
  if array_length(v_meas, 1) > 8 then raise exception 'Choose at most eight numbers.'; end if;
  v_b := app.scope_branch(nullif(p->>'branch_id', '')::uuid);

  v_where := replace(cat->>'where', '%biz%', quote_literal(v_biz));
  if (cat->>'dated')::boolean then
    v_to := coalesce(nullif(p->>'to', '')::date, app.today(v_biz));
    v_from := coalesce(nullif(p->>'from', '')::date, v_to - 29);
    if v_to < v_from then raise exception 'Choose a valid date range.'; end if;
    v_where := v_where || format(' and %s between %L and %L', cat->>'date', v_from, v_to);
  end if;
  if v_b is not null then v_where := v_where || format(' and %s = %L', cat->>'branch', v_b); end if;

  if jsonb_typeof(p->'filters') = 'array' then
    for f in select e.value from jsonb_array_elements(p->'filters') as e(value) loop
      if not (cat->'dims') ? (f->>'dim') then raise exception 'Unknown filter column.'; end if;
      v_expr := cat->'dims'->(f->>'dim')->>0;
      v_op := f->>'op'; v_val := coalesce(f->>'value', '');
      if v_op = 'eq' then v_where := v_where || format(' and (%s)::text = %L', v_expr, v_val);
      elsif v_op = 'ne' then v_where := v_where || format(' and (%s)::text <> %L', v_expr, v_val);
      elsif v_op = 'contains' then v_where := v_where || format(' and (%s)::text ilike %L', v_expr, '%' || replace(replace(v_val, '%', ''), '_', '') || '%');
      elsif v_op = 'starts' then v_where := v_where || format(' and (%s)::text ilike %L', v_expr, replace(replace(v_val, '%', ''), '_', '') || '%');
      else raise exception 'Unknown filter type.'; end if;
    end loop;
  end if;

  foreach k in array v_dims loop
    if not (cat->'dims') ? k then raise exception 'Unknown column "%".', k; end if;
    i := i + 1;
    v_sel := v_sel || format('%s as d_%s, ', cat->'dims'->k->>0, k);
    v_grp := v_grp || case when v_grp = '' then '' else ', ' end || i::text;
    v_cols := v_cols || jsonb_build_object('key', k, 'label', cat->'dims'->k->>1, 'kind', 'dim', 'type', 'text');
  end loop;
  foreach k in array v_meas loop
    if not (cat->'measures') ? k then raise exception 'Unknown number "%".', k; end if;
    v_sel := v_sel || format('%s as m_%s, ', cat->'measures'->k->>0, k);
    v_msel := v_msel || format('%s as m_%s, ', cat->'measures'->k->>0, k);
    v_cols := v_cols || jsonb_build_object('key', k, 'label', cat->'measures'->k->>1, 'kind', 'measure', 'type', cat->'measures'->k->>2);
  end loop;
  v_sel := rtrim(v_sel, ', '); v_msel := rtrim(v_msel, ', ');

  v_sort := p->'sort'->>'key'; v_dir := case when lower(coalesce(p->'sort'->>'dir', 'desc')) = 'asc' then 'asc' else 'desc' end;
  v_limit := least(greatest(coalesce(nullif(p->>'limit', '')::integer, 500), 1), 5000);
  v_sql := format('select %s from %s where %s', v_sel, cat->>'from', v_where);
  if v_grp <> '' then v_sql := v_sql || ' group by ' || v_grp; end if;
  if v_sort is not null then
    if v_sort = any (v_dims) then v_sql := v_sql || format(' order by d_%s %s', v_sort, v_dir);
    elsif v_sort = any (v_meas) then v_sql := v_sql || format(' order by m_%s %s nulls last', v_sort, v_dir);
    else raise exception 'Cannot sort by "%".', v_sort; end if;
  elsif v_grp <> '' then
    v_sql := v_sql || format(' order by m_%s desc nulls last', v_meas[1]);
  end if;
  v_sql := v_sql || format(' limit %s', v_limit);
  execute format('select coalesce(jsonb_agg(to_jsonb(q)), ''[]''::jsonb) from (%s) q', v_sql) into v_rows;
  execute format('select to_jsonb(q) from (select %s from %s where %s) q', v_msel, cat->>'from', v_where) into v_tot;
  return jsonb_build_object('dataset', v_ds, 'title', cat->>'label', 'from', v_from, 'to', v_to, 'branch_id', v_b, 'columns', v_cols,
    'rows', (select coalesce(jsonb_agg(
        (select jsonb_object_agg(case when key like 'd\_%' then substr(key, 3) else substr(key, 3) end, value) from jsonb_each(r))), '[]'::jsonb) from jsonb_array_elements(v_rows) r),
    'totals', (select jsonb_object_agg(substr(key, 3), value) from jsonb_each(v_tot)), 'truncated', jsonb_array_length(v_rows) >= v_limit);
end $$;

-- ---------------------------------------------------------------- saved reports and snapshots
-- Payload: {id?, name, definition, is_shared?}   definition is a run_custom_report payload or {standard: name, params: {...}}
create or replace function public.save_report(p jsonb) returns uuid
language plpgsql security definer set search_path = public as $$
declare v_biz uuid; v_id uuid := nullif(p->>'id', '')::uuid; v_name text := nullif(trim(coalesce(p->>'name', '')), ''); ex record;
begin
  v_biz := app.require_perm('reports.view');
  if v_name is null then raise exception 'Give the report a name.'; end if;
  if jsonb_typeof(p->'definition') is distinct from 'object' then raise exception 'The report has no settings to save.'; end if;
  if length((p->'definition')::text) > 20000 then raise exception 'This report is too large to save.'; end if;
  if v_id is null then
    insert into saved_reports(business_id, name, kind, definition, is_shared, created_by)
    values (v_biz, v_name, case when p->'definition' ? 'standard' then 'standard' else 'builder' end, p->'definition',
            coalesce((p->>'is_shared')::boolean, false), auth.uid()) returning id into v_id;
  else
    select * into ex from saved_reports where id = v_id and business_id = v_biz for update;
    if not found or (ex.created_by <> auth.uid() and app.current_role() <> 'owner') then raise exception 'Report not found.'; end if;
    update saved_reports set name = v_name, definition = p->'definition', is_shared = coalesce((p->>'is_shared')::boolean, is_shared), updated_at = now() where id = v_id;
  end if;
  return v_id;
end $$;

create or replace function public.delete_saved_report(p_id uuid) returns void
language plpgsql security definer set search_path = public as $$
declare v_biz uuid;
begin
  v_biz := app.require_perm('reports.view');
  delete from saved_reports where id = p_id and business_id = v_biz and (created_by = auth.uid() or app.current_role() = 'owner');
  if not found then raise exception 'Report not found.'; end if;
end $$;

-- Runs a saved builder report again, with the dates (and branch) replaced if given: {from, to, branch_id}
create or replace function public.run_saved_report(p_id uuid, p_overrides jsonb default '{}'::jsonb) returns jsonb
language plpgsql security definer set search_path = public as $$
declare v_biz uuid; r record; v_res jsonb;
begin
  v_biz := app.require_perm('reports.view');
  select * into r from saved_reports where id = p_id and business_id = v_biz and (created_by = auth.uid() or is_shared);
  if not found then raise exception 'Report not found.'; end if;
  if r.kind <> 'builder' then raise exception 'This saved report is opened from its own screen.'; end if;
  v_res := public.run_custom_report(r.definition || coalesce(p_overrides, '{}'::jsonb));
  update saved_reports set last_run_at = now() where id = p_id;
  return v_res;
end $$;

-- Keeps the figures of a report as they were on a day. Payload: {saved_report_id?, title, period_from?, period_to?, columns, rows, totals?}
create or replace function public.save_report_snapshot(p jsonb) returns uuid
language plpgsql security definer set search_path = public as $$
declare v_biz uuid; v_id uuid; v_title text := nullif(trim(coalesce(p->>'title', '')), ''); v_sr uuid := nullif(p->>'saved_report_id', '')::uuid;
begin
  v_biz := app.require_perm('reports.view');
  if v_title is null then raise exception 'Give the saved copy a title.'; end if;
  if jsonb_typeof(p->'rows') is distinct from 'array' or jsonb_typeof(p->'columns') is distinct from 'array' then raise exception 'There is nothing to save.'; end if;
  if jsonb_array_length(p->'rows') > 5000 then raise exception 'Save up to 5000 rows.'; end if;
  if length(p::text) > 3000000 then raise exception 'This report is too large to keep.'; end if;
  if v_sr is not null and not exists (select 1 from saved_reports where id = v_sr and business_id = v_biz) then raise exception 'Report not found.'; end if;
  insert into saved_report_snapshots(business_id, saved_report_id, title, period_from, period_to, columns, rows, totals, created_by)
  values (v_biz, v_sr, left(v_title, 120), nullif(p->>'period_from', '')::date, nullif(p->>'period_to', '')::date, p->'columns', p->'rows',
          coalesce(p->'totals', '{}'::jsonb), auth.uid())
  returning id into v_id;
  return v_id;
end $$;

create or replace function public.delete_report_snapshot(p_id uuid) returns void
language plpgsql security definer set search_path = public as $$
declare v_biz uuid;
begin
  v_biz := app.require_perm('reports.view');
  delete from saved_report_snapshots where id = p_id and business_id = v_biz and (created_by = auth.uid() or app.current_role() = 'owner');
  if not found then raise exception 'Saved copy not found.'; end if;
end $$;

-- ---------------------------------------------------------------- dashboard layout (per person)
-- Layout: {order: [widget keys], hidden: [widget keys], range: 'day|week|month'}
create or replace function public.save_dashboard_layout(p_layout jsonb) returns void
language plpgsql security definer set search_path = public as $$
declare v_biz uuid := app.current_business_id();
begin
  if v_biz is null then raise exception 'You are not part of a business yet.'; end if;
  if jsonb_typeof(p_layout) is distinct from 'object' then raise exception 'Invalid layout.'; end if;
  if length(p_layout::text) > 20000 then raise exception 'The layout is too large.'; end if;
  insert into dashboard_layouts(user_id, business_id, layout, updated_at) values (auth.uid(), v_biz, p_layout, now())
  on conflict (user_id) do update set layout = excluded.layout, business_id = excluded.business_id, updated_at = now();
end $$;

-- ---------------------------------------------------------------- data policy and account closure
create or replace function public.get_data_policy() returns jsonb
language plpgsql stable security definer set search_path = public as $$
declare v_biz uuid; b record;
begin
  v_biz := app.require_perm('data.export');
  select settings, closure_requested_at, closure_reason into b from businesses where id = v_biz;
  return jsonb_build_object(
    'activity_retention_days', coalesce(nullif(b.settings->>'activity_retention_days', '')::integer, 730),
    'closure_requested_at', b.closure_requested_at, 'closure_reason', b.closure_reason,
    'closure_effective_on', case when b.closure_requested_at is not null then (b.closure_requested_at + interval '30 days')::date end,
    'last_full_export', (select max(created_at) from activity_log where business_id = v_biz and action = 'data.export'),
    'records', jsonb_build_object(
      'activity_log', (select count(*) from activity_log where business_id = v_biz),
      'notifications', (select count(*) from notifications where business_id = v_biz),
      'messages', (select count(*) from message_outbox where business_id = v_biz)));
end $$;

create or replace function public.save_data_policy(p jsonb) returns void
language plpgsql security definer set search_path = public as $$
declare v_biz uuid; v_days integer := nullif(p->>'activity_retention_days', '')::integer;
begin
  v_biz := app.require_perm('data.export');
  if app.current_role() <> 'owner' then raise exception 'Only the owner can change the data policy.'; end if;
  if v_days is null or v_days < 365 or v_days > 3650 then raise exception 'Keep the activity log for between 365 and 3650 days.'; end if;
  update businesses set settings = settings || jsonb_build_object('activity_retention_days', v_days) where id = v_biz;
  perform app.log(v_biz, 'policy.retention', 'business', v_biz, jsonb_build_object('activity_retention_days', v_days));
end $$;

-- Deletes only working data that is past its retention: old activity entries, read notifications, delivered messages,
-- finished import records and expired approvals. Sales, payments, stock, ledgers and every other financial record stay.
create or replace function public.purge_old_operational_data() returns jsonb
language plpgsql security definer set search_path = public as $$
declare v_biz uuid; v_days integer; a integer; n integer; m integer; i integer; ap integer;
begin
  v_biz := app.require_perm('data.export');
  if app.current_role() <> 'owner' then raise exception 'Only the owner can clear old working data.'; end if;
  select coalesce(nullif(settings->>'activity_retention_days', '')::integer, 730) into v_days from businesses where id = v_biz;
  delete from activity_log where business_id = v_biz and created_at < now() - make_interval(days => v_days); get diagnostics a = row_count;
  delete from notifications where business_id = v_biz and created_at < now() - interval '90 days'
    and exists (select 1 from notification_reads r where r.notification_id = notifications.id); get diagnostics n = row_count;
  delete from message_outbox where business_id = v_biz and status in ('sent', 'delivered', 'failed', 'skipped', 'cancelled') and created_at < now() - interval '180 days'; get diagnostics m = row_count;
  delete from import_jobs where business_id = v_biz and created_at < now() - interval '365 days'; get diagnostics i = row_count;
  delete from approval_requests where business_id = v_biz and status in ('rejected', 'cancelled', 'expired', 'used') and requested_at < now() - interval '365 days'; get diagnostics ap = row_count;
  perform app.log(v_biz, 'policy.purge', 'business', v_biz, jsonb_build_object('activity', a, 'notifications', n, 'messages', m, 'imports', i, 'approvals', ap));
  return jsonb_build_object('activity_log', a, 'notifications', n, 'messages', m, 'import_jobs', i, 'approvals', ap);
end $$;

-- The owner asks for the business to be closed. Nothing is deleted by this call and the business keeps working during the
-- 30 day waiting period, so the owner can export the data first or change their mind.
create or replace function public.request_account_closure(p_reason text) returns jsonb
language plpgsql security definer set search_path = public as $$
declare v_biz uuid;
begin
  v_biz := app.require_perm('data.export');
  if app.current_role() <> 'owner' then raise exception 'Only the owner can close the business.'; end if;
  if nullif(trim(coalesce(p_reason, '')), '') is null then raise exception 'Tell us why you are closing the business.'; end if;
  update businesses set closure_requested_at = now(), closure_requested_by = auth.uid(), closure_reason = trim(p_reason)
  where id = v_biz and closure_requested_at is null;
  if not found then raise exception 'A closure request is already open.'; end if;
  perform app.log(v_biz, 'policy.closure_request', 'business', v_biz, jsonb_build_object('reason', p_reason));
  return jsonb_build_object('effective_on', (now() + interval '30 days')::date);
end $$;

create or replace function public.cancel_account_closure() returns void
language plpgsql security definer set search_path = public as $$
declare v_biz uuid;
begin
  v_biz := app.require_perm('data.export');
  if app.current_role() <> 'owner' then raise exception 'Only the owner can cancel the closure.'; end if;
  update businesses set closure_requested_at = null, closure_requested_by = null, closure_reason = null where id = v_biz and closure_requested_at is not null;
  if not found then raise exception 'There is no closure request.'; end if;
  perform app.log(v_biz, 'policy.closure_cancel', 'business', v_biz, '{}'::jsonb);
end $$;
