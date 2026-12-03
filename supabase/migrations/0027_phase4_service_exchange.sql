-- EZ POS - Phase 4 - 0027: warranty and service management, and the product exchange workflow.

-- ================================================================ warranty
create or replace function app.warranty_event(p_biz uuid, p_w uuid, p_type text, p_note text) returns void
language sql security definer set search_path = public as $$
  insert into warranty_events(business_id, warranty_id, event_type, note, user_id) values (p_biz, p_w, p_type, p_note, auth.uid())
$$;

create view public.warranties_view with (security_invoker = true) as
select w.*, s.invoice_no, c.name as customer_name, c.phone as customer_phone,
       case when w.status = 'void' then 'void' when w.ends_on < current_date then 'expired' else 'active' end as effective_status,
       (w.ends_on - current_date) as days_left,
       (select count(*) from public.service_tickets t where t.warranty_id = w.id) as claims
from public.warranties w
left join public.sales s on s.id = w.sale_id
left join public.customers c on c.id = w.customer_id;
grant select on public.warranties_view to authenticated;

-- Search by serial or IMEI, invoice number, customer phone or name. Returns the matching warranties, newest first.
create or replace function public.warranty_lookup(p_query text) returns jsonb
language plpgsql stable security definer set search_path = public as $$
declare v_biz uuid; q text := trim(coalesce(p_query, '')); v_today date;
begin
  v_biz := app.require_perm('service.view');
  if length(q) < 3 then raise exception 'Type at least 3 characters to search.'; end if;
  v_today := app.today(v_biz);
  return coalesce((select jsonb_agg(row_to_json(x)::jsonb order by x.starts_on desc)
    from (select w.id, w.product_id, w.product_name, w.serial_no, w.quantity, w.starts_on, w.ends_on, s.invoice_no, w.sale_id,
                 w.customer_id, c.name as customer_name, c.phone as customer_phone, w.terms,
                 case when w.status = 'void' then 'void' when w.ends_on < v_today then 'expired' else 'active' end as status,
                 (w.ends_on - v_today) as days_left,
                 (select count(*) from service_tickets t where t.warranty_id = w.id) as claims
          from warranties w
          left join sales s on s.id = w.sale_id
          left join customers c on c.id = w.customer_id
          where w.business_id = v_biz and app.branch_ok(w.branch_id)
            and (w.serial_no ilike q or s.invoice_no ilike '%' || q || '%' or c.phone like '%' || q || '%' or c.name ilike '%' || q || '%'
                 or w.product_name ilike '%' || q || '%')
          order by w.starts_on desc limit 25) x), '[]'::jsonb);
end $$;

create or replace function public.extend_warranty(p_id uuid, p_months integer, p_reason text) returns date
language plpgsql security definer set search_path = public as $$
declare v_biz uuid; w warranties; v_new date;
begin
  v_biz := app.require_perm('warranty.manage');
  if p_months is null or p_months < 1 or p_months > 60 then raise exception 'Extend by between 1 and 60 months.'; end if;
  if nullif(trim(coalesce(p_reason, '')), '') is null then raise exception 'A reason is required.'; end if;
  select * into w from warranties where id = p_id and business_id = v_biz for update;
  if not found then raise exception 'Warranty not found.'; end if;
  if w.status = 'void' then raise exception 'This warranty is void.'; end if;
  v_new := (greatest(w.ends_on, app.today(v_biz)) + make_interval(months => p_months))::date;
  update warranties set ends_on = v_new where id = p_id;
  perform app.warranty_event(v_biz, p_id, 'extended', p_months || ' months to ' || v_new || ': ' || trim(p_reason));
  perform app.log(v_biz, 'warranty.extend', 'warranty', p_id, jsonb_build_object('months', p_months, 'ends_on', v_new, 'reason', p_reason));
  return v_new;
end $$;

create or replace function public.void_warranty(p_id uuid, p_reason text) returns void
language plpgsql security definer set search_path = public as $$
declare v_biz uuid;
begin
  v_biz := app.require_perm('warranty.manage');
  if nullif(trim(coalesce(p_reason, '')), '') is null then raise exception 'A reason is required.'; end if;
  update warranties set status = 'void' where id = p_id and business_id = v_biz and status = 'active';
  if not found then raise exception 'Active warranty not found.'; end if;
  perform app.warranty_event(v_biz, p_id, 'void', trim(p_reason));
  perform app.log(v_biz, 'warranty.void', 'warranty', p_id, jsonb_build_object('reason', p_reason));
end $$;

-- ================================================================ service tickets
create or replace function app.service_event(p_biz uuid, p_t uuid, p_type text, p_from text, p_to text, p_note text) returns void
language sql security definer set search_path = public as $$
  insert into service_ticket_events(business_id, ticket_id, event_type, from_status, to_status, note, user_id) values (p_biz, p_t, p_type, p_from, p_to, p_note, auth.uid())
$$;

-- Payload: {kind?, priority?, customer_id? | customer_name + customer_phone, product_id?, product_name?, serial_no?, warranty_id?,
--           accessories?, issue, promised_on?, technician_id?, estimate_amount?, branch_id?}
-- A warranty claim needs a warranty that is still running. A serial number is matched to its warranty when none is given.
create or replace function public.create_service_ticket(p jsonb) returns jsonb
language plpgsql security definer set search_path = public as $$
declare
  v_biz uuid; v_branch uuid; w warranties; v_kind text := coalesce(nullif(p->>'kind', ''), 'repair'); v_cust uuid := nullif(p->>'customer_id', '')::uuid;
  v_name text; v_phone text; v_pid uuid := nullif(p->>'product_id', '')::uuid; v_pname text := nullif(trim(coalesce(p->>'product_name', '')), '');
  v_serial text := nullif(trim(coalesce(p->>'serial_no', '')), ''); v_sale uuid; v_no text; v_id uuid; v_today date; v_dec text; v_open text; v_tech uuid := nullif(p->>'technician_id', '')::uuid;
