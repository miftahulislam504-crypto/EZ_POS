-- EZ POS - Phase 4 - 0025: loyalty points, membership, gift cards, promotions and coupons, and the pricing engine
-- that the sale function and the POS preview share (see 0026 for the sale itself).

-- ================================================================ helpers
create or replace function app.service_product(p_biz uuid, p_key text, p_name text) returns uuid
language plpgsql security definer set search_path = public as $$
declare v_id uuid;
begin
  select id into v_id from products where business_id = p_biz and sku = p_key;
  if v_id is null then
    insert into products(business_id, name, sku, product_type, track_stock, selling_price, tax_rate, is_active)
    values (p_biz, p_name, p_key, 'service', false, 0, 0, true) returning id into v_id;
  end if;
  return v_id;
end $$;

create or replace function app.cat_in(p_cat uuid, p_target uuid) returns boolean
language plpgsql stable security definer set search_path = public as $$
declare c uuid := p_cat; i integer := 0;
begin
  while c is not null and i < 6 loop
    if c = p_target then return true; end if;
    select parent_id into c from categories where id = c;
    i := i + 1;
  end loop;
  return false;
end $$;

-- ================================================================ loyalty
create or replace function public.save_loyalty_settings(p jsonb) returns void
language plpgsql security definer set search_path = public as $$
declare v_biz uuid; v_on boolean := coalesce((p->>'is_enabled')::boolean, false);
        v_ea numeric := nullif(p->>'earn_amount', '')::numeric; v_ep numeric := nullif(p->>'earn_points', '')::numeric;
        v_rv numeric := nullif(p->>'redeem_value', '')::numeric; v_basis text := coalesce(nullif(p->>'earn_basis', ''), 'net');
        v_max numeric := coalesce(nullif(p->>'max_redeem_percent', '')::numeric, 100);
begin
  v_biz := app.require_perm('loyalty.manage');
  if v_basis not in ('net', 'total') then raise exception 'Unknown earning basis.'; end if;
  if v_on and (v_ea is null or v_ep is null or v_rv is null) then
    raise exception 'Enter how many points are earned per amount spent and what a point is worth before switching the program on.';
  end if;
  if v_max <= 0 or v_max > 100 then raise exception 'The redeem limit must be between 1 and 100 percent.'; end if;
  insert into loyalty_settings(business_id, is_enabled, earn_amount, earn_points, earn_basis, redeem_value, min_redeem_points,
                               max_redeem_percent, expiry_months, welcome_bonus_points, birthday_bonus_points, updated_at)
  values (v_biz, v_on, v_ea, v_ep, v_basis, v_rv, coalesce((p->>'min_redeem_points')::integer, 0), v_max,
          nullif(p->>'expiry_months', '')::integer, coalesce((p->>'welcome_bonus_points')::integer, 0),
          coalesce((p->>'birthday_bonus_points')::integer, 0), now())
  on conflict (business_id) do update set is_enabled = excluded.is_enabled, earn_amount = excluded.earn_amount,
    earn_points = excluded.earn_points, earn_basis = excluded.earn_basis, redeem_value = excluded.redeem_value,
    min_redeem_points = excluded.min_redeem_points, max_redeem_percent = excluded.max_redeem_percent,
    expiry_months = excluded.expiry_months, welcome_bonus_points = excluded.welcome_bonus_points,
    birthday_bonus_points = excluded.birthday_bonus_points, updated_at = now();
  perform app.log(v_biz, 'loyalty.settings', 'loyalty', null, p);
end $$;

-- Points past their expiry date are removed the first time the balance is read or used.
create or replace function app.loyalty_expire(p_biz uuid, p_customer uuid) returns void
language plpgsql security definer set search_path = public as $$
declare l record; v_today date := app.today(p_biz);
begin
  for l in select id, remaining from loyalty_ledger
           where business_id = p_biz and customer_id = p_customer and remaining > 0 and expires_on is not null and expires_on < v_today
           order by created_at for update
  loop
    update loyalty_ledger set remaining = 0 where id = l.id;
    insert into loyalty_ledger(business_id, customer_id, entry_type, points, reference, note)
    values (p_biz, p_customer, 'expire', -l.remaining, 'lot:' || l.id, 'Points expired');
  end loop;
end $$;

create or replace function app.loyalty_balance(p_biz uuid, p_customer uuid) returns integer
language plpgsql security definer set search_path = public as $$
begin
  perform app.loyalty_expire(p_biz, p_customer);
  return coalesce((select sum(points) from loyalty_ledger where business_id = p_biz and customer_id = p_customer), 0)::integer;
end $$;

create or replace function app.loyalty_add(p_biz uuid, p_customer uuid, p_type text, p_points integer, p_sale uuid, p_ref text, p_note text)
returns void language plpgsql security definer set search_path = public as $$
declare v_months integer; v_exp date;
begin
  if p_points = 0 then return; end if;
  if p_points > 0 then
    select expiry_months into v_months from loyalty_settings where business_id = p_biz;
    v_exp := case when v_months is not null then (app.today(p_biz) + make_interval(months => v_months))::date end;
  end if;
  insert into loyalty_ledger(business_id, customer_id, entry_type, points, remaining, expires_on, sale_id, reference, note, created_by)
  values (p_biz, p_customer, p_type, p_points, greatest(p_points, 0), v_exp, p_sale, p_ref, p_note, auth.uid());
end $$;

-- Take points off the oldest lots first. A negative entry is always written; lots only shrink as far as they go.
create or replace function app.loyalty_take(p_biz uuid, p_customer uuid, p_type text, p_points integer, p_sale uuid, p_ref text, p_note text)
returns void language plpgsql security definer set search_path = public as $$
declare l record; v_left integer := p_points; v_use integer;
begin
  if p_points <= 0 then return; end if;
  for l in select id, remaining from loyalty_ledger
           where business_id = p_biz and customer_id = p_customer and remaining > 0
           order by expires_on nulls last, created_at for update
  loop
    exit when v_left <= 0;
    v_use := least(l.remaining, v_left);
    update loyalty_ledger set remaining = remaining - v_use where id = l.id;
    v_left := v_left - v_use;
  end loop;
  insert into loyalty_ledger(business_id, customer_id, entry_type, points, sale_id, reference, note, created_by)
  values (p_biz, p_customer, p_type, -p_points, p_sale, p_ref, p_note, auth.uid());
end $$;

create or replace function public.adjust_loyalty_points(p_customer uuid, p_points integer, p_reason text) returns integer
language plpgsql security definer set search_path = public as $$
declare v_biz uuid; v_bal integer;
begin
  v_biz := app.require_perm('loyalty.manage');
  if p_points is null or p_points = 0 then raise exception 'Enter the number of points to add or remove.'; end if;
  if nullif(trim(coalesce(p_reason, '')), '') is null then raise exception 'A reason is required to change points.'; end if;
  if not exists (select 1 from customers where id = p_customer and business_id = v_biz) then raise exception 'Customer not found.'; end if;
  v_bal := app.loyalty_balance(v_biz, p_customer);
  if p_points < 0 and v_bal < -p_points then raise exception 'The customer only has % points.', v_bal; end if;
  if p_points > 0 then perform app.loyalty_add(v_biz, p_customer, 'adjust', p_points, null, 'adjust', trim(p_reason));
  else perform app.loyalty_take(v_biz, p_customer, 'adjust', -p_points, null, 'adjust', trim(p_reason)); end if;
  perform app.log(v_biz, 'loyalty.adjust', 'customer', p_customer, jsonb_build_object('points', p_points, 'reason', p_reason));
  return app.loyalty_balance(v_biz, p_customer);
end $$;

