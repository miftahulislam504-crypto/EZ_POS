-- EZ POS - Gap pass - 0030: variable products, reserved stock, maximum stock and reorder suggestions.
-- Applies on top of 0001 to 0029. Nothing here rewrites a Phase 1 to 4 function. One text patch (with a check that fails
-- loudly) makes the stock check inside create_sale count stock reserved for other customers.
--
-- Variable product design
--   A variable product is a parent row (product_type 'variable') that groups real product rows (its variants). Every variant
--   is an ordinary product with its own SKU, barcode, price and stock, so sales, purchases, serial numbers, returns, price
--   lists, promotions and reports work on variants with no special case. The parent is never sold, bought or stocked.

-- ---------------------------------------------------------------- permissions for the whole gap pass
-- inventory.reserve          reserve and release stock for a customer
-- latefees.view / manage     see late fees; waive a fee
-- credit.override            sell on credit above a customer's limit without asking for approval
-- commission.view / manage   see everyone's commission; rules, payouts
-- portal.manage              create customer portal links
-- paylinks.manage            create and cancel online payment links
-- integrations.manage        e-commerce channels, accounting mapping, push settings
-- accounting.export          export vouchers for the accounting system
alter function app.default_permissions(text) rename to default_permissions_p4;
create or replace function app.default_permissions(p_role text) returns text[]
language sql immutable as $$
  select app.default_permissions_p4(p_role) || case p_role
    when 'manager' then array['inventory.reserve','latefees.view','latefees.manage','credit.override','commission.view',
                              'commission.manage','portal.manage','paylinks.manage','accounting.export']
    when 'cashier' then array['inventory.reserve','latefees.view','portal.manage','paylinks.manage']
    when 'storekeeper' then array['inventory.reserve']
    else array[]::text[]
  end
$$;

insert into public.role_permissions(business_id, role, permission)
select b.id, 'manager', p from public.businesses b
cross join unnest(array['inventory.reserve','latefees.view','latefees.manage','credit.override','commission.view',
  'commission.manage','portal.manage','paylinks.manage','accounting.export']) as p
on conflict do nothing;
insert into public.role_permissions(business_id, role, permission)
select b.id, 'cashier', p from public.businesses b
cross join unnest(array['inventory.reserve','latefees.view','portal.manage','paylinks.manage']) as p
on conflict do nothing;
insert into public.role_permissions(business_id, role, permission)
select b.id, 'storekeeper', 'inventory.reserve' from public.businesses b
on conflict do nothing;

-- ---------------------------------------------------------------- variable products
alter table public.products add column if not exists parent_id uuid references public.products(id) on delete cascade;
alter table public.products add column if not exists variant_attributes jsonb;
alter table public.products add column if not exists variant_options jsonb;
create index if not exists products_parent_idx on public.products(parent_id) where parent_id is not null;

-- A parent is only a group: it can be neither sold nor bought.
create or replace function app.block_variable_parent() returns trigger
language plpgsql security definer set search_path = public as $$
begin
  if exists (select 1 from products where id = new.product_id and product_type = 'variable') then
    raise exception 'Choose a variant (for example a size or colour) instead of the variable product itself.';
  end if;
  return new;
end $$;
drop trigger if exists sale_items_no_parent on public.sale_items;
create trigger sale_items_no_parent before insert on public.sale_items for each row execute function app.block_variable_parent();
drop trigger if exists purchase_items_no_parent on public.purchase_items;
create trigger purchase_items_no_parent before insert on public.purchase_items for each row execute function app.block_variable_parent();

-- Options look like [{"name":"Size","values":["S","M"]},{"name":"Color","values":["Red"]}]. Up to 3 options, 300 variants.
create or replace function app.clean_options(p_opts jsonb) returns jsonb
language plpgsql immutable as $$
declare o jsonb; v text; names text[] := '{}'; n text; vals text[]; out jsonb := '[]'::jsonb;
begin
  if jsonb_typeof(p_opts) is distinct from 'array' or jsonb_array_length(p_opts) = 0 then
    raise exception 'Add at least one option such as Size, Color or Model.';
  end if;
  if jsonb_array_length(p_opts) > 3 then raise exception 'A product can have up to 3 options.'; end if;
  for o in select e.value from jsonb_array_elements(p_opts) as e(value) loop
    n := nullif(btrim(coalesce(o->>'name', '')), '');
    if n is null then raise exception 'Every option needs a name.'; end if;
    if lower(n) = any (names) then raise exception 'The option "%" is listed twice.', n; end if;
    names := names || lower(n);
    vals := '{}';
    for v in select btrim(x) from jsonb_array_elements_text(coalesce(o->'values', '[]'::jsonb)) as x loop
      if v <> '' and not (lower(v) = any (select lower(y) from unnest(vals) as y)) then vals := vals || v; end if;
    end loop;
    if coalesce(array_length(vals, 1), 0) = 0 then raise exception 'The option "%" needs at least one value.', n; end if;
    out := out || jsonb_build_array(jsonb_build_object('name', n, 'values', to_jsonb(vals)));
  end loop;
  return out;
