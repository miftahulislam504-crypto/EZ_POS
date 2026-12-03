-- EZ POS - Phase 3 - 0016: branch and warehouse management, user branch assignment, branch and promotional prices,
-- location comparison and stock by location.

-- ---------------------------------------------------------------- branches and warehouses
-- Payload: {id?, name, kind: branch|warehouse, code?, address?, phone?, manager_member_id?, allow_sales?, notes?, is_active?}
-- Replaces the Phase 2 save_branch with the same name and payload plus the Phase 3 fields.
create or replace function public.save_branch(p jsonb) returns uuid
language plpgsql security definer set search_path = public as $$
declare
  v_biz uuid; v_id uuid := nullif(p->>'id', '')::uuid; v_kind text; v_name text; v_sales boolean;
  v_mgr uuid := nullif(p->>'manager_member_id', '')::uuid; v_active boolean; cur record;
begin
  v_biz := app.require_perm('settings.manage');
  v_name := nullif(trim(coalesce(p->>'name', '')), '');
  if v_name is null then raise exception 'Enter a name.'; end if;
  v_kind := coalesce(nullif(p->>'kind', ''), 'branch');
  if v_kind not in ('branch', 'warehouse') then raise exception 'Invalid type.'; end if;
  if exists (select 1 from branches where business_id = v_biz and lower(name) = lower(v_name) and id is distinct from v_id) then
    raise exception 'A location named "%" already exists.', v_name;
  end if;
  if v_mgr is not null and not exists (select 1 from business_members where id = v_mgr and business_id = v_biz and is_active) then
    raise exception 'Manager not found.';
  end if;
  v_sales := coalesce((p->>'allow_sales')::boolean, v_kind = 'branch');
  if v_kind = 'warehouse' then v_sales := false; end if;

  if v_id is null then
    insert into branches(business_id, name, address, phone, kind, code, manager_member_id, allow_sales, notes)
    values (v_biz, v_name, nullif(p->>'address', ''), nullif(p->>'phone', ''), v_kind, nullif(trim(coalesce(p->>'code', '')), ''),
            v_mgr, v_sales, nullif(p->>'notes', ''))
    returning id into v_id;
  else
    select * into cur from branches where id = v_id and business_id = v_biz for update;
    if not found then raise exception 'Branch not found.'; end if;
    v_active := coalesce((p->>'is_active')::boolean, cur.is_active);
    if cur.is_default and (not v_active or v_kind = 'warehouse') then
      raise exception 'The main branch cannot be deactivated or turned into a warehouse.';
    end if;
    if cur.is_active and not v_active then
      if exists (select 1 from stock_levels where branch_id = v_id and (quantity <> 0 or damaged_quantity <> 0 or inspection_quantity <> 0)) then
        raise exception 'Move or write off the stock at this location before closing it.';
      end if;
      if exists (select 1 from stock_transfers where (from_branch_id = v_id or to_branch_id = v_id) and status in ('requested', 'in_transit', 'partially_received')) then
        raise exception 'Finish the open transfers of this location before closing it.';
      end if;
    end if;
    update branches set name = v_name, address = nullif(p->>'address', ''), phone = nullif(p->>'phone', ''), kind = v_kind,
           code = nullif(trim(coalesce(p->>'code', '')), ''), manager_member_id = v_mgr, allow_sales = v_sales,
           notes = nullif(p->>'notes', ''), is_active = v_active
    where id = v_id;
  end if;
  perform app.log(v_biz, 'branch.save', 'branch', v_id, p);
  return v_id;
end $$;

-- ---------------------------------------------------------------- assign a user to a branch
-- Restricted: the user only sees and works in that branch (rows, reports, POS). Owners cannot be restricted.
create or replace function public.assign_member_branch(p_member uuid, p_branch uuid, p_restricted boolean) returns void
language plpgsql security definer set search_path = public as $$
declare v_biz uuid; m record;
begin
  v_biz := app.require_perm('users.manage');
  select * into m from business_members where id = p_member and business_id = v_biz;
  if not found then raise exception 'Team member not found.'; end if;
  if m.role = 'owner' then raise exception 'The owner always has access to every branch.'; end if;
  if p_branch is null or not exists (select 1 from branches where id = p_branch and business_id = v_biz and is_active) then
    raise exception 'Branch not found.';
  end if;
  update business_members set branch_id = p_branch, branch_restricted = coalesce(p_restricted, false) where id = p_member;
  perform app.log(v_biz, 'member.branch', 'member', p_member,
                  jsonb_build_object('branch_id', p_branch, 'restricted', coalesce(p_restricted, false), 'name', m.full_name));
end $$;

-- ---------------------------------------------------------------- branch and promotional prices
-- Payload: {id?, product_id, price_type: branch|promo, branch_id?, selling_price, wholesale_price?, label?,
--           starts_on?, ends_on?, is_active?}
create or replace function public.save_product_price(p jsonb) returns uuid
language plpgsql security definer set search_path = public as $$
declare
  v_biz uuid; v_id uuid := nullif(p->>'id', '')::uuid; v_type text; v_branch uuid := nullif(p->>'branch_id', '')::uuid;
  v_price numeric; v_whole numeric; v_from date; v_to date; pr record; v_active boolean;