-- Balance, what it is worth, points about to expire, the last entries and the customer's membership.
create or replace function public.loyalty_summary(p_customer uuid) returns jsonb
language plpgsql security definer set search_path = public as $$
declare v_biz uuid; ls record; v_bal integer; v_plan jsonb;
begin
  v_biz := app.current_business_id();
  if v_biz is null or not (app.has_perm('loyalty.view') or app.has_perm('sales.create')) then raise exception 'You do not have permission for this action (loyalty.view).'; end if;
  if not exists (select 1 from customers where id = p_customer and business_id = v_biz) then raise exception 'Customer not found.'; end if;
  select * into ls from loyalty_settings where business_id = v_biz;
  v_bal := app.loyalty_balance(v_biz, p_customer);
  select jsonb_build_object('plan_id', pl.id, 'name', pl.name, 'discount_percent', pl.discount_percent, 'points_multiplier', pl.points_multiplier,
                            'ends_on', m.ends_on, 'color', pl.color)
    into v_plan from customer_memberships m join membership_plans pl on pl.id = m.plan_id
   where m.customer_id = p_customer and m.status = 'active' and (m.ends_on is null or m.ends_on >= app.today(v_biz));
  return jsonb_build_object(
    'enabled', coalesce(ls.is_enabled, false), 'balance', v_bal,
    'value', case when ls.redeem_value is not null then round(v_bal * ls.redeem_value, 2) end,
    'redeem_value', ls.redeem_value, 'min_redeem_points', coalesce(ls.min_redeem_points, 0),
    'max_redeem_percent', coalesce(ls.max_redeem_percent, 100), 'membership', v_plan,
    'expiring', coalesce((select jsonb_agg(jsonb_build_object('points', x.pts, 'expires_on', x.expires_on) order by x.expires_on)
        from (select expires_on, sum(remaining) as pts from loyalty_ledger
              where customer_id = p_customer and remaining > 0 and expires_on is not null group by expires_on order by expires_on limit 3) x), '[]'::jsonb));
end $$;

-- Points issued, spent and expired in a period, what is still owed to customers, and the biggest balances.
create or replace function public.loyalty_report(p_from date, p_to date) returns jsonb
language plpgsql stable security definer set search_path = public as $$
declare v_biz uuid; v_tz text; ls record;
begin
  v_biz := app.require_perm('loyalty.view');
  v_tz := app.tz(v_biz);
  select * into ls from loyalty_settings where business_id = v_biz;
  return jsonb_build_object(
    'issued', coalesce((select sum(points) from loyalty_ledger where business_id = v_biz and points > 0 and entry_type in ('earn', 'bonus', 'adjust')
                         and (created_at at time zone v_tz)::date between p_from and p_to), 0),
    'redeemed', coalesce((select -sum(points) from loyalty_ledger where business_id = v_biz and entry_type = 'redeem'
                           and (created_at at time zone v_tz)::date between p_from and p_to), 0),
    'expired', coalesce((select -sum(points) from loyalty_ledger where business_id = v_biz and entry_type = 'expire'
                          and (created_at at time zone v_tz)::date between p_from and p_to), 0),
    'outstanding_points', coalesce((select sum(points) from loyalty_ledger where business_id = v_biz), 0),
    'outstanding_value', case when ls.redeem_value is not null then round(coalesce((select sum(points) from loyalty_ledger where business_id = v_biz), 0) * ls.redeem_value, 2) end,
    'members_with_points', (select count(*) from (select customer_id from loyalty_ledger where business_id = v_biz group by customer_id having sum(points) > 0) z),
    'top_balances', coalesce((select jsonb_agg(row_to_json(t)::jsonb order by t.points desc)
        from (select c.id as customer_id, c.name, c.phone, sum(l.points) as points from loyalty_ledger l join customers c on c.id = l.customer_id
              where l.business_id = v_biz group by c.id, c.name, c.phone having sum(l.points) > 0 order by sum(l.points) desc limit 10) t), '[]'::jsonb));
end $$;

-- ================================================================ membership
create or replace function public.save_membership_plan(p jsonb) returns uuid
language plpgsql security definer set search_path = public as $$
declare v_biz uuid; v_id uuid := nullif(p->>'id', '')::uuid; v_name text := nullif(trim(coalesce(p->>'name', '')), '');
        v_disc numeric := coalesce((p->>'discount_percent')::numeric, 0); v_mult numeric := coalesce((p->>'points_multiplier')::numeric, 1);
begin
  v_biz := app.require_perm('membership.manage');
  if v_name is null then raise exception 'Enter a name for the plan.'; end if;
  if v_disc < 0 or v_disc >= 100 then raise exception 'The discount must be between 0 and 100 percent.'; end if;
  if v_mult < 0 then raise exception 'The points multiplier cannot be negative.'; end if;
  if coalesce((p->>'fee')::numeric, 0) < 0 then raise exception 'The fee cannot be negative.'; end if;
  if v_id is null then
    insert into membership_plans(business_id, name, description, fee, duration_months, discount_percent, points_multiplier,
                                 auto_spend_threshold, benefits, color, rank, is_active)
    values (v_biz, v_name, nullif(p->>'description', ''), coalesce((p->>'fee')::numeric, 0), nullif(p->>'duration_months', '')::integer,
            v_disc, v_mult, nullif(p->>'auto_spend_threshold', '')::numeric, nullif(p->>'benefits', ''), nullif(p->>'color', ''),
            coalesce((p->>'rank')::integer, 1), coalesce((p->>'is_active')::boolean, true)) returning id into v_id;
  else
    update membership_plans set name = v_name, description = nullif(p->>'description', ''), fee = coalesce((p->>'fee')::numeric, 0),
           duration_months = nullif(p->>'duration_months', '')::integer, discount_percent = v_disc, points_multiplier = v_mult,
           auto_spend_threshold = nullif(p->>'auto_spend_threshold', '')::numeric, benefits = nullif(p->>'benefits', ''),
           color = nullif(p->>'color', ''), rank = coalesce((p->>'rank')::integer, rank), is_active = coalesce((p->>'is_active')::boolean, is_active)
    where id = v_id and business_id = v_biz;
    if not found then raise exception 'Plan not found.'; end if;
  end if;
  perform app.log(v_biz, 'membership.plan', 'membership_plan', v_id, jsonb_build_object('name', v_name));
  return v_id;
end $$;

-- The plan a customer is on today, or no row.
create or replace function app.active_plan(p_biz uuid, p_customer uuid)
returns table(membership_id uuid, plan_id uuid, name text, discount_percent numeric, points_multiplier numeric, rank integer)
language sql stable security definer set search_path = public as $$
  select m.id, pl.id, pl.name, pl.discount_percent, pl.points_multiplier, pl.rank
  from customer_memberships m join membership_plans pl on pl.id = m.plan_id
  where m.business_id = p_biz and m.customer_id = p_customer and m.status = 'active' and pl.is_active
    and (m.ends_on is null or m.ends_on >= app.today(p_biz))
$$;

-- Payload: {customer_id, plan_id, starts_on?, note?, branch_id?, payments?: [{account_id, amount, reference?}]}
-- A plan with a fee is sold through create_sale (a membership fee service item), so the fee shows on an invoice and in the
-- sales and profit reports like any other sale. A fee sale earns no points and gets no discount.
create or replace function public.enroll_membership(p jsonb) returns jsonb
language plpgsql security definer set search_path = public as $$
declare v_biz uuid; v_cust uuid := (p->>'customer_id')::uuid; pl record; v_start date; v_end date; v_sale jsonb; v_sid uuid; v_id uuid; v_src text;
begin
  v_biz := app.require_perm('membership.manage');
  select * into pl from membership_plans where id = (p->>'plan_id')::uuid and business_id = v_biz and is_active;
  if not found then raise exception 'Plan not found.'; end if;
  if not exists (select 1 from customers where id = v_cust and business_id = v_biz) then raise exception 'Customer not found.'; end if;
  v_start := coalesce(nullif(p->>'starts_on', '')::date, app.today(v_biz));
  v_end := case when pl.duration_months is not null then (v_start + make_interval(months => pl.duration_months))::date end;

  if pl.fee > 0 then
    perform set_config('app.no_programs', '1', true);
    v_sale := public.create_sale(jsonb_build_object('customer_id', v_cust, 'branch_id', p->'branch_id',
      'note', 'Membership fee: ' || pl.name, 'payments', coalesce(p->'payments', '[]'::jsonb),
      'items', jsonb_build_array(jsonb_build_object('product_id', app.service_product(v_biz, 'MEMBERSHIP-FEE', 'Membership fee'),
                                                    'quantity', 1, 'unit_price', pl.fee))));
    perform set_config('app.no_programs', '', true);
    v_sid := (v_sale->>'id')::uuid;
  end if;

  update customer_memberships set status = 'replaced', ended_reason = 'Changed to ' || pl.name
  where customer_id = v_cust and status = 'active';
  v_src := case when pl.fee > 0 then 'purchase' else 'manual' end;
  insert into customer_memberships(business_id, customer_id, plan_id, status, source, starts_on, ends_on, fee_paid, fee_sale_id, note, created_by)
  values (v_biz, v_cust, pl.id, 'active', v_src, v_start, v_end, pl.fee, v_sid, nullif(p->>'note', ''), auth.uid()) returning id into v_id;
  perform app.log(v_biz, 'membership.enroll', 'customer', v_cust, jsonb_build_object('plan', pl.name, 'fee', pl.fee, 'ends_on', v_end));
  return jsonb_build_object('id', v_id, 'plan', pl.name, 'ends_on', v_end, 'fee', pl.fee, 'invoice_no', v_sale->>'invoice_no', 'sale_id', v_sid);