end $$;

create or replace function app.variant_label(p_attrs jsonb, p_opts jsonb) returns text
language sql immutable as $$
  select coalesce(string_agg(p_attrs->>(o.value->>'name'), ' / ' order by o.ordinality), '')
  from jsonb_array_elements(p_opts) with ordinality as o(value, ordinality)
  where p_attrs ? (o.value->>'name')
$$;

-- Create one variant row for a parent. SKU: parent SKU plus the option values, made unique with a number if needed.
create or replace function app.make_variant(p_parent record, p_attrs jsonb, p_opts jsonb, p_extra jsonb default '{}'::jsonb) returns uuid
language plpgsql security definer set search_path = public as $$
declare v_id uuid; v_sku text; v_try text; v_code text; v_i integer := 1; v_label text;
begin
  v_label := app.variant_label(p_attrs, p_opts);
  v_sku := nullif(btrim(coalesce(p_extra->>'sku', '')), '');
  if v_sku is null and p_parent.sku is not null and p_parent.sku <> '' then
    v_code := upper(regexp_replace(replace(v_label, ' / ', '-'), '[^A-Za-z0-9-]+', '', 'g'));
    v_sku := p_parent.sku || '-' || v_code;
    v_try := v_sku;
    while exists (select 1 from products where business_id = p_parent.business_id and sku = v_try) loop
      v_i := v_i + 1; v_try := v_sku || '-' || v_i;
    end loop;
    v_sku := v_try;
  end if;
  insert into products(business_id, name, sku, barcode, category_id, brand_id, model, unit_id, product_type, tracking_type, track_stock,
                       purchase_price, selling_price, wholesale_price, min_selling_price, tax_rate, warranty_months, description,
                       image_url, supplier_id, low_stock_limit, max_stock_limit, max_discount_percent, is_active, parent_id, variant_attributes)
  values (p_parent.business_id, p_parent.name || ' - ' || v_label, v_sku, nullif(btrim(coalesce(p_extra->>'barcode', '')), ''),
          p_parent.category_id, p_parent.brand_id, p_parent.model, p_parent.unit_id, 'standard', p_parent.tracking_type, true,
          coalesce(nullif(p_extra->>'purchase_price', '')::numeric, p_parent.purchase_price),
          coalesce(nullif(p_extra->>'selling_price', '')::numeric, p_parent.selling_price),
          coalesce(nullif(p_extra->>'wholesale_price', '')::numeric, p_parent.wholesale_price),
          coalesce(nullif(p_extra->>'min_selling_price', '')::numeric, p_parent.min_selling_price),
          p_parent.tax_rate, p_parent.warranty_months, p_parent.description,
          coalesce(nullif(p_extra->>'image_url', ''), p_parent.image_url), p_parent.supplier_id,
          coalesce(nullif(p_extra->>'low_stock_limit', '')::numeric, p_parent.low_stock_limit),
          coalesce(nullif(p_extra->>'max_stock_limit', '')::numeric, p_parent.max_stock_limit),
          p_parent.max_discount_percent, p_parent.is_active, p_parent.id, p_attrs)
  returning id into v_id;
  return v_id;
end $$;

-- Payload: {id?, name, sku?, category_id?, brand_id?, unit_id?, model?, tax_rate?, warranty_months?, description?, image_url?,
--           supplier_id?, tracking_type?, purchase_price?, selling_price?, wholesale_price?, min_selling_price?,
--           low_stock_limit?, max_stock_limit?, options: [{name, values[]}], generate?: true, apply_to_variants?: false}
-- The price fields are the starting values for new variants. generate=true adds every combination that does not exist yet.
create or replace function public.save_variable_product(p jsonb) returns jsonb
language plpgsql security definer set search_path = public as $$
declare
  v_biz uuid; v_id uuid := nullif(p->>'id', '')::uuid; pr record; v_opts jsonb; o jsonb; v text; v_combos jsonb[] := array['{}'::jsonb];
  v_next jsonb[]; c jsonb; v_made integer := 0; v_have integer := 0; v_name text := nullif(btrim(coalesce(p->>'name', '')), '');
  v_tracking text := coalesce(nullif(p->>'tracking_type', ''), 'none'); v_n integer; r record;
