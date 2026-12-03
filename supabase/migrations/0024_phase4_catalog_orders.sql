-- EZ POS - Phase 4 - 0024: combo products, wholesale and group price lists, supplier catalogue, purchase orders.

-- ================================================================ combo (bundle) products
-- A combo is a product of type combo with its own selling price and a list of component products. It holds no stock.
-- When a combo is sold, the sale function expands it into one line per component (see 0026), so stock, serial numbers,
-- cost, returns and reports all keep working per component. The bundle price is shared across components in proportion
-- to their list prices.
create or replace function app.combo_allocation(p_biz uuid, p_combo uuid, p_qty numeric, p_total numeric)
returns table(component_id uuid, name text, qty_per numeric, list_price numeric, min_price numeric, track_stock boolean,
              line_qty numeric, list_gross numeric, alloc numeric)
language plpgsql stable security definer set search_path = public as $$
declare c record; w numeric; wsum numeric := 0; acc numeric := 0; n integer; i integer := 0; a numeric;
begin
  select count(*), sum(case when pr.selling_price * ci.quantity > 0 then pr.selling_price * ci.quantity else 0 end)
    into n, wsum
  from product_combo_items ci join products pr on pr.id = ci.component_id
  where ci.combo_id = p_combo and ci.business_id = p_biz;
  if n = 0 then raise exception 'This bundle has no items.'; end if;
  for c in
    select ci.component_id as cid, pr.name as pname, ci.quantity as q, pr.selling_price as sp, pr.min_selling_price as mp,
           pr.track_stock as ts, pr.is_active as act
    from product_combo_items ci join products pr on pr.id = ci.component_id
    where ci.combo_id = p_combo and ci.business_id = p_biz order by ci.component_id
  loop
    if not c.act then raise exception '"%" in this bundle is no longer available.', c.pname; end if;
    i := i + 1;
    w := case when wsum > 0 then c.sp * c.q / wsum else 1.0 / n end;
    a := case when i = n then p_total - acc else round(p_total * w, 2) end;
    acc := acc + a;
    component_id := c.cid; name := c.pname; qty_per := c.q; list_price := c.sp; min_price := c.mp; track_stock := c.ts;
    line_qty := p_qty * c.q; list_gross := round(p_qty * c.q * c.sp, 2); alloc := a;
    return next;
  end loop;
end $$;

-- Payload: {id?, name, sku?, barcode?, category_id?, brand_id?, selling_price, description?, image_url?, is_active?,
--           items: [{product_id, quantity}]}
create or replace function public.save_combo(p jsonb) returns uuid
language plpgsql security definer set search_path = public as $$
declare
  v_biz uuid; v_id uuid := nullif(p->>'id', '')::uuid; v_name text := nullif(trim(coalesce(p->>'name', '')), '');
  v_price numeric; it record; pr record; v_cost numeric := 0; v_sum numeric := 0; a record; v_seen uuid[] := '{}';
begin
  v_biz := app.require_perm('products.manage');
  if v_name is null then raise exception 'Enter a name for the bundle.'; end if;
  v_price := round(coalesce((p->>'selling_price')::numeric, -1), 2);
  if v_price < 0 then raise exception 'Enter the bundle price.'; end if;
  if jsonb_typeof(p->'items') is distinct from 'array' or jsonb_array_length(p->'items') = 0 then
    raise exception 'Add at least one item to the bundle.';
  end if;
  if v_id is not null and not exists (select 1 from products where id = v_id and business_id = v_biz and product_type = 'combo') then
    raise exception 'Bundle not found.';
  end if;

  for it in select e.value as j from jsonb_array_elements(p->'items') as e(value) loop
    select * into pr from products where id = nullif(it.j->>'product_id', '')::uuid and business_id = v_biz;
    if not found then raise exception 'An item in the bundle was not found.'; end if;
    if pr.product_type = 'combo' then raise exception 'A bundle cannot contain another bundle ("%").', pr.name; end if;
    if pr.id = any (v_seen) then raise exception '"%" is listed twice in the bundle.', pr.name; end if;
    if coalesce((it.j->>'quantity')::numeric, 0) <= 0 then raise exception 'Enter a quantity for "%".', pr.name; end if;
    v_seen := v_seen || pr.id;
    v_sum := v_sum + pr.selling_price * (it.j->>'quantity')::numeric;
    v_cost := v_cost + pr.avg_cost * (it.j->>'quantity')::numeric;
  end loop;
  if v_price > round(v_sum, 2) + 0.004 then
    raise exception 'The bundle price (%) is above the total of its items (%).', v_price, round(v_sum, 2);
  end if;

  if v_id is null then
    insert into products(business_id, name, sku, barcode, category_id, brand_id, product_type, track_stock, selling_price,
                         purchase_price, avg_cost, description, image_url, is_active)
    values (v_biz, v_name, nullif(trim(coalesce(p->>'sku', '')), ''), nullif(trim(coalesce(p->>'barcode', '')), ''),
            nullif(p->>'category_id', '')::uuid, nullif(p->>'brand_id', '')::uuid, 'combo', false, v_price,
            round(v_cost, 2), round(v_cost, 4), nullif(p->>'description', ''), nullif(p->>'image_url', ''),
            coalesce((p->>'is_active')::boolean, true))
    returning id into v_id;
  else
    update products set name = v_name, sku = coalesce(nullif(trim(coalesce(p->>'sku', '')), ''), sku),
           barcode = nullif(trim(coalesce(p->>'barcode', '')), ''), category_id = nullif(p->>'category_id', '')::uuid,
           brand_id = nullif(p->>'brand_id', '')::uuid, selling_price = v_price, purchase_price = round(v_cost, 2),
           avg_cost = round(v_cost, 4), description = nullif(p->>'description', ''), image_url = nullif(p->>'image_url', ''),
           is_active = coalesce((p->>'is_active')::boolean, is_active)
    where id = v_id and business_id = v_biz;
    delete from product_combo_items where combo_id = v_id;
  end if;

  insert into product_combo_items(business_id, combo_id, component_id, quantity)
  select v_biz, v_id, (e.value->>'product_id')::uuid, (e.value->>'quantity')::numeric
  from jsonb_array_elements(p->'items') as e(value);

  -- A cashier with no discount right must still be able to sell it: no component may fall below its minimum price.
  for a in select * from app.combo_allocation(v_biz, v_id, 1, v_price) loop
    if a.min_price is not null and a.alloc / a.line_qty < a.min_price - 0.004 then
      raise exception 'At this bundle price "%" would sell below its minimum price (%).', a.name, a.min_price;
    end if;
  end loop;

  perform app.log(v_biz, 'combo.save', 'product', v_id, jsonb_build_object('name', v_name, 'price', v_price, 'items', jsonb_array_length(p->'items')));
  return v_id;