end $$;

create or replace function public.cancel_membership(p_membership uuid, p_reason text) returns void
language plpgsql security definer set search_path = public as $$
declare v_biz uuid; m record;
begin
  v_biz := app.require_perm('membership.manage');
  if nullif(trim(coalesce(p_reason, '')), '') is null then raise exception 'A reason is required.'; end if;
  update customer_memberships set status = 'cancelled', ended_reason = trim(p_reason)
  where id = p_membership and business_id = v_biz and status = 'active' returning * into m;
  if not found then raise exception 'Active membership not found.'; end if;
  perform app.log(v_biz, 'membership.cancel', 'customer', m.customer_id, jsonb_build_object('reason', p_reason));
end $$;

-- A customer whose spend over the last 12 months reaches a plan's threshold is enrolled in the best plan they qualify
-- for, if that is better than what they have. Automatic enrolment never charges a fee.
create or replace function app.membership_autoqualify(p_biz uuid, p_customer uuid) returns void
language plpgsql security definer set search_path = public as $$
declare v_spend numeric; pl record; cur integer; v_today date := app.today(p_biz);
begin
  if not exists (select 1 from membership_plans where business_id = p_biz and is_active and auto_spend_threshold is not null) then return; end if;
  select coalesce(sum(total - returned_amount), 0) into v_spend from sales
   where business_id = p_biz and customer_id = p_customer and status = 'completed' and sale_date >= now() - interval '12 months'
     and not exists (select 1 from customer_memberships fm where fm.fee_sale_id = sales.id);
  select coalesce(max(rank), 0) into cur from app.active_plan(p_biz, p_customer);
  select * into pl from membership_plans
   where business_id = p_biz and is_active and auto_spend_threshold is not null and auto_spend_threshold <= v_spend and rank > cur
   order by rank desc limit 1;
  if not found then return; end if;
  update customer_memberships set status = 'replaced', ended_reason = 'Upgraded to ' || pl.name where customer_id = p_customer and status = 'active';
  insert into customer_memberships(business_id, customer_id, plan_id, status, source, starts_on, ends_on, note)
  values (p_biz, p_customer, pl.id, 'active', 'auto', v_today,
          case when pl.duration_months is not null then (v_today + make_interval(months => pl.duration_months))::date end,
          'Reached ' || pl.auto_spend_threshold || ' in 12 months');
  perform app.log(p_biz, 'membership.auto', 'customer', p_customer, jsonb_build_object('plan', pl.name, 'spend', v_spend));
end $$;

create or replace function public.membership_report() returns jsonb
language plpgsql stable security definer set search_path = public as $$
declare v_biz uuid; v_today date;
begin
  v_biz := app.require_perm('membership.manage');
  v_today := app.today(v_biz);
  return jsonb_build_object(
    'plans', coalesce((select jsonb_agg(row_to_json(x)::jsonb order by x.rank desc)
        from (select pl.id, pl.name, pl.rank, pl.fee, pl.discount_percent, pl.points_multiplier,
                     count(m.id) filter (where m.status = 'active' and (m.ends_on is null or m.ends_on >= v_today)) as members,
                     coalesce(sum(m.fee_paid) filter (where m.source = 'purchase'), 0) as fees_collected
              from membership_plans pl left join customer_memberships m on m.plan_id = pl.id
              where pl.business_id = v_biz group by pl.id) x), '[]'::jsonb),
    'expiring', coalesce((select jsonb_agg(jsonb_build_object('membership_id', m.id, 'customer_id', c.id, 'customer', c.name, 'phone', c.phone,
                 'plan', pl.name, 'ends_on', m.ends_on) order by m.ends_on)
        from customer_memberships m join customers c on c.id = m.customer_id join membership_plans pl on pl.id = m.plan_id
        where m.business_id = v_biz and m.status = 'active' and m.ends_on between v_today and v_today + 30), '[]'::jsonb));
end $$;

-- ================================================================ gift cards
-- Money for a gift card is kept apart from sales. Selling a card puts the money into the account the customer paid and
-- takes the same amount out of the system account "Gift card", so the two cancel and nothing is counted as sales.
-- Paying a sale with a card puts the amount into the "Gift card" account. Its balance is therefore the (negative) total
-- still owed to card holders.
create or replace function app.gift_account(p_biz uuid) returns uuid
language plpgsql security definer set search_path = public as $$
declare v_id uuid;
begin
  select id into v_id from payment_accounts where business_id = p_biz and system_kind = 'gift_card';
  if v_id is null then
    insert into payment_accounts(business_id, name, account_type, is_system, system_kind, sort_order)
    values (p_biz, 'Gift card', 'other', true, 'gift_card', 900) returning id into v_id;
  end if;
  return v_id;
end $$;

create or replace function app.gift_code(p_biz uuid) returns text
language plpgsql security definer set search_path = public as $$
declare v text; i integer := 0;
begin
  loop
    v := upper(substr(replace(gen_random_uuid()::text, '-', ''), 1, 12));
    v := 'GC-' || substr(v, 1, 4) || '-' || substr(v, 5, 4) || '-' || substr(v, 9, 4);
    exit when not exists (select 1 from gift_cards where business_id = p_biz and code = v);
    i := i + 1; if i > 20 then raise exception 'Could not create a card code. Try again.'; end if;
  end loop;
  return v;
end $$;

create or replace function app.gift_status(c gift_cards, p_biz uuid) returns text
language sql stable security definer set search_path = public as $$
  select case when c.status = 'active' and c.expires_on is not null and c.expires_on < app.today(p_biz) then 'expired' else c.status end
$$;

-- Payload: {amount, account_id, code?, expires_on?, buyer_customer_id?, recipient_name?, recipient_phone?, message?, note?, branch_id?}
-- Validity: the date given, otherwise the business setting gift_card_validity_months, otherwise no expiry.
create or replace function public.issue_gift_card(p jsonb) returns jsonb
language plpgsql security definer set search_path = public as $$
declare v_biz uuid; v_amt numeric := round(coalesce((p->>'amount')::numeric, 0), 2); v_branch uuid; v_code text; v_id uuid; v_exp date;
        v_acc uuid := nullif(p->>'account_id', '')::uuid; v_months integer; v_no text; v_gift uuid;
