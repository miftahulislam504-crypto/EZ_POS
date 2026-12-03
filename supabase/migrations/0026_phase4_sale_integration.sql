-- EZ POS - Phase 4 - 0026: the sale itself.
-- create_sale, void_sale and create_sales_return keep their names and arguments. The Phase 3 versions are renamed into
-- the app schema (..._gate) and a thin function in front of each adds the Phase 4 rules:
--   before the sale: bundles are expanded into component lines, price list prices are applied, promotions, coupons, the
--                    membership discount and loyalty points are worked out, gift card payments are checked
--   after the sale:  offers are recorded, points are earned and spent, gift cards are charged, warranties are created
-- Nothing in the older functions is rewritten. One text patch (minimum price check) fails loudly if its target changes.

-- ---------------------------------------------------------------- two small hooks in the older code
-- A price list price or a bundle price counts as a listed price, so a cashier without the discount right can sell at it.
-- The sale function below fills app.authorized_prices (one transaction only) after it has checked each price itself.
create or replace function app.is_listed_price(p_biz uuid, p_branch uuid, p_product uuid, p_price numeric) returns boolean
language sql stable security definer set search_path = public as $$
  select exists (select 1 from app.price_override(p_biz, p_branch, p_product) o
                 where o.selling_price = p_price or (o.wholesale_price is not null and o.wholesale_price = p_price))
      or (p_product::text || '|' || trim_scale(p_price)::text) = any (string_to_array(coalesce(current_setting('app.authorized_prices', true), ''), ','))
$$;

-- The minimum selling price protects against manual discounts. A bundle is checked against it when it is saved, and a
-- warranty repair is free by design, so those two sale paths switch the check off for their own transaction.
do $$
declare d text; n text;
begin
  select pg_get_functiondef('app.create_sale_raw(jsonb)'::regprocedure) into d;
  n := replace(d, 'v_role not in (''owner'', ''manager'')',
                  'v_role not in (''owner'', ''manager'') and coalesce(current_setting(''app.skip_min_price'', true), '''') <> ''1''');
  if n = d then raise exception 'create_sale minimum price patch did not apply'; end if;
  execute n;
end $$;

-- ---------------------------------------------------------------- bundles into lines
create or replace function app.expand_combo_line(p_biz uuid, p_item jsonb, p_bundle uuid) returns jsonb
language plpgsql security definer set search_path = public as $$
declare cb record; n numeric; price numeric; total numeric; manual numeric; a record; v_out jsonb := '[]'::jsonb; acc_m numeric := 0;
        cnt integer; i integer := 0; m numeric; sv numeric; ser jsonb;
begin
  select id, name, selling_price into cb from products
   where id = (p_item->>'product_id')::uuid and business_id = p_biz and product_type = 'combo' and is_active;
  if not found then raise exception 'This bundle is not available.'; end if;
  n := (p_item->>'quantity')::numeric;
  if n is null or n <= 0 or n <> trunc(n) then raise exception 'Bundles are sold in whole numbers.'; end if;
  price := coalesce(nullif(p_item->>'unit_price', '')::numeric, cb.selling_price);
  total := round(n * price, 2);
  manual := least(greatest(coalesce(nullif(p_item->>'discount', '')::numeric, 0), 0), total);
  select count(*) into cnt from app.combo_allocation(p_biz, cb.id, n, total);
  for a in select * from app.combo_allocation(p_biz, cb.id, n, total) loop
    i := i + 1;
    if a.alloc > a.list_gross + 0.005 then
      raise exception 'The price of bundle "%" is above the current prices of its items. Update the bundle.', cb.name;
    end if;
    m := case when i = cnt then manual - acc_m when total > 0 then round(manual * a.alloc / total, 2) else 0 end;
    acc_m := acc_m + m;
    sv := a.list_gross - a.alloc;
    ser := p_item->'component_serials'->(a.component_id::text);
    v_out := v_out || jsonb_build_array(jsonb_build_object('product_id', a.component_id, 'quantity', a.line_qty, 'unit_price', a.list_price,
      'discount', sv + m, 'serials', coalesce(ser, '[]'::jsonb), '_bundle', true, '_bundle_id', p_bundle, '_bundle_name', cb.name,
      '_bundle_qty', n, '_bundle_saving', sv));
  end loop;
  return v_out;