begin
  v_biz := app.require_perm('service.manage');
  v_branch := app.resolve_branch(v_biz, nullif(p->>'branch_id', '')::uuid);
  v_today := app.today(v_biz);
  if nullif(trim(coalesce(p->>'issue', '')), '') is null then raise exception 'Describe the problem.'; end if;
  if v_kind not in ('repair', 'warranty_claim', 'replacement', 'installation', 'inspection') then raise exception 'Unknown ticket type.'; end if;
  if v_tech is not null and not exists (select 1 from business_members where business_id = v_biz and user_id = v_tech and is_active) then
    raise exception 'The technician is not an active team member.';
  end if;

  if nullif(p->>'warranty_id', '') is not null then
    select * into w from warranties where id = (p->>'warranty_id')::uuid and business_id = v_biz;
    if not found then raise exception 'Warranty not found.'; end if;
  elsif v_serial is not null then
    select * into w from warranties where business_id = v_biz and lower(serial_no) = lower(v_serial) and status = 'active' order by ends_on desc limit 1;
  end if;
  if w.id is not null then
    v_pid := coalesce(v_pid, w.product_id); v_pname := coalesce(v_pname, w.product_name); v_serial := coalesce(v_serial, w.serial_no);
    v_sale := w.sale_id; v_cust := coalesce(v_cust, w.customer_id);
  end if;
  if v_kind = 'warranty_claim' then
    if w.id is null then raise exception 'A warranty claim needs a warranty. Look up the serial number or the invoice.'; end if;
    if w.status <> 'active' then raise exception 'This warranty is void.'; end if;
    if w.ends_on < v_today then raise exception 'The warranty ended on %. Create a repair ticket instead.', w.ends_on; end if;
  end if;
  if v_pid is not null and v_pname is null then select name into v_pname from products where id = v_pid and business_id = v_biz; end if;
  if v_pname is null then raise exception 'Enter the product.'; end if;

  if v_cust is not null then
    select name, phone into v_name, v_phone from customers where id = v_cust and business_id = v_biz;
    if not found then raise exception 'Customer not found.'; end if;
  else
    v_name := nullif(trim(coalesce(p->>'customer_name', '')), ''); v_phone := nullif(trim(coalesce(p->>'customer_phone', '')), '');
    if v_name is null or v_phone is null then raise exception 'Select a customer or enter a name and phone number.'; end if;
  end if;
  if v_serial is not null then
    select ticket_no into v_open from service_tickets where business_id = v_biz and lower(serial_no) = lower(v_serial)
      and status not in ('delivered', 'rejected', 'cancelled') limit 1;
    if v_open is not null then raise exception 'There is already an open ticket for this serial number (%).', v_open; end if;
  end if;

  v_dec := case when v_kind = 'warranty_claim' then 'pending' else 'not_applicable' end;
  v_no := app.doc_no(v_biz, 'service', 'SRV');
  insert into service_tickets(business_id, branch_id, ticket_no, kind, priority, customer_id, customer_name, customer_phone, sale_id, warranty_id,
                              product_id, product_name, serial_no, accessories, issue, received_on, promised_on, technician_id, warranty_decision,
                              estimate_amount, created_by)
  values (v_biz, v_branch, v_no, v_kind, coalesce(nullif(p->>'priority', ''), 'normal'), v_cust, case when v_cust is null then v_name end,
          case when v_cust is null then v_phone end, v_sale, w.id, v_pid, v_pname, v_serial, nullif(p->>'accessories', ''), trim(p->>'issue'), v_today,
          nullif(p->>'promised_on', '')::date, v_tech, v_dec, greatest(coalesce((p->>'estimate_amount')::numeric, 0), 0), auth.uid())
  returning id into v_id;
  perform app.service_event(v_biz, v_id, 'received', null, 'received', trim(p->>'issue'));
  if w.id is not null then perform app.warranty_event(v_biz, w.id, 'ticket', v_no); end if;
  perform app.log(v_biz, 'service.create', 'service_ticket', v_id, jsonb_build_object('ticket_no', v_no, 'kind', v_kind, 'product', v_pname));
  return jsonb_build_object('id', v_id, 'ticket_no', v_no, 'warranty_id', w.id, 'warranty_ends_on', w.ends_on);
exception when check_violation then
  raise exception 'The ticket details are not valid. Check the priority and amounts.';
end $$;