begin
  v_biz := app.require_perm('giftcards.sell');
  if v_amt <= 0 then raise exception 'Enter the gift card amount.'; end if;
  perform app.check_account(v_biz, v_acc);
  v_branch := app.resolve_branch(v_biz, nullif(p->>'branch_id', '')::uuid);
  if nullif(p->>'buyer_customer_id', '') is not null and not exists (select 1 from customers where id = (p->>'buyer_customer_id')::uuid and business_id = v_biz) then
    raise exception 'Customer not found.';
  end if;
  v_code := nullif(upper(trim(coalesce(p->>'code', ''))), '');
  if v_code is null then v_code := app.gift_code(v_biz);
  elsif v_code !~ '^[A-Z0-9_-]{4,30}$' then raise exception 'A card code can use letters, numbers, dash and underscore (4 to 30 characters).';
  elsif exists (select 1 from gift_cards where business_id = v_biz and code = v_code) then raise exception 'This card code is already used.'; end if;
  v_exp := nullif(p->>'expires_on', '')::date;
  if v_exp is null then
    select nullif(settings->>'gift_card_validity_months', '')::integer into v_months from businesses where id = v_biz;
    if v_months is not null then v_exp := (app.today(v_biz) + make_interval(months => v_months))::date; end if;
  end if;
  if v_exp is not null and v_exp < app.today(v_biz) then raise exception 'The expiry date is in the past.'; end if;
  v_no := app.doc_no(v_biz, 'gift_card', 'GCR');
  v_gift := app.gift_account(v_biz);
  insert into gift_cards(business_id, branch_id, code, receipt_no, initial_amount, balance, issued_on, expires_on, buyer_customer_id,
                         recipient_name, recipient_phone, message, issue_account_id, note, created_by)
  values (v_biz, v_branch, v_code, v_no, v_amt, v_amt, app.today(v_biz), v_exp, nullif(p->>'buyer_customer_id', '')::uuid,
          nullif(trim(coalesce(p->>'recipient_name', '')), ''), nullif(trim(coalesce(p->>'recipient_phone', '')), ''),
          nullif(p->>'message', ''), v_acc, nullif(p->>'note', ''), auth.uid()) returning id into v_id;
  insert into gift_card_txns(business_id, card_id, txn_type, amount, balance_after, account_id, note, created_by)
  values (v_biz, v_id, 'issue', v_amt, v_amt, v_acc, v_no, auth.uid());
  perform app.acct_txn(v_biz, v_branch, v_acc, 'in', v_amt, 'gift_card_issue', v_id, 'Gift card ' || v_code);
  perform app.acct_txn(v_biz, v_branch, v_gift, 'out', v_amt, 'gift_card_issue', v_id, 'Gift card ' || v_code);
  perform app.log(v_biz, 'giftcard.issue', 'gift_card', v_id, jsonb_build_object('code', v_code, 'amount', v_amt, 'receipt_no', v_no));
  return jsonb_build_object('id', v_id, 'code', v_code, 'receipt_no', v_no, 'amount', v_amt, 'expires_on', v_exp);
end $$;

create or replace function public.topup_gift_card(p_code text, p_amount numeric, p_account uuid) returns jsonb
language plpgsql security definer set search_path = public as $$
declare v_biz uuid; c gift_cards; v_amt numeric := round(coalesce(p_amount, 0), 2); v_gift uuid; v_new numeric;
begin
  v_biz := app.require_perm('giftcards.sell');
  if v_amt <= 0 then raise exception 'Enter the amount to add.'; end if;
  perform app.check_account(v_biz, p_account);
  select * into c from gift_cards where business_id = v_biz and code = upper(trim(coalesce(p_code, ''))) for update;
  if not found then raise exception 'Gift card not found.'; end if;
  if app.gift_status(c, v_biz) <> 'active' then raise exception 'This card is % and cannot be reloaded.', app.gift_status(c, v_biz); end if;
  v_new := c.balance + v_amt;
  update gift_cards set balance = v_new, status = 'active' where id = c.id;
  insert into gift_card_txns(business_id, card_id, txn_type, amount, balance_after, account_id, created_by) values (v_biz, c.id, 'topup', v_amt, v_new, p_account, auth.uid());
  v_gift := app.gift_account(v_biz);
  perform app.acct_txn(v_biz, c.branch_id, p_account, 'in', v_amt, 'gift_card_issue', c.id, 'Reload ' || c.code);
  perform app.acct_txn(v_biz, c.branch_id, v_gift, 'out', v_amt, 'gift_card_issue', c.id, 'Reload ' || c.code);
  perform app.log(v_biz, 'giftcard.topup', 'gift_card', c.id, jsonb_build_object('code', c.code, 'amount', v_amt));
  return jsonb_build_object('code', c.code, 'balance', v_new);
end $$;

create or replace function public.gift_card_lookup(p_code text) returns jsonb
language plpgsql security definer set search_path = public as $$
declare v_biz uuid; c gift_cards;
begin
  v_biz := app.current_business_id();
  if v_biz is null or not (app.has_perm('giftcards.view') or app.has_perm('sales.create')) then raise exception 'You do not have permission for this action (giftcards.view).'; end if;
  select * into c from gift_cards where business_id = v_biz and code = upper(trim(coalesce(p_code, '')));
  if not found then raise exception 'Gift card not found.'; end if;
  return jsonb_build_object('id', c.id, 'code', c.code, 'balance', c.balance, 'initial_amount', c.initial_amount, 'status', app.gift_status(c, v_biz),
                            'expires_on', c.expires_on, 'recipient_name', c.recipient_name);
end $$;

-- A card nobody has used can be cancelled and the money returned from the account it came from.
create or replace function public.void_gift_card(p_card uuid, p_reason text, p_refund_account uuid default null) returns void
language plpgsql security definer set search_path = public as $$
declare v_biz uuid; c gift_cards; v_acc uuid; v_gift uuid;
begin
  v_biz := app.require_perm('giftcards.manage');
  if nullif(trim(coalesce(p_reason, '')), '') is null then raise exception 'A reason is required.'; end if;
  select * into c from gift_cards where id = p_card and business_id = v_biz for update;
  if not found then raise exception 'Gift card not found.'; end if;
  if c.status = 'void' then raise exception 'This card is already void.'; end if;
  if exists (select 1 from gift_card_txns where card_id = c.id and txn_type in ('redeem', 'refund')) or c.balance <> c.initial_amount then
    raise exception 'This card has been used, so it cannot be voided. Write off the balance instead.';
  end if;
  v_acc := coalesce(p_refund_account, c.issue_account_id);
  perform app.check_account(v_biz, v_acc);
  v_gift := app.gift_account(v_biz);
  perform app.acct_txn(v_biz, c.branch_id, v_acc, 'out', c.balance, 'gift_card_void', c.id, 'Void ' || c.code);
  perform app.acct_txn(v_biz, c.branch_id, v_gift, 'in', c.balance, 'gift_card_void', c.id, 'Void ' || c.code);
  insert into gift_card_txns(business_id, card_id, txn_type, amount, balance_after, account_id, note, created_by)
  values (v_biz, c.id, 'void', -c.balance, 0, v_acc, trim(p_reason), auth.uid());
  update gift_cards set balance = 0, status = 'void' where id = c.id;
  perform app.log(v_biz, 'giftcard.void', 'gift_card', c.id, jsonb_build_object('code', c.code, 'reason', p_reason));
end $$;

-- An expired card's unused balance leaves what is owed to card holders. It is not counted as sales income.
create or replace function public.write_off_gift_card(p_card uuid, p_reason text) returns numeric
language plpgsql security definer set search_path = public as $$
declare v_biz uuid; c gift_cards; v_gift uuid; v_amt numeric;
begin
  v_biz := app.require_perm('giftcards.manage');
  if nullif(trim(coalesce(p_reason, '')), '') is null then raise exception 'A reason is required.'; end if;
  select * into c from gift_cards where id = p_card and business_id = v_biz for update;
  if not found then raise exception 'Gift card not found.'; end if;
  if app.gift_status(c, v_biz) <> 'expired' then raise exception 'Only an expired card can be written off.'; end if;
  if c.balance <= 0 then raise exception 'This card has no balance.'; end if;
  v_amt := c.balance;
  v_gift := app.gift_account(v_biz);
  perform app.acct_txn(v_biz, c.branch_id, v_gift, 'in', v_amt, 'gift_card_expire', c.id, 'Expired ' || c.code);
  insert into gift_card_txns(business_id, card_id, txn_type, amount, balance_after, note, created_by) values (v_biz, c.id, 'expire', -v_amt, 0, trim(p_reason), auth.uid());
  update gift_cards set balance = 0, status = 'expired' where id = c.id;
  perform app.log(v_biz, 'giftcard.writeoff', 'gift_card', c.id, jsonb_build_object('code', c.code, 'amount', v_amt, 'reason', p_reason));
  return v_amt;
end $$;

create view public.gift_cards_view with (security_invoker = true) as
select g.*, case when g.status = 'active' and g.expires_on is not null and g.expires_on < current_date then 'expired' else g.status end as effective_status,
       c.name as buyer_name
from public.gift_cards g left join public.customers c on c.id = g.buyer_customer_id;
grant select on public.gift_cards_view to authenticated;