end $$;

-- ---------------------------------------------------------------- one preparation shared by the sale and the POS preview
create or replace function app.prepare_sale(p_biz uuid, p_branch uuid, p_customer uuid, p jsonb, p_manager boolean, p_programs boolean)
returns jsonb language plpgsql security definer set search_path = public as $$
declare
  it record; pr record; o record; r record; v_items jsonb := '[]'::jsonb; v_line jsonb; v_auth text[] := '{}'; v_base numeric; v_qty numeric;
  v_prog jsonb; v_extra jsonb; i integer; v_bundles integer := 0; v_manual boolean := false; v_price numeric; v_codes text[];
  v_pts integer := coalesce(nullif(p->>'redeem_points', '')::integer, 0); v_pd numeric; v_n integer; v_bsave numeric := 0;
begin
  for it in select e.value as j from jsonb_array_elements(p->'items') as e(value) loop
    select id, product_type, selling_price, wholesale_price into pr from products where id = nullif(it.j->>'product_id', '')::uuid and business_id = p_biz;
    if not found then v_items := v_items || jsonb_build_array(it.j); continue; end if;
    v_price := nullif(it.j->>'unit_price', '')::numeric;

    if pr.product_type = 'combo' then
      if not p_programs then raise exception 'A bundle cannot be sold here.'; end if;
      if (v_price is not null and v_price < pr.selling_price) or coalesce(nullif(it.j->>'discount', '')::numeric, 0) > 0 then v_manual := true; end if;
      v_items := v_items || app.expand_combo_line(p_biz, it.j, gen_random_uuid());
      v_bundles := v_bundles + 1;
      continue;
    end if;

    v_line := it.j;
    v_qty := coalesce((it.j->>'quantity')::numeric, 0);
    if p_programs and p_customer is not null and v_qty > 0 then
      select * into o from app.price_override(p_biz, p_branch, pr.id);
      v_base := coalesce(o.selling_price, pr.selling_price);
      select * into r from app.resolve_list_price(p_biz, p_customer, pr.id, v_qty, v_base);
      if found and (v_price is null or v_price = r.price) then
        v_line := v_line || jsonb_build_object('unit_price', r.price, '_list', true, '_list_name', r.list_name);
        v_auth := v_auth || (pr.id::text || '|' || trim_scale(r.price)::text);
        v_price := r.price;
      end if;
    end if;
    if coalesce(nullif(it.j->>'discount', '')::numeric, 0) > 0 then
      -- warranty billing sets app.authorized_discounts: its free parts are the owner's policy, not a cashier discount
      if coalesce(current_setting('app.authorized_discounts', true), '') <> '1' then v_manual := true; end if;
    elsif v_price is not null and v_price < pr.selling_price and v_price is distinct from pr.wholesale_price
          and not app.is_listed_price(p_biz, p_branch, pr.id, v_price) and not ((pr.id::text || '|' || trim_scale(v_price)::text) = any (v_auth)) then
      v_manual := true;
    end if;
    v_items := v_items || jsonb_build_array(v_line);
  end loop;
  if coalesce(nullif(p->>'invoice_discount', '')::numeric, 0) > 0 then v_manual := true; end if;

  if p_programs then
    select coalesce(array_agg(x), '{}') into v_codes from jsonb_array_elements_text(coalesce(p->'coupon_codes', '[]'::jsonb)) x;
    v_prog := app.program_pricing(p_biz, p_branch, p_customer, v_items, v_codes, v_pts, p_manager);
    v_n := jsonb_array_length(v_items);
    for i in 1..v_n loop
      v_line := v_items->(i - 1);
      v_extra := (v_prog->'lines')->(i - 1);
      v_pd := coalesce((v_extra->>'promo_discount')::numeric, 0) + coalesce((v_extra->>'member_discount')::numeric, 0);
      v_bsave := coalesce((v_line->>'_bundle_saving')::numeric, 0);
      v_items := jsonb_set(v_items, array[(i - 1)::text], v_line || jsonb_build_object(
        'discount', coalesce(nullif(v_line->>'discount', '')::numeric, 0) + v_pd, '_program_discount', v_pd + v_bsave));
    end loop;
  else
    v_prog := jsonb_build_object('lines', '[]'::jsonb, 'applications', '[]'::jsonb, 'coupon_notes', '[]'::jsonb, 'membership', null,
                                 'promo_total', 0, 'member_total', 0, 'loyalty', jsonb_build_object('points', 0, 'discount', 0));
  end if;
  return jsonb_build_object('items', v_items, 'program', v_prog, 'authorized', to_jsonb(v_auth), 'manual', v_manual, 'bundles', v_bundles);