begin
  v_biz := app.require_perm('pricing.manage');
  v_type := p->>'price_type';
  if v_type not in ('branch', 'promo') then raise exception 'Choose branch price or promotion.'; end if;
  select id, name, min_selling_price into pr from products where id = (p->>'product_id')::uuid and business_id = v_biz;
  if not found then raise exception 'Product not found.'; end if;
  v_price := round(coalesce((p->>'selling_price')::numeric, -1), 2);
  if v_price < 0 then raise exception 'Enter a selling price.'; end if;
  v_whole := nullif(p->>'wholesale_price', '')::numeric;
  if pr.min_selling_price is not null and v_price < pr.min_selling_price then
    raise exception 'The price cannot be below the minimum selling price (%).', pr.min_selling_price;
  end if;
  if v_branch is not null and not exists (select 1 from branches where id = v_branch and business_id = v_biz) then
    raise exception 'Branch not found.';
  end if;
  if v_type = 'branch' and v_branch is null then raise exception 'Choose the branch for this price.'; end if;
  v_active := coalesce((p->>'is_active')::boolean, true);
  if v_type = 'promo' then
    v_from := nullif(p->>'starts_on', '')::date; v_to := nullif(p->>'ends_on', '')::date;
    if v_from is null or v_to is null then raise exception 'Enter the start and end date of the promotion.'; end if;
    if v_to < v_from then raise exception 'The end date is before the start date.'; end if;
  end if;
  if v_active then
    if exists (
      select 1 from product_prices x
      where x.business_id = v_biz and x.product_id = pr.id and x.is_active and x.price_type = v_type
        and x.branch_id is not distinct from v_branch and x.id is distinct from v_id
        and (v_type = 'branch' or (x.starts_on <= v_to and x.ends_on >= v_from))) then
      raise exception 'There is already an active % for this product at that location%.',
        case when v_type = 'branch' then 'branch price' else 'promotion' end,
        case when v_type = 'promo' then ' in these dates' else '' end;
    end if;
  end if;

  if v_id is null then
    insert into product_prices(business_id, product_id, branch_id, price_type, label, selling_price, wholesale_price,
                               starts_on, ends_on, is_active, created_by)
    values (v_biz, pr.id, v_branch, v_type, nullif(trim(coalesce(p->>'label', '')), ''), v_price, v_whole, v_from, v_to, v_active, auth.uid())
    returning id into v_id;
  else
    update product_prices set branch_id = v_branch, price_type = v_type, label = nullif(trim(coalesce(p->>'label', '')), ''),
           selling_price = v_price, wholesale_price = v_whole, starts_on = v_from, ends_on = v_to, is_active = v_active,
           product_id = pr.id
    where id = v_id and business_id = v_biz;
    if not found then raise exception 'Price not found.'; end if;
  end if;
  perform app.log(v_biz, 'price.save', 'product', pr.id, jsonb_build_object('type', v_type, 'price', v_price, 'branch_id', v_branch,
                  'starts_on', v_from, 'ends_on', v_to, 'product', pr.name));
  return v_id;
end $$;

create or replace function public.delete_product_price(p_id uuid) returns void
language plpgsql security definer set search_path = public as $$
declare v_biz uuid; x record;
begin
  v_biz := app.require_perm('pricing.manage');
  delete from product_prices where id = p_id and business_id = v_biz returning * into x;
  if not found then raise exception 'Price not found.'; end if;
  perform app.log(v_biz, 'price.delete', 'product', x.product_id, jsonb_build_object('type', x.price_type, 'price', x.selling_price));
end $$;

-- The selling price that applies today at a branch: promotion first, then branch price, otherwise nothing (the product
-- list price applies). A price for one branch wins over a price for all branches.
create or replace function app.price_override(p_biz uuid, p_branch uuid, p_product uuid)
returns table(selling_price numeric, wholesale_price numeric, source text, label text)
language sql stable security definer set search_path = public as $$
  select x.selling_price, x.wholesale_price, x.price_type, x.label
  from product_prices x
  where x.business_id = p_biz and x.product_id = p_product and x.is_active
    and (x.branch_id = p_branch or (x.branch_id is null and x.price_type = 'promo'))
    and (x.price_type = 'branch' or app.today(p_biz) between x.starts_on and x.ends_on)
  order by (x.price_type = 'promo') desc, (x.branch_id is not null) desc, x.created_at desc
  limit 1
$$;

create or replace function app.is_listed_price(p_biz uuid, p_branch uuid, p_product uuid, p_price numeric) returns boolean
language sql stable security definer set search_path = public as $$
  select exists (select 1 from app.price_override(p_biz, p_branch, p_product) o
                 where o.selling_price = p_price or (o.wholesale_price is not null and o.wholesale_price = p_price))
$$;