create or replace function public.gift_card_report(p_from date, p_to date) returns jsonb
language plpgsql stable security definer set search_path = public as $$
declare v_biz uuid; v_tz text; v_today date;
begin
  v_biz := app.require_perm('giftcards.view');
  v_tz := app.tz(v_biz); v_today := app.today(v_biz);
  return jsonb_build_object(
    'issued', coalesce((select sum(amount) from gift_card_txns where business_id = v_biz and txn_type in ('issue', 'topup') and (created_at at time zone v_tz)::date between p_from and p_to), 0),
    'redeemed', coalesce((select -sum(amount) from gift_card_txns where business_id = v_biz and txn_type = 'redeem' and (created_at at time zone v_tz)::date between p_from and p_to), 0),
    'refunded_to_cards', coalesce((select sum(amount) from gift_card_txns where business_id = v_biz and txn_type = 'refund' and (created_at at time zone v_tz)::date between p_from and p_to), 0),
    'written_off', coalesce((select -sum(amount) from gift_card_txns where business_id = v_biz and txn_type = 'expire' and (created_at at time zone v_tz)::date between p_from and p_to), 0),
    'outstanding', coalesce((select sum(balance) from gift_cards where business_id = v_biz and status = 'active' and (expires_on is null or expires_on >= v_today)), 0),
    'expired_unclaimed', coalesce((select sum(balance) from gift_cards where business_id = v_biz and status = 'active' and expires_on < v_today), 0),
    'active_cards', (select count(*) from gift_cards where business_id = v_biz and status = 'active' and balance > 0 and (expires_on is null or expires_on >= v_today)));
end $$;

-- Used by the sale function. Checks a card can pay an amount, and takes it.
create or replace function app.gift_check(p_biz uuid, p_code text, p_amount numeric) returns uuid
language plpgsql security definer set search_path = public as $$
declare c gift_cards;
begin
  select * into c from gift_cards where business_id = p_biz and code = upper(trim(coalesce(p_code, ''))) for update;
  if not found then raise exception 'Gift card % not found.', coalesce(p_code, ''); end if;
  if app.gift_status(c, p_biz) <> 'active' then raise exception 'Gift card % is %.', c.code, app.gift_status(c, p_biz); end if;
  if p_amount > c.balance + 0.004 then raise exception 'Gift card % has only % left.', c.code, c.balance; end if;
  return c.id;
end $$;

create or replace function app.gift_redeem(p_biz uuid, p_card uuid, p_amount numeric, p_sale uuid, p_note text) returns void
language plpgsql security definer set search_path = public as $$
declare v_new numeric;
begin
  update gift_cards set balance = balance - p_amount, status = case when balance - p_amount <= 0.004 then 'used' else status end
  where id = p_card and business_id = p_biz returning balance into v_new;
  insert into gift_card_txns(business_id, card_id, txn_type, amount, balance_after, sale_id, note, created_by)
  values (p_biz, p_card, 'redeem', -p_amount, v_new, p_sale, p_note, auth.uid());
end $$;

-- ================================================================ promotions and coupons
-- Payload: {id?, name, description?, kind: percent|amount|buy_get, trigger: auto|coupon, percent_off?, amount_off?, buy_qty?,
--           get_qty?, get_percent?, min_subtotal?, max_discount?, scope: all|products|categories|brands, targets: [{type, id}],
--           customer_groups?, plan_ids?, requires_customer?, branch_id?, weekdays? (1 Monday to 7 Sunday), starts_on?, ends_on?,
--           stackable?, excludes_membership?, usage_limit?, per_customer_limit?, priority?, is_active?}
create or replace function public.save_promotion(p jsonb) returns uuid
language plpgsql security definer set search_path = public as $$
declare
  v_biz uuid; v_id uuid := nullif(p->>'id', '')::uuid; v_name text := nullif(trim(coalesce(p->>'name', '')), ''); v_kind text := p->>'kind';
  v_scope text := coalesce(nullif(p->>'scope', ''), 'all'); v_trig text := coalesce(nullif(p->>'trigger', ''), 'auto'); t record;
  v_groups text[]; v_plans uuid[]; v_days smallint[]; v_from date := nullif(p->>'starts_on', '')::date; v_to date := nullif(p->>'ends_on', '')::date;
begin
  v_biz := app.require_perm('promotions.manage');
  if v_name is null then raise exception 'Enter a name for the promotion.'; end if;
  if v_kind not in ('percent', 'amount', 'buy_get') then raise exception 'Choose what the promotion gives.'; end if;
  if v_trig not in ('auto', 'coupon') then raise exception 'Unknown promotion type.'; end if;
  if v_scope not in ('all', 'products', 'categories', 'brands') then raise exception 'Unknown scope.'; end if;
  if v_kind = 'percent' and coalesce((p->>'percent_off')::numeric, 0) not between 0.01 and 100 then raise exception 'Enter a discount percent between 0 and 100.'; end if;
  if v_kind = 'amount' and coalesce((p->>'amount_off')::numeric, 0) <= 0 then raise exception 'Enter the discount amount.'; end if;
  if v_kind = 'buy_get' and (coalesce((p->>'buy_qty')::numeric, 0) <= 0 or coalesce((p->>'get_qty')::numeric, 0) <= 0
      or coalesce((p->>'get_percent')::numeric, 0) not between 0.01 and 100) then
    raise exception 'Enter how many to buy, how many are discounted and the discount percent.';
  end if;
  if v_scope <> 'all' and (jsonb_typeof(p->'targets') is distinct from 'array' or jsonb_array_length(p->'targets') = 0) then
    raise exception 'Choose the products, categories or brands this promotion covers.';
  end if;
  if v_from is not null and v_to is not null and v_to < v_from then raise exception 'The end date is before the start date.'; end if;
  select coalesce(array_agg(g), '{}') into v_groups from jsonb_array_elements_text(coalesce(p->'customer_groups', '[]'::jsonb)) g;
  select coalesce(array_agg(g::uuid), '{}') into v_plans from jsonb_array_elements_text(coalesce(p->'plan_ids', '[]'::jsonb)) g;
  select coalesce(array_agg(g::smallint), '{}') into v_days from jsonb_array_elements_text(coalesce(p->'weekdays', '[]'::jsonb)) g;
  if exists (select 1 from unnest(v_days) d where d not between 1 and 7) then raise exception 'Weekdays are 1 (Monday) to 7 (Sunday).'; end if;

  if v_id is null then
    insert into promotions(business_id, name, description, kind, trigger, percent_off, amount_off, buy_qty, get_qty, get_percent, min_subtotal,
                           max_discount, scope, customer_groups, plan_ids, requires_customer, branch_id, weekdays, starts_on, ends_on, stackable,
                           excludes_membership, usage_limit, per_customer_limit, priority, is_active, created_by)
    values (v_biz, v_name, nullif(p->>'description', ''), v_kind, v_trig,
            case when v_kind = 'percent' then (p->>'percent_off')::numeric end, case when v_kind = 'amount' then (p->>'amount_off')::numeric end,
            case when v_kind = 'buy_get' then (p->>'buy_qty')::numeric end, case when v_kind = 'buy_get' then (p->>'get_qty')::numeric end,
            case when v_kind = 'buy_get' then (p->>'get_percent')::numeric end, coalesce((p->>'min_subtotal')::numeric, 0),
            nullif(p->>'max_discount', '')::numeric, v_scope, v_groups, v_plans, coalesce((p->>'requires_customer')::boolean, false),
            nullif(p->>'branch_id', '')::uuid, v_days, v_from, v_to, coalesce((p->>'stackable')::boolean, false),
            coalesce((p->>'excludes_membership')::boolean, false), nullif(p->>'usage_limit', '')::integer, nullif(p->>'per_customer_limit', '')::integer,
            coalesce((p->>'priority')::integer, 0), coalesce((p->>'is_active')::boolean, true), auth.uid()) returning id into v_id;
  else
    update promotions set name = v_name, description = nullif(p->>'description', ''), kind = v_kind, trigger = v_trig,
           percent_off = case when v_kind = 'percent' then (p->>'percent_off')::numeric end, amount_off = case when v_kind = 'amount' then (p->>'amount_off')::numeric end,
           buy_qty = case when v_kind = 'buy_get' then (p->>'buy_qty')::numeric end, get_qty = case when v_kind = 'buy_get' then (p->>'get_qty')::numeric end,
           get_percent = case when v_kind = 'buy_get' then (p->>'get_percent')::numeric end, min_subtotal = coalesce((p->>'min_subtotal')::numeric, 0),
           max_discount = nullif(p->>'max_discount', '')::numeric, scope = v_scope, customer_groups = v_groups, plan_ids = v_plans,
           requires_customer = coalesce((p->>'requires_customer')::boolean, false), branch_id = nullif(p->>'branch_id', '')::uuid, weekdays = v_days,
           starts_on = v_from, ends_on = v_to, stackable = coalesce((p->>'stackable')::boolean, false),
           excludes_membership = coalesce((p->>'excludes_membership')::boolean, false), usage_limit = nullif(p->>'usage_limit', '')::integer,
           per_customer_limit = nullif(p->>'per_customer_limit', '')::integer, priority = coalesce((p->>'priority')::integer, 0),
           is_active = coalesce((p->>'is_active')::boolean, is_active)
    where id = v_id and business_id = v_biz;
    if not found then raise exception 'Promotion not found.'; end if;
    delete from promotion_targets where promotion_id = v_id;
  end if;
  if v_scope <> 'all' then
    for t in select e.value as j from jsonb_array_elements(p->'targets') as e(value) loop
      if t.j->>'type' not in ('product', 'category', 'brand') then raise exception 'Unknown target type.'; end if;
      insert into promotion_targets(promotion_id, target_type, target_id, business_id)
      values (v_id, t.j->>'type', (t.j->>'id')::uuid, v_biz) on conflict do nothing;
    end loop;
  end if;
  perform app.log(v_biz, 'promotion.save', 'promotion', v_id, jsonb_build_object('name', v_name, 'kind', v_kind, 'trigger', v_trig));
  return v_id;