end $$;

-- What the POS shows before the sale is saved. Payload: {items, customer_id?, branch_id?, coupon_codes?, redeem_points?, invoice_discount?}
-- Returns the final lines (bundles expanded, discounts added), the program details and any coupon messages, and the total the
-- sale will come to. The total uses the same rounding as create_sale, line by line.
create or replace function public.evaluate_program(p jsonb) returns jsonb
language plpgsql security definer set search_path = public as $$
declare
  v_biz uuid; v_branch uuid; v_cust uuid := nullif(p->>'customer_id', '')::uuid; v_prep jsonb; v_prog jsonb; it record;
  v_sub1 numeric := 0; v_inv numeric; v_n numeric; v_tax numeric := 0; v_net numeric := 0; v_gross numeric := 0; v_load numeric;
  v_nets numeric[] := '{}'; v_rates numeric[] := '{}'; v_i integer;
begin
  v_biz := app.require_perm('sales.create');
  if jsonb_typeof(p->'items') is distinct from 'array' or jsonb_array_length(p->'items') = 0 then raise exception 'Add at least one item to the cart.'; end if;
  v_branch := app.resolve_branch(v_biz, nullif(p->>'branch_id', '')::uuid);
  if v_cust is not null and not exists (select 1 from customers where id = v_cust and business_id = v_biz) then v_cust := null; end if;
  v_prep := app.prepare_sale(v_biz, v_branch, v_cust, p, app.current_role() in ('owner', 'manager'), true);
  v_prog := v_prep->'program';
  v_load := coalesce((v_prog->'loyalty'->>'discount')::numeric, 0);

  for it in select e.value as j from jsonb_array_elements(v_prep->'items') as e(value) loop
    declare pr record; v_g numeric; v_net1 numeric;
    begin
      select selling_price, tax_rate into pr from products where id = (it.j->>'product_id')::uuid and business_id = v_biz;
      if not found then continue; end if;
      v_g := round(coalesce((it.j->>'quantity')::numeric, 0) * coalesce(nullif(it.j->>'unit_price', '')::numeric, pr.selling_price), 2);
      v_net1 := v_g - least(greatest(coalesce(nullif(it.j->>'discount', '')::numeric, 0), 0), v_g);
      v_gross := v_gross + v_g; v_sub1 := v_sub1 + v_net1;
      v_nets := v_nets || v_net1; v_rates := v_rates || pr.tax_rate;
    end;
  end loop;
  v_inv := least(greatest(coalesce(nullif(p->>'invoice_discount', '')::numeric, 0), 0) + v_load, v_sub1);
  for v_i in 1..coalesce(array_length(v_nets, 1), 0) loop
    v_n := case when v_sub1 > 0 then round(v_nets[v_i] * (v_sub1 - v_inv) / v_sub1, 2) else 0 end;
    v_net := v_net + v_n; v_tax := v_tax + round(v_n * v_rates[v_i] / 100, 2);
  end loop;

  return jsonb_build_object('items', v_prep->'items', 'program', v_prog,
    'program_discount', coalesce((v_prog->>'promo_total')::numeric, 0) + coalesce((v_prog->>'member_total')::numeric, 0),
    'loyalty_discount', v_load, 'estimated_net', v_net, 'estimated_tax', v_tax, 'estimated_total', v_net + v_tax, 'gross', v_gross);
end $$;