end $$;

-- How many of each bundle can be sold from a location: the smallest whole number of sets its components allow.
create or replace function public.combo_availability(p_branch uuid default null) returns jsonb
language plpgsql stable security definer set search_path = public as $$
declare v_biz uuid; v_b uuid;
begin
  v_biz := app.current_business_id();
  if v_biz is null then raise exception 'You are not part of a business yet.'; end if;
  v_b := app.resolve_branch(v_biz, p_branch);
  return coalesce((
    select jsonb_agg(jsonb_build_object('combo_id', x.combo_id, 'available', x.avail))
    from (
      select ci.combo_id,
             min(case when pr.track_stock then floor(coalesce(sl.quantity, 0) / ci.quantity) else 999999 end)::numeric as avail
      from product_combo_items ci
      join products pr on pr.id = ci.component_id
      left join stock_levels sl on sl.product_id = ci.component_id and sl.branch_id = v_b
      where ci.business_id = v_biz
      group by ci.combo_id) x), '[]'::jsonb);
end $$;

-- ================================================================ wholesale and group price lists
create or replace function public.save_price_list(p jsonb) returns uuid
language plpgsql security definer set search_path = public as $$
declare v_biz uuid; v_id uuid := nullif(p->>'id', '')::uuid; v_name text := nullif(trim(coalesce(p->>'name', '')), '');
        v_groups text[]; v_from date := nullif(p->>'starts_on', '')::date; v_to date := nullif(p->>'ends_on', '')::date;
        v_pct numeric := coalesce((p->>'discount_percent')::numeric, 0); v_kind text := coalesce(nullif(p->>'kind', ''), 'wholesale');
begin
  v_biz := app.require_perm('pricelists.manage');
  if v_name is null then raise exception 'Enter a name for the price list.'; end if;
  if v_kind not in ('wholesale', 'group', 'custom') then raise exception 'Unknown price list type.'; end if;
  if v_pct < 0 or v_pct >= 100 then raise exception 'The group discount must be between 0 and 100 percent.'; end if;
  if v_from is not null and v_to is not null and v_to < v_from then raise exception 'The end date is before the start date.'; end if;
  select coalesce(array_agg(g), '{}') into v_groups from jsonb_array_elements_text(coalesce(p->'customer_groups', '[]'::jsonb)) as g;
  if exists (select 1 from unnest(v_groups) g where g not in ('regular', 'wholesale', 'vip', 'corporate', 'custom')) then
    raise exception 'Unknown customer group.';
  end if;
  if v_id is null then
    insert into price_lists(business_id, name, description, kind, customer_groups, discount_percent, priority, starts_on, ends_on, is_active, created_by)
    values (v_biz, v_name, nullif(p->>'description', ''), v_kind, v_groups, v_pct, coalesce((p->>'priority')::integer, 0),
            v_from, v_to, coalesce((p->>'is_active')::boolean, true), auth.uid())
    returning id into v_id;
  else
    update price_lists set name = v_name, description = nullif(p->>'description', ''), kind = v_kind, customer_groups = v_groups,
           discount_percent = v_pct, priority = coalesce((p->>'priority')::integer, priority), starts_on = v_from, ends_on = v_to,
           is_active = coalesce((p->>'is_active')::boolean, is_active)
    where id = v_id and business_id = v_biz;
    if not found then raise exception 'Price list not found.'; end if;
  end if;
  perform app.log(v_biz, 'pricelist.save', 'price_list', v_id, jsonb_build_object('name', v_name, 'groups', v_groups, 'discount', v_pct));
  return v_id;
end $$;

