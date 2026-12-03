-- EZ POS - Phase 4 - 0028: advanced CRM and customer segmentation.
-- Purchase insight per customer, RFM scoring, saved segments built from rules, tags, follow-up tasks and notes, marketing
-- consent, and campaigns that queue messages through the Phase 3 message outbox (so quiet hours and daily limits apply).

-- ================================================================ insight per customer
-- Spend is net of returns. Membership fee invoices are not counted as shopping. RFM: recency, frequency and monetary value
-- are each scored 1 to 5 across the customers who have bought, then mapped to a named segment.
create or replace function app.customer_insight(p_biz uuid)
returns table(customer_id uuid, name text, phone text, customer_group text, birth_date date, marketing_opt_in boolean, assigned_to uuid,
              orders integer, spend numeric, avg_order numeric, first_purchase date, last_purchase date, days_since integer, due numeric,
              points integer, plan_id uuid, plan text, tags text[], r integer, f integer, m integer, segment text)
language sql stable security definer set search_path = public as $$
  with st as (
    select s.customer_id as cid, count(*)::integer as n, sum(s.total - s.returned_amount) as spend,
           min((s.sale_date at time zone app.tz(p_biz))::date) as first_p, max((s.sale_date at time zone app.tz(p_biz))::date) as last_p
    from sales s
    where s.business_id = p_biz and s.status = 'completed' and s.customer_id is not null
      and not exists (select 1 from customer_memberships fm where fm.fee_sale_id = s.id)
    group by s.customer_id),
  sc as (
    select st.*, ntile(5) over (order by last_p) as rr, ntile(5) over (order by n) as ff, ntile(5) over (order by spend) as mm from st)
  select c.id, c.name, c.phone, c.customer_group, c.birth_date, c.marketing_opt_in, c.assigned_to,
         coalesce(sc.n, 0), coalesce(sc.spend, 0)::numeric(14,2), case when sc.n > 0 then round(sc.spend / sc.n, 2) else 0 end,
         sc.first_p, sc.last_p, case when sc.last_p is not null then app.today(p_biz) - sc.last_p end,
         coalesce((select sum(l.debit - l.credit) from customer_ledger l where l.customer_id = c.id), 0)::numeric(14,2),
         coalesce((select sum(x.points) from loyalty_ledger x where x.customer_id = c.id), 0)::integer,
         ap.plan_id, ap.name,
         coalesce((select array_agg(t.tag order by t.tag) from customer_tags t where t.customer_id = c.id), '{}'::text[]),
         sc.rr, sc.ff, sc.mm,
         case when sc.n is null then 'No purchases'
              when sc.rr >= 4 and sc.ff >= 4 and sc.mm >= 4 then 'Champions'
              when sc.rr >= 3 and sc.ff >= 3 then 'Loyal'
              when sc.rr >= 4 and sc.ff <= 2 then 'New or recent'
              when sc.rr <= 2 and sc.ff >= 3 then 'At risk'
              when sc.rr = 1 and sc.ff <= 2 then 'Lost'
              when sc.rr <= 2 then 'Hibernating'
              else 'Needs attention' end
  from customers c
  left join sc on sc.cid = c.id
  left join lateral (select a.plan_id, a.name from app.active_plan(p_biz, c.id) a limit 1) ap on true
  where c.business_id = p_biz and c.is_active
$$;