-- ---------------------------------------------------------------- earn points on a finished sale
create or replace function app.loyalty_earn(p_biz uuid, p_sale uuid) returns integer
language plpgsql security definer set search_path = public as $$
declare s record; ls record; v_mult numeric := 1; v_basis numeric; v_pts integer := 0; v_welcome integer := 0;
begin
  select * into ls from loyalty_settings where business_id = p_biz;
  if not found or not ls.is_enabled or ls.earn_amount is null or ls.earn_points is null then return 0; end if;
  select * into s from sales where id = p_sale;
  if s.customer_id is null or s.total <= 0 then return 0; end if;
  select points_multiplier into v_mult from app.active_plan(p_biz, s.customer_id);
  v_mult := coalesce(v_mult, 1);
  v_basis := case when ls.earn_basis = 'total' then s.total else s.net_amount end;
  v_basis := v_basis * least(s.paid_amount / s.total, 1);
  v_pts := floor(v_basis / ls.earn_amount * ls.earn_points * v_mult)::integer;
  if ls.welcome_bonus_points > 0 and not exists (select 1 from loyalty_ledger where customer_id = s.customer_id and reference = 'welcome') then
    perform app.loyalty_add(p_biz, s.customer_id, 'bonus', ls.welcome_bonus_points, null, 'welcome', 'Welcome bonus');
  end if;
  if v_pts > 0 then perform app.loyalty_add(p_biz, s.customer_id, 'earn', v_pts, p_sale, s.invoice_no, null); end if;
  return v_pts;
end $$;

-- ---------------------------------------------------------------- warranties from a sale
create or replace function app.create_warranties(p_biz uuid, p_sale uuid) returns integer
language plpgsql security definer set search_path = public as $$
declare s record; si record; su record; v_start date; v_n integer := 0; c integer;
begin
  select * into s from sales where id = p_sale and business_id = p_biz;
  if not found or s.status <> 'completed' then return 0; end if;
  v_start := (s.sale_date at time zone app.tz(p_biz))::date;
  for si in select i.id, i.product_id, i.product_name, i.quantity, pr.warranty_months, pr.tracking_type
            from sale_items i join products pr on pr.id = i.product_id where i.sale_id = p_sale and coalesce(pr.warranty_months, 0) > 0 loop
    if si.tracking_type in ('serial', 'imei') then
      for su in select id, serial_no from stock_units where sale_item_id = si.id loop
        insert into warranties(business_id, branch_id, customer_id, sale_id, sale_item_id, product_id, product_name, stock_unit_id, serial_no, quantity, starts_on, ends_on)
        values (p_biz, s.branch_id, s.customer_id, p_sale, si.id, si.product_id, si.product_name, su.id, su.serial_no, 1, v_start,
                (v_start + make_interval(months => si.warranty_months))::date) on conflict do nothing;
        get diagnostics c = row_count; v_n := v_n + c;
      end loop;
    else
      insert into warranties(business_id, branch_id, customer_id, sale_id, sale_item_id, product_id, product_name, quantity, starts_on, ends_on)
      values (p_biz, s.branch_id, s.customer_id, p_sale, si.id, si.product_id, si.product_name, si.quantity, v_start,
              (v_start + make_interval(months => si.warranty_months))::date) on conflict do nothing;
      get diagnostics c = row_count; v_n := v_n + c;
    end if;
  end loop;
  return v_n;
end $$;

-- sales made before Phase 4 get their warranty records too
select app.create_warranties(s.business_id, s.id) from public.sales s where s.status = 'completed';

-- ---------------------------------------------------------------- after the sale
create or replace function app.sale_commit(p_biz uuid, p_sale uuid, p_prep jsonb, p_gifts jsonb, p_programs boolean) returns jsonb
language plpgsql security definer set search_path = public as $$
declare
  s record; it record; g record; a record; v_prog jsonb := p_prep->'program'; v_save numeric := 0; v_applied jsonb := '[]'::jsonb; v_pts integer := 0;
  v_redeem integer := coalesce((v_prog->'loyalty'->>'points')::integer, 0); v_ldisc numeric := coalesce((v_prog->'loyalty'->>'discount')::numeric, 0);
  v_i integer := 0; v_plan uuid; v_bal integer; v_gifts jsonb := '[]'::jsonb;