exception when check_violation then
  raise exception 'The promotion values are not valid. Check the discount, quantities and dates.';
end $$;

create or replace function public.delete_promotion(p_id uuid) returns void
language plpgsql security definer set search_path = public as $$
declare v_biz uuid; x record;
begin
  v_biz := app.require_perm('promotions.manage');
  if exists (select 1 from promotion_applications where promotion_id = p_id) then
    raise exception 'This promotion has been used on sales. Switch it off instead of deleting it.';
  end if;
  delete from promotions where id = p_id and business_id = v_biz returning * into x;
  if not found then raise exception 'Promotion not found.'; end if;
  perform app.log(v_biz, 'promotion.delete', 'promotion', p_id, jsonb_build_object('name', x.name));
end $$;

-- Payload: {promotion_id, count?, prefix?, code?, usage_limit?, per_customer_limit?, customer_id?, starts_on?, ends_on?, note?}
-- One custom code, or up to 500 random ones with an optional prefix. Returns the codes.
create or replace function public.generate_coupons(p jsonb) returns jsonb
language plpgsql security definer set search_path = public as $$
declare v_biz uuid; pm promotions; v_n integer := coalesce((p->>'count')::integer, 1); v_pre text := upper(coalesce(trim(p->>'prefix'), ''));
        v_code text; v_codes jsonb := '[]'::jsonb; i integer; v_custom text := nullif(upper(trim(coalesce(p->>'code', ''))), ''); v_try integer;
begin
  v_biz := app.require_perm('promotions.manage');
  select * into pm from promotions where id = (p->>'promotion_id')::uuid and business_id = v_biz;
  if not found then raise exception 'Promotion not found.'; end if;
  if pm.trigger <> 'coupon' then raise exception 'Coupons can only be made for a promotion that needs a code.'; end if;
  if v_n < 1 or v_n > 500 then raise exception 'Make between 1 and 500 coupons at a time.'; end if;
  if v_pre !~ '^[A-Z0-9_-]{0,10}$' then raise exception 'The prefix can use letters, numbers, dash and underscore (10 characters at most).'; end if;
  if nullif(p->>'customer_id', '') is not null and not exists (select 1 from customers where id = (p->>'customer_id')::uuid and business_id = v_biz) then
    raise exception 'Customer not found.';
  end if;
  if v_custom is not null then
    if v_custom !~ '^[A-Z0-9_-]{3,24}$' then raise exception 'A coupon code can use letters, numbers, dash and underscore (3 to 24 characters).'; end if;
    v_n := 1;
  end if;
  for i in 1..v_n loop
    v_try := 0;
    loop
      v_code := coalesce(v_custom, v_pre || upper(substr(replace(gen_random_uuid()::text, '-', ''), 1, 8)));
      exit when not exists (select 1 from coupons where business_id = v_biz and code = v_code);
      if v_custom is not null then raise exception 'The code % is already used.', v_custom; end if;
      v_try := v_try + 1; if v_try > 20 then raise exception 'Could not create a unique code. Try again.'; end if;
    end loop;
    insert into coupons(business_id, promotion_id, code, customer_id, usage_limit, per_customer_limit, starts_on, ends_on, note, created_by)
    values (v_biz, pm.id, v_code, nullif(p->>'customer_id', '')::uuid, nullif(p->>'usage_limit', '')::integer,
            nullif(p->>'per_customer_limit', '')::integer, nullif(p->>'starts_on', '')::date, nullif(p->>'ends_on', '')::date,
            nullif(p->>'note', ''), auth.uid());
    v_codes := v_codes || to_jsonb(v_code);
  end loop;
  perform app.log(v_biz, 'coupon.generate', 'promotion', pm.id, jsonb_build_object('count', v_n, 'promotion', pm.name));
  return v_codes;
end $$;

create or replace function public.set_coupon_active(p_id uuid, p_active boolean) returns void
language plpgsql security definer set search_path = public as $$
declare v_biz uuid;
begin
  v_biz := app.require_perm('promotions.manage');
  update coupons set is_active = p_active where id = p_id and business_id = v_biz;
  if not found then raise exception 'Coupon not found.'; end if;
  perform app.log(v_biz, 'coupon.toggle', 'coupon', p_id, jsonb_build_object('active', p_active));
end $$;

create view public.promotions_view with (security_invoker = true) as
select pm.*,
       coalesce(a.uses, 0)::integer as uses, coalesce(a.given, 0)::numeric(14,2) as discount_given,
       coalesce(c.coupons, 0)::integer as coupon_count
from public.promotions pm
left join (select promotion_id, count(*) as uses, sum(amount) as given from public.promotion_applications where status = 'applied' group by promotion_id) a on a.promotion_id = pm.id
left join (select promotion_id, count(*) as coupons from public.coupons group by promotion_id) c on c.promotion_id = pm.id;
grant select on public.promotions_view to authenticated;

create view public.coupons_view with (security_invoker = true) as
select cp.*, pm.name as promotion_name, cu.name as customer_name, coalesce(a.uses, 0)::integer as uses
from public.coupons cp join public.promotions pm on pm.id = cp.promotion_id
left join public.customers cu on cu.id = cp.customer_id
left join (select coupon_id, count(*) as uses from public.promotion_applications where status = 'applied' group by coupon_id) a on a.coupon_id = cp.id;
grant select on public.coupons_view to authenticated;

create or replace function public.promotion_report(p_from date, p_to date) returns jsonb
language plpgsql stable security definer set search_path = public as $$
declare v_biz uuid; v_tz text;
begin
  v_biz := app.require_perm('promotions.manage');
  v_tz := app.tz(v_biz);
  return jsonb_build_object(
    'promotions', coalesce((select jsonb_agg(row_to_json(x)::jsonb order by x.discount_given desc)
        from (select pm.id, pm.name, pm.kind, pm.trigger, count(a.id) as uses, coalesce(sum(a.amount), 0) as discount_given,
                     coalesce(sum(s.total), 0) as sales_value
              from promotions pm
              left join promotion_applications a on a.promotion_id = pm.id and a.status = 'applied' and (a.created_at at time zone v_tz)::date between p_from and p_to
              left join sales s on s.id = a.sale_id
              where pm.business_id = v_biz group by pm.id) x), '[]'::jsonb),
    'total_given', coalesce((select sum(amount) from promotion_applications where business_id = v_biz and status = 'applied'
                              and (created_at at time zone v_tz)::date between p_from and p_to), 0),
    'loyalty_discount', coalesce((select sum(loyalty_discount) from sales where business_id = v_biz and status = 'completed'
                                   and (sale_date at time zone v_tz)::date between p_from and p_to), 0),
    'bundle_and_member_discount', coalesce((select sum(program_discount) from sales where business_id = v_biz and status = 'completed'
                                             and (sale_date at time zone v_tz)::date between p_from and p_to), 0));