begin
  v_biz := app.require_perm('products.manage');
  if v_name is null then raise exception 'Enter the product name.'; end if;
  if v_tracking not in ('none', 'serial', 'imei', 'batch', 'expiry') then raise exception 'Unknown tracking type.'; end if;
  v_opts := app.clean_options(p->'options');

  v_n := 1;
  for o in select e.value from jsonb_array_elements(v_opts) as e(value) loop v_n := v_n * jsonb_array_length(o->'values'); end loop;
  if v_n > 300 then raise exception 'These options make % variants. The limit is 300; remove some values.', v_n; end if;

  if v_id is null then
    insert into products(business_id, name, sku, category_id, brand_id, unit_id, model, product_type, tracking_type, track_stock,
                         purchase_price, selling_price, wholesale_price, min_selling_price, tax_rate, warranty_months, description,
                         image_url, supplier_id, low_stock_limit, max_stock_limit, variant_options)
    values (v_biz, v_name, nullif(btrim(coalesce(p->>'sku', '')), ''), nullif(p->>'category_id', '')::uuid, nullif(p->>'brand_id', '')::uuid,
            nullif(p->>'unit_id', '')::uuid, nullif(p->>'model', ''), 'variable', v_tracking, false,
            coalesce(nullif(p->>'purchase_price', '')::numeric, 0), coalesce(nullif(p->>'selling_price', '')::numeric, 0),
            nullif(p->>'wholesale_price', '')::numeric, nullif(p->>'min_selling_price', '')::numeric,
            coalesce(nullif(p->>'tax_rate', '')::numeric, 0), nullif(p->>'warranty_months', '')::integer, nullif(p->>'description', ''),
            nullif(p->>'image_url', ''), nullif(p->>'supplier_id', '')::uuid, coalesce(nullif(p->>'low_stock_limit', '')::numeric, 0),
            nullif(p->>'max_stock_limit', '')::numeric, v_opts)
    returning id into v_id;
    perform app.log(v_biz, 'product.variable.create', 'product', v_id, jsonb_build_object('name', v_name, 'options', v_opts));
  else
    select * into pr from products where id = v_id and business_id = v_biz and product_type = 'variable' for update;
    if not found then raise exception 'Variable product not found.'; end if;
    update products set name = v_name, sku = coalesce(nullif(btrim(coalesce(p->>'sku', '')), ''), sku),
           category_id = nullif(p->>'category_id', '')::uuid, brand_id = nullif(p->>'brand_id', '')::uuid,
           unit_id = nullif(p->>'unit_id', '')::uuid, model = nullif(p->>'model', ''),
           tax_rate = coalesce(nullif(p->>'tax_rate', '')::numeric, tax_rate), warranty_months = nullif(p->>'warranty_months', '')::integer,
           description = nullif(p->>'description', ''), image_url = nullif(p->>'image_url', ''), supplier_id = nullif(p->>'supplier_id', '')::uuid,
           low_stock_limit = coalesce(nullif(p->>'low_stock_limit', '')::numeric, low_stock_limit),
           max_stock_limit = nullif(p->>'max_stock_limit', '')::numeric,
           purchase_price = coalesce(nullif(p->>'purchase_price', '')::numeric, purchase_price),
           selling_price = coalesce(nullif(p->>'selling_price', '')::numeric, selling_price),
           wholesale_price = nullif(p->>'wholesale_price', '')::numeric, min_selling_price = nullif(p->>'min_selling_price', '')::numeric,
           variant_options = v_opts, is_active = coalesce((p->>'is_active')::boolean, is_active)
    where id = v_id;
    if coalesce((p->>'apply_to_variants')::boolean, false) then
      update products v set category_id = nullif(p->>'category_id', '')::uuid, brand_id = nullif(p->>'brand_id', '')::uuid,
             unit_id = nullif(p->>'unit_id', '')::uuid, model = nullif(p->>'model', ''),
             tax_rate = coalesce(nullif(p->>'tax_rate', '')::numeric, v.tax_rate), warranty_months = nullif(p->>'warranty_months', '')::integer,
             description = nullif(p->>'description', ''), supplier_id = nullif(p->>'supplier_id', '')::uuid
      where v.parent_id = v_id;
    end if;
    -- a new name carries into the variants; an inactive parent deactivates them
    update products v set name = v_name || ' - ' || app.variant_label(v.variant_attributes, v_opts)
    where v.parent_id = v_id and app.variant_label(v.variant_attributes, v_opts) <> '';
    if p ? 'is_active' and not (p->>'is_active')::boolean then update products set is_active = false where parent_id = v_id; end if;
    perform app.log(v_biz, 'product.variable.update', 'product', v_id, jsonb_build_object('name', v_name, 'options', v_opts));
  end if;

  if coalesce((p->>'generate')::boolean, true) then
    select * into pr from products where id = v_id;
    for o in select e.value from jsonb_array_elements(v_opts) as e(value) loop
      v_next := '{}';
      foreach c in array v_combos loop
        for v in select jsonb_array_elements_text(o->'values') loop
          v_next := v_next || (c || jsonb_build_object(o->>'name', v));
        end loop;
      end loop;
      v_combos := v_next;
    end loop;
    foreach c in array v_combos loop
      if exists (select 1 from products where parent_id = v_id and variant_attributes = c) then
        v_have := v_have + 1;
      else
        perform app.make_variant(pr, c, v_opts);
        v_made := v_made + 1;
      end if;
    end loop;
  end if;
  return jsonb_build_object('id', v_id, 'created', v_made, 'existing', v_have);
end $$;