begin
  select * into s from sales where id = p_sale;
  for it in select e.value as j from jsonb_array_elements(p_prep->'items') as e(value) loop
    v_i := v_i + 1;
    v_save := v_save + coalesce((it.j->>'_program_discount')::numeric, 0);
    if coalesce((it.j->>'_bundle')::boolean, false) or coalesce((it.j->>'_program_discount')::numeric, 0) > 0 then
      update sale_items set bundle_id = nullif(it.j->>'_bundle_id', '')::uuid, bundle_name = it.j->>'_bundle_name',
             bundle_qty = nullif(it.j->>'_bundle_qty', '')::numeric, program_discount = coalesce((it.j->>'_program_discount')::numeric, 0)
      where sale_id = p_sale and line_no = v_i;
    end if;
  end loop;

  if p_programs then
    for a in select e.value as j from jsonb_array_elements(coalesce(v_prog->'applications', '[]'::jsonb)) as e(value) loop
      insert into promotion_applications(business_id, sale_id, promotion_id, coupon_id, customer_id, label, amount)
      values (p_biz, p_sale, (a.j->>'promotion_id')::uuid, nullif(a.j->>'coupon_id', '')::uuid, s.customer_id, a.j->>'label', (a.j->>'amount')::numeric);
      v_applied := v_applied || jsonb_build_array(a.j->>'label');
    end loop;
    v_plan := nullif(v_prog->'membership'->>'plan_id', '')::uuid;
    if s.customer_id is not null then
      if v_redeem > 0 then perform app.loyalty_take(p_biz, s.customer_id, 'redeem', v_redeem, p_sale, s.invoice_no, 'Redeemed at sale'); end if;
      v_pts := app.loyalty_earn(p_biz, p_sale);
      perform app.membership_autoqualify(p_biz, s.customer_id);
    end if;
  end if;
  update sales set program_discount = round(v_save, 2), loyalty_discount = v_ldisc, loyalty_points_earned = v_pts,
                   loyalty_points_redeemed = v_redeem, membership_plan_id = v_plan where id = p_sale;

  for g in select e.value as j from jsonb_array_elements(coalesce(p_gifts, '[]'::jsonb)) as e(value) loop
    perform app.gift_redeem(p_biz, (g.j->>'card_id')::uuid, (g.j->>'amount')::numeric, p_sale, s.invoice_no);
    v_gifts := v_gifts || jsonb_build_array(jsonb_build_object('code', g.j->>'code', 'amount', (g.j->>'amount')::numeric,
                 'balance', (select balance from gift_cards where id = (g.j->>'card_id')::uuid)));
  end loop;

  perform app.create_warranties(p_biz, p_sale);
  v_bal := case when s.customer_id is not null and p_programs then app.loyalty_balance(p_biz, s.customer_id) end;
  return jsonb_build_object('program_discount', round(v_save, 2), 'loyalty_discount', v_ldisc, 'points_earned', v_pts, 'points_redeemed', v_redeem,
                            'points_balance', v_bal, 'offers', v_applied, 'gift_cards', v_gifts);
end $$;

-- ---------------------------------------------------------------- create_sale
alter function public.create_sale(jsonb) set schema app;
alter function app.create_sale(jsonb) rename to create_sale_gate;

-- Extra payload keys (all optional): coupon_codes [text], redeem_points int, payments[].gift_card_code.
create or replace function public.create_sale(p jsonb) returns jsonb
language plpgsql security definer set search_path = public as $$
declare
  v_biz uuid := app.current_business_id(); v_branch uuid; v_cust uuid := nullif(p->>'customer_id', '')::uuid; v_ref uuid := nullif(p->>'client_ref', '')::uuid;
  v_programs boolean := coalesce(current_setting('app.no_programs', true), '') <> '1';
  v_prep jsonb; v_prog jsonb; v_pay jsonb := '[]'::jsonb; v_gifts jsonb := '[]'::jsonb; pay record; v_card uuid; v_amt numeric; v_gift_acct uuid;
  v_load numeric := 0; v_has_disc boolean; v_prev_ovr text; v_prev_gate text; v_prev_auth text; v_prev_min text; v_prev_sys text;
  v_new jsonb; v_res jsonb; v_extra jsonb; v_sale uuid; v_body jsonb; v_inv_disc numeric; v_bundles integer; v_pd numeric;
  v_card_sum jsonb := '{}'::jsonb; v_sys uuid[]; v_key text;