-- ================================================================ segments from rules
-- Rules (every key optional): min_spend, max_spend, min_orders, max_orders, inactive_days (no purchase for N days or more),
-- active_days (bought within N days), never_purchased, groups [text], tags [text], plan_ids [uuid], has_membership,
-- min_points, has_due, min_due, birthday_month (1 to 12), segments [RFM names], opt_in_only, search, product_ids, category_ids.
create or replace function app.segment_ids(p_biz uuid, p_rules jsonb) returns setof uuid
language plpgsql stable security definer set search_path = public as $$
declare
  v_groups text[] := coalesce((select array_agg(x) from jsonb_array_elements_text(coalesce(p_rules->'groups', '[]'::jsonb)) x), '{}');
  v_tags text[] := coalesce((select array_agg(lower(x)) from jsonb_array_elements_text(coalesce(p_rules->'tags', '[]'::jsonb)) x), '{}');
  v_plans uuid[] := coalesce((select array_agg(x::uuid) from jsonb_array_elements_text(coalesce(p_rules->'plan_ids', '[]'::jsonb)) x), '{}');
  v_segs text[] := coalesce((select array_agg(x) from jsonb_array_elements_text(coalesce(p_rules->'segments', '[]'::jsonb)) x), '{}');
  v_prods uuid[] := coalesce((select array_agg(x::uuid) from jsonb_array_elements_text(coalesce(p_rules->'product_ids', '[]'::jsonb)) x), '{}');
  v_cats uuid[] := coalesce((select array_agg(x::uuid) from jsonb_array_elements_text(coalesce(p_rules->'category_ids', '[]'::jsonb)) x), '{}');
  v_search text := nullif(trim(coalesce(p_rules->>'search', '')), '');
begin
  return query
  select c.customer_id from app.customer_insight(p_biz) c
  where (p_rules->>'min_spend' is null or c.spend >= (p_rules->>'min_spend')::numeric)
    and (p_rules->>'max_spend' is null or c.spend <= (p_rules->>'max_spend')::numeric)
    and (p_rules->>'min_orders' is null or c.orders >= (p_rules->>'min_orders')::integer)
    and (p_rules->>'max_orders' is null or c.orders <= (p_rules->>'max_orders')::integer)
    and (p_rules->>'inactive_days' is null or (c.orders > 0 and c.days_since >= (p_rules->>'inactive_days')::integer))
    and (p_rules->>'active_days' is null or (c.orders > 0 and c.days_since <= (p_rules->>'active_days')::integer))
    and (coalesce((p_rules->>'never_purchased')::boolean, false) = false or c.orders = 0)
    and (coalesce(array_length(v_groups, 1), 0) = 0 or c.customer_group = any (v_groups))
    and (coalesce(array_length(v_tags, 1), 0) = 0 or exists (select 1 from unnest(c.tags) t where lower(t) = any (v_tags)))
    and (coalesce(array_length(v_plans, 1), 0) = 0 or c.plan_id = any (v_plans))
    and (p_rules->>'has_membership' is null or ((c.plan_id is not null) = (p_rules->>'has_membership')::boolean))
    and (p_rules->>'min_points' is null or c.points >= (p_rules->>'min_points')::integer)
    and (coalesce((p_rules->>'has_due')::boolean, false) = false or c.due > 0)
    and (p_rules->>'min_due' is null or c.due >= (p_rules->>'min_due')::numeric)
    and (p_rules->>'birthday_month' is null or extract(month from c.birth_date) = (p_rules->>'birthday_month')::integer)
    and (coalesce(array_length(v_segs, 1), 0) = 0 or c.segment = any (v_segs))
    and (coalesce((p_rules->>'opt_in_only')::boolean, false) = false or c.marketing_opt_in)
    and (v_search is null or c.name ilike '%' || v_search || '%' or c.phone like '%' || v_search || '%')
    and (coalesce(array_length(v_prods, 1), 0) = 0 or exists (
           select 1 from sales s join sale_items si on si.sale_id = s.id
           where s.business_id = p_biz and s.customer_id = c.customer_id and s.status = 'completed' and si.product_id = any (v_prods)))
    and (coalesce(array_length(v_cats, 1), 0) = 0 or exists (
           select 1 from sales s join sale_items si on si.sale_id = s.id join products pr on pr.id = si.product_id
           where s.business_id = p_biz and s.customer_id = c.customer_id and s.status = 'completed' and pr.category_id = any (v_cats)));
end $$;