-- Items: [{product_id, min_qty?, price}]. With p_replace true the list's items are replaced by this set.
create or replace function public.set_price_list_items(p_list uuid, p_items jsonb, p_replace boolean default false) returns integer
language plpgsql security definer set search_path = public as $$
declare v_biz uuid; it record; v_n integer := 0; v_price numeric; v_min numeric;
begin
  v_biz := app.require_perm('pricelists.manage');
  if not exists (select 1 from price_lists where id = p_list and business_id = v_biz) then raise exception 'Price list not found.'; end if;
  if jsonb_typeof(p_items) is distinct from 'array' then raise exception 'Items must be a list.'; end if;
  if p_replace then delete from price_list_items where price_list_id = p_list; end if;
  for it in select e.value as j from jsonb_array_elements(p_items) as e(value) loop
    v_price := (it.j->>'price')::numeric; v_min := coalesce(nullif(it.j->>'min_qty', '')::numeric, 1);
    if v_price is null or v_price < 0 then raise exception 'Enter a valid price.'; end if;
    if v_min <= 0 then raise exception 'The minimum quantity must be more than zero.'; end if;
    if not exists (select 1 from products where id = (it.j->>'product_id')::uuid and business_id = v_biz) then
      raise exception 'A product in the list was not found.';
    end if;
    insert into price_list_items(business_id, price_list_id, product_id, min_qty, price)
    values (v_biz, p_list, (it.j->>'product_id')::uuid, v_min, round(v_price, 2))
    on conflict (price_list_id, product_id, min_qty) do update set price = excluded.price;
    v_n := v_n + 1;
  end loop;
  perform app.log(v_biz, 'pricelist.items', 'price_list', p_list, jsonb_build_object('count', v_n, 'replace', p_replace));
  return v_n;
end $$;

create or replace function public.remove_price_list_item(p_item uuid) returns void
language plpgsql security definer set search_path = public as $$
declare v_biz uuid; x record;
begin
  v_biz := app.require_perm('pricelists.manage');
  delete from price_list_items where id = p_item and business_id = v_biz returning * into x;
  if not found then raise exception 'Price not found.'; end if;
  perform app.log(v_biz, 'pricelist.item_remove', 'price_list', x.price_list_id, jsonb_build_object('product_id', x.product_id, 'min_qty', x.min_qty));
end $$;

create or replace function public.set_price_list_customers(p_list uuid, p_customers uuid[]) returns integer
language plpgsql security definer set search_path = public as $$
declare v_biz uuid; v_n integer;
begin
  v_biz := app.require_perm('pricelists.manage');
  if not exists (select 1 from price_lists where id = p_list and business_id = v_biz) then raise exception 'Price list not found.'; end if;
  delete from price_list_customers where price_list_id = p_list;
  insert into price_list_customers(price_list_id, customer_id, business_id)
  select p_list, c.id, v_biz from customers c where c.business_id = v_biz and c.id = any (coalesce(p_customers, '{}'))
  on conflict do nothing;
  get diagnostics v_n = row_count;
  perform app.log(v_biz, 'pricelist.customers', 'price_list', p_list, jsonb_build_object('count', v_n));
  return v_n;
end $$;

create or replace function public.delete_price_list(p_list uuid) returns void
language plpgsql security definer set search_path = public as $$
declare v_biz uuid; x record;
begin
  v_biz := app.require_perm('pricelists.manage');
  delete from price_lists where id = p_list and business_id = v_biz returning * into x;
  if not found then raise exception 'Price list not found.'; end if;
  perform app.log(v_biz, 'pricelist.delete', 'price_list', p_list, jsonb_build_object('name', x.name));
end $$;

-- The price a customer gets for a product and quantity from the price lists, or no row. Lists apply when the customer
-- is named on the list or belongs to one of its groups, and the dates allow it. Per list a quantity tier beats the
-- list-wide discount. Across lists the lowest price wins; a tie goes to the higher priority.
create or replace function app.resolve_list_price(p_biz uuid, p_customer uuid, p_product uuid, p_qty numeric, p_base numeric)
returns table(price numeric, list_id uuid, list_name text, min_qty numeric)
language sql stable security definer set search_path = public as $$
  with cu as (select customer_group as grp from customers where id = p_customer and business_id = p_biz),
  cand as (
    select l.id, l.name, l.priority,
           coalesce(t.price, case when l.discount_percent > 0 then round(p_base * (1 - l.discount_percent / 100), 2) end) as price,
           t.min_qty as min_qty
    from price_lists l
    left join lateral (
      select i.price, i.min_qty from price_list_items i
      where i.price_list_id = l.id and i.product_id = p_product and i.min_qty <= greatest(p_qty, 0.001)
      order by i.min_qty desc limit 1) t on true
    where l.business_id = p_biz and l.is_active and p_customer is not null
      and (l.starts_on is null or l.starts_on <= app.today(p_biz)) and (l.ends_on is null or l.ends_on >= app.today(p_biz))
      and (exists (select 1 from price_list_customers c where c.price_list_id = l.id and c.customer_id = p_customer)
           or exists (select 1 from cu where cu.grp = any (l.customer_groups))))
  select c.price, c.id, c.name, c.min_qty from cand c where c.price is not null
  order by c.price asc, c.priority desc limit 1
$$;

-- For the POS: Items [{product_id, quantity}] -> [{product_id, price, list_id, list_name, min_qty}] for products that have a list price.
create or replace function public.price_list_prices(p_customer uuid, p_items jsonb, p_branch uuid default null) returns jsonb
language plpgsql stable security definer set search_path = public as $$
declare v_biz uuid; v_b uuid; it record; pr record; o record; r record; v_out jsonb := '[]'::jsonb; v_base numeric;
begin
  v_biz := app.require_perm('sales.create');
  v_b := app.resolve_branch(v_biz, p_branch);
  if p_customer is null or jsonb_typeof(p_items) is distinct from 'array' then return v_out; end if;
  for it in select e.value as j from jsonb_array_elements(p_items) as e(value) loop
    select id, selling_price, product_type into pr from products where id = nullif(it.j->>'product_id', '')::uuid and business_id = v_biz;
    continue when not found or pr.product_type = 'combo';
    select * into o from app.price_override(v_biz, v_b, pr.id);
    v_base := coalesce(o.selling_price, pr.selling_price);
    select * into r from app.resolve_list_price(v_biz, p_customer, pr.id, coalesce((it.j->>'quantity')::numeric, 1), v_base);
    if found then
      v_out := v_out || jsonb_build_array(jsonb_build_object('product_id', pr.id, 'price', r.price, 'list_id', r.list_id,
                                                             'list_name', r.list_name, 'min_qty', r.min_qty));
    end if;
  end loop;
  return v_out;