begin
  if v_biz is null or jsonb_typeof(p->'items') is distinct from 'array' or jsonb_array_length(p->'items') = 0 or not app.has_perm('sales.create')
     or (v_ref is not null and exists (select 1 from sales where business_id = v_biz and client_ref = v_ref))
     or (v_cust is not null and not exists (select 1 from customers where id = v_cust and business_id = v_biz)) then
    return app.create_sale_gate(p);
  end if;
  v_branch := app.resolve_branch(v_biz, nullif(p->>'branch_id', '')::uuid);
  v_prep := app.prepare_sale(v_biz, v_branch, v_cust, p, app.current_role() in ('owner', 'manager'), v_programs);
  v_prog := v_prep->'program';

  -- a coupon the cashier typed that cannot be used stops the sale with the reason
  for pay in select e.value as j from jsonb_array_elements(coalesce(v_prog->'coupon_notes', '[]'::jsonb)) as e(value) loop
    if not coalesce((pay.j->>'applied')::boolean, false) and (pay.j->>'reason') not like 'Not applied.%' then
      raise exception 'Coupon %: %', pay.j->>'code', pay.j->>'reason';
    end if;
  end loop;

  -- payments: a gift card is checked now and charged after the sale; no other payment may use the gift card account
  select coalesce(array_agg(id), '{}') into v_sys from payment_accounts where business_id = v_biz and is_system;
  if jsonb_typeof(p->'payments') = 'array' then
    for pay in select e.value as j from jsonb_array_elements(p->'payments') as e(value) loop
      if nullif(pay.j->>'gift_card_code', '') is not null then
        v_amt := round(coalesce((pay.j->>'amount')::numeric, 0), 2);
        continue when v_amt <= 0;
        v_key := upper(trim(pay.j->>'gift_card_code'));
        v_card_sum := jsonb_set(v_card_sum, array[v_key], to_jsonb(coalesce((v_card_sum->>v_key)::numeric, 0) + v_amt));
        v_card := app.gift_check(v_biz, v_key, (v_card_sum->>v_key)::numeric);
        v_gift_acct := app.gift_account(v_biz);
        v_pay := v_pay || jsonb_build_array(jsonb_build_object('account_id', v_gift_acct, 'amount', v_amt, 'reference', v_key));
        v_gifts := v_gifts || jsonb_build_array(jsonb_build_object('card_id', v_card, 'code', v_key, 'amount', v_amt));
      else
        if nullif(pay.j->>'account_id', '')::uuid = any (v_sys) then raise exception 'Payment method not found.'; end if;
        v_pay := v_pay || jsonb_build_array(pay.j);
      end if;
    end loop;
  end if;

  v_pd := coalesce((v_prog->>'promo_total')::numeric, 0) + coalesce((v_prog->>'member_total')::numeric, 0);
  v_load := coalesce((v_prog->'loyalty'->>'discount')::numeric, 0);
  v_bundles := coalesce((v_prep->>'bundles')::integer, 0);
  v_has_disc := v_pd + v_load > 0 or v_bundles > 0 or coalesce(current_setting('app.authorized_discounts', true), '') = '1' or exists (
    select 1 from jsonb_array_elements(v_prep->'items') e where coalesce((e.value->>'_program_discount')::numeric, 0) > 0);

  v_inv_disc := greatest(coalesce(nullif(p->>'invoice_discount', '')::numeric, 0), 0) + v_load;
  v_body := p || jsonb_build_object('items', v_prep->'items', 'payments', v_pay, 'invoice_discount', v_inv_disc);

  v_prev_ovr := coalesce(current_setting('app.perm_override', true), ''); v_prev_gate := coalesce(current_setting('app.gate_inner', true), '');
  v_prev_auth := coalesce(current_setting('app.authorized_prices', true), ''); v_prev_min := coalesce(current_setting('app.skip_min_price', true), '');
  v_prev_sys := coalesce(current_setting('app.allow_system_account', true), '');
  -- Program discounts are pre-authorised by the owner, so they pass the discount right and the approval rule. Only when
  -- the cashier typed no discount of their own: otherwise the Phase 3 gate and the discount right decide, as before.
  if v_has_disc and not coalesce((v_prep->>'manual')::boolean, false) then
    if not app.has_perm('sales.discount') then perform set_config('app.perm_override', 'sales.discount', true); end if;
    perform set_config('app.gate_inner', 'sale_discount', true);
  end if;
  if v_bundles > 0 or coalesce(current_setting('app.authorized_discounts', true), '') = '1' then perform set_config('app.skip_min_price', '1', true); end if;
  perform set_config('app.authorized_prices', array_to_string(array(select jsonb_array_elements_text(v_prep->'authorized')), ','), true);
  if jsonb_array_length(v_gifts) > 0 then perform set_config('app.allow_system_account', '1', true); end if;

  v_res := app.create_sale_gate(v_body);

  perform set_config('app.perm_override', v_prev_ovr, true); perform set_config('app.gate_inner', v_prev_gate, true);
  perform set_config('app.authorized_prices', v_prev_auth, true); perform set_config('app.skip_min_price', v_prev_min, true);
  perform set_config('app.allow_system_account', v_prev_sys, true);

  v_sale := (v_res->>'id')::uuid;
  v_extra := app.sale_commit(v_biz, v_sale, v_prep, v_gifts, v_programs);
  return v_res || v_extra;