create or replace function app.check_rules(p_rules jsonb) returns void
language plpgsql immutable as $$
declare k text;
begin
  if jsonb_typeof(p_rules) is distinct from 'object' then raise exception 'The segment rules are not valid.'; end if;
  for k in select jsonb_object_keys(p_rules) loop
    if k not in ('min_spend', 'max_spend', 'min_orders', 'max_orders', 'inactive_days', 'active_days', 'never_purchased', 'groups', 'tags',
                 'plan_ids', 'has_membership', 'min_points', 'has_due', 'min_due', 'birthday_month', 'segments', 'opt_in_only', 'search',
                 'product_ids', 'category_ids') then
      raise exception 'Unknown segment rule "%".', k;
    end if;
  end loop;
  if p_rules ? 'birthday_month' and ((p_rules->>'birthday_month')::integer not between 1 and 12) then raise exception 'The birthday month must be 1 to 12.'; end if;
exception when invalid_text_representation or numeric_value_out_of_range then
  raise exception 'A segment rule has a value that is not valid.';
end $$;

-- A page of customers matching rules, with their insight. Sort: spend, recent, orders, name, due, points.
create or replace function public.segment_customers(p_rules jsonb default '{}'::jsonb, p_sort text default 'spend', p_limit integer default 50, p_offset integer default 0)
returns jsonb language plpgsql stable security definer set search_path = public as $$
declare v_biz uuid; v_total integer; v_sum numeric; v_rows jsonb; v_ids uuid[];
begin
  v_biz := app.require_perm('crm.view');
  perform app.check_rules(coalesce(p_rules, '{}'::jsonb));
  v_ids := array(select app.segment_ids(v_biz, coalesce(p_rules, '{}'::jsonb)));
  select count(*), coalesce(sum(i.spend), 0) into v_total, v_sum from app.customer_insight(v_biz) i where i.customer_id = any (v_ids);
  select coalesce(jsonb_agg(row_to_json(x)::jsonb), '[]'::jsonb) into v_rows from (
    select i.customer_id, i.name, i.phone, i.customer_group, i.orders, i.spend, i.avg_order, i.last_purchase, i.days_since, i.due, i.points,
           i.plan, i.tags, i.segment, i.marketing_opt_in
    from app.customer_insight(v_biz) i where i.customer_id = any (v_ids)
    order by case when p_sort = 'name' then i.name end asc,
             case when p_sort = 'recent' then i.last_purchase end desc nulls last,
             case when p_sort = 'orders' then i.orders end desc,
             case when p_sort = 'due' then i.due end desc,
             case when p_sort = 'points' then i.points end desc,
             i.spend desc, i.name
    limit greatest(least(coalesce(p_limit, 50), 500), 0) offset greatest(coalesce(p_offset, 0), 0)) x;
  return jsonb_build_object('total', v_total, 'total_spend', v_sum, 'rows', v_rows);
end $$;

create or replace function public.save_segment(p jsonb) returns uuid
language plpgsql security definer set search_path = public as $$
declare v_biz uuid; v_id uuid := nullif(p->>'id', '')::uuid; v_name text := nullif(trim(coalesce(p->>'name', '')), ''); v_rules jsonb := coalesce(p->'rules', '{}'::jsonb);
begin
  v_biz := app.require_perm('crm.manage');
  if v_name is null then raise exception 'Enter a name for the segment.'; end if;
  perform app.check_rules(v_rules);
  if v_rules = '{}'::jsonb then raise exception 'Add at least one rule to the segment.'; end if;
  begin
    if v_id is null then
      insert into customer_segments(business_id, name, description, rules, color, created_by)
      values (v_biz, v_name, nullif(p->>'description', ''), v_rules, nullif(p->>'color', ''), auth.uid()) returning id into v_id;
    else
      update customer_segments set name = v_name, description = nullif(p->>'description', ''), rules = v_rules, color = nullif(p->>'color', '')
      where id = v_id and business_id = v_biz;
      if not found then raise exception 'Segment not found.'; end if;
    end if;
  exception when unique_violation then
    raise exception 'A segment with this name already exists.';
  end;
  perform app.log(v_biz, 'crm.segment', 'customer_segment', v_id, jsonb_build_object('name', v_name));
  return v_id;