-- Payload: {id, diagnosis?, resolution?, promised_on?, technician_id?, priority?, estimate_amount?, labour_charge?, discount?,
--           accessories?, supplier_id?, supplier_ref?}. Charges are locked once the ticket is billed.
create or replace function public.update_service_ticket(p jsonb) returns void
language plpgsql security definer set search_path = public as $$
declare v_biz uuid; t service_tickets; v_tech uuid;
begin
  v_biz := app.require_perm('service.manage');
  select * into t from service_tickets where id = (p->>'id')::uuid and business_id = v_biz for update;
  if not found or not app.branch_ok(t.branch_id) then raise exception 'Ticket not found.'; end if;
  if t.status in ('delivered', 'rejected', 'cancelled') then raise exception 'This ticket is closed.'; end if;
  if t.bill_sale_id is not null and (p ? 'labour_charge' or p ? 'discount') then raise exception 'This ticket has been billed. Charges can no longer change.'; end if;
  v_tech := case when p ? 'technician_id' then nullif(p->>'technician_id', '')::uuid else t.technician_id end;
  if v_tech is not null and not exists (select 1 from business_members where business_id = v_biz and user_id = v_tech and is_active) then
    raise exception 'The technician is not an active team member.';
  end if;
  if p ? 'supplier_id' and nullif(p->>'supplier_id', '') is not null and not exists (select 1 from suppliers where id = (p->>'supplier_id')::uuid and business_id = v_biz) then
    raise exception 'Supplier not found.';
  end if;
  update service_tickets set
    diagnosis = case when p ? 'diagnosis' then nullif(p->>'diagnosis', '') else diagnosis end,
    resolution = case when p ? 'resolution' then nullif(p->>'resolution', '') else resolution end,
    promised_on = case when p ? 'promised_on' then nullif(p->>'promised_on', '')::date else promised_on end,
    technician_id = v_tech, priority = coalesce(nullif(p->>'priority', ''), priority),
    estimate_amount = case when p ? 'estimate_amount' then greatest(coalesce((p->>'estimate_amount')::numeric, 0), 0) else estimate_amount end,
    labour_charge = case when p ? 'labour_charge' then greatest(coalesce((p->>'labour_charge')::numeric, 0), 0) else labour_charge end,
    discount = case when p ? 'discount' then greatest(coalesce((p->>'discount')::numeric, 0), 0) else discount end,
    accessories = case when p ? 'accessories' then nullif(p->>'accessories', '') else accessories end,
    supplier_id = case when p ? 'supplier_id' then nullif(p->>'supplier_id', '')::uuid else supplier_id end,
    supplier_ref = case when p ? 'supplier_ref' then nullif(p->>'supplier_ref', '') else supplier_ref end,
    updated_at = now()
  where id = t.id;
  if (p ? 'discount') and coalesce((p->>'discount')::numeric, 0) > 0 and not app.has_perm('sales.discount') then
    raise exception 'You do not have permission to give discounts.';
  end if;
  perform app.service_event(v_biz, t.id, 'updated', null, null, null);
exception when check_violation then
  raise exception 'The ticket details are not valid. Check the priority and amounts.';
end $$;

-- Allowed moves. Delivery has its own function because it needs the ticket billed first.
create or replace function public.set_service_status(p_id uuid, p_status text, p_note text default null) returns void
language plpgsql security definer set search_path = public as $$
declare
  v_biz uuid; t service_tickets; v_ok boolean;
begin
  v_biz := app.require_perm('service.manage');
  select * into t from service_tickets where id = p_id and business_id = v_biz for update;
  if not found or not app.branch_ok(t.branch_id) then raise exception 'Ticket not found.'; end if;
  v_ok := case t.status
    when 'received' then p_status in ('diagnosing', 'rejected', 'cancelled')
    when 'diagnosing' then p_status in ('waiting_approval', 'waiting_parts', 'in_repair', 'sent_to_supplier', 'ready', 'rejected', 'cancelled')
    when 'waiting_approval' then p_status in ('in_repair', 'waiting_parts', 'rejected', 'cancelled')
    when 'waiting_parts' then p_status in ('in_repair', 'cancelled')
    when 'in_repair' then p_status in ('waiting_parts', 'sent_to_supplier', 'ready', 'cancelled')
    when 'sent_to_supplier' then p_status in ('in_repair', 'ready', 'cancelled')
    when 'ready' then p_status in ('in_repair', 'cancelled')
    else false end;
  if not v_ok then raise exception 'A ticket that is % cannot move to %.', replace(t.status, '_', ' '), replace(p_status, '_', ' '); end if;
  if p_status in ('rejected', 'cancelled') and nullif(trim(coalesce(p_note, '')), '') is null then raise exception 'Say why this ticket is %.', p_status; end if;
  if p_status = 'sent_to_supplier' and t.supplier_id is null then raise exception 'Choose the supplier before sending the item to them.'; end if;
  if p_status = 'cancelled' and t.bill_sale_id is not null then raise exception 'This ticket has been billed. Void the invoice first.'; end if;
  update service_tickets set status = p_status, updated_at = now(),
         completed_on = case when p_status = 'ready' then app.today(v_biz) else completed_on end,
         cancel_reason = case when p_status in ('rejected', 'cancelled') then trim(p_note) else cancel_reason end
  where id = t.id;
  perform app.service_event(v_biz, t.id, 'status', t.status, p_status, p_note);
  perform app.log(v_biz, 'service.status', 'service_ticket', t.id, jsonb_build_object('ticket_no', t.ticket_no, 'from', t.status, 'to', p_status));
end $$;

-- Decide whether the warranty covers this job. Covered: parts are free and no labour is charged.
create or replace function public.decide_warranty_claim(p_id uuid, p_covered boolean, p_note text default null) returns void
language plpgsql security definer set search_path = public as $$
declare v_biz uuid; t service_tickets;
begin
  v_biz := app.require_perm('service.manage');
  select * into t from service_tickets where id = p_id and business_id = v_biz for update;
  if not found or not app.branch_ok(t.branch_id) then raise exception 'Ticket not found.'; end if;
  if t.warranty_id is null then raise exception 'This ticket has no warranty.'; end if;
  if t.bill_sale_id is not null then raise exception 'This ticket has been billed.'; end if;
  if t.status in ('delivered', 'rejected', 'cancelled') then raise exception 'This ticket is closed.'; end if;
  if not p_covered and nullif(trim(coalesce(p_note, '')), '') is null then raise exception 'Say why the warranty does not cover this.'; end if;
  update service_tickets set warranty_decision = case when p_covered then 'covered' else 'not_covered' end, updated_at = now() where id = t.id;
  update service_ticket_parts set covered = p_covered where ticket_id = t.id;
  perform app.service_event(v_biz, t.id, case when p_covered then 'warranty_covered' else 'warranty_declined' end, null, null, p_note);
  perform app.log(v_biz, 'service.warranty', 'service_ticket', t.id, jsonb_build_object('ticket_no', t.ticket_no, 'covered', p_covered, 'note', p_note));
end $$;