end $$;

-- ---------------------------------------------------------------- why an offer does not apply today (null means it does)
create or replace function app.promo_block(pm promotions, p_customer uuid, p_group text, p_plan uuid, p_branch uuid, p_today date, p_coupon uuid)
returns text language plpgsql stable security definer set search_path = public as $$
declare cp coupons; v_uses integer; v_cust integer;
begin
  if not pm.is_active then return 'This offer is switched off.'; end if;
  if pm.starts_on is not null and p_today < pm.starts_on then return 'This offer has not started yet.'; end if;
  if pm.ends_on is not null and p_today > pm.ends_on then return 'This offer has ended.'; end if;
  if coalesce(array_length(pm.weekdays, 1), 0) > 0 and not (extract(isodow from p_today)::smallint = any (pm.weekdays)) then return 'This offer is not valid today.'; end if;
  if pm.branch_id is not null and pm.branch_id is distinct from p_branch then return 'This offer is not valid at this location.'; end if;
  if pm.requires_customer and p_customer is null then return 'Select a customer to use this offer.'; end if;
  if coalesce(array_length(pm.customer_groups, 1), 0) > 0 and (p_group is null or not (p_group = any (pm.customer_groups))) then return 'This offer is for a different customer group.'; end if;
  if coalesce(array_length(pm.plan_ids, 1), 0) > 0 and (p_plan is null or not (p_plan = any (pm.plan_ids))) then return 'This offer is for members only.'; end if;
  if pm.usage_limit is not null then
    select count(*) into v_uses from promotion_applications where promotion_id = pm.id and status = 'applied';
    if v_uses >= pm.usage_limit then return 'This offer has reached its usage limit.'; end if;
  end if;
  if pm.per_customer_limit is not null and p_customer is not null then
    select count(*) into v_cust from promotion_applications where promotion_id = pm.id and customer_id = p_customer and status = 'applied';
    if v_cust >= pm.per_customer_limit then return 'This customer has already used this offer the most times allowed.'; end if;
  end if;
  if p_coupon is not null then
    select * into cp from coupons where id = p_coupon;
    if not cp.is_active then return 'This coupon is switched off.'; end if;
    if cp.starts_on is not null and p_today < cp.starts_on then return 'This coupon is not valid yet.'; end if;
    if cp.ends_on is not null and p_today > cp.ends_on then return 'This coupon has expired.'; end if;
    if cp.customer_id is not null and cp.customer_id is distinct from p_customer then return 'This coupon belongs to another customer.'; end if;
    if cp.usage_limit is not null then
      select count(*) into v_uses from promotion_applications where coupon_id = cp.id and status = 'applied';
      if v_uses >= cp.usage_limit then return 'This coupon has already been used.'; end if;
    end if;
    if cp.per_customer_limit is not null and p_customer is not null then
      select count(*) into v_cust from promotion_applications where coupon_id = cp.id and customer_id = p_customer and status = 'applied';
      if v_cust >= cp.per_customer_limit then return 'This customer has already used this coupon.'; end if;
    end if;
  end if;
  return null;
end $$;

-- The discount a promotion gives on each line, given what is left of each line after earlier discounts.
create or replace function app.promo_lines(pm promotions, p_base numeric[], p_qty numeric[], p_pid uuid[], p_cat uuid[], p_brand uuid[],
                                           p_minp numeric[], p_skip boolean[], p_manager boolean)
returns numeric[] language plpgsql stable security definer set search_path = public as $$
declare
  n integer := coalesce(array_length(p_base, 1), 0); o numeric[]; el boolean[]; i integer; s numeric := 0; t numeric; acc numeric := 0; lastel integer := 0;
  sets numeric; v_sum numeric := 0; k integer; d numeric;
begin
  if n = 0 then return '{}'::numeric[]; end if;
  o := array_fill(0::numeric, array[n]); el := array_fill(false, array[n]);
  for i in 1..n loop
    continue when coalesce(p_skip[i], false) or p_base[i] <= 0;
    el[i] := case pm.scope
      when 'all' then true
      when 'products' then exists (select 1 from promotion_targets x where x.promotion_id = pm.id and x.target_type = 'product' and x.target_id = p_pid[i])
      when 'brands' then p_brand[i] is not null and exists (select 1 from promotion_targets x where x.promotion_id = pm.id and x.target_type = 'brand' and x.target_id = p_brand[i])
      when 'categories' then p_cat[i] is not null and exists (select 1 from promotion_targets x where x.promotion_id = pm.id and x.target_type = 'category' and app.cat_in(p_cat[i], x.target_id))
      else false end;
    if el[i] then s := s + p_base[i]; lastel := i; end if;
  end loop;
  if s <= 0 or s < pm.min_subtotal then return o; end if;

  if pm.kind = 'percent' then
    for i in 1..n loop if el[i] then o[i] := round(p_base[i] * pm.percent_off / 100, 2); end if; end loop;
  elsif pm.kind = 'amount' then
    t := least(pm.amount_off, s);
    for i in 1..n loop
      if el[i] then
        o[i] := case when i = lastel then t - acc else round(t * p_base[i] / s, 2) end;
        acc := acc + o[i];
      end if;
    end loop;
  else
    for i in 1..n loop
      if el[i] and p_qty[i] > 0 then
        sets := floor(p_qty[i] / (pm.buy_qty + pm.get_qty));
        o[i] := round(sets * pm.get_qty * (p_base[i] / p_qty[i]) * pm.get_percent / 100, 2);
      end if;
    end loop;
  end if;

  -- the promotion's own cap, then never more than the line is worth, then the minimum price rule for non-managers
  select coalesce(sum(x), 0) into v_sum from unnest(o) x;
  if pm.max_discount is not null and v_sum > pm.max_discount then
    acc := 0; k := 0;
    for i in 1..n loop if o[i] > 0 then k := i; end if; end loop;
    for i in 1..n loop
      if o[i] > 0 then
        d := case when i = k then pm.max_discount - acc else round(o[i] * pm.max_discount / v_sum, 2) end;
        acc := acc + d; o[i] := d;
      end if;
    end loop;
  end if;
  for i in 1..n loop
    o[i] := least(o[i], p_base[i]);
    if not p_manager and p_minp[i] is not null then
      o[i] := least(o[i], greatest(round(p_base[i] - p_qty[i] * p_minp[i], 2), 0));
    end if;
    o[i] := greatest(o[i], 0);
  end loop;
  return o;
end $$;

-- The program part of a sale: automatic promotions and coupons, then the membership discount, then loyalty points.
-- p_items are final cart lines (bundles already expanded). Lines marked _bundle or _list are left alone: their price is
-- already a deal. Returns per-line discounts, the offers used, notes about coupons that did not apply, and the points.
create or replace function app.program_pricing(p_biz uuid, p_branch uuid, p_customer uuid, p_items jsonb, p_codes text[], p_points integer, p_manager boolean)
returns jsonb language plpgsql security definer set search_path = public as $$
declare
  n integer := coalesce(jsonb_array_length(p_items), 0); i integer; it jsonb; pr record;
  v_base numeric[]; v_qty numeric[]; v_pid uuid[]; v_cat uuid[]; v_brd uuid[]; v_minp numeric[]; v_skip boolean[]; v_gross numeric[];
  v_pd numeric[]; v_md numeric[]; v_cur numeric[]; v_arr numeric[]; v_price numeric; v_g numeric; v_man numeric;
  v_group text; v_plan_id uuid; v_plan_name text; v_plan_pct numeric := 0; v_today date := app.today(p_biz); pm promotions; v_cp coupons; v_code text; v_block text;
  c_pm uuid[] := '{}'; c_cp uuid[] := '{}'; c_val numeric[] := '{}'; k integer; v_best integer; v_tot numeric;
  v_apps jsonb := '[]'::jsonb; v_notes jsonb := '[]'::jsonb; v_excl boolean := false; v_labels jsonb := '[]'::jsonb;
  v_member jsonb; v_pct numeric; ls record; v_bal integer; v_payable numeric := 0; v_max_pts integer; v_ldisc numeric := 0;
  v_order integer[]; j integer; v_done uuid[] := '{}'; v_total_p numeric := 0;