end $$;

create or replace function public.delete_segment(p_id uuid) returns void
language plpgsql security definer set search_path = public as $$
declare v_biz uuid; x record;
begin
  v_biz := app.require_perm('crm.manage');
  delete from customer_segments where id = p_id and business_id = v_biz returning * into x;
  if not found then raise exception 'Segment not found.'; end if;
  perform app.log(v_biz, 'crm.segment_delete', 'customer_segment', p_id, jsonb_build_object('name', x.name));
end $$;

-- ================================================================ overview, profile, birthdays
create or replace function public.crm_overview() returns jsonb
language plpgsql stable security definer set search_path = public as $$
declare v_biz uuid; v_today date;
begin
  v_biz := app.require_perm('crm.view');
  v_today := app.today(v_biz);
  return (select jsonb_build_object(
      'customers', count(*), 'buyers', count(*) filter (where orders > 0),
      'active_90', count(*) filter (where orders > 0 and days_since <= 90),
      'new_30', count(*) filter (where first_purchase >= v_today - 30),
      'repeat_rate', case when count(*) filter (where orders > 0) > 0 then round(100.0 * count(*) filter (where orders >= 2) / count(*) filter (where orders > 0), 1) end,
      'avg_spend', coalesce(round(avg(spend) filter (where orders > 0), 2), 0),
      'with_membership', count(*) filter (where plan_id is not null),
      'opted_in', count(*) filter (where marketing_opt_in),
      'with_due', count(*) filter (where due > 0),
      'birthdays_7', count(*) filter (where birth_date is not null and ((to_char(birth_date, 'MMDD') >= to_char(v_today, 'MMDD') and to_char(birth_date, 'MMDD') <= to_char(v_today + 7, 'MMDD'))
                                      or (to_char(v_today + 7, 'MMDD') < to_char(v_today, 'MMDD') and (to_char(birth_date, 'MMDD') >= to_char(v_today, 'MMDD') or to_char(birth_date, 'MMDD') <= to_char(v_today + 7, 'MMDD'))))),
      'segments', coalesce((select jsonb_agg(jsonb_build_object('segment', s, 'customers', n, 'spend', sp) order by sp desc)
                            from (select segment as s, count(*) as n, sum(spend) as sp from app.customer_insight(v_biz) where orders > 0 group by segment) z), '[]'::jsonb),
      'open_tasks', (select count(*) from crm_activities where business_id = v_biz and status = 'open'),
      'overdue_tasks', (select count(*) from crm_activities where business_id = v_biz and status = 'open' and due_on < v_today))
    from app.customer_insight(v_biz));
end $$;

-- Everything about one customer in one call: insight, tags, recent notes, top products, open work.
create or replace function public.customer_profile(p_customer uuid) returns jsonb
language plpgsql stable security definer set search_path = public as $$
declare v_biz uuid; v_row jsonb;
begin
  v_biz := app.require_perm('crm.view');
  select to_jsonb(i) into v_row from app.customer_insight(v_biz) i where i.customer_id = p_customer;
  if v_row is null then raise exception 'Customer not found.'; end if;
  return jsonb_build_object('insight', v_row,
    'activities', coalesce((select jsonb_agg(row_to_json(a)::jsonb order by a.created_at desc) from (
        select ac.id, ac.kind, ac.subject, ac.body, ac.status, ac.due_on, ac.outcome, ac.created_at, ac.completed_at, m.full_name as by_name, t.full_name as assigned_name
        from crm_activities ac left join business_members m on m.business_id = ac.business_id and m.user_id = ac.created_by
        left join business_members t on t.business_id = ac.business_id and t.user_id = ac.assigned_to
        where ac.customer_id = p_customer order by ac.created_at desc limit 30) a), '[]'::jsonb),
    'top_products', coalesce((select jsonb_agg(row_to_json(tp)::jsonb order by tp.qty desc) from (
        select si.product_name, sum(si.quantity - si.returned_quantity) as qty, sum(si.line_total) as value
        from sales s join sale_items si on si.sale_id = s.id where s.business_id = v_biz and s.customer_id = p_customer and s.status = 'completed'
        group by si.product_name order by sum(si.quantity - si.returned_quantity) desc limit 5) tp), '[]'::jsonb),
    'open_tickets', (select count(*) from service_tickets where business_id = v_biz and customer_id = p_customer and status not in ('delivered', 'rejected', 'cancelled')),
    'active_warranties', (select count(*) from warranties where business_id = v_biz and customer_id = p_customer and status = 'active' and ends_on >= app.today(v_biz)),
    'open_exchanges', (select count(*) from exchange_requests where business_id = v_biz and customer_id = p_customer and status in ('requested', 'approved', 'received', 'inspected')));