-- Payload: {ticket_id, product_id, quantity, unit_price?, covered?, serials?}. Stock is taken when the ticket is billed.
create or replace function public.add_service_part(p jsonb) returns uuid
language plpgsql security definer set search_path = public as $$
declare v_biz uuid; t service_tickets; pr products; v_id uuid; v_q numeric := (p->>'quantity')::numeric; v_price numeric;
begin
  v_biz := app.require_perm('service.manage');
  select * into t from service_tickets where id = (p->>'ticket_id')::uuid and business_id = v_biz for update;
  if not found or not app.branch_ok(t.branch_id) then raise exception 'Ticket not found.'; end if;
  if t.status in ('delivered', 'rejected', 'cancelled') or t.bill_sale_id is not null then raise exception 'Parts can no longer be added to this ticket.'; end if;
  select * into pr from products where id = (p->>'product_id')::uuid and business_id = v_biz and is_active and product_type <> 'combo';
  if not found then raise exception 'Part not found.'; end if;
  if v_q is null or v_q <= 0 then raise exception 'Enter a quantity.'; end if;
  v_price := round(coalesce(nullif(p->>'unit_price', '')::numeric, pr.selling_price), 2);
  if v_price < 0 then raise exception 'Enter a valid price.'; end if;
  insert into service_ticket_parts(business_id, ticket_id, product_id, product_name, quantity, unit_price, covered, serials, added_by)
  values (v_biz, t.id, pr.id, pr.name, v_q, v_price, coalesce((p->>'covered')::boolean, t.warranty_decision = 'covered'),
          coalesce((select array_agg(x) from jsonb_array_elements_text(coalesce(p->'serials', '[]'::jsonb)) x), '{}'), auth.uid())
  returning id into v_id;
  perform app.service_event(v_biz, t.id, 'part_added', null, null, pr.name || ' x ' || v_q);
  return v_id;
end $$;

create or replace function public.remove_service_part(p_part uuid) returns void
language plpgsql security definer set search_path = public as $$
declare v_biz uuid; x record; t service_tickets;
begin
  v_biz := app.require_perm('service.manage');
  select pt.*, pt.ticket_id as tid into x from service_ticket_parts pt where pt.id = p_part and pt.business_id = v_biz;
  if not found then raise exception 'Part not found.'; end if;
  select * into t from service_tickets where id = x.tid for update;
  if t.bill_sale_id is not null or t.status in ('delivered', 'rejected', 'cancelled') then raise exception 'This ticket can no longer change.'; end if;
  delete from service_ticket_parts where id = p_part;
  perform app.service_event(v_biz, t.id, 'part_removed', null, null, x.product_name);
end $$;

-- Billing makes a real sale: parts are sold from stock, labour is a service item, so the invoice, stock, cost and the
-- sales and profit reports all follow the normal rules. Covered parts are on the invoice at their price with the full
-- amount discounted, so their cost shows as warranty cost. Payload: {ticket_id, payments?: [{account_id, amount}], note?}
create or replace function public.bill_service_ticket(p jsonb) returns jsonb
language plpgsql security definer set search_path = public as $$
declare
  v_biz uuid; t service_tickets; pt record; v_items jsonb := '[]'::jsonb; v_labour numeric; v_res jsonb; v_cov boolean; v_gross numeric;
  v_prev_a text; v_prev_p text;
begin
  v_biz := app.require_perm('service.bill');
  perform app.require_perm('sales.create');
  select * into t from service_tickets where id = (p->>'ticket_id')::uuid and business_id = v_biz for update;
  if not found or not app.branch_ok(t.branch_id) then raise exception 'Ticket not found.'; end if;
  if t.bill_sale_id is not null then raise exception 'This ticket has already been billed.'; end if;
  if t.status <> 'ready' then raise exception 'Mark the ticket ready before billing it.'; end if;
  if t.warranty_decision = 'pending' then raise exception 'Decide whether the warranty covers this job first.'; end if;
  v_cov := t.warranty_decision = 'covered';
  v_labour := case when v_cov then 0 else t.labour_charge end;
  if t.discount > 0 and not app.has_perm('sales.discount') then raise exception 'You do not have permission to give discounts.'; end if;

  for pt in select * from service_ticket_parts where ticket_id = t.id order by created_at loop
    v_gross := round(pt.quantity * pt.unit_price, 2);
    v_items := v_items || jsonb_build_array(jsonb_build_object('product_id', pt.product_id, 'quantity', pt.quantity, 'unit_price', pt.unit_price,
        'discount', case when pt.covered then v_gross else 0 end, 'serials', to_jsonb(pt.serials)));
  end loop;
  if v_labour > 0 then
    v_items := v_items || jsonb_build_array(jsonb_build_object('product_id', app.service_product(v_biz, 'SERVICE-LABOUR', 'Service labour'),
        'quantity', 1, 'unit_price', v_labour));
  end if;
  if jsonb_array_length(v_items) = 0 then raise exception 'There is nothing to bill on this ticket. Deliver it instead.'; end if;

  v_prev_a := coalesce(current_setting('app.authorized_discounts', true), ''); v_prev_p := coalesce(current_setting('app.no_programs', true), '');
  perform set_config('app.authorized_discounts', '1', true);
  perform set_config('app.no_programs', '1', true);
  v_res := public.create_sale(jsonb_build_object('branch_id', t.branch_id, 'customer_id', t.customer_id, 'items', v_items,
      'invoice_discount', least(t.discount, 1000000000), 'payments', coalesce(p->'payments', '[]'::jsonb),
      'note', 'Service ' || t.ticket_no || coalesce(' - ' || nullif(p->>'note', ''), '')));
  perform set_config('app.authorized_discounts', v_prev_a, true);
  perform set_config('app.no_programs', v_prev_p, true);

  update service_tickets set bill_sale_id = (v_res->>'id')::uuid, billed_at = now(), updated_at = now() where id = t.id;
  perform app.service_event(v_biz, t.id, 'billed', null, null, v_res->>'invoice_no');
  perform app.log(v_biz, 'service.bill', 'service_ticket', t.id, jsonb_build_object('ticket_no', t.ticket_no, 'invoice_no', v_res->>'invoice_no', 'total', v_res->>'total'));
  return v_res;