end $$;

-- ---------------------------------------------------------------- void_sale
alter function public.void_sale(uuid, text, uuid) set schema app;
alter function app.void_sale(uuid, text, uuid) rename to void_sale_gate;

create or replace function app.sale_void_programs(p_sale uuid) returns void
language plpgsql security definer set search_path = public as $$
declare s record; v_earned integer; v_rev integer; g record; v_new numeric;
begin
  select * into s from sales where id = p_sale;
  update promotion_applications set status = 'reversed' where sale_id = p_sale and status = 'applied';
  if s.customer_id is not null then
    select coalesce(sum(points), 0) into v_earned from loyalty_ledger where sale_id = p_sale and entry_type = 'earn';
    select coalesce(-sum(points), 0) into v_rev from loyalty_ledger where sale_id = p_sale and entry_type = 'reverse_earn';
    if v_earned - v_rev > 0 then perform app.loyalty_take(s.business_id, s.customer_id, 'reverse_earn', v_earned - v_rev, p_sale, s.invoice_no, 'Sale voided'); end if;
    if s.loyalty_points_redeemed > 0 and not exists (select 1 from loyalty_ledger where sale_id = p_sale and entry_type = 'reverse_redeem') then
      perform app.loyalty_add(s.business_id, s.customer_id, 'reverse_redeem', s.loyalty_points_redeemed, p_sale, s.invoice_no, 'Sale voided');
    end if;
  end if;
  for g in select card_id, -sum(amount) as amt from gift_card_txns where sale_id = p_sale and txn_type in ('redeem', 'refund') group by card_id having -sum(amount) > 0 loop
    update gift_cards set balance = balance + g.amt, status = case when status = 'used' then 'active' else status end where id = g.card_id returning balance into v_new;
    insert into gift_card_txns(business_id, card_id, txn_type, amount, balance_after, sale_id, note, created_by)
    values (s.business_id, g.card_id, 'refund', g.amt, v_new, p_sale, 'Void ' || s.invoice_no, auth.uid());
  end loop;
  update warranties set status = 'void' where sale_id = p_sale and status = 'active';
  update customer_memberships set status = 'cancelled', ended_reason = 'Fee invoice voided' where fee_sale_id = p_sale and status = 'active';
end $$;

create or replace function public.void_sale(p_sale uuid, p_reason text, p_approval uuid default null) returns void
language plpgsql security definer set search_path = public as $$
begin
  perform app.void_sale_gate(p_sale, p_reason, p_approval);
  perform app.sale_void_programs(p_sale);
end $$;

-- ---------------------------------------------------------------- create_sales_return
alter function public.create_sales_return(jsonb) set schema app;
alter function app.create_sales_return(jsonb) rename to create_sales_return_gate;