end $$;

-- Birthdays in the next N days (the year of birth is ignored).
create or replace function public.upcoming_birthdays(p_days integer default 30) returns jsonb
language plpgsql stable security definer set search_path = public as $$
declare v_biz uuid; v_today date;
begin
  v_biz := app.require_perm('crm.view');
  v_today := app.today(v_biz);
  return coalesce((select jsonb_agg(row_to_json(x)::jsonb order by x.days_to) from (
    select c.id as customer_id, c.name, c.phone, c.birth_date, c.marketing_opt_in,
           (make_date(extract(year from v_today)::integer + case when to_char(c.birth_date, 'MMDD') < to_char(v_today, 'MMDD') then 1 else 0 end,
                      extract(month from c.birth_date)::integer, case when extract(month from c.birth_date) = 2 and extract(day from c.birth_date) = 29 then 28 else extract(day from c.birth_date)::integer end) - v_today) as days_to
    from customers c where c.business_id = v_biz and c.is_active and c.birth_date is not null) x
    where x.days_to <= greatest(coalesce(p_days, 30), 0)), '[]'::jsonb);
end $$;

-- ================================================================ tags, notes, tasks, ownership, consent
create or replace function public.add_customer_tag(p_customer uuid, p_tag text) returns void
language plpgsql security definer set search_path = public as $$
declare v_biz uuid; v_tag text := trim(coalesce(p_tag, ''));
begin
  v_biz := app.require_perm('crm.manage');
  if length(v_tag) not between 1 and 40 then raise exception 'A tag is 1 to 40 characters.'; end if;
  if not exists (select 1 from customers where id = p_customer and business_id = v_biz) then raise exception 'Customer not found.'; end if;
  insert into customer_tags(business_id, customer_id, tag, created_by) values (v_biz, p_customer, v_tag, auth.uid()) on conflict do nothing;
  perform app.log(v_biz, 'crm.tag', 'customer', p_customer, jsonb_build_object('tag', v_tag));
end $$;

create or replace function public.remove_customer_tag(p_customer uuid, p_tag text) returns void
language plpgsql security definer set search_path = public as $$
declare v_biz uuid;
begin
  v_biz := app.require_perm('crm.manage');
  delete from customer_tags where business_id = v_biz and customer_id = p_customer and lower(tag) = lower(trim(coalesce(p_tag, '')));
  perform app.log(v_biz, 'crm.untag', 'customer', p_customer, jsonb_build_object('tag', p_tag));
end $$;

-- Tag everyone who matches a saved segment or a set of rules.
create or replace function public.tag_customers(p_rules jsonb, p_tag text) returns integer
language plpgsql security definer set search_path = public as $$
declare v_biz uuid; v_tag text := trim(coalesce(p_tag, '')); v_n integer;
begin
  v_biz := app.require_perm('crm.manage');
  if length(v_tag) not between 1 and 40 then raise exception 'A tag is 1 to 40 characters.'; end if;
  perform app.check_rules(coalesce(p_rules, '{}'::jsonb));
  insert into customer_tags(business_id, customer_id, tag, created_by)
  select v_biz, id, v_tag, auth.uid() from app.segment_ids(v_biz, coalesce(p_rules, '{}'::jsonb)) id on conflict do nothing;
  get diagnostics v_n = row_count;
  perform app.log(v_biz, 'crm.tag_bulk', 'customer', null, jsonb_build_object('tag', v_tag, 'customers', v_n));
  return v_n;