end $$;

create or replace function public.deliver_service_ticket(p_id uuid, p_note text default null) returns void
language plpgsql security definer set search_path = public as $$
declare v_biz uuid; t service_tickets; v_has boolean;
begin
  v_biz := app.require_perm('service.manage');
  select * into t from service_tickets where id = p_id and business_id = v_biz for update;
  if not found or not app.branch_ok(t.branch_id) then raise exception 'Ticket not found.'; end if;
  if t.status <> 'ready' then raise exception 'Only a ticket that is ready can be delivered.'; end if;
  select exists (select 1 from service_ticket_parts where ticket_id = t.id) or (t.labour_charge > 0 and t.warranty_decision <> 'covered') into v_has;
  if v_has and t.bill_sale_id is null then raise exception 'Bill this ticket before delivering it.'; end if;
  update service_tickets set status = 'delivered', delivered_on = app.today(v_biz), updated_at = now() where id = t.id;
  perform app.service_event(v_biz, t.id, 'status', t.status, 'delivered', p_note);
  perform app.log(v_biz, 'service.deliver', 'service_ticket', t.id, jsonb_build_object('ticket_no', t.ticket_no));
end $$;

create view public.service_tickets_view with (security_invoker = true) as
select t.*, coalesce(c.name, t.customer_name) as customer_display, coalesce(c.phone, t.customer_phone) as phone_display,
       m.full_name as technician_name, w.ends_on as warranty_ends_on, b.name as branch_name, s.invoice_no as bill_invoice_no,
       coalesce(pt.parts_value, 0)::numeric(14,2) as parts_value, coalesce(pt.billable_parts, 0)::numeric(14,2) as billable_parts,
       (t.status not in ('delivered', 'rejected', 'cancelled') and t.promised_on is not null and t.promised_on < current_date) as is_overdue,
       (coalesce(t.completed_on, current_date) - t.received_on) as age_days
from public.service_tickets t
left join public.customers c on c.id = t.customer_id
left join public.business_members m on m.business_id = t.business_id and m.user_id = t.technician_id
left join public.warranties w on w.id = t.warranty_id
left join public.branches b on b.id = t.branch_id
left join public.sales s on s.id = t.bill_sale_id
left join (select ticket_id, sum(round(quantity * unit_price, 2)) as parts_value,
                  sum(case when covered then 0 else round(quantity * unit_price, 2) end) as billable_parts
           from public.service_ticket_parts group by ticket_id) pt on pt.ticket_id = t.id;
grant select on public.service_tickets_view to authenticated;

-- Tickets by status and type, turnaround, what warranty jobs cost, money billed, and each technician's load.
create or replace function public.service_report(p_from date, p_to date) returns jsonb
language plpgsql stable security definer set search_path = public as $$
declare v_biz uuid;
begin
  v_biz := app.require_perm('service.view');
  return jsonb_build_object(
    'by_status', coalesce((select jsonb_agg(jsonb_build_object('status', status, 'tickets', n) order by status) from
        (select status, count(*) as n from service_tickets where business_id = v_biz and received_on between p_from and p_to and app.branch_ok(branch_id) group by status) x), '[]'::jsonb),
    'by_kind', coalesce((select jsonb_agg(jsonb_build_object('kind', kind, 'tickets', n) order by kind) from
        (select kind, count(*) as n from service_tickets where business_id = v_biz and received_on between p_from and p_to and app.branch_ok(branch_id) group by kind) x), '[]'::jsonb),
    'open_tickets', (select count(*) from service_tickets where business_id = v_biz and status not in ('delivered', 'rejected', 'cancelled') and app.branch_ok(branch_id)),
    'overdue_tickets', (select count(*) from service_tickets where business_id = v_biz and status not in ('delivered', 'rejected', 'cancelled') and promised_on < app.today(v_biz) and app.branch_ok(branch_id)),
    'avg_days_to_deliver', (select round(avg(delivered_on - received_on), 1) from service_tickets where business_id = v_biz and delivered_on between p_from and p_to and app.branch_ok(branch_id)),
    'billed_total', coalesce((select sum(s.total) from service_tickets t join sales s on s.id = t.bill_sale_id where t.business_id = v_biz and s.status = 'completed'
        and (s.sale_date at time zone app.tz(v_biz))::date between p_from and p_to and app.branch_ok(t.branch_id)), 0),
    'warranty_cost', coalesce((select sum(si.cost_amount) from service_tickets t join sale_items si on si.sale_id = t.bill_sale_id join sales s on s.id = t.bill_sale_id
        where t.business_id = v_biz and t.warranty_decision = 'covered' and s.status = 'completed'
          and (s.sale_date at time zone app.tz(v_biz))::date between p_from and p_to and app.branch_ok(t.branch_id)), 0),
    'technicians', coalesce((select jsonb_agg(row_to_json(y)::jsonb order by y.open_tickets desc) from
        (select coalesce(m.full_name, 'Unassigned') as technician,
                count(*) filter (where t.status not in ('delivered', 'rejected', 'cancelled')) as open_tickets,
                count(*) filter (where t.status = 'delivered' and t.delivered_on between p_from and p_to) as delivered
         from service_tickets t left join business_members m on m.business_id = t.business_id and m.user_id = t.technician_id
         where t.business_id = v_biz and app.branch_ok(t.branch_id) group by m.full_name) y), '[]'::jsonb));
end $$;

-- ================================================================ exchange workflow
-- requested -> approved -> received -> inspected -> completed (or rejected / cancelled). Completing it runs the existing
-- create_exchange with the conditions found at inspection, so stock, credit, refund and the approval rules are unchanged.
create or replace function app.exchange_event(p_biz uuid, p_r uuid, p_type text, p_note text) returns void
language sql security definer set search_path = public as $$
  insert into exchange_request_events(business_id, request_id, event_type, note, user_id) values (p_biz, p_r, p_type, p_note, auth.uid())