end $$;

-- ================================================================ supplier catalogue
create or replace function public.save_supplier_product(p jsonb) returns uuid
language plpgsql security definer set search_path = public as $$
declare v_biz uuid; v_id uuid := nullif(p->>'id', '')::uuid; v_sup uuid := (p->>'supplier_id')::uuid; v_prod uuid := (p->>'product_id')::uuid;
        v_cost numeric := round(coalesce((p->>'unit_cost')::numeric, 0), 2); old numeric; v_pref boolean := coalesce((p->>'is_preferred')::boolean, false);
begin
  v_biz := app.require_perm('suppliers.manage');
  if not exists (select 1 from suppliers where id = v_sup and business_id = v_biz) then raise exception 'Supplier not found.'; end if;
  if not exists (select 1 from products where id = v_prod and business_id = v_biz and product_type <> 'combo') then raise exception 'Product not found.'; end if;
  if v_cost < 0 then raise exception 'Enter a valid cost.'; end if;
  if coalesce((p->>'min_order_qty')::numeric, 1) <= 0 then raise exception 'The minimum order quantity must be more than zero.'; end if;
  if v_id is null then
    select id, unit_cost into v_id, old from supplier_products where supplier_id = v_sup and product_id = v_prod;
  else
    select unit_cost into old from supplier_products where id = v_id and business_id = v_biz;
    if not found then raise exception 'Catalogue entry not found.'; end if;
  end if;
  if v_pref then update supplier_products set is_preferred = false where product_id = v_prod and business_id = v_biz and id is distinct from v_id; end if;
  if v_id is null then
    insert into supplier_products(business_id, supplier_id, product_id, supplier_sku, supplier_product_name, unit_cost, min_order_qty,
                                  pack_size, lead_time_days, is_preferred, is_active, notes)
    values (v_biz, v_sup, v_prod, nullif(trim(coalesce(p->>'supplier_sku', '')), ''), nullif(trim(coalesce(p->>'supplier_product_name', '')), ''),
            v_cost, coalesce((p->>'min_order_qty')::numeric, 1), nullif(p->>'pack_size', '')::numeric, nullif(p->>'lead_time_days', '')::integer,
            v_pref, coalesce((p->>'is_active')::boolean, true), nullif(p->>'notes', ''))
    returning id into v_id;
    insert into supplier_cost_history(business_id, supplier_product_id, cost, source, changed_by) values (v_biz, v_id, v_cost, 'manual', auth.uid());
  else
    update supplier_products set supplier_sku = nullif(trim(coalesce(p->>'supplier_sku', '')), ''),
           supplier_product_name = nullif(trim(coalesce(p->>'supplier_product_name', '')), ''), unit_cost = v_cost,
           min_order_qty = coalesce((p->>'min_order_qty')::numeric, min_order_qty), pack_size = nullif(p->>'pack_size', '')::numeric,
           lead_time_days = nullif(p->>'lead_time_days', '')::integer, is_preferred = v_pref,
           is_active = coalesce((p->>'is_active')::boolean, is_active), notes = nullif(p->>'notes', ''), updated_at = now()
    where id = v_id;
    if old is distinct from v_cost then
      insert into supplier_cost_history(business_id, supplier_product_id, cost, source, changed_by) values (v_biz, v_id, v_cost, 'manual', auth.uid());
    end if;
  end if;
  perform app.log(v_biz, 'catalog.save', 'supplier_product', v_id, jsonb_build_object('supplier_id', v_sup, 'product_id', v_prod, 'cost', v_cost));
  return v_id;
end $$;

create or replace function public.delete_supplier_product(p_id uuid) returns void
language plpgsql security definer set search_path = public as $$
declare v_biz uuid; x record;
begin
  v_biz := app.require_perm('suppliers.manage');
  delete from supplier_products where id = p_id and business_id = v_biz returning * into x;
  if not found then raise exception 'Catalogue entry not found.'; end if;
  perform app.log(v_biz, 'catalog.delete', 'supplier_product', p_id, jsonb_build_object('supplier_id', x.supplier_id, 'product_id', x.product_id));
end $$;

-- Every purchase keeps the catalogue current: last cost and last purchase date, and an entry for a new pairing.
create or replace function app.catalog_from_purchase() returns trigger
language plpgsql security definer set search_path = public as $$
declare pu record; v_id uuid; v_old numeric;
begin
  select supplier_id, purchase_date, purchase_no into pu from purchases where id = new.purchase_id;
  if not found then return new; end if;
  select id, last_cost into v_id, v_old from supplier_products where supplier_id = pu.supplier_id and product_id = new.product_id;
  if v_id is null then
    insert into supplier_products(business_id, supplier_id, product_id, unit_cost, last_cost, last_purchased_on)
    values (new.business_id, pu.supplier_id, new.product_id, new.unit_cost, new.unit_cost, pu.purchase_date)
    returning id into v_id;
    insert into supplier_cost_history(business_id, supplier_product_id, cost, source, reference) values (new.business_id, v_id, new.unit_cost, 'purchase', pu.purchase_no);
  elsif pu.purchase_date >= coalesce((select last_purchased_on from supplier_products where id = v_id), pu.purchase_date) then
    update supplier_products set last_cost = new.unit_cost, last_purchased_on = pu.purchase_date, updated_at = now() where id = v_id;
    if v_old is distinct from new.unit_cost then
      insert into supplier_cost_history(business_id, supplier_product_id, cost, source, reference) values (new.business_id, v_id, new.unit_cost, 'purchase', pu.purchase_no);
    end if;
  end if;
  return new;