create or replace function app.sale_return_programs(p_sale uuid) returns void
language plpgsql security definer set search_path = public as $$
declare s record; v_target integer; v_rev integer;
begin
  select * into s from sales where id = p_sale;
  if s.customer_id is not null and s.loyalty_points_earned > 0 and s.total > 0 then
    v_target := floor(s.loyalty_points_earned * least(s.returned_amount / s.total, 1))::integer;
    select coalesce(-sum(points), 0) into v_rev from loyalty_ledger where sale_id = p_sale and entry_type = 'reverse_earn';
    if v_target - v_rev > 0 then perform app.loyalty_take(s.business_id, s.customer_id, 'reverse_earn', v_target - v_rev, p_sale, s.invoice_no, 'Return'); end if;
  end if;
  update warranties w set status = 'void'
  where w.sale_id = p_sale and w.status = 'active'
    and (exists (select 1 from sale_items si where si.id = w.sale_item_id and si.returned_quantity >= si.quantity)
         or (w.stock_unit_id is not null and exists (select 1 from stock_units su where su.id = w.stock_unit_id and su.sale_id is distinct from p_sale)));
end $$;

-- A sale paid in part with a gift card cannot be refunded in cash: that would turn card value into cash.
create or replace function public.create_sales_return(p jsonb) returns jsonb
language plpgsql security definer set search_path = public as $$
declare v_biz uuid := app.current_business_id(); v_sale uuid := nullif(p->>'sale_id', '')::uuid; v_mode text := coalesce(nullif(p->>'refund_mode', ''), 'cash'); v_res jsonb;
begin
  if v_biz is not null and v_sale is not null and v_mode = 'cash' and exists (
       select 1 from sale_payments sp join payment_accounts a on a.id = sp.account_id
       where sp.sale_id = v_sale and sp.business_id = v_biz and a.system_kind = 'gift_card') then
    raise exception 'This sale was paid with a gift card. Return the value as customer credit instead of cash.';
  end if;
  v_res := app.create_sales_return_gate(p);
  if v_sale is not null then perform app.sale_return_programs(v_sale); end if;
  return v_res;
end $$;

-- ---------------------------------------------------------------- daily upkeep: expiry, birthdays, memberships
create or replace function app.daily_programs(p_biz uuid) returns jsonb
language plpgsql security definer set search_path = public as $$
declare c record; ls record; v_today date := app.today(p_biz); v_exp integer := 0; v_bd integer := 0; v_mem integer;
begin
  for c in select distinct customer_id from loyalty_ledger where business_id = p_biz and remaining > 0 and expires_on < v_today loop
    perform app.loyalty_expire(p_biz, c.customer_id); v_exp := v_exp + 1;
  end loop;
  select * into ls from loyalty_settings where business_id = p_biz;
  if found and ls.is_enabled and ls.birthday_bonus_points > 0 then
    for c in select id from customers where business_id = p_biz and is_active and birth_date is not null
               and to_char(birth_date, 'MM-DD') = to_char(v_today, 'MM-DD')
               and not exists (select 1 from loyalty_ledger l where l.customer_id = customers.id and l.reference = 'birthday:' || extract(year from v_today)::text) loop
      perform app.loyalty_add(p_biz, c.id, 'bonus', ls.birthday_bonus_points, null, 'birthday:' || extract(year from v_today)::text, 'Birthday bonus');
      v_bd := v_bd + 1;
    end loop;
  end if;
  update customer_memberships set status = 'expired' where business_id = p_biz and status = 'active' and ends_on < v_today;
  get diagnostics v_mem = row_count;
  return jsonb_build_object('customers_expired', v_exp, 'birthday_bonuses', v_bd, 'memberships_expired', v_mem);
end $$;

create or replace function public.run_daily_programs() returns jsonb
language plpgsql security definer set search_path = public as $$
declare v_biz uuid;
begin
  v_biz := app.require_perm('loyalty.manage');
  return app.daily_programs(v_biz);
end $$;

-- for a scheduled job (pg_cron): every business
create or replace function app.daily_programs_all() returns integer
language plpgsql security definer set search_path = public as $$
declare b record; n integer := 0;
begin
  for b in select id from businesses loop perform app.daily_programs(b.id); n := n + 1; end loop;
  return n;
end $$;