-- Edit one variant, or add a single one. Payload: {id | parent_id, attributes?: {Size: "M"}, sku?, barcode?, purchase_price?,
--   selling_price?, wholesale_price?, min_selling_price?, low_stock_limit?, max_stock_limit?, image_url?, is_active?}
create or replace function public.save_variant(p jsonb) returns uuid
language plpgsql security definer set search_path = public as $$
declare v_biz uuid; v_id uuid := nullif(p->>'id', '')::uuid; v_par uuid := nullif(p->>'parent_id', '')::uuid; pr record; v record;
        a jsonb := p->'attributes'; val text; v_opts jsonb; o jsonb; v_vals jsonb; v_cnt integer;
begin
  v_biz := app.require_perm('products.manage');
  if v_id is not null then
    select * into v from products where id = v_id and business_id = v_biz and parent_id is not null for update;
    if not found then raise exception 'Variant not found.'; end if;
    update products set sku = coalesce(nullif(btrim(coalesce(p->>'sku', '')), ''), sku),
           barcode = case when p ? 'barcode' then nullif(btrim(coalesce(p->>'barcode', '')), '') else barcode end,
           purchase_price = coalesce(nullif(p->>'purchase_price', '')::numeric, purchase_price),
           selling_price = coalesce(nullif(p->>'selling_price', '')::numeric, selling_price),
           wholesale_price = case when p ? 'wholesale_price' then nullif(p->>'wholesale_price', '')::numeric else wholesale_price end,
           min_selling_price = case when p ? 'min_selling_price' then nullif(p->>'min_selling_price', '')::numeric else min_selling_price end,
           low_stock_limit = coalesce(nullif(p->>'low_stock_limit', '')::numeric, low_stock_limit),
           max_stock_limit = case when p ? 'max_stock_limit' then nullif(p->>'max_stock_limit', '')::numeric else max_stock_limit end,
           image_url = case when p ? 'image_url' then nullif(p->>'image_url', '') else image_url end,
           is_active = coalesce((p->>'is_active')::boolean, is_active)
    where id = v_id;
    perform app.log(v_biz, 'product.variant.update', 'product', v_id, p);
    return v_id;
  end if;

  select * into pr from products where id = v_par and business_id = v_biz and product_type = 'variable' for update;
  if not found then raise exception 'Variable product not found.'; end if;
  if jsonb_typeof(a) is distinct from 'object' or a = '{}'::jsonb then raise exception 'Choose a value for each option.'; end if;
  v_opts := pr.variant_options;
  -- every option needs exactly one value; a value that is new is added to the option list
  for o in select e.value from jsonb_array_elements(v_opts) as e(value) loop
    val := nullif(btrim(coalesce(a->>(o->>'name'), '')), '');
    if val is null then raise exception 'Choose a value for %.', o->>'name'; end if;
  end loop;
  select count(*) into v_cnt from jsonb_object_keys(a);
  if v_cnt <> jsonb_array_length(v_opts) then raise exception 'Use only the options of this product.'; end if;
  v_vals := '[]'::jsonb;
  for o in select e.value from jsonb_array_elements(v_opts) as e(value) loop
    val := btrim(a->>(o->>'name'));
    if not exists (select 1 from jsonb_array_elements_text(o->'values') x where lower(x) = lower(val)) then
      o := jsonb_set(o, '{values}', (o->'values') || to_jsonb(val));
    end if;
    v_vals := v_vals || jsonb_build_array(o);
  end loop;
  -- normalise the attributes to the stored value spelling
  a := (select jsonb_object_agg(o.value->>'name', (select x from jsonb_array_elements_text(o.value->'values') x where lower(x) = lower(btrim(a->>(o.value->>'name'))) limit 1))
        from jsonb_array_elements(v_vals) o);
  if exists (select 1 from products where parent_id = v_par and variant_attributes = a) then
    raise exception 'This variant already exists.';
  end if;
  update products set variant_options = v_vals where id = v_par;
  v_id := app.make_variant(pr, a, v_vals, p);
  perform app.log(v_biz, 'product.variant.create', 'product', v_id, jsonb_build_object('parent', v_par, 'attributes', a));
  return v_id;
end $$;

-- ---------------------------------------------------------------- reserved stock
create table if not exists public.stock_reservations (
  id uuid primary key default gen_random_uuid(),
  business_id uuid not null references public.businesses(id) on delete cascade,
  branch_id uuid not null references public.branches(id) on delete cascade,
  product_id uuid not null references public.products(id) on delete cascade,
  customer_id uuid references public.customers(id) on delete set null,
  holder_name text,
  quantity numeric(14,3) not null check (quantity >= 0),
  original_quantity numeric(14,3) not null,
  status text not null default 'active' check (status in ('active', 'fulfilled', 'released', 'expired')),
  reserved_until timestamptz,
  note text,
  sale_id uuid references public.sales(id) on delete set null,
  created_by uuid,
  created_at timestamptz not null default now(),
  closed_at timestamptz,
  closed_by uuid,
  close_reason text
);
create index if not exists stock_reservations_open on public.stock_reservations(branch_id, product_id) where status = 'active';
create index if not exists stock_reservations_biz on public.stock_reservations(business_id, created_at desc);
alter table public.stock_reservations enable row level security;
drop policy if exists stock_reservations_sel on public.stock_reservations;
create policy stock_reservations_sel on public.stock_reservations for select to authenticated
  using (business_id = app.current_business_id() and (app.has_perm('inventory.view') or app.has_perm('inventory.reserve')) and app.branch_ok(branch_id));