end $$;
drop trigger if exists purchase_items_catalog on public.purchase_items;
create trigger purchase_items_catalog after insert on public.purchase_items
  for each row execute function app.catalog_from_purchase();

create view public.supplier_products_view with (security_invoker = true) as
select sp.*, s.name as supplier_name, pr.name as product_name, pr.sku as product_sku, pr.purchase_price as product_cost,
       coalesce((select sum(sl.quantity) from public.stock_levels sl where sl.product_id = sp.product_id), 0)::numeric(14,3) as stock_on_hand,
       pr.low_stock_limit,
       (sp.unit_cost = min(sp.unit_cost) filter (where sp.is_active) over (partition by sp.product_id)) as is_lowest_cost
from public.supplier_products sp
join public.suppliers s on s.id = sp.supplier_id
join public.products pr on pr.id = sp.product_id;
grant select on public.supplier_products_view to authenticated;

-- ================================================================ purchase orders
create or replace function app.po_recalc(p_po uuid) returns void
language plpgsql security definer set search_path = public as $$
declare v_sub numeric; po record;
begin
  select * into po from purchase_orders where id = p_po;
  select coalesce(sum(line_total), 0) into v_sub from purchase_order_items where po_id = p_po;
  update purchase_orders set subtotal = v_sub, total = greatest(v_sub - discount + tax_amount + other_charges, 0), updated_at = now() where id = p_po;
end $$;

create or replace function app.po_event(p_biz uuid, p_po uuid, p_type text, p_note text) returns void
language sql security definer set search_path = public as $$
  insert into purchase_order_events(business_id, po_id, event_type, note, user_id) values (p_biz, p_po, p_type, p_note, auth.uid())
$$;

-- Payload: {id?, supplier_id, branch_id?, order_date?, expected_date?, payment_terms?, ship_to?, note?, internal_note?,
--           discount?, tax_amount?, other_charges?, items: [{product_id, quantity, unit_cost?, discount?, note?}]}
-- Only a draft can be edited. A missing unit cost is taken from the supplier catalogue, then the product cost.
create or replace function public.save_purchase_order(p jsonb) returns jsonb
language plpgsql security definer set search_path = public as $$
declare
  v_biz uuid; v_id uuid := nullif(p->>'id', '')::uuid; v_sup uuid := nullif(p->>'supplier_id', '')::uuid; v_branch uuid; po record;
  it record; pr record; sp record; v_qty numeric; v_cost numeric; v_disc numeric; v_no text; v_below jsonb := '[]'::jsonb; v_sub numeric := 0;
  v_hd numeric := greatest(coalesce((p->>'discount')::numeric, 0), 0); v_pono text; v_ptotal numeric;
begin
  v_biz := app.require_perm('po.manage');
  if not exists (select 1 from suppliers where id = v_sup and business_id = v_biz) then raise exception 'Select a supplier for this order.'; end if;
  if jsonb_typeof(p->'items') is distinct from 'array' or jsonb_array_length(p->'items') = 0 then raise exception 'Add at least one product to the order.'; end if;
  v_branch := app.resolve_branch(v_biz, nullif(p->>'branch_id', '')::uuid);
  if v_id is not null then
    select * into po from purchase_orders where id = v_id and business_id = v_biz for update;
    if not found then raise exception 'Purchase order not found.'; end if;
    if po.status <> 'draft' then raise exception 'Only a draft order can be edited. Cancel this order and create a new one.'; end if;
  end if;

  if v_id is null then
    v_no := app.doc_no(v_biz, 'po', 'PO');
    insert into purchase_orders(business_id, branch_id, po_no, supplier_id, order_date, expected_date, payment_terms, ship_to, note,
                                internal_note, discount, tax_amount, other_charges, created_by)
    values (v_biz, v_branch, v_no, v_sup, coalesce(nullif(p->>'order_date', '')::date, app.today(v_biz)), nullif(p->>'expected_date', '')::date,
            nullif(p->>'payment_terms', ''), nullif(p->>'ship_to', ''), nullif(p->>'note', ''), nullif(p->>'internal_note', ''), v_hd,
            greatest(coalesce((p->>'tax_amount')::numeric, 0), 0), greatest(coalesce((p->>'other_charges')::numeric, 0), 0), auth.uid())
    returning id into v_id;
    perform app.po_event(v_biz, v_id, 'created', v_no);
  else
    update purchase_orders set branch_id = v_branch, supplier_id = v_sup, order_date = coalesce(nullif(p->>'order_date', '')::date, order_date),
           expected_date = nullif(p->>'expected_date', '')::date, payment_terms = nullif(p->>'payment_terms', ''), ship_to = nullif(p->>'ship_to', ''),
           note = nullif(p->>'note', ''), internal_note = nullif(p->>'internal_note', ''), discount = v_hd,
           tax_amount = greatest(coalesce((p->>'tax_amount')::numeric, 0), 0), other_charges = greatest(coalesce((p->>'other_charges')::numeric, 0), 0)
    where id = v_id;
    delete from purchase_order_items where po_id = v_id;
    perform app.po_event(v_biz, v_id, 'edited', null);
  end if;

  for it in select e.value as j, e.ordinality as ord from jsonb_array_elements(p->'items') with ordinality as e(value, ordinality) loop
    select * into pr from products where id = nullif(it.j->>'product_id', '')::uuid and business_id = v_biz and is_active;
    if not found or pr.product_type = 'combo' then raise exception 'A product in the order is not available.'; end if;
    v_qty := (it.j->>'quantity')::numeric;
    if v_qty is null or v_qty <= 0 then raise exception 'Enter a quantity for "%".', pr.name; end if;
    select * into sp from supplier_products where supplier_id = v_sup and product_id = pr.id and is_active;
    v_cost := round(coalesce(nullif(it.j->>'unit_cost', '')::numeric, sp.unit_cost, pr.purchase_price), 2);
    if v_cost < 0 then raise exception 'Invalid cost for "%".', pr.name; end if;
    v_disc := greatest(coalesce((it.j->>'discount')::numeric, 0), 0);
    if v_disc > round(v_qty * v_cost, 2) then raise exception 'The discount on "%" is more than the line value.', pr.name; end if;
    if sp.id is not null and v_qty < sp.min_order_qty then
      v_below := v_below || jsonb_build_array(jsonb_build_object('product', pr.name, 'ordered', v_qty, 'minimum', sp.min_order_qty));
    end if;
    insert into purchase_order_items(business_id, po_id, line_no, product_id, product_name, supplier_sku, quantity, unit_cost, discount, line_total, note)
    values (v_biz, v_id, it.ord, pr.id, pr.name, sp.supplier_sku, v_qty, v_cost, v_disc, round(v_qty * v_cost, 2) - v_disc, nullif(it.j->>'note', ''));
    v_sub := v_sub + round(v_qty * v_cost, 2) - v_disc;
  end loop;
  if v_hd > v_sub then raise exception 'The order discount is more than the items total.'; end if;
  perform app.po_recalc(v_id);
  perform app.log(v_biz, 'po.save', 'purchase_order', v_id, jsonb_build_object('supplier_id', v_sup, 'items', jsonb_array_length(p->'items')));
  select o.po_no, o.total into v_pono, v_ptotal from purchase_orders o where o.id = v_id;
  return jsonb_build_object('id', v_id, 'po_no', v_pono, 'total', v_ptotal, 'below_minimum', v_below);