$$;

-- Payload: {sale_id, reason_code?, reason?, items: [{sale_item_id, quantity, serials?}], new_items: [{product_id, quantity, unit_price?, serials?}],
--           service_ticket_id?}. Quantities already in another open request for the same line are not offered twice.
create or replace function public.request_exchange(p jsonb) returns jsonb
language plpgsql security definer set search_path = public as $$
declare
  v_biz uuid; s sales; it record; si sale_items; v_q numeric; v_open numeric; v_no text; v_id uuid; v_code text := coalesce(nullif(p->>'reason_code', ''), 'other');
  v_window integer; v_late boolean := false; v_ser text[]; ni record; pr products; v_ticket uuid := nullif(p->>'service_ticket_id', '')::uuid;
begin
  v_biz := app.require_perm('exchanges.request');
  select * into s from sales where id = (p->>'sale_id')::uuid and business_id = v_biz;
  if not found or not app.branch_ok(s.branch_id) then raise exception 'Sale not found.'; end if;
  if s.status <> 'completed' then raise exception 'Exchanges are only possible on completed sales.'; end if;
  if v_code not in ('defective', 'wrong_item', 'not_needed', 'size_fit', 'warranty_replacement', 'other') then raise exception 'Unknown reason.'; end if;
  if jsonb_typeof(p->'items') is distinct from 'array' or jsonb_array_length(p->'items') = 0 then raise exception 'Select the items being returned.'; end if;
  if jsonb_typeof(p->'new_items') is distinct from 'array' or jsonb_array_length(p->'new_items') = 0 then raise exception 'Add the items the customer wants instead.'; end if;
  if v_code = 'other' and nullif(trim(coalesce(p->>'reason', '')), '') is null then raise exception 'Describe the reason.'; end if;
  if v_ticket is not null and not exists (select 1 from service_tickets where id = v_ticket and business_id = v_biz) then raise exception 'Service ticket not found.'; end if;

  v_no := app.doc_no(v_biz, 'exchange', 'EXR');
  insert into exchange_requests(business_id, branch_id, request_no, sale_id, customer_id, reason_code, reason, requested_by, service_ticket_id)
  values (v_biz, s.branch_id, v_no, s.id, s.customer_id, v_code, nullif(trim(coalesce(p->>'reason', '')), ''), auth.uid(), v_ticket) returning id into v_id;

  for it in select e.value as j from jsonb_array_elements(p->'items') as e(value) loop
    select * into si from sale_items where id = (it.j->>'sale_item_id')::uuid and sale_id = s.id;
    if not found then raise exception 'A selected item is not on this invoice.'; end if;
    v_q := (it.j->>'quantity')::numeric;
    if v_q is null or v_q <= 0 then raise exception 'Enter a quantity for "%".', si.product_name; end if;
    select coalesce(sum(i.quantity), 0) into v_open from exchange_request_items i join exchange_requests r on r.id = i.request_id
     where i.sale_item_id = si.id and r.id <> v_id and r.status in ('requested', 'approved', 'received', 'inspected');
    if v_q > si.quantity - si.returned_quantity - v_open + 0.0005 then
      raise exception 'Only % of "%" can be exchanged (the rest is returned or in another request).', greatest(si.quantity - si.returned_quantity - v_open, 0), si.product_name;
    end if;
    v_ser := coalesce((select array_agg(x) from jsonb_array_elements_text(coalesce(it.j->'serials', '[]'::jsonb)) x), '{}');
    if coalesce(array_length(v_ser, 1), 0) > 0 and exists (
         select 1 from unnest(v_ser) x where not exists (select 1 from stock_units u where u.sale_item_id = si.id and lower(u.serial_no) = lower(x))) then
      raise exception 'A serial number does not belong to "%" on this invoice.', si.product_name;
    end if;
    insert into exchange_request_items(business_id, request_id, sale_item_id, product_id, product_name, quantity, serials)
    values (v_biz, v_id, si.id, si.product_id, si.product_name, v_q, v_ser);
  end loop;

  for ni in select e.value as j from jsonb_array_elements(p->'new_items') as e(value) loop
    select * into pr from products where id = (ni.j->>'product_id')::uuid and business_id = v_biz and is_active and product_type <> 'combo';
    if not found then raise exception 'A replacement item is not available.'; end if;
    if coalesce((ni.j->>'quantity')::numeric, 0) <= 0 then raise exception 'Enter a quantity for "%".', pr.name; end if;
    insert into exchange_request_new_items(business_id, request_id, product_id, product_name, quantity, unit_price, serials)
    values (v_biz, v_id, pr.id, pr.name, (ni.j->>'quantity')::numeric, nullif(ni.j->>'unit_price', '')::numeric,
            coalesce((select array_agg(x) from jsonb_array_elements_text(coalesce(ni.j->'serials', '[]'::jsonb)) x), '{}'));
  end loop;

  select coalesce(case when (settings->>'return_window_days') ~ '^[0-9]+$' then (settings->>'return_window_days')::integer end, 0) into v_window from businesses where id = v_biz;
  if v_window > 0 and app.today(v_biz) - (s.sale_date at time zone app.tz(v_biz))::date > v_window then v_late := true; end if;
  if v_ticket is not null then update service_tickets set exchange_request_id = v_id where id = v_ticket; end if;
  perform app.exchange_event(v_biz, v_id, 'requested', coalesce(nullif(trim(coalesce(p->>'reason', '')), ''), v_code));
  perform app.log(v_biz, 'exchange.request', 'exchange_request', v_id, jsonb_build_object('request_no', v_no, 'invoice_no', s.invoice_no, 'reason', v_code));
  return jsonb_build_object('id', v_id, 'request_no', v_no, 'outside_return_window', v_late, 'return_window_days', v_window);