end $$;

-- Payload: {customer_id, kind?: note|call|visit|message|task|complaint, subject, body?, due_on?, assigned_to?, outcome?}
-- A task (or anything with a due date) stays open until it is completed; other entries are logged as done.
create or replace function public.log_crm_activity(p jsonb) returns uuid
language plpgsql security definer set search_path = public as $$
declare v_biz uuid; v_kind text := coalesce(nullif(p->>'kind', ''), 'note'); v_open boolean; v_id uuid; v_to uuid := nullif(p->>'assigned_to', '')::uuid;
begin
  v_biz := app.require_perm('crm.manage');
  if v_kind not in ('note', 'call', 'visit', 'message', 'task', 'complaint') then raise exception 'Unknown activity type.'; end if;
  if nullif(trim(coalesce(p->>'subject', '')), '') is null then raise exception 'Enter a subject.'; end if;
  if not exists (select 1 from customers where id = (p->>'customer_id')::uuid and business_id = v_biz) then raise exception 'Customer not found.'; end if;
  if v_to is not null and not exists (select 1 from business_members where business_id = v_biz and user_id = v_to and is_active) then raise exception 'The assignee is not an active team member.'; end if;
  v_open := v_kind = 'task' or (nullif(p->>'due_on', '') is not null and v_kind <> 'note');
  if v_kind = 'task' and nullif(p->>'due_on', '') is null then raise exception 'Set a due date for the task.'; end if;
  insert into crm_activities(business_id, customer_id, kind, subject, body, status, due_on, assigned_to, outcome, created_by, completed_at)
  values (v_biz, (p->>'customer_id')::uuid, v_kind, trim(p->>'subject'), nullif(p->>'body', ''), case when v_open then 'open' else 'done' end,
          nullif(p->>'due_on', '')::date, coalesce(v_to, case when v_open then auth.uid() end), nullif(p->>'outcome', ''), auth.uid(), case when v_open then null else now() end)
  returning id into v_id;
  return v_id;
end $$;

create or replace function public.complete_crm_task(p_id uuid, p_outcome text default null, p_cancel boolean default false) returns void
language plpgsql security definer set search_path = public as $$
declare v_biz uuid;
begin
  v_biz := app.require_perm('crm.manage');
  update crm_activities set status = case when p_cancel then 'cancelled' else 'done' end, outcome = nullif(trim(coalesce(p_outcome, '')), ''), completed_at = now()
  where id = p_id and business_id = v_biz and status = 'open';
  if not found then raise exception 'Open task not found.'; end if;
end $$;

create or replace function public.assign_customer(p_customer uuid, p_user uuid) returns void
language plpgsql security definer set search_path = public as $$
declare v_biz uuid;
begin
  v_biz := app.require_perm('crm.manage');
  if p_user is not null and not exists (select 1 from business_members where business_id = v_biz and user_id = p_user and is_active) then raise exception 'The person is not an active team member.'; end if;
  update customers set assigned_to = p_user where id = p_customer and business_id = v_biz;
  if not found then raise exception 'Customer not found.'; end if;
  perform app.log(v_biz, 'crm.assign', 'customer', p_customer, jsonb_build_object('assigned_to', p_user));
end $$;

-- Marketing messages only go to customers who agreed. Reminders about their own purchases are a separate setting.
create or replace function public.set_marketing_opt_in(p_customer uuid, p_opt_in boolean) returns void
language plpgsql security definer set search_path = public as $$
declare v_biz uuid;
begin
  v_biz := app.current_business_id();
  if v_biz is null or not (app.has_perm('crm.manage') or app.has_perm('customers.manage')) then raise exception 'You do not have permission for this action (crm.manage).'; end if;
  update customers set marketing_opt_in = coalesce(p_opt_in, false) where id = p_customer and business_id = v_biz;
  if not found then raise exception 'Customer not found.'; end if;
  perform app.log(v_biz, 'crm.consent', 'customer', p_customer, jsonb_build_object('opt_in', p_opt_in));