end $$;

-- An order at or above the owner's approval amount waits for someone with po.approve. With no amount set, none waits.
create or replace function public.submit_purchase_order(p_id uuid) returns text
language plpgsql security definer set search_path = public as $$
declare v_biz uuid; po record; v_limit numeric; v_to text;
begin
  v_biz := app.require_perm('po.manage');
  select * into po from purchase_orders where id = p_id and business_id = v_biz for update;
  if not found or not app.branch_ok(po.branch_id) then raise exception 'Purchase order not found.'; end if;
  if po.status <> 'draft' then raise exception 'Only a draft order can be submitted.'; end if;
  if po.total <= 0 then raise exception 'The order total is zero.'; end if;
  select nullif(settings->>'po_approval_amount', '')::numeric into v_limit from businesses where id = v_biz;
  v_to := case when v_limit is not null and po.total >= v_limit and not app.has_perm('po.approve') then 'pending_approval' else 'approved' end;
  update purchase_orders set status = v_to, approved_by = case when v_to = 'approved' then auth.uid() end,
         approved_at = case when v_to = 'approved' then now() end, updated_at = now() where id = p_id;
  perform app.po_event(v_biz, p_id, case when v_to = 'approved' then 'approved' else 'submitted' end, null);
  perform app.log(v_biz, 'po.submit', 'purchase_order', p_id, jsonb_build_object('po_no', po.po_no, 'status', v_to));
  return v_to;
end $$;

create or replace function public.decide_purchase_order(p_id uuid, p_approve boolean, p_note text default null) returns text
language plpgsql security definer set search_path = public as $$
declare v_biz uuid; po record; v_to text;
begin
  v_biz := app.require_perm('po.approve');
  select * into po from purchase_orders where id = p_id and business_id = v_biz for update;
  if not found or not app.branch_ok(po.branch_id) then raise exception 'Purchase order not found.'; end if;
  if po.status <> 'pending_approval' then raise exception 'This order is not waiting for approval.'; end if;
  if not p_approve and nullif(trim(coalesce(p_note, '')), '') is null then raise exception 'Say why the order is sent back.'; end if;
  v_to := case when p_approve then 'approved' else 'draft' end;
  update purchase_orders set status = v_to, approved_by = case when p_approve then auth.uid() end,
         approved_at = case when p_approve then now() end, updated_at = now() where id = p_id;
  perform app.po_event(v_biz, p_id, case when p_approve then 'approved' else 'returned' end, p_note);
  perform app.log(v_biz, case when p_approve then 'po.approve' else 'po.return' end, 'purchase_order', p_id, jsonb_build_object('po_no', po.po_no, 'note', p_note));
  return v_to;
end $$;

create or replace function public.send_purchase_order(p_id uuid) returns void
language plpgsql security definer set search_path = public as $$
declare v_biz uuid; po record;
begin
  v_biz := app.require_perm('po.manage');
  select * into po from purchase_orders where id = p_id and business_id = v_biz for update;
  if not found or not app.branch_ok(po.branch_id) then raise exception 'Purchase order not found.'; end if;
  if po.status <> 'approved' then raise exception 'Only an approved order can be marked as sent.'; end if;
  update purchase_orders set status = 'sent', sent_at = now(), updated_at = now() where id = p_id;
  perform app.po_event(v_biz, p_id, 'sent', null);
  perform app.log(v_biz, 'po.send', 'purchase_order', p_id, jsonb_build_object('po_no', po.po_no));