end $$;

create or replace function public.decide_exchange(p_id uuid, p_approve boolean, p_note text default null) returns void
language plpgsql security definer set search_path = public as $$
declare v_biz uuid; r exchange_requests;
begin
  v_biz := app.require_perm('exchanges.decide');
  select * into r from exchange_requests where id = p_id and business_id = v_biz for update;
  if not found or not app.branch_ok(r.branch_id) then raise exception 'Exchange request not found.'; end if;
  if r.status <> 'requested' then raise exception 'This request has already been decided.'; end if;
  if not p_approve and nullif(trim(coalesce(p_note, '')), '') is null then raise exception 'Say why the request is rejected.'; end if;
  update exchange_requests set status = case when p_approve then 'approved' else 'rejected' end, decided_by = auth.uid(), decided_at = now(), decision_note = nullif(trim(coalesce(p_note, '')), '') where id = r.id;
  perform app.exchange_event(v_biz, r.id, case when p_approve then 'approved' else 'rejected' end, p_note);
  perform app.log(v_biz, case when p_approve then 'exchange.approve' else 'exchange.reject' end, 'exchange_request', r.id, jsonb_build_object('request_no', r.request_no, 'note', p_note));
end $$;

create or replace function public.receive_exchange_goods(p_id uuid, p_note text default null) returns void
language plpgsql security definer set search_path = public as $$
declare v_biz uuid; r exchange_requests;
begin
  v_biz := app.require_perm('exchanges.decide');
  select * into r from exchange_requests where id = p_id and business_id = v_biz for update;
  if not found or not app.branch_ok(r.branch_id) then raise exception 'Exchange request not found.'; end if;
  if r.status <> 'approved' then raise exception 'Only an approved request can be marked as received.'; end if;
  update exchange_requests set status = 'received', received_by = auth.uid(), received_at = now() where id = r.id;
  perform app.exchange_event(v_biz, r.id, 'received', p_note);
  perform app.log(v_biz, 'exchange.receive', 'exchange_request', r.id, jsonb_build_object('request_no', r.request_no));
end $$;

-- Payload: {id, items: [{id: request item id, condition: resellable|damaged|inspection}], note?}. Every item needs a condition.
create or replace function public.inspect_exchange(p jsonb) returns void
language plpgsql security definer set search_path = public as $$
declare v_biz uuid; r exchange_requests; it record; v_missing integer;
begin
  v_biz := app.require_perm('exchanges.decide');
  select * into r from exchange_requests where id = (p->>'id')::uuid and business_id = v_biz for update;
  if not found or not app.branch_ok(r.branch_id) then raise exception 'Exchange request not found.'; end if;
  if r.status <> 'received' then raise exception 'Receive the goods before inspecting them.'; end if;
  for it in select e.value as j from jsonb_array_elements(coalesce(p->'items', '[]'::jsonb)) as e(value) loop
    if it.j->>'condition' not in ('resellable', 'damaged', 'inspection') then raise exception 'Choose resellable, damaged or inspection required.'; end if;
    update exchange_request_items set inspected_condition = it.j->>'condition' where id = (it.j->>'id')::uuid and request_id = r.id;
  end loop;
  select count(*) into v_missing from exchange_request_items where request_id = r.id and inspected_condition is null;
  if v_missing > 0 then raise exception 'Set the condition of every returned item.'; end if;
  update exchange_requests set status = 'inspected', inspected_by = auth.uid(), inspected_at = now(), inspection_note = nullif(trim(coalesce(p->>'note', '')), '') where id = r.id;
  perform app.exchange_event(v_biz, r.id, 'inspected', p->>'note');
  perform app.log(v_biz, 'exchange.inspect', 'exchange_request', r.id, jsonb_build_object('request_no', r.request_no));
end $$;

create or replace function public.cancel_exchange_request(p_id uuid, p_note text) returns void
language plpgsql security definer set search_path = public as $$
declare v_biz uuid; r exchange_requests;
begin
  v_biz := app.current_business_id();
  select * into r from exchange_requests where id = p_id and business_id = v_biz for update;
  if not found or not app.branch_ok(r.branch_id) then raise exception 'Exchange request not found.'; end if;
  if not (app.has_perm('exchanges.decide') or (app.has_perm('exchanges.request') and r.requested_by = auth.uid())) then
    raise exception 'You do not have permission for this action (exchanges.decide).';
  end if;
  if r.status not in ('requested', 'approved', 'received', 'inspected') then raise exception 'This request can no longer be cancelled.'; end if;
  if nullif(trim(coalesce(p_note, '')), '') is null then raise exception 'Say why the request is cancelled.'; end if;
  update exchange_requests set status = 'cancelled' where id = r.id;
  perform app.exchange_event(v_biz, r.id, 'cancelled', p_note);
  perform app.log(v_biz, 'exchange.cancel', 'exchange_request', r.id, jsonb_build_object('request_no', r.request_no, 'note', p_note));
end $$;