-- Stock held for people other than p_except. A reservation past its end time stops counting at once; the daily job tidies the status.
create or replace function app.reserved_qty(p_branch uuid, p_product uuid, p_except uuid default null) returns numeric
language sql stable security definer set search_path = public as $$
  select coalesce(sum(quantity), 0) from stock_reservations
  where product_id = p_product and (p_branch is null or branch_id = p_branch) and status = 'active'
    and (reserved_until is null or reserved_until > now()) and (p_except is null or customer_id is distinct from p_except)
$$;

-- The stock check inside create_sale counts what is reserved for other customers.
do $$
declare d text; n text;
begin
  select pg_get_functiondef('app.create_sale_raw(jsonb)'::regprocedure) into d;
  n := replace(d, 'if v_stock < v_qty and not v_allow_neg then
        raise exception ''Insufficient stock for "%": % available, % requested.'', pr.name, v_stock, v_qty;',
'if v_stock - app.reserved_qty(v_branch, pr.id, v_customer) < v_qty and not v_allow_neg then
        raise exception ''Insufficient stock for "%": % available, % requested (% reserved for other customers).'', pr.name,
          v_stock - app.reserved_qty(v_branch, pr.id, v_customer), v_qty, app.reserved_qty(v_branch, pr.id, v_customer);');
  if n = d then raise exception 'create_sale reserved stock patch did not apply'; end if;
  execute n;
end $$;

-- A sale uses up the buyer's own reservations of the products sold (oldest first).
create or replace function app.fulfil_reservations(p_biz uuid, p_sale uuid) returns void
language plpgsql security definer set search_path = public as $$
declare s record; it record; r record; v_left numeric; v_take numeric;
begin
  select customer_id, branch_id into s from sales where id = p_sale;
  if s.customer_id is null then return; end if;
  for it in select product_id, sum(quantity) as qty from sale_items where sale_id = p_sale group by product_id loop
    v_left := it.qty;
    for r in select * from stock_reservations where business_id = p_biz and branch_id = s.branch_id and product_id = it.product_id
                   and customer_id = s.customer_id and status = 'active' order by created_at for update loop
      exit when v_left <= 0;
      v_take := least(r.quantity, v_left);
      update stock_reservations set quantity = quantity - v_take,
             status = case when quantity - v_take <= 0.0005 then 'fulfilled' else 'active' end,
             sale_id = p_sale, closed_at = case when quantity - v_take <= 0.0005 then now() end
      where id = r.id;
      v_left := v_left - v_take;
    end loop;
  end loop;
end $$;

-- Payload: {product_id, quantity, branch_id?, customer_id?, holder_name?, reserved_until?, note?}
create or replace function public.reserve_stock(p jsonb) returns uuid
language plpgsql security definer set search_path = public as $$
declare v_biz uuid; v_branch uuid; v_prod uuid := nullif(p->>'product_id', '')::uuid; v_qty numeric := coalesce(nullif(p->>'quantity', '')::numeric, 0);
        v_cust uuid := nullif(p->>'customer_id', '')::uuid; pr record; v_on numeric; v_res numeric; v_until timestamptz := nullif(p->>'reserved_until', '')::timestamptz; v_id uuid;
begin
  v_biz := app.require_perm('inventory.reserve');
  if v_qty <= 0 then raise exception 'Enter a quantity greater than zero.'; end if;
  select * into pr from products where id = v_prod and business_id = v_biz;
  if not found then raise exception 'Product not found.'; end if;
  if pr.product_type in ('variable', 'combo', 'service') or not pr.track_stock then raise exception 'Stock cannot be reserved for this kind of product.'; end if;
  if v_cust is not null and not exists (select 1 from customers where id = v_cust and business_id = v_biz) then raise exception 'Customer not found.'; end if;
  if v_cust is null and nullif(btrim(coalesce(p->>'holder_name', '')), '') is null then raise exception 'Choose a customer or enter who the stock is held for.'; end if;
  if v_until is not null and v_until <= now() then raise exception 'The hold end time must be in the future.'; end if;
  v_branch := app.resolve_branch(v_biz, nullif(p->>'branch_id', '')::uuid);
  insert into stock_levels(business_id, branch_id, product_id) values (v_biz, v_branch, v_prod) on conflict (branch_id, product_id) do nothing;
  select quantity into v_on from stock_levels where branch_id = v_branch and product_id = v_prod for update;
  v_res := app.reserved_qty(v_branch, v_prod, null);
  if v_on - v_res < v_qty then
    raise exception 'Only % of "%" can be reserved (% in stock, % already reserved).', greatest(v_on - v_res, 0), pr.name, v_on, v_res;
  end if;
  insert into stock_reservations(business_id, branch_id, product_id, customer_id, holder_name, quantity, original_quantity, reserved_until, note, created_by)
  values (v_biz, v_branch, v_prod, v_cust, nullif(btrim(coalesce(p->>'holder_name', '')), ''), v_qty, v_qty, v_until, nullif(p->>'note', ''), auth.uid())
  returning id into v_id;
  perform app.log(v_biz, 'stock.reserve', 'stock_reservation', v_id, jsonb_build_object('product', pr.name, 'quantity', v_qty, 'until', v_until));
  return v_id;
end $$;

create or replace function public.release_reservation(p_id uuid, p_reason text default null) returns void
language plpgsql security definer set search_path = public as $$
declare v_biz uuid; r record;
begin
  v_biz := app.require_perm('inventory.reserve');
  select * into r from stock_reservations where id = p_id and business_id = v_biz and app.branch_ok(branch_id) for update;
  if not found then raise exception 'Reservation not found.'; end if;
  if r.status <> 'active' then raise exception 'This reservation is already %.', r.status; end if;
  update stock_reservations set status = 'released', closed_at = now(), closed_by = auth.uid(), close_reason = nullif(btrim(coalesce(p_reason, '')), '') where id = p_id;
  perform app.log(v_biz, 'stock.reserve.release', 'stock_reservation', p_id, jsonb_build_object('reason', p_reason));
end $$;

create or replace function public.extend_reservation(p_id uuid, p_until timestamptz) returns void
language plpgsql security definer set search_path = public as $$
declare v_biz uuid; r record;
begin
  v_biz := app.require_perm('inventory.reserve');
  if p_until is null or p_until <= now() then raise exception 'The new end time must be in the future.'; end if;
  select * into r from stock_reservations where id = p_id and business_id = v_biz and app.branch_ok(branch_id) for update;
  if not found then raise exception 'Reservation not found.'; end if;
  if r.status <> 'active' then raise exception 'This reservation is already %.', r.status; end if;
  update stock_reservations set reserved_until = p_until where id = p_id;
  perform app.log(v_biz, 'stock.reserve.extend', 'stock_reservation', p_id, jsonb_build_object('until', p_until));
end $$;

create or replace view public.stock_reservations_view with (security_invoker = true) as
select r.*, p.name as product_name, p.sku, c.name as customer_name, c.phone as customer_phone, b.name as branch_name,
       (r.status = 'active' and r.reserved_until is not null and r.reserved_until <= now()) as is_lapsed
from public.stock_reservations r
join public.products p on p.id = r.product_id
join public.branches b on b.id = r.branch_id
left join public.customers c on c.id = r.customer_id;

-- Daily tidy: a lapsed reservation becomes 'expired'. (Counting already ignores it.)
create or replace function app.expire_reservations(p_biz uuid) returns integer
language plpgsql security definer set search_path = public as $$
declare n integer;
begin
  update stock_reservations set status = 'expired', closed_at = now(), close_reason = 'Hold time ended'
  where business_id = p_biz and status = 'active' and reserved_until is not null and reserved_until <= now();
  get diagnostics n = row_count;
  return n;
end $$;

-- ---------------------------------------------------------------- availability (on hand, reserved, available, limits)
-- status: out | low | over | ok. Variable parents are left out; their variants are listed.
create or replace function public.stock_availability(p_branch uuid default null, p_search text default null, p_status text default null)
returns table(product_id uuid, name text, sku text, barcode text, category_id uuid, on_hand numeric, damaged numeric, reserved numeric,
              available numeric, low_limit numeric, max_limit numeric, status text, over_by numeric)
language plpgsql stable security definer set search_path = public as $$
declare v_biz uuid := app.current_business_id();
begin
  if v_biz is null then raise exception 'You are not part of a business yet.'; end if;
  if not (app.has_perm('inventory.view') or app.has_perm('products.view')) then raise exception 'You do not have permission for this action (inventory.view).'; end if;
  return query
  with s as (
    select p.id, p.name, p.sku, p.barcode, p.category_id, p.low_stock_limit, p.max_stock_limit,
           coalesce(sum(sl.quantity) filter (where app.branch_ok(sl.branch_id) and (p_branch is null or sl.branch_id = p_branch)), 0) as oh,
           coalesce(sum(sl.damaged_quantity) filter (where app.branch_ok(sl.branch_id) and (p_branch is null or sl.branch_id = p_branch)), 0) as dm
    from products p left join stock_levels sl on sl.product_id = p.id
    where p.business_id = v_biz and p.is_active and p.track_stock and p.product_type not in ('variable', 'combo', 'service')
      and (p_search is null or p.name ilike '%' || p_search || '%' or p.sku ilike '%' || p_search || '%' or p.barcode = p_search)
    group by p.id
  ), r as (
    select s.*, coalesce((select sum(x.quantity) from stock_reservations x
                          where x.product_id = s.id and x.status = 'active' and (x.reserved_until is null or x.reserved_until > now())
                            and app.branch_ok(x.branch_id) and (p_branch is null or x.branch_id = p_branch)), 0) as rs
    from s
  )
  select r.id, r.name, r.sku, r.barcode, r.category_id, r.oh, r.dm, r.rs, r.oh - r.rs, r.low_stock_limit, r.max_stock_limit,
         case when r.oh - r.rs <= 0 then 'out'
              when r.low_stock_limit > 0 and r.oh - r.rs <= r.low_stock_limit then 'low'
              when r.max_stock_limit is not null and r.oh > r.max_stock_limit then 'over'
              else 'ok' end,
         case when r.max_stock_limit is not null and r.oh > r.max_stock_limit then r.oh - r.max_stock_limit else 0 end
  from r
  where p_status is null or p_status = (case when r.oh - r.rs <= 0 then 'out'
              when r.low_stock_limit > 0 and r.oh - r.rs <= r.low_stock_limit then 'low'
              when r.max_stock_limit is not null and r.oh > r.max_stock_limit then 'over' else 'ok' end)
  order by r.name;
end $$;

-- ---------------------------------------------------------------- reorder (purchase) suggestions
-- For each stocked product: sales speed over the last p_days, stock on hand, stock reserved, stock already on open purchase
-- orders, then how much to buy to reach the target. The target is the product's maximum stock when set, otherwise the minimum
-- stock plus p_cover_days of sales. A product is listed when its available stock is at or below the minimum (or is out), or
-- when it will run out within the supplier's lead time (7 days when no lead time is saved).
create or replace function public.reorder_suggestions(p_branch uuid default null, p_days integer default 30, p_cover_days integer default 14, p_supplier uuid default null)
returns table(product_id uuid, name text, sku text, supplier_id uuid, supplier_name text, on_hand numeric, reserved numeric, available numeric,
              on_order numeric, low_limit numeric, max_limit numeric, daily_sales numeric, days_left numeric, target numeric,
              suggested_qty numeric, unit_cost numeric, est_cost numeric, reason text)
language plpgsql stable security definer set search_path = public as $$
declare v_biz uuid := app.current_business_id(); v_days integer := least(greatest(coalesce(p_days, 30), 1), 365); v_cover integer := least(greatest(coalesce(p_cover_days, 14), 1), 365);
begin
  if v_biz is null then raise exception 'You are not part of a business yet.'; end if;
  if not (app.has_perm('inventory.view') or app.has_perm('purchases.view') or app.has_perm('po.manage')) then
    raise exception 'You do not have permission for this action (inventory.view).';
  end if;
  return query
  with sold as (
    select si.product_id, sum(si.quantity) as qty
    from sale_items si join sales s on s.id = si.sale_id
    where s.business_id = v_biz and s.status <> 'void' and s.created_at >= now() - make_interval(days => v_days)
      and (p_branch is null or s.branch_id = p_branch) and app.branch_ok(s.branch_id)
    group by si.product_id
  ), returned as (
    select ri.product_id, sum(ri.quantity) as qty
    from sales_return_items ri join sales_returns r on r.id = ri.return_id
    where r.business_id = v_biz and r.created_at >= now() - make_interval(days => v_days) and (p_branch is null or r.branch_id = p_branch)
    group by ri.product_id
  ), stock as (
    select sl.product_id, sum(sl.quantity) as oh from stock_levels sl
    where sl.business_id = v_biz and (p_branch is null or sl.branch_id = p_branch) and app.branch_ok(sl.branch_id) group by sl.product_id
  ), resv as (
    select x.product_id, sum(x.quantity) as rs from stock_reservations x
    where x.business_id = v_biz and x.status = 'active' and (x.reserved_until is null or x.reserved_until > now())
      and (p_branch is null or x.branch_id = p_branch) group by x.product_id
  ), ordered as (
    select i.product_id, sum(greatest(i.quantity - coalesce(i.received_quantity, 0), 0)) as q
    from purchase_order_items i join purchase_orders o on o.id = i.po_id
    where o.business_id = v_biz and o.status in ('approved', 'sent', 'partially_received') and (p_branch is null or o.branch_id = p_branch)
    group by i.product_id
  ), base as (
    select p.id, p.name, p.sku, coalesce(sp.supplier_id, p.supplier_id) as sup, p.low_stock_limit as lo, p.max_stock_limit as hi,
           coalesce(st.oh, 0) as oh, coalesce(rv.rs, 0) as rs, coalesce(od.q, 0) as oo,
           greatest(coalesce(sd.qty, 0) - coalesce(rt.qty, 0), 0) / v_days as daily,
           coalesce(sp.lead_time_days, 7) as lead, coalesce(sp.min_order_qty, 0) as moq,
           coalesce(nullif(sp.unit_cost, 0), nullif(p.avg_cost, 0), p.purchase_price, 0) as cost
    from products p
    left join stock st on st.product_id = p.id
    left join resv rv on rv.product_id = p.id
    left join ordered od on od.product_id = p.id
    left join sold sd on sd.product_id = p.id
    left join returned rt on rt.product_id = p.id
    left join lateral (select s.* from supplier_products s where s.product_id = p.id and s.business_id = v_biz
                       order by s.is_preferred desc, s.created_at limit 1) sp on true
    where p.business_id = v_biz and p.is_active and p.track_stock and p.product_type not in ('variable', 'combo', 'service')
      and (p_supplier is null or coalesce(sp.supplier_id, p.supplier_id) = p_supplier)
  ), calc as (
    select b.*, b.oh - b.rs as av,
           case when b.daily > 0 then (b.oh - b.rs) / b.daily end as dl,
           coalesce(b.hi, b.lo + ceil(b.daily * v_cover)) as tgt
    from base b
  )
  select c.id, c.name, c.sku, c.sup, su.name, c.oh, c.rs, c.av, c.oo, c.lo, c.hi, round(c.daily, 3), round(c.dl, 1), c.tgt,
         greatest(ceil(greatest(c.tgt - (c.av + c.oo), 0) / greatest(case when c.moq > 0 then c.moq else 1 end, 1)) * greatest(case when c.moq > 0 then c.moq else 1 end, 1), 0),
         c.cost,
         round(greatest(ceil(greatest(c.tgt - (c.av + c.oo), 0) / greatest(case when c.moq > 0 then c.moq else 1 end, 1)) * greatest(case when c.moq > 0 then c.moq else 1 end, 1), 0) * c.cost, 2),
         case when c.av <= 0 then 'out_of_stock' when c.lo > 0 and c.av <= c.lo then 'below_minimum' else 'runs_out_soon' end
  from calc c left join suppliers su on su.id = c.sup
  where c.tgt - (c.av + c.oo) > 0
    and (c.av <= 0 and (c.daily > 0 or c.lo > 0)
         or (c.lo > 0 and c.av <= c.lo)
         or (c.dl is not null and c.dl <= c.lead))
  order by case when c.av <= 0 then 0 when c.lo > 0 and c.av <= c.lo then 1 else 2 end, c.name;
end $$;

-- One draft purchase order per supplier from the suggestions the person ticked.
-- Payload: {supplier_id, branch_id?, items: [{product_id, quantity, unit_cost}]}
create or replace function public.create_po_from_suggestions(p jsonb) returns jsonb
language plpgsql security definer set search_path = public as $$
declare v_items jsonb := '[]'::jsonb; it record; v_res jsonb;
begin
  perform app.require_perm('po.manage');
  if jsonb_typeof(p->'items') is distinct from 'array' or jsonb_array_length(p->'items') = 0 then raise exception 'Tick at least one product.'; end if;
  for it in select e.value as j from jsonb_array_elements(p->'items') as e(value) loop
    v_items := v_items || jsonb_build_array(jsonb_build_object('product_id', it.j->>'product_id',
              'quantity', it.j->>'quantity', 'unit_cost', coalesce(it.j->>'unit_cost', '0')));
  end loop;
  v_res := public.save_purchase_order(jsonb_build_object('supplier_id', p->>'supplier_id', 'branch_id', p->>'branch_id',
            'note', 'Created from reorder suggestions', 'items', v_items));
  return v_res;
end $$;


-- ---------------------------------------------------------------- the variant grid of one variable product
-- Runs as the caller, so row level security (business, branch limit) applies to the stock figures.
create or replace function public.variant_matrix(p_parent uuid) returns table(
  id uuid, name text, attributes jsonb, sku text, barcode text, purchase_price numeric, selling_price numeric, wholesale_price numeric,
  min_selling_price numeric, low_stock_limit numeric, max_stock_limit numeric, is_active boolean, on_hand numeric, reserved numeric, available numeric)
language sql stable as $$
  select v.id, v.name, v.variant_attributes, v.sku, v.barcode, v.purchase_price, v.selling_price, v.wholesale_price, v.min_selling_price,
         v.low_stock_limit, v.max_stock_limit, v.is_active,
         coalesce((select sum(sl.quantity) from stock_levels sl where sl.product_id = v.id), 0),
         coalesce((select sum(x.quantity) from stock_reservations x where x.product_id = v.id and x.status = 'active'
                   and (x.reserved_until is null or x.reserved_until > now())), 0),
         coalesce((select sum(sl.quantity) from stock_levels sl where sl.product_id = v.id), 0)
           - coalesce((select sum(x.quantity) from stock_reservations x where x.product_id = v.id and x.status = 'active'
                       and (x.reserved_until is null or x.reserved_until > now())), 0)
  from products v where v.parent_id = p_parent order by v.name
$$;

-- the daily upkeep of reservations is added to the all-business job in 0032