end $$;

create or replace function public.cancel_purchase_order(p_id uuid, p_reason text) returns void
language plpgsql security definer set search_path = public as $$
declare v_biz uuid; po record;
begin
  v_biz := app.require_perm('po.manage');
  if nullif(trim(coalesce(p_reason, '')), '') is null then raise exception 'A reason is required to cancel an order.'; end if;
  select * into po from purchase_orders where id = p_id and business_id = v_biz for update;
  if not found or not app.branch_ok(po.branch_id) then raise exception 'Purchase order not found.'; end if;
  if po.status in ('received', 'closed', 'cancelled') then raise exception 'This order can no longer be cancelled.'; end if;
  if exists (select 1 from purchase_order_receipts where po_id = p_id) then
    raise exception 'Goods have been received on this order. Close it instead.';
  end if;
  update purchase_orders set status = 'cancelled', cancel_reason = trim(p_reason), updated_at = now() where id = p_id;
  perform app.po_event(v_biz, p_id, 'cancelled', trim(p_reason));
  perform app.log(v_biz, 'po.cancel', 'purchase_order', p_id, jsonb_build_object('po_no', po.po_no, 'reason', p_reason));
end $$;

-- Close an order that will not be delivered in full. What was received stays received.
create or replace function public.close_purchase_order(p_id uuid, p_reason text) returns void
language plpgsql security definer set search_path = public as $$
declare v_biz uuid; po record;
begin
  v_biz := app.require_perm('po.manage');
  if nullif(trim(coalesce(p_reason, '')), '') is null then raise exception 'A reason is required to close an order.'; end if;
  select * into po from purchase_orders where id = p_id and business_id = v_biz for update;
  if not found or not app.branch_ok(po.branch_id) then raise exception 'Purchase order not found.'; end if;
  if po.status <> 'partially_received' then raise exception 'Only a partly received order can be closed short.'; end if;
  update purchase_orders set status = 'closed', closed_at = now(), updated_at = now() where id = p_id;
  perform app.po_event(v_biz, p_id, 'closed', trim(p_reason));
  perform app.log(v_biz, 'po.close', 'purchase_order', p_id, jsonb_build_object('po_no', po.po_no, 'reason', p_reason));
end $$;

-- Receive goods against an order. The purchase itself is made by create_purchase, so stock, cost, serial numbers, batches,
-- the supplier ledger and payments all follow the existing rules. Receiving more or less than ordered is allowed and shows
-- on the order. Payload: {po_id, items: [{po_item_id, quantity, unit_cost?, serials?, batch_no?, expiry_date?}],
-- supplier_invoice_no?, purchase_date?, note?, discount?, tax_amount?, other_charges?, payments?, client_ref?}
create or replace function public.receive_purchase_order(p jsonb) returns jsonb
language plpgsql security definer set search_path = public as $$
declare
  v_biz uuid; po record; it record; li record; v_items jsonb := '[]'::jsonb; v_qty numeric; v_cost numeric; v_disc numeric;
  v_val numeric := 0; v_share numeric; v_res jsonb; v_pid uuid; v_open integer; v_to text; v_ref uuid := nullif(p->>'client_ref', '')::uuid;
  v_payload jsonb; v_hd numeric; v_tax numeric; v_oth numeric;