begin
  v_base := array_fill(0::numeric, array[greatest(n, 1)]); v_qty := v_base; v_minp := array_fill(null::numeric, array[greatest(n, 1)]);
  v_pid := array_fill(null::uuid, array[greatest(n, 1)]); v_cat := v_pid; v_brd := v_pid; v_skip := array_fill(false, array[greatest(n, 1)]);
  v_gross := v_base; v_pd := v_base; v_md := v_base;
  for i in 1..n loop
    it := p_items->(i - 1);
    select id, selling_price, category_id, brand_id, min_selling_price into pr from products where id = (it->>'product_id')::uuid and business_id = p_biz;
    if not found then continue; end if;
    v_price := coalesce(nullif(it->>'unit_price', '')::numeric, pr.selling_price);
    v_qty[i] := coalesce((it->>'quantity')::numeric, 0);
    v_g := round(v_qty[i] * v_price, 2);
    v_man := least(greatest(coalesce(nullif(it->>'discount', '')::numeric, 0), 0), v_g);
    v_gross[i] := v_g; v_base[i] := v_g - v_man;
    v_pid[i] := pr.id; v_cat[i] := pr.category_id; v_brd[i] := pr.brand_id; v_minp[i] := pr.min_selling_price;
    v_skip[i] := coalesce((it->>'_bundle')::boolean, false) or coalesce((it->>'_list')::boolean, false);
  end loop;
  v_cur := v_base;

  if p_customer is not null then
    select customer_group into v_group from customers where id = p_customer and business_id = p_biz;
    select plan_id, name, discount_percent into v_plan_id, v_plan_name, v_plan_pct from app.active_plan(p_biz, p_customer);
  end if;

  -- candidates: every automatic promotion that is valid now, then each coupon code entered
  for pm in select * from promotions where business_id = p_biz and is_active and trigger = 'auto' order by priority desc, created_at loop
    if app.promo_block(pm, p_customer, v_group, v_plan_id, p_branch, v_today, null) is null then
      c_pm := c_pm || pm.id; c_cp := c_cp || null::uuid;
    end if;
  end loop;
  foreach v_code in array coalesce(p_codes, '{}') loop
    v_code := upper(trim(coalesce(v_code, '')));
    continue when v_code = '';
    select * into v_cp from coupons where business_id = p_biz and code = v_code;
    if not found then v_notes := v_notes || jsonb_build_array(jsonb_build_object('code', v_code, 'applied', false, 'reason', 'This coupon code was not found.')); continue; end if;
    select * into pm from promotions where id = v_cp.promotion_id;
    v_block := app.promo_block(pm, p_customer, v_group, v_plan_id, p_branch, v_today, v_cp.id);
    if v_block is not null then v_notes := v_notes || jsonb_build_array(jsonb_build_object('code', v_code, 'applied', false, 'reason', v_block)); continue; end if;
    if pm.id = any (c_pm) and exists (select 1 from unnest(c_pm, c_cp) u(a, b) where u.a = pm.id and u.b = v_cp.id) then continue; end if;
    c_pm := c_pm || pm.id; c_cp := c_cp || v_cp.id;
  end loop;

  -- values on the starting amounts; the best non-stackable offer wins, then stackable offers are added in priority order
  v_best := 0;
  for k in 1..coalesce(array_length(c_pm, 1), 0) loop
    select * into pm from promotions where id = c_pm[k];
    v_arr := app.promo_lines(pm, v_cur, v_qty, v_pid, v_cat, v_brd, v_minp, v_skip, p_manager);
    select coalesce(sum(x), 0) into v_tot from unnest(v_arr) x;
    c_val := c_val || v_tot;
    if not pm.stackable and v_tot > 0 and (v_best = 0 or v_tot > c_val[v_best]) then v_best := k; end if;
  end loop;

  v_order := '{}';
  if v_best > 0 then v_order := v_order || v_best; end if;
  for k in 1..coalesce(array_length(c_pm, 1), 0) loop
    select * into pm from promotions where id = c_pm[k];
    if pm.stackable then v_order := v_order || k; end if;
  end loop;
  foreach k in array v_order loop
    select * into pm from promotions where id = c_pm[k];
    v_arr := app.promo_lines(pm, v_cur, v_qty, v_pid, v_cat, v_brd, v_minp, v_skip, p_manager);
    select coalesce(sum(x), 0) into v_tot from unnest(v_arr) x;
    continue when v_tot <= 0;
    for i in 1..n loop v_cur[i] := v_cur[i] - v_arr[i]; v_pd[i] := v_pd[i] + v_arr[i]; end loop;
    if pm.excludes_membership then v_excl := true; end if;
    v_apps := v_apps || jsonb_build_array(jsonb_build_object('promotion_id', pm.id, 'coupon_id', c_cp[k], 'label', pm.name, 'amount', round(v_tot, 2),
                'code', (select code from coupons where id = c_cp[k])));
    v_total_p := v_total_p + v_tot;
  end loop;
  -- coupons that were valid but did not end up used
  for k in 1..coalesce(array_length(c_pm, 1), 0) loop
    continue when c_cp[k] is null;
    if not exists (select 1 from jsonb_array_elements(v_apps) a where nullif(a->>'coupon_id', '')::uuid = c_cp[k]) then
      v_notes := v_notes || jsonb_build_array(jsonb_build_object('code', (select code from coupons where id = c_cp[k]), 'applied', false,
        'reason', 'Not applied. Another offer already gives a better discount, or the cart does not meet the conditions.'));
    else
      v_notes := v_notes || jsonb_build_array(jsonb_build_object('code', (select code from coupons where id = c_cp[k]), 'applied', true));
    end if;
  end loop;

  -- membership discount on what is left of the lines that take part
  v_member := null;
  if v_plan_id is not null and v_plan_pct > 0 and not v_excl then
    v_pct := v_plan_pct; v_tot := 0;
    for i in 1..n loop
      continue when v_skip[i] or v_cur[i] <= 0;
      v_g := round(v_cur[i] * v_pct / 100, 2);
      if not p_manager and v_minp[i] is not null then v_g := least(v_g, greatest(round(v_cur[i] - v_qty[i] * v_minp[i], 2), 0)); end if;
      v_md[i] := v_g; v_cur[i] := v_cur[i] - v_g; v_tot := v_tot + v_g;
    end loop;
    if v_tot > 0 then v_member := jsonb_build_object('plan_id', v_plan_id, 'name', v_plan_name, 'percent', v_pct, 'amount', round(v_tot, 2)); end if;
  end if;

  -- loyalty points: an invoice level discount after everything else
  for i in 1..n loop v_payable := v_payable + greatest(v_cur[i], 0); end loop;
  select * into ls from loyalty_settings where business_id = p_biz;
  if coalesce(p_points, 0) > 0 then
    if not coalesce(ls.is_enabled, false) then raise exception 'The loyalty program is not switched on.'; end if;
    if p_customer is null then raise exception 'Select a customer to redeem points.'; end if;
    v_bal := app.loyalty_balance(p_biz, p_customer);
    if p_points > v_bal then raise exception 'The customer has only % points.', v_bal; end if;
    if p_points < ls.min_redeem_points then raise exception 'At least % points are needed to redeem.', ls.min_redeem_points; end if;
    v_max_pts := floor(v_payable * ls.max_redeem_percent / 100 / ls.redeem_value)::integer;
    if p_points > v_max_pts then raise exception 'At most % points can be redeemed on this bill.', v_max_pts; end if;
    v_ldisc := round(p_points * ls.redeem_value, 2);
  end if;

  return jsonb_build_object(
    'lines', coalesce((select jsonb_agg(jsonb_build_object('idx', g, 'promo_discount', v_pd[g], 'member_discount', v_md[g]) order by g) from generate_series(1, n) g), '[]'::jsonb),
    'applications', v_apps, 'coupon_notes', v_notes, 'membership', v_member,
    'promo_total', round(v_total_p, 2), 'member_total', coalesce((v_member->>'amount')::numeric, 0),
    'loyalty', jsonb_build_object('points', coalesce(p_points, 0), 'discount', v_ldisc, 'enabled', coalesce(ls.is_enabled, false),
                                  'balance', case when p_customer is not null and coalesce(ls.is_enabled, false) then app.loyalty_balance(p_biz, p_customer) end,
                                  'payable_before', round(v_payable, 2)));
end $$;