-- Overrides for the POS. Returns only products that have one. p_products null means all.
create or replace function public.effective_prices(p_branch uuid default null, p_products uuid[] default null) returns jsonb
language plpgsql stable security definer set search_path = public as $$
declare v_biz uuid; v_b uuid;
begin
  v_biz := app.require_perm('sales.create');
  v_b := app.resolve_branch(v_biz, p_branch);
  return coalesce((
    select jsonb_agg(jsonb_build_object('product_id', pr.id, 'selling_price', o.selling_price,
                     'wholesale_price', o.wholesale_price, 'source', o.source, 'label', o.label))
    from products pr cross join lateral app.price_override(v_biz, v_b, pr.id) o
    where pr.business_id = v_biz and pr.is_active and (p_products is null or pr.id = any (p_products))), '[]'::jsonb);
end $$;

-- A cashier without the discount permission may still sell at a listed branch or promotional price.
-- Surgical patch of create_sale: one extra condition in the price check. Fails loudly if the text ever changes.
do $$
declare d text; n text;
begin
  select pg_get_functiondef('public.create_sale(jsonb)'::regprocedure) into d;
  n := replace(d, 'v_price is distinct from pr.wholesale_price))',
                  'v_price is distinct from pr.wholesale_price and not app.is_listed_price(v_biz, v_branch, pr.id, v_price)))');
  if n = d then raise exception 'create_sale patch did not apply'; end if;
  execute n;
end $$;

-- ---------------------------------------------------------------- location comparison
-- Per branch and warehouse over a date range. A restricted user only gets their own branch.
create or replace function public.branch_comparison(p_from date, p_to date) returns jsonb
language plpgsql stable security definer set search_path = public as $$
declare v_biz uuid; v_tz text; v_r uuid := app.my_restricted_branch();
begin
  v_biz := app.require_perm('reports.view');
  v_tz := app.tz(v_biz);
  return coalesce((
    select jsonb_agg(row_to_json(x)::jsonb order by x.sales desc, x.name)
    from (
      select b.id as branch_id, b.name, b.kind,
        coalesce((select sum(s.total) from sales s where s.branch_id = b.id and s.status = 'completed'
                  and (s.sale_date at time zone v_tz)::date between p_from and p_to), 0) as sales,
        coalesce((select count(*) from sales s where s.branch_id = b.id and s.status = 'completed'
                  and (s.sale_date at time zone v_tz)::date between p_from and p_to), 0) as invoices,
        coalesce((select sum(r.total) from sales_returns r where r.branch_id = b.id
                  and (r.return_date at time zone v_tz)::date between p_from and p_to), 0) as returns,
        coalesce((select sum(pu.total) from purchases pu where pu.branch_id = b.id and pu.status = 'received'
                  and pu.purchase_date between p_from and p_to), 0) as purchases,
        coalesce((select sum(e.amount) from expenses e where e.branch_id = b.id and e.status = 'approved'
                  and e.expense_date between p_from and p_to), 0) as expenses,
        coalesce((select sum(si.net_amount - si.cost_amount) from sale_items si join sales s on s.id = si.sale_id
                  where s.branch_id = b.id and s.status = 'completed'
                  and (s.sale_date at time zone v_tz)::date between p_from and p_to), 0)
          - coalesce((select sum(ri.net_amount - ri.cost_amount) from sales_return_items ri join sales_returns r on r.id = ri.return_id
                  where r.branch_id = b.id and (r.return_date at time zone v_tz)::date between p_from and p_to), 0) as gross_profit,
        coalesce((select sum(s.due_amount) from sales s where s.branch_id = b.id and s.status = 'completed' and s.due_amount > 0), 0) as customer_due,
        coalesce((select sum(greatest(sl.quantity, 0) * pr.avg_cost) from stock_levels sl join products pr on pr.id = sl.product_id
                  where sl.branch_id = b.id), 0) as stock_value
      from branches b
      where b.business_id = v_biz and b.is_active and (v_r is null or b.id = v_r)
    ) x), '[]'::jsonb);
end $$;

-- Stock on hand by location (branches and warehouses).
create or replace function public.stock_by_location() returns jsonb
language plpgsql stable security definer set search_path = public as $$
declare v_biz uuid; v_r uuid := app.my_restricted_branch();
begin
  v_biz := app.require_perm('inventory.view');
  return coalesce((
    select jsonb_agg(row_to_json(x)::jsonb order by x.kind, x.name)
    from (
      select b.id as branch_id, b.name, b.kind, b.code,
        coalesce(sum(greatest(sl.quantity, 0) * pr.avg_cost), 0) as stock_value,
        coalesce(sum(greatest(sl.quantity, 0)), 0) as units,
        count(*) filter (where sl.quantity > 0) as products_in_stock,
        count(*) filter (where pr.track_stock and sl.quantity <= 0) as out_of_stock,
        count(*) filter (where pr.track_stock and sl.quantity > 0 and pr.low_stock_limit > 0 and sl.quantity <= pr.low_stock_limit) as low_stock,
        coalesce(sum(sl.damaged_quantity), 0) as damaged_units
      from branches b
      left join stock_levels sl on sl.branch_id = b.id
      left join products pr on pr.id = sl.product_id and pr.is_active
      where b.business_id = v_biz and b.is_active and (v_r is null or b.id = v_r)
      group by b.id, b.name, b.kind, b.code
    ) x), '[]'::jsonb);
end $$;