end $$;

create view public.crm_tasks_view with (security_invoker = true) as
select a.*, c.name as customer_name, c.phone as customer_phone, m.full_name as assigned_name,
       (a.status = 'open' and a.due_on is not null and a.due_on < current_date) as is_overdue
from public.crm_activities a
join public.customers c on c.id = a.customer_id
left join public.business_members m on m.business_id = a.business_id and m.user_id = a.assigned_to;
grant select on public.crm_tasks_view to authenticated;

-- ================================================================ campaigns
-- Payload: {name, segment_id? | rules?, body}. Body placeholders: {name} {shop} {points} {plan}.
-- Only customers who opted in receive it, and only through the channels switched on in the message settings. Quiet hours and
-- the daily limit per customer apply. Returns how many were queued and why the rest were skipped.
create or replace function public.launch_campaign(p jsonb) returns jsonb
language plpgsql security definer set search_path = public as $$
declare
  v_biz uuid; v_rules jsonb; v_seg uuid := nullif(p->>'segment_id', '')::uuid; v_body text := trim(coalesce(p->>'body', '')); v_name text := nullif(trim(coalesce(p->>'name', '')), '');
  v_id uuid; c record; v_n integer; v_aud integer := 0; v_q integer := 0; v_opt integer := 0; v_oth integer := 0; v_shop text;
begin
  v_biz := app.require_perm('crm.campaigns');
  if v_name is null then raise exception 'Enter a name for the campaign.'; end if;
  if length(v_body) < 5 then raise exception 'Write the message.'; end if;
  if length(v_body) > 600 then raise exception 'The message is too long (600 characters at most).'; end if;
  if v_seg is not null then
    select rules into v_rules from customer_segments where id = v_seg and business_id = v_biz;
    if not found then raise exception 'Segment not found.'; end if;
  else
    v_rules := coalesce(p->'rules', '{}'::jsonb);
    perform app.check_rules(v_rules);
    if v_rules = '{}'::jsonb then raise exception 'Choose a segment or add rules.'; end if;
  end if;
  if not exists (select 1 from messaging_settings where business_id = v_biz and (sms_enabled or whatsapp_enabled or email_enabled)) then
    raise exception 'Switch on at least one message channel in the message settings first.';
  end if;
  select name into v_shop from businesses where id = v_biz;
  insert into crm_campaigns(business_id, name, segment_id, rules, body, created_by) values (v_biz, v_name, v_seg, v_rules, v_body, auth.uid()) returning id into v_id;
  for c in select i.* from app.customer_insight(v_biz) i where i.customer_id in (select app.segment_ids(v_biz, v_rules)) loop
    v_aud := v_aud + 1;
    if not c.marketing_opt_in then v_opt := v_opt + 1; continue; end if;
    v_n := app.enqueue_message(v_biz, c.customer_id, 'campaign', '{}'::jsonb, 'campaign', v_id, 'camp:' || v_id || ':' || c.customer_id,
             app.render_message(v_body, jsonb_build_object('name', c.name, 'shop', coalesce(v_shop, ''), 'points', c.points, 'plan', coalesce(c.plan, ''))));
    if v_n > 0 then v_q := v_q + 1; else v_oth := v_oth + 1; end if;
  end loop;
  update crm_campaigns set audience_count = v_aud, queued_count = v_q, skipped_optout = v_opt, skipped_other = v_oth where id = v_id;
  perform app.log(v_biz, 'crm.campaign', 'crm_campaign', v_id, jsonb_build_object('name', v_name, 'audience', v_aud, 'queued', v_q));
  return jsonb_build_object('id', v_id, 'audience', v_aud, 'queued', v_q, 'skipped_not_opted_in', v_opt, 'skipped_other', v_oth);
end $$;