-- Payload: {id, payments?, refund_mode?: cash|credit, refund_account_id?, coupon_codes?, approval_id?, note?}
create or replace function public.complete_exchange_request(p jsonb) returns jsonb
language plpgsql security definer set search_path = public as $$
declare v_biz uuid; r exchange_requests; v_ret jsonb := '[]'::jsonb; v_new jsonb := '[]'::jsonb; it record; v_res jsonb; v_mode text := coalesce(nullif(p->>'refund_mode', ''), 'cash');
begin
  v_biz := app.require_perm('exchanges.decide');
  select * into r from exchange_requests where id = (p->>'id')::uuid and business_id = v_biz for update;
  if not found or not app.branch_ok(r.branch_id) then raise exception 'Exchange request not found.'; end if;
  if r.status <> 'inspected' then raise exception 'Inspect the returned goods before completing the exchange.'; end if;
  for it in select * from exchange_request_items where request_id = r.id loop
    v_ret := v_ret || jsonb_build_array(jsonb_build_object('sale_item_id', it.sale_item_id, 'quantity', it.quantity,
        'condition', it.inspected_condition, 'serials', to_jsonb(it.serials)));
  end loop;
  for it in select * from exchange_request_new_items where request_id = r.id loop
    v_new := v_new || jsonb_build_array(jsonb_strip_nulls(jsonb_build_object('product_id', it.product_id, 'quantity', it.quantity,
        'unit_price', it.unit_price, 'serials', to_jsonb(it.serials))));
  end loop;
  v_res := public.create_exchange(jsonb_build_object('sale_id', r.sale_id, 'reason', coalesce(r.reason, r.reason_code) || ' (' || r.request_no || ')',
      'return_items', v_ret, 'new_sale', jsonb_build_object('items', v_new, 'coupon_codes', coalesce(p->'coupon_codes', '[]'::jsonb), 'note', 'Exchange ' || r.request_no),
      'payments', coalesce(p->'payments', '[]'::jsonb), 'refund_mode', v_mode, 'refund_account_id', p->>'refund_account_id', 'approval_id', p->>'approval_id'));
  update exchange_requests set status = 'completed', completed_at = now(), return_id = (v_res->>'return_id')::uuid, new_sale_id = (v_res->>'sale_id')::uuid where id = r.id;
  perform app.exchange_event(v_biz, r.id, 'completed', v_res->>'invoice_no');
  perform app.log(v_biz, 'exchange.complete', 'exchange_request', r.id, jsonb_build_object('request_no', r.request_no, 'invoice_no', v_res->>'invoice_no'));
  return v_res || jsonb_build_object('request_id', r.id, 'request_no', r.request_no);
end $$;

-- the original sale's gift card value cannot come back as cash through an exchange either
alter function public.create_exchange(jsonb) set schema app;
alter function app.create_exchange(jsonb) rename to create_exchange_gate;
create or replace function public.create_exchange(p jsonb) returns jsonb
language plpgsql security definer set search_path = public as $$
declare v_biz uuid := app.current_business_id(); v_sale uuid := nullif(p->>'sale_id', '')::uuid; v_mode text := coalesce(nullif(p->>'refund_mode', ''), 'cash');
begin
  if v_biz is not null and v_sale is not null and v_mode = 'cash' and exists (
       select 1 from sale_payments sp join payment_accounts a on a.id = sp.account_id
       where sp.sale_id = v_sale and sp.business_id = v_biz and a.system_kind = 'gift_card') then
    raise exception 'This sale was paid with a gift card. Keep any leftover value as customer credit instead of cash.';
  end if;
  return app.create_exchange_gate(p);
end $$;

create view public.exchange_requests_view with (security_invoker = true) as
select r.*, s.invoice_no, c.name as customer_name, c.phone as customer_phone, m.full_name as requested_by_name,
       n.full_name as decided_by_name, ns.invoice_no as new_invoice_no,
       coalesce(i.units, 0)::numeric(14,3) as return_units, coalesce(i.lines, 0)::integer as return_lines,
       coalesce(w.units, 0)::numeric(14,3) as new_units
from public.exchange_requests r
join public.sales s on s.id = r.sale_id
left join public.customers c on c.id = r.customer_id
left join public.business_members m on m.business_id = r.business_id and m.user_id = r.requested_by
left join public.business_members n on n.business_id = r.business_id and n.user_id = r.decided_by
left join public.sales ns on ns.id = r.new_sale_id
left join (select request_id, sum(quantity) as units, count(*) as lines from public.exchange_request_items group by request_id) i on i.request_id = r.id
left join (select request_id, sum(quantity) as units from public.exchange_request_new_items group by request_id) w on w.request_id = r.id;
grant select on public.exchange_requests_view to authenticated;

create or replace function public.exchange_report(p_from date, p_to date) returns jsonb
language plpgsql stable security definer set search_path = public as $$
declare v_biz uuid; v_tz text;
begin
  v_biz := app.require_perm('exchanges.decide');
  v_tz := app.tz(v_biz);
  return jsonb_build_object(
    'by_status', coalesce((select jsonb_agg(jsonb_build_object('status', status, 'requests', n) order by status) from
        (select status, count(*) as n from exchange_requests where business_id = v_biz and (requested_at at time zone v_tz)::date between p_from and p_to and app.branch_ok(branch_id) group by status) x), '[]'::jsonb),
    'by_reason', coalesce((select jsonb_agg(jsonb_build_object('reason', reason_code, 'requests', n) order by n desc) from
        (select reason_code, count(*) as n from exchange_requests where business_id = v_biz and (requested_at at time zone v_tz)::date between p_from and p_to and app.branch_ok(branch_id) group by reason_code) x), '[]'::jsonb),
    'avg_days_to_complete', (select round(avg(extract(epoch from (completed_at - requested_at)) / 86400)::numeric, 1) from exchange_requests
        where business_id = v_biz and status = 'completed' and (completed_at at time zone v_tz)::date between p_from and p_to and app.branch_ok(branch_id)),
    'returned_value', coalesce((select sum(sr.total) from exchange_requests r join sales_returns sr on sr.id = r.return_id
        where r.business_id = v_biz and (r.completed_at at time zone v_tz)::date between p_from and p_to and app.branch_ok(r.branch_id)), 0),
    'new_sales_value', coalesce((select sum(s.total) from exchange_requests r join sales s on s.id = r.new_sale_id
        where r.business_id = v_biz and (r.completed_at at time zone v_tz)::date between p_from and p_to and app.branch_ok(r.branch_id)), 0),
    'open_requests', (select count(*) from exchange_requests where business_id = v_biz and status in ('requested', 'approved', 'received', 'inspected') and app.branch_ok(branch_id)));
end $$;