begin
  v_biz := app.require_perm('po.manage');
  select * into po from purchase_orders where id = (p->>'po_id')::uuid and business_id = v_biz for update;
  if not found or not app.branch_ok(po.branch_id) then raise exception 'Purchase order not found.'; end if;
  if po.status not in ('approved', 'sent', 'partially_received') then raise exception 'This order is not open for receiving.'; end if;
  if jsonb_typeof(p->'items') is distinct from 'array' or jsonb_array_length(p->'items') = 0 then raise exception 'Enter the quantities received.'; end if;

  for it in select e.value as j from jsonb_array_elements(p->'items') as e(value) loop
    v_qty := (it.j->>'quantity')::numeric;
    continue when v_qty is null or v_qty = 0;
    if v_qty < 0 then raise exception 'A received quantity cannot be negative.'; end if;
    select * into li from purchase_order_items where id = (it.j->>'po_item_id')::uuid and po_id = po.id;
    if not found then raise exception 'A line does not belong to this order.'; end if;
    v_cost := coalesce(nullif(it.j->>'unit_cost', '')::numeric, li.unit_cost);
    v_disc := case when nullif(it.j->>'unit_cost', '') is null then round(li.discount * least(v_qty / li.quantity, 1), 2) else 0 end;
    v_val := v_val + greatest(round(v_qty * v_cost, 2) - v_disc, 0);
    v_items := v_items || jsonb_build_array(jsonb_build_object('product_id', li.product_id, 'quantity', v_qty, 'unit_cost', v_cost,
      'discount', v_disc, 'serials', coalesce(it.j->'serials', '[]'::jsonb), 'batch_no', it.j->>'batch_no', 'expiry_date', it.j->>'expiry_date',
      'po_item_id', li.id));
  end loop;
  if jsonb_array_length(v_items) = 0 then raise exception 'Enter the quantities received.'; end if;

  -- header charges: what the person typed, otherwise this delivery's share of the order's own
  v_share := case when po.subtotal > 0 then least(v_val / po.subtotal, 1) else 0 end;
  v_hd := case when p ? 'discount' then greatest(coalesce((p->>'discount')::numeric, 0), 0) else round(po.discount * v_share, 2) end;
  v_tax := case when p ? 'tax_amount' then greatest(coalesce((p->>'tax_amount')::numeric, 0), 0) else round(po.tax_amount * v_share, 2) end;
  v_oth := case when p ? 'other_charges' then greatest(coalesce((p->>'other_charges')::numeric, 0), 0) else round(po.other_charges * v_share, 2) end;

  v_payload := jsonb_build_object('supplier_id', po.supplier_id, 'branch_id', po.branch_id,
      'purchase_date', coalesce(nullif(p->>'purchase_date', ''), app.today(v_biz)::text),
      'supplier_invoice_no', nullif(p->>'supplier_invoice_no', ''), 'note', coalesce(nullif(p->>'note', ''), 'Against ' || po.po_no),
      'discount', v_hd, 'tax_amount', v_tax, 'other_charges', v_oth, 'payments', coalesce(p->'payments', '[]'::jsonb),
      'items', v_items, 'client_ref', v_ref);
  v_res := public.create_purchase(v_payload);
  v_pid := (v_res->>'id')::uuid;
  if coalesce((v_res->>'duplicate')::boolean, false) then return v_res || jsonb_build_object('po_id', po.id); end if;

  for it in select e.value as j from jsonb_array_elements(v_items) as e(value) loop
    update purchase_order_items set received_quantity = received_quantity + (it.j->>'quantity')::numeric where id = (it.j->>'po_item_id')::uuid;
  end loop;
  insert into purchase_order_receipts(business_id, po_id, purchase_id, received_on, received_by)
  values (v_biz, po.id, v_pid, app.today(v_biz), auth.uid());
  select count(*) into v_open from purchase_order_items where po_id = po.id and received_quantity < quantity;
  v_to := case when v_open = 0 then 'received' else 'partially_received' end;
  update purchase_orders set status = v_to, updated_at = now() where id = po.id;
  perform app.po_event(v_biz, po.id, 'received', (v_res->>'purchase_no') || case when v_to = 'received' then ' (complete)' else ' (partial)' end);
  perform app.log(v_biz, 'po.receive', 'purchase_order', po.id, jsonb_build_object('po_no', po.po_no, 'purchase_no', v_res->>'purchase_no', 'status', v_to));
  return v_res || jsonb_build_object('po_id', po.id, 'po_status', v_to);
end $$;

create view public.purchase_orders_view with (security_invoker = true) as
select o.*, s.name as supplier_name, b.name as branch_name,
       coalesce(i.ordered_qty, 0)::numeric(14,3) as ordered_qty, coalesce(i.received_qty, 0)::numeric(14,3) as received_qty,
       coalesce(i.lines, 0)::integer as line_count,
       (o.status in ('sent', 'partially_received') and o.expected_date is not null and o.expected_date < current_date) as is_overdue
from public.purchase_orders o
join public.suppliers s on s.id = o.supplier_id
join public.branches b on b.id = o.branch_id
left join (select po_id, sum(quantity) as ordered_qty, sum(received_quantity) as received_qty, count(*) as lines
           from public.purchase_order_items group by po_id) i on i.po_id = o.id;
grant select on public.purchase_orders_view to authenticated;

-- Orders by status, open and overdue orders, and how each supplier performs (fill rate and days to the first receipt).
create or replace function public.purchase_order_report(p_from date, p_to date, p_supplier uuid default null) returns jsonb
language plpgsql stable security definer set search_path = public as $$
declare v_biz uuid; v_today date;
begin
  v_biz := app.require_perm('reports.view');
  v_today := app.today(v_biz);
  return jsonb_build_object(
    'by_status', coalesce((select jsonb_agg(jsonb_build_object('status', x.status, 'orders', x.n, 'value', x.v) order by x.status)
        from (select status, count(*) as n, sum(total) as v from purchase_orders
              where business_id = v_biz and order_date between p_from and p_to and (p_supplier is null or supplier_id = p_supplier)
                and app.branch_ok(branch_id) group by status) x), '[]'::jsonb),
    'overdue', coalesce((select jsonb_agg(jsonb_build_object('id', o.id, 'po_no', o.po_no, 'supplier', s.name, 'expected_date', o.expected_date,
                 'days_late', v_today - o.expected_date, 'total', o.total) order by o.expected_date)
        from purchase_orders o join suppliers s on s.id = o.supplier_id
        where o.business_id = v_biz and o.status in ('sent', 'partially_received') and o.expected_date < v_today
          and (p_supplier is null or o.supplier_id = p_supplier) and app.branch_ok(o.branch_id)), '[]'::jsonb),
    'suppliers', coalesce((select jsonb_agg(row_to_json(y)::jsonb order by y.ordered_value desc)
        from (select s.id as supplier_id, s.name, count(distinct o.id) as orders, sum(o.total) as ordered_value,
                     round(100 * coalesce(sum(least(i.received_quantity, i.quantity)), 0) / nullif(sum(i.quantity), 0), 1) as fill_rate,
                     round(avg(fr.first_receipt - o.order_date) filter (where fr.first_receipt is not null), 1) as avg_days_to_receive
              from purchase_orders o
              join suppliers s on s.id = o.supplier_id
              join purchase_order_items i on i.po_id = o.id
              left join lateral (select min(received_on) as first_receipt from purchase_order_receipts r where r.po_id = o.id) fr on true
              where o.business_id = v_biz and o.order_date between p_from and p_to and o.status not in ('draft', 'cancelled')
                and (p_supplier is null or o.supplier_id = p_supplier) and app.branch_ok(o.branch_id)
              group by s.id, s.name) y), '[]'::jsonb));
end $$;
