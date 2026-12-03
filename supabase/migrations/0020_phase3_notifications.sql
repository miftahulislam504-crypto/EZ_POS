-- EZ POS - Phase 3 - 0020: notifications (in-app), alert generation, customer messaging (SMS, WhatsApp, email) outbox.
-- Messages are written to message_outbox. The send-messages Edge Function delivers them through the provider the owner
-- configures (secrets live in the Edge Function environment, never in the database).

-- ---------------------------------------------------------------- event catalogue
create or replace function app.event_default(p_event text)
returns table(event_type text, enabled boolean, threshold numeric, has_threshold boolean, label text, unit text, sort integer)
language sql immutable as $$
  select v.event_type, v.enabled, v.threshold, v.has_threshold, v.label, v.unit, v.sort
  from (values
    ('sale_created',          false, null::numeric,  false, 'New sale',                          null::text, 1),
    ('big_sale',              true,  50000::numeric, true,  'Large sale',                        'amount',   2),
    ('big_discount',          true,  20::numeric,    true,  'Large discount',                    'percent',  3),
    ('due_increase',          true,  20000::numeric, true,  'Large credit sale',                 'amount',   4),
    ('installment_due_today', true,  null,           false, 'Installments due today',            null,       5),
    ('installment_overdue',   true,  null,           false, 'Installment overdue',               null,       6),
    ('low_stock',             true,  null,           false, 'Low stock',                         null,       7),
    ('out_of_stock',          true,  null,           false, 'Out of stock',                      null,       8),
    ('purchase_due',          true,  null,           false, 'Supplier bill overdue',             null,       9),
    ('supplier_payment_due',  true,  3::numeric,     true,  'Supplier payment coming up',        'days',     10),
    ('abnormal_adjustment',   true,  10000::numeric, true,  'Large stock adjustment',            'amount',   11),
    ('day_closing_pending',   true,  21::numeric,    true,  'Day closing not done',              'hour',     12),
    ('day_closed',            false, null,           false, 'Day closed',                        null,       13),
    ('approval_requested',    true,  null,           false, 'Approval requested',                null,       14),
    ('approval_decided',      true,  null,           false, 'Approval decision',                 null,       15)
  ) as v(event_type, enabled, threshold, has_threshold, label, unit, sort)
  where p_event is null or v.event_type = p_event
$$;

create or replace function app.event_cfg(p_biz uuid, p_event text) returns table(enabled boolean, threshold numeric, push boolean)
language sql stable security definer set search_path = public as $$
  select coalesce(s.enabled, d.enabled), coalesce(s.threshold, d.threshold), coalesce(s.push, false)
  from app.event_default(p_event) d left join notification_settings s on s.business_id = p_biz and s.event_type = d.event_type
$$;

create or replace function app.notify(
  p_biz uuid, p_branch uuid, p_event text, p_severity text, p_title text, p_body text,
  p_entity_type text, p_entity_id uuid, p_audience text, p_target uuid, p_dedupe text) returns void
language plpgsql security definer set search_path = public as $$
declare c record;
begin
  select * into c from app.event_cfg(p_biz, p_event);
  if found and not c.enabled then return; end if;
  insert into notifications(business_id, branch_id, event_type, severity, title, body, entity_type, entity_id, audience, target_user, dedupe_key)
  values (p_biz, p_branch, p_event, coalesce(p_severity, 'info'), p_title, p_body, p_entity_type, p_entity_id,
          coalesce(p_audience, 'managers'), p_target, p_dedupe)
  on conflict (business_id, dedupe_key) where dedupe_key is not null do nothing;
end $$;

create or replace function public.get_notification_settings() returns jsonb
language plpgsql stable security definer set search_path = public as $$
declare v_biz uuid;
begin
  v_biz := app.require_perm('notifications.manage');
  return coalesce((select jsonb_agg(jsonb_build_object('event_type', d.event_type, 'label', d.label, 'unit', d.unit,
            'has_threshold', d.has_threshold, 'enabled', c.enabled, 'threshold', c.threshold, 'push', c.push) order by d.sort)
          from app.event_default(null) d cross join lateral app.event_cfg(v_biz, d.event_type) c), '[]'::jsonb);
end $$;

-- Payload: {event_type, enabled, threshold?, push?}
create or replace function public.save_notification_setting(p jsonb) returns void
language plpgsql security definer set search_path = public as $$
declare v_biz uuid; d record; v_thr numeric := nullif(p->>'threshold', '')::numeric;
begin
  v_biz := app.require_perm('notifications.manage');
  select * into d from app.event_default(p->>'event_type');
  if not found then raise exception 'Unknown alert type.'; end if;
  if d.has_threshold and v_thr is not null and v_thr < 0 then raise exception 'The limit cannot be negative.'; end if;
  if d.unit = 'percent' and v_thr > 100 then raise exception 'A percentage limit cannot be above 100.'; end if;
  if d.unit = 'hour' and v_thr is not null and (v_thr < 0 or v_thr > 23) then raise exception 'Choose an hour from 0 to 23.'; end if;
  insert into notification_settings(business_id, event_type, enabled, threshold, push)
  values (v_biz, d.event_type, coalesce((p->>'enabled')::boolean, d.enabled), case when d.has_threshold then coalesce(v_thr, d.threshold) end,
          coalesce((p->>'push')::boolean, false))
  on conflict (business_id, event_type) do update set enabled = excluded.enabled, threshold = excluded.threshold, push = excluded.push;
  perform app.log(v_biz, 'notification.setting', 'notification_setting', null, p);
end $$;

-- ---------------------------------------------------------------- reading notifications (row level security applies)
create policy notification_reads_ins on public.notification_reads for insert to authenticated with check (user_id = auth.uid());

create or replace function public.list_notifications(p_limit integer default 50, p_unread boolean default false, p_before timestamptz default null)
returns jsonb language sql stable as $$
  select coalesce(jsonb_agg(jsonb_build_object('id', x.id, 'event_type', x.event_type, 'severity', x.severity, 'title', x.title,
           'body', x.body, 'entity_type', x.entity_type, 'entity_id', x.entity_id, 'branch_id', x.branch_id,
           'created_at', x.created_at, 'is_read', x.is_read) order by x.created_at desc), '[]'::jsonb)
  from (
    select n.*, (r.user_id is not null) as is_read
    from public.notifications n
    left join public.notification_reads r on r.notification_id = n.id and r.user_id = auth.uid()
    where (not p_unread or r.user_id is null) and (p_before is null or n.created_at < p_before)
    order by n.created_at desc limit least(greatest(coalesce(p_limit, 50), 1), 200)
  ) x
$$;

create or replace function public.unread_notification_count() returns integer
language sql stable as $$
  select count(*)::integer from public.notifications n
  where not exists (select 1 from public.notification_reads r where r.notification_id = n.id and r.user_id = auth.uid())
$$;

create or replace function public.mark_notifications_read(p_ids uuid[] default null) returns integer
language plpgsql as $$
declare v_n integer;
begin
  insert into public.notification_reads(notification_id, user_id)
  select n.id, auth.uid() from public.notifications n where p_ids is null or n.id = any (p_ids)
  on conflict do nothing;
  get diagnostics v_n = row_count;
  return v_n;
end $$;

-- ---------------------------------------------------------------- phone numbers and templates
-- Bangladesh numbers: 01XXXXXXXXX becomes 8801XXXXXXXXX. Anything already in international form is kept.
create or replace function app.normalize_phone(p text) returns text
language sql immutable as $$
  select case
    when d = '' then null
    when d like '880%' then d
    when d like '0%' then '880' || substr(d, 2)
    else d end
  from (select regexp_replace(coalesce(p, ''), '[^0-9]', '', 'g') as d) x
$$;

create or replace function app.message_default(p_event text) returns text
language sql immutable as $$
  select case p_event
    when 'sale_confirmation' then 'Dear {name}, thank you for shopping at {shop}. Invoice {invoice}: total {amount}, paid {paid}, due {due}.'
    when 'payment_received' then 'Dear {name}, we received {amount} on {date}. Receipt {receipt}. Your balance is {balance}. Thank you, {shop}.'
    when 'return_confirmation' then 'Dear {name}, your return {receipt} for {amount} has been recorded at {shop}.'
    when 'due_reminder' then 'Dear {name}, you have an outstanding balance of {balance} at {shop}. Please pay at your earliest convenience.'
  end
$$;

create or replace function app.render_message(p_body text, p_vars jsonb) returns text
language plpgsql immutable as $$
declare k text; v text := p_body;
begin
  for k in select jsonb_object_keys(p_vars) loop
    v := replace(v, '{' || k || '}', coalesce(p_vars->>k, ''));
  end loop;
  return v;
end $$;

-- ---------------------------------------------------------------- messaging settings and templates
create or replace function public.get_messaging_settings() returns jsonb
language plpgsql stable security definer set search_path = public as $$
declare v_biz uuid; s record;
begin
  v_biz := app.require_perm('notifications.manage');
  select * into s from messaging_settings where business_id = v_biz;
  if not found then
    return jsonb_build_object('sms_enabled', false, 'whatsapp_enabled', false, 'email_enabled', false, 'sms_provider', null,
      'whatsapp_provider', null, 'email_provider', null, 'sender_name', null, 'quiet_start', null, 'quiet_end', null, 'max_per_day', 2);
  end if;
  return jsonb_build_object('sms_enabled', s.sms_enabled, 'whatsapp_enabled', s.whatsapp_enabled, 'email_enabled', s.email_enabled,
    'sms_provider', s.sms_provider, 'whatsapp_provider', s.whatsapp_provider, 'email_provider', s.email_provider,
    'sender_name', s.sender_name, 'quiet_start', s.quiet_start, 'quiet_end', s.quiet_end, 'max_per_day', s.max_per_day);
end $$;

-- Payload: {sms_enabled, whatsapp_enabled, email_enabled, sms_provider, whatsapp_provider, email_provider, sender_name,
--           quiet_start (HH:MM), quiet_end, max_per_day}
create or replace function public.save_messaging_settings(p jsonb) returns void
language plpgsql security definer set search_path = public as $$
declare v_biz uuid; v_qs time := nullif(p->>'quiet_start', '')::time; v_qe time := nullif(p->>'quiet_end', '')::time;
begin
  v_biz := app.require_perm('notifications.manage');
  if (v_qs is null) <> (v_qe is null) then raise exception 'Set both the start and the end of the quiet hours, or neither.'; end if;
  insert into messaging_settings(business_id, sms_enabled, whatsapp_enabled, email_enabled, sms_provider, whatsapp_provider, email_provider,
                                 sender_name, quiet_start, quiet_end, max_per_day, updated_at)
  values (v_biz, coalesce((p->>'sms_enabled')::boolean, false), coalesce((p->>'whatsapp_enabled')::boolean, false),
          coalesce((p->>'email_enabled')::boolean, false), nullif(p->>'sms_provider', ''), nullif(p->>'whatsapp_provider', ''),
          nullif(p->>'email_provider', ''), nullif(trim(coalesce(p->>'sender_name', '')), ''), v_qs, v_qe,
          coalesce(nullif(p->>'max_per_day', '')::integer, 2), now())
  on conflict (business_id) do update set sms_enabled = excluded.sms_enabled, whatsapp_enabled = excluded.whatsapp_enabled,
    email_enabled = excluded.email_enabled, sms_provider = excluded.sms_provider, whatsapp_provider = excluded.whatsapp_provider,
    email_provider = excluded.email_provider, sender_name = excluded.sender_name, quiet_start = excluded.quiet_start,
    quiet_end = excluded.quiet_end, max_per_day = excluded.max_per_day, updated_at = now();
  perform app.log(v_biz, 'messaging.settings', 'messaging', null,
                  p - 'sender_name');
end $$;

-- Templates the business can edit: one per event and channel. A missing row means the default text and active.
create or replace function public.list_message_templates() returns jsonb
language plpgsql stable security definer set search_path = public as $$
declare v_biz uuid;
begin
  v_biz := app.require_perm('notifications.manage');
  return coalesce((
    select jsonb_agg(jsonb_build_object('event_type', e.event_type, 'channel', c.channel,
             'subject', t.subject, 'body', coalesce(t.body, app.message_default(e.event_type)),
             'is_active', coalesce(t.is_active, true), 'is_default', t.id is null) order by e.ord, c.channel)
    from (values ('sale_confirmation', 1), ('payment_received', 2), ('return_confirmation', 3), ('due_reminder', 4)) e(event_type, ord)
    cross join (values ('sms'), ('whatsapp'), ('email')) c(channel)
    left join message_templates t on t.business_id = v_biz and t.event_type = e.event_type and t.channel = c.channel), '[]'::jsonb);
end $$;

-- Payload: {event_type, channel, subject?, body, is_active}
create or replace function public.save_message_template(p jsonb) returns void
language plpgsql security definer set search_path = public as $$
declare v_biz uuid; v_body text := nullif(trim(coalesce(p->>'body', '')), '');
begin
  v_biz := app.require_perm('notifications.manage');
  if p->>'event_type' not in ('sale_confirmation', 'payment_received', 'return_confirmation', 'due_reminder') then raise exception 'Unknown message type.'; end if;
  if p->>'channel' not in ('sms', 'whatsapp', 'email') then raise exception 'Unknown channel.'; end if;
  if v_body is null then raise exception 'Write the message text.'; end if;
  if length(v_body) > 1000 then raise exception 'The message is too long (1000 characters at most).'; end if;
  insert into message_templates(business_id, event_type, channel, subject, body, is_active)
  values (v_biz, p->>'event_type', p->>'channel', nullif(p->>'subject', ''), v_body, coalesce((p->>'is_active')::boolean, true))
  on conflict (business_id, event_type, channel) do update set subject = excluded.subject, body = excluded.body, is_active = excluded.is_active;
  perform app.log(v_biz, 'messaging.template', 'message_template', null, jsonb_build_object('event', p->>'event_type', 'channel', p->>'channel'));
end $$;

-- ---------------------------------------------------------------- queueing a message for a customer
-- One row per enabled channel. Skips a customer who has switched reminders off, has no number or email for the channel,
-- or has already reached the daily limit. Messages inside the quiet hours wait until they end.
create or replace function app.enqueue_message(
  p_biz uuid, p_customer uuid, p_event text, p_vars jsonb, p_entity_type text, p_entity_id uuid,
  p_dedupe text, p_body_override text default null) returns integer
language plpgsql security definer set search_path = public as $$
declare
  ms record; cu record; ch text; v_to text; tpl record; v_body text; v_at timestamptz; v_n integer := 0; v_tz text; v_local time;
  v_today integer; v_shop text; v_subject text;
begin
  select * into ms from messaging_settings where business_id = p_biz;
  if not found then return 0; end if;
  select id, name, phone, email, reminders_enabled into cu from customers where id = p_customer and business_id = p_biz;
  if not found or not cu.reminders_enabled then return 0; end if;
  select name into v_shop from businesses where id = p_biz;
  v_tz := app.tz(p_biz);
  v_at := now();
  if ms.quiet_start is not null and ms.quiet_end is not null then
    v_local := (now() at time zone v_tz)::time;
    if ms.quiet_start < ms.quiet_end then
      if v_local >= ms.quiet_start and v_local < ms.quiet_end then
        v_at := ((((now() at time zone v_tz)::date)::timestamp + ms.quiet_end::interval) at time zone v_tz);
      end if;
    else
      if v_local >= ms.quiet_start then
        v_at := ((((now() at time zone v_tz)::date + 1)::timestamp + ms.quiet_end::interval) at time zone v_tz);
      elsif v_local < ms.quiet_end then
        v_at := ((((now() at time zone v_tz)::date)::timestamp + ms.quiet_end::interval) at time zone v_tz);
      end if;
    end if;
  end if;

  select count(*) into v_today from message_outbox
  where business_id = p_biz and customer_id = p_customer and status <> 'cancelled'
    and (created_at at time zone v_tz)::date = (now() at time zone v_tz)::date;
  if v_today >= ms.max_per_day then return 0; end if;

  foreach ch in array array['sms', 'whatsapp', 'email'] loop
    continue when (ch = 'sms' and not ms.sms_enabled) or (ch = 'whatsapp' and not ms.whatsapp_enabled) or (ch = 'email' and not ms.email_enabled);
    v_to := case when ch = 'email' then nullif(trim(coalesce(cu.email, '')), '') else app.normalize_phone(cu.phone) end;
    continue when v_to is null;
    v_body := p_body_override;
    v_subject := coalesce(v_shop, 'Message');
    if v_body is null then
      select * into tpl from message_templates where business_id = p_biz and event_type = p_event and channel = ch;
      if found then
        if not tpl.is_active then continue; end if;
        v_subject := coalesce(tpl.subject, v_subject);
      end if;
      v_body := app.render_message(coalesce(tpl.body, app.message_default(p_event)),
                                   p_vars || jsonb_build_object('name', cu.name, 'shop', coalesce(v_shop, '')));
    end if;
    insert into message_outbox(business_id, customer_id, channel, event_type, recipient, subject, body, scheduled_at,
                               entity_type, entity_id, dedupe_key, created_by)
    values (p_biz, p_customer, ch, p_event, v_to, case when ch = 'email' then v_subject end,
            v_body, v_at, p_entity_type, p_entity_id, p_dedupe || ':' || ch, auth.uid())
    on conflict (business_id, dedupe_key) where dedupe_key is not null do nothing;
    if found then v_n := v_n + 1; end if;
  end loop;
  return v_n;
end $$;

-- ---------------------------------------------------------------- event hooks (run when the transaction commits)
-- The sale and its ledger entries are written by several statements, so these read the final rows at commit time.
create or replace function app.on_sale_committed() returns trigger
language plpgsql security definer set search_path = public as $$
declare s record; c record; v_pct numeric; v_name text; v_bal numeric;
begin
  select * into s from sales where id = new.id;
  if not found or s.status <> 'completed' or s.total <= 0 then return null; end if;
  select * into c from app.event_cfg(s.business_id, 'sale_created');
  if c.enabled then
    perform app.notify(s.business_id, s.branch_id, 'sale_created', 'info', 'New sale ' || s.invoice_no, 'Total ' || to_char(s.total, 'FM999G999G990D00'),
                       'sale', s.id, 'managers', null, 'sale:' || s.id);
  end if;
  select * into c from app.event_cfg(s.business_id, 'big_sale');
  if c.enabled and c.threshold is not null and s.total >= c.threshold then
    perform app.notify(s.business_id, s.branch_id, 'big_sale', 'info', 'Large sale ' || s.invoice_no, 'Total ' || to_char(s.total, 'FM999G999G990D00'),
                       'sale', s.id, 'managers', null, 'bigsale:' || s.id);
  end if;
  select * into c from app.event_cfg(s.business_id, 'big_discount');
  v_pct := case when s.subtotal > 0 then (s.item_discount + s.invoice_discount) / s.subtotal * 100 else 0 end;
  if c.enabled and c.threshold is not null and v_pct >= c.threshold and v_pct > 0 then
    perform app.notify(s.business_id, s.branch_id, 'big_discount', 'warning', 'Large discount on ' || s.invoice_no,
                       round(v_pct, 1) || ' percent discount (' || to_char(s.item_discount + s.invoice_discount, 'FM999G999G990D00') || ').',
                       'sale', s.id, 'managers', null, 'bigdisc:' || s.id);
  end if;
  select * into c from app.event_cfg(s.business_id, 'due_increase');
  if c.enabled and c.threshold is not null and s.due_amount >= c.threshold and s.sale_type = 'regular' then
    select name into v_name from customers where id = s.customer_id;
    perform app.notify(s.business_id, s.branch_id, 'due_increase', 'warning', 'Large credit sale ' || s.invoice_no,
                       coalesce(v_name, 'Customer') || ' owes ' || to_char(s.due_amount, 'FM999G999G990D00') || ' on this invoice.',
                       'sale', s.id, 'managers', null, 'due:' || s.id);
  end if;
  if s.customer_id is not null and s.sale_type = 'regular' then
    select coalesce(sum(debit - credit), 0) into v_bal from customer_ledger where customer_id = s.customer_id;
    perform app.enqueue_message(s.business_id, s.customer_id, 'sale_confirmation',
      jsonb_build_object('invoice', s.invoice_no, 'amount', to_char(s.total, 'FM999G999G990D00'), 'paid', to_char(s.paid_amount, 'FM999G999G990D00'),
                         'due', to_char(s.due_amount, 'FM999G999G990D00'), 'balance', to_char(v_bal, 'FM999G999G990D00'),
                         'date', to_char(s.sale_date, 'DD Mon YYYY')), 'sale', s.id, 'sale:' || s.id);
  end if;
  return null;
end $$;
drop trigger if exists sales_committed on public.sales;
create constraint trigger sales_committed after insert on public.sales
  deferrable initially deferred for each row execute function app.on_sale_committed();

create or replace function app.on_payment_committed() returns trigger
language plpgsql security definer set search_path = public as $$
declare pm record; v_bal numeric;
begin
  select * into pm from customer_payments where id = new.id;
  if not found or pm.status = 'void' then return null; end if;
  select coalesce(sum(debit - credit), 0) into v_bal from customer_ledger where customer_id = pm.customer_id;
  perform app.enqueue_message(pm.business_id, pm.customer_id, 'payment_received',
    jsonb_build_object('amount', to_char(pm.amount, 'FM999G999G990D00'), 'receipt', pm.receipt_no,
                       'balance', to_char(v_bal, 'FM999G999G990D00'), 'date', to_char(pm.payment_date, 'DD Mon YYYY')),
    'customer_payment', pm.id, 'pay:' || pm.id);
  return null;
end $$;
drop trigger if exists customer_payments_committed on public.customer_payments;
create constraint trigger customer_payments_committed after insert on public.customer_payments
  deferrable initially deferred for each row execute function app.on_payment_committed();

create or replace function app.on_installment_payment_committed() returns trigger
language plpgsql security definer set search_path = public as $$
declare pm record; v_bal numeric;
begin
  select * into pm from installment_payments where id = new.id;
  if not found then return null; end if;
  select coalesce(sum(debit - credit), 0) into v_bal from customer_ledger where customer_id = pm.customer_id;
  perform app.enqueue_message(pm.business_id, pm.customer_id, 'payment_received',
    jsonb_build_object('amount', to_char(pm.amount, 'FM999G999G990D00'), 'receipt', pm.receipt_no,
                       'balance', to_char(v_bal, 'FM999G999G990D00'), 'date', to_char(pm.payment_date, 'DD Mon YYYY')),
    'installment_payment', pm.id, 'ipay:' || pm.id);
  return null;
end $$;
drop trigger if exists installment_payments_committed on public.installment_payments;
create constraint trigger installment_payments_committed after insert on public.installment_payments
  deferrable initially deferred for each row execute function app.on_installment_payment_committed();

create or replace function app.on_return_committed() returns trigger
language plpgsql security definer set search_path = public as $$
declare r record;
begin
  select * into r from sales_returns where id = new.id;
  if not found or r.customer_id is null then return null; end if;
  perform app.enqueue_message(r.business_id, r.customer_id, 'return_confirmation',
    jsonb_build_object('amount', to_char(r.total, 'FM999G999G990D00'), 'receipt', r.return_no, 'date', to_char(r.return_date, 'DD Mon YYYY')),
    'sales_return', r.id, 'ret:' || r.id);
  return null;
end $$;
drop trigger if exists sales_returns_committed on public.sales_returns;
create constraint trigger sales_returns_committed after insert on public.sales_returns
  deferrable initially deferred for each row execute function app.on_return_committed();

-- Stock crossing a limit
create or replace function app.on_stock_level_change() returns trigger
language plpgsql security definer set search_path = public as $$
declare pr record; v_biz uuid; v_branch text; c record; v_day text;
begin
  if new.quantity = old.quantity then return new; end if;
  select name, low_stock_limit, track_stock, business_id into pr from products where id = new.product_id;
  if not found or not pr.track_stock then return new; end if;
  v_biz := pr.business_id;
  select name into v_branch from branches where id = new.branch_id;
  v_day := to_char(app.today(v_biz), 'YYYY-MM-DD');
  if new.quantity <= 0 and old.quantity > 0 then
    perform app.notify(v_biz, new.branch_id, 'out_of_stock', 'critical', pr.name || ' is out of stock', 'At ' || coalesce(v_branch, 'a location') || '.',
                       'product', new.product_id, 'all', null, 'oos:' || new.product_id || ':' || new.branch_id || ':' || v_day);
  elsif new.quantity > 0 and pr.low_stock_limit > 0 and new.quantity <= pr.low_stock_limit and old.quantity > pr.low_stock_limit then
    perform app.notify(v_biz, new.branch_id, 'low_stock', 'warning', pr.name || ' is running low',
                       new.quantity || ' left at ' || coalesce(v_branch, 'a location') || ' (limit ' || pr.low_stock_limit || ').',
                       'product', new.product_id, 'all', null, 'low:' || new.product_id || ':' || new.branch_id || ':' || v_day);
  end if;
  return new;
end $$;
drop trigger if exists stock_levels_alerts on public.stock_levels;
create trigger stock_levels_alerts after update of quantity on public.stock_levels
  for each row execute function app.on_stock_level_change();

create or replace function app.on_stock_movement() returns trigger
language plpgsql security definer set search_path = public as $$
declare c record; v_val numeric; v_name text;
begin
  if new.bucket <> 'quantity' or new.quantity >= 0 or new.movement_type not in ('adjust_damage', 'adjust_loss', 'adjust_expired', 'adjust_decrease') then
    return new;
  end if;
  select * into c from app.event_cfg(new.business_id, 'abnormal_adjustment');
  v_val := -new.quantity * new.unit_cost;
  if c.enabled and c.threshold is not null and v_val >= c.threshold then
    select name into v_name from products where id = new.product_id;
    perform app.notify(new.business_id, new.branch_id, 'abnormal_adjustment', 'warning', 'Large stock write-down: ' || coalesce(v_name, 'product'),
                       to_char(-new.quantity, 'FM999G990D###') || ' units (' || to_char(v_val, 'FM999G999G990D00') || ' at cost).',
                       'product', new.product_id, 'managers', null, 'adj:' || new.id);
  end if;
  return new;
end $$;
drop trigger if exists stock_movements_alerts on public.stock_movements;
create trigger stock_movements_alerts after insert on public.stock_movements
  for each row execute function app.on_stock_movement();

create or replace function app.on_day_closed() returns trigger
language plpgsql security definer set search_path = public as $$
declare b text;
begin
  select name into b from branches where id = new.branch_id;
  perform app.notify(new.business_id, new.branch_id, 'day_closed', case when coalesce(new.difference, 0) <> 0 then 'warning' else 'info' end,
                     'Day closed: ' || coalesce(b, 'branch') || ' ' || new.closing_date,
                     case when coalesce(new.difference, 0) <> 0 then 'Cash difference ' || to_char(new.difference, 'FM999G999G990D00') else 'Cash matched.' end,
                     'day_closing', new.id, 'managers', null, 'closed:' || new.id);
  return new;
end $$;
drop trigger if exists day_closings_alerts on public.day_closings;
create trigger day_closings_alerts after insert on public.day_closings
  for each row execute function app.on_day_closed();

-- ---------------------------------------------------------------- scheduled style alerts (safe to run often)
-- The app calls this when it opens. It can also run from a scheduled job. Every alert has a date based key, so repeating
-- the call never creates duplicates.
create or replace function public.refresh_alerts() returns jsonb
language plpgsql security definer set search_path = public as $$
declare
  v_biz uuid := app.current_business_id(); v_today date; v_tz text; c record; r record; v_n integer := 0; v_hour integer; v_week text;
begin
  if v_biz is null then raise exception 'You are not part of a business yet.'; end if;
  v_today := app.today(v_biz); v_tz := app.tz(v_biz);
  v_week := to_char(v_today, 'IYYY-IW');
  update approval_requests set status = 'expired' where business_id = v_biz and status in ('pending', 'approved') and expires_at < now();

  select * into c from app.event_cfg(v_biz, 'installment_due_today');
  if c.enabled then
    select count(*) as n, coalesce(sum(remaining), 0) as amt into r
    from installment_items_view where business_id = v_biz and status in ('pending', 'partial') and plan_status = 'active' and due_date = v_today;
    if r.n > 0 then
      perform app.notify(v_biz, null, 'installment_due_today', 'info', r.n || ' installment(s) due today',
                         'Total ' || to_char(r.amt, 'FM999G999G990D00') || ' to collect.', null, null, 'managers', null, 'inst_today:' || v_today);
      v_n := v_n + 1;
    end if;
  end if;

  select * into c from app.event_cfg(v_biz, 'installment_overdue');
  if c.enabled then
    for r in
      select plan_id, plan_no, customer_name, branch_id, count(*) as n, sum(remaining) as amt, max(v_today - due_date) as days
      from installment_items_view
      where business_id = v_biz and status in ('pending', 'partial') and plan_status = 'active' and due_date < v_today
      group by plan_id, plan_no, customer_name, branch_id
    loop
      perform app.notify(v_biz, r.branch_id, 'installment_overdue', case when r.days > 30 then 'critical' else 'warning' end,
                         r.customer_name || ': ' || r.n || ' installment(s) overdue',
                         r.plan_no || ', ' || to_char(r.amt, 'FM999G999G990D00') || ' overdue, oldest ' || r.days || ' day(s).',
                         'installment_plan', r.plan_id, 'managers', null, 'inst_over:' || r.plan_id || ':' || v_today);
      v_n := v_n + 1;
    end loop;
  end if;

  select * into c from app.event_cfg(v_biz, 'purchase_due');
  if c.enabled then
    for r in select pu.id, pu.purchase_no, pu.due_amount, pu.branch_id, s.name as supplier, v_today - pu.payment_due_date as late
             from purchases pu join suppliers s on s.id = pu.supplier_id
             where pu.business_id = v_biz and pu.status = 'received' and pu.due_amount > 0 and pu.payment_due_date < v_today
    loop
      perform app.notify(v_biz, r.branch_id, 'purchase_due', 'critical', 'Supplier bill overdue: ' || r.supplier,
                         r.purchase_no || ', ' || to_char(r.due_amount, 'FM999G999G990D00') || ', ' || r.late || ' day(s) late.',
                         'purchase', r.id, 'managers', null, 'bill_over:' || r.id || ':' || v_week);
      v_n := v_n + 1;
    end loop;
  end if;

  select * into c from app.event_cfg(v_biz, 'supplier_payment_due');
  if c.enabled then
    for r in select pu.id, pu.purchase_no, pu.due_amount, pu.branch_id, s.name as supplier, pu.payment_due_date - v_today as soon
             from purchases pu join suppliers s on s.id = pu.supplier_id
             where pu.business_id = v_biz and pu.status = 'received' and pu.due_amount > 0
               and pu.payment_due_date between v_today and v_today + coalesce(c.threshold, 3)::integer
    loop
      perform app.notify(v_biz, r.branch_id, 'supplier_payment_due', 'warning', 'Pay ' || r.supplier || case when r.soon = 0 then ' today' else ' in ' || r.soon || ' day(s)' end,
                         r.purchase_no || ', ' || to_char(r.due_amount, 'FM999G999G990D00') || '.', 'purchase', r.id, 'managers', null, 'bill_soon:' || r.id);
      v_n := v_n + 1;
    end loop;
  end if;

  select * into c from app.event_cfg(v_biz, 'day_closing_pending');
  v_hour := extract(hour from now() at time zone v_tz)::integer;
  if c.enabled and v_hour >= coalesce(c.threshold, 21)::integer then
    for r in
      select b.id, b.name from branches b
      where b.business_id = v_biz and b.is_active and b.allow_sales
        and exists (select 1 from sales s where s.branch_id = b.id and s.status = 'completed' and (s.sale_date at time zone v_tz)::date = v_today)
        and not exists (select 1 from day_closings d where d.branch_id = b.id and d.closing_date = v_today and d.status = 'closed')
    loop
      perform app.notify(v_biz, r.id, 'day_closing_pending', 'warning', 'Day not closed: ' || r.name, 'There were sales today but the day has not been closed.',
                         'branch', r.id, 'managers', null, 'close_pending:' || r.id || ':' || v_today);
      v_n := v_n + 1;
    end loop;
  end if;
  return jsonb_build_object('checked', true, 'alerts', v_n);
end $$;

-- ---------------------------------------------------------------- reminders into the outbox
-- Installment reminders use the rules and wording already set in Settings > Installments.
create or replace function public.queue_installment_reminders(p_date date default null) returns jsonb
language plpgsql security definer set search_path = public as $$
declare v_biz uuid; v_today date; x jsonb; v_n integer := 0; v_added integer;
begin
  v_biz := app.require_perm('installments.view');
  v_today := coalesce(p_date, app.today(v_biz));
  for x in select e.value from jsonb_array_elements(public.installment_reminders(v_today)) as e(value) loop
    v_added := app.enqueue_message(v_biz, (x->>'customer_id')::uuid, 'installment_' || (x->>'kind'),
                 '{}'::jsonb, 'installment_item', (x->>'item_id')::uuid,
                 'inst:' || (x->>'item_id') || ':' || (x->>'kind') || ':' || v_today, x->>'message');
    v_n := v_n + v_added;
  end loop;
  return jsonb_build_object('queued', v_n);
end $$;

-- Customers whose oldest open invoice is at least p_min_days old and who owe at least p_min_amount. Once a week each.
create or replace function public.queue_due_reminders(p_min_days integer default 7, p_min_amount numeric default 1) returns jsonb
language plpgsql security definer set search_path = public as $$
declare v_biz uuid; v_tz text; v_today date; r record; v_n integer := 0; v_week text;
begin
  v_biz := app.require_perm('customers.payment');
  v_tz := app.tz(v_biz); v_today := app.today(v_biz); v_week := to_char(v_today, 'IYYY-IW');
  for r in
    select c.id, coalesce(sum(l.debit - l.credit), 0) as bal
    from customers c join customer_ledger l on l.customer_id = c.id
    where c.business_id = v_biz and c.is_active and c.reminders_enabled
    group by c.id
    having coalesce(sum(l.debit - l.credit), 0) >= p_min_amount
       and exists (select 1 from sales s where s.customer_id = c.id and s.status = 'completed' and s.sale_type = 'regular'
                   and s.due_amount > 0 and v_today - (s.sale_date at time zone v_tz)::date >= p_min_days)
  loop
    v_n := v_n + app.enqueue_message(v_biz, r.id, 'due_reminder', jsonb_build_object('balance', to_char(r.bal, 'FM999G999G990D00')),
                                     'customer', r.id, 'due:' || r.id || ':' || v_week);
  end loop;
  return jsonb_build_object('queued', v_n);
end $$;

-- ---------------------------------------------------------------- outbox control
create or replace function public.cancel_outbox(p_id uuid) returns void
language plpgsql security definer set search_path = public as $$
declare v_biz uuid;
begin
  v_biz := app.require_perm('notifications.manage');
  update message_outbox set status = 'cancelled' where id = p_id and business_id = v_biz and status in ('queued', 'failed');
  if not found then raise exception 'Only a waiting or failed message can be cancelled.'; end if;
end $$;

create or replace function public.retry_outbox(p_id uuid) returns void
language plpgsql security definer set search_path = public as $$
declare v_biz uuid;
begin
  v_biz := app.require_perm('notifications.manage');
  update message_outbox set status = 'queued', error = null, scheduled_at = now() where id = p_id and business_id = v_biz and status = 'failed';
  if not found then raise exception 'Only a failed message can be retried.'; end if;
end $$;

create or replace function public.outbox_summary() returns jsonb
language plpgsql stable security definer set search_path = public as $$
declare v_biz uuid;
begin
  v_biz := app.require_perm('customers.view');
  return jsonb_build_object(
    'queued', (select count(*) from message_outbox where business_id = v_biz and status in ('queued', 'sending')),
    'sent_today', (select count(*) from message_outbox where business_id = v_biz and status in ('sent', 'delivered')
                   and (sent_at at time zone app.tz(v_biz))::date = app.today(v_biz)),
    'failed', (select count(*) from message_outbox where business_id = v_biz and status = 'failed'));
end $$;

-- ---------------------------------------------------------------- hand-off to the delivery functions (service role only)
create or replace function public.claim_outbox(p_business uuid default null, p_limit integer default 50) returns setof public.message_outbox
language plpgsql security definer set search_path = public as $$
begin
  return query
  update message_outbox m set status = 'sending', attempts = m.attempts + 1
  where m.id in (select id from message_outbox where status = 'queued' and scheduled_at <= now() and (p_business is null or business_id = p_business)
                 order by scheduled_at limit least(greatest(p_limit, 1), 200) for update skip locked)
  returning m.*;
end $$;

create or replace function public.complete_outbox(p_id uuid, p_status text, p_ref text default null, p_error text default null) returns void
language plpgsql security definer set search_path = public as $$
declare m record; v_item record;
begin
  if p_status not in ('sent', 'delivered', 'failed', 'skipped') then raise exception 'Invalid status.'; end if;
  select * into m from message_outbox where id = p_id for update;
  if not found then raise exception 'Message not found.'; end if;
  if p_status = 'failed' and m.attempts < 3 then
    update message_outbox set status = 'queued', error = left(p_error, 500), scheduled_at = now() + make_interval(mins => 5 * m.attempts) where id = p_id;
    return;
  end if;
  update message_outbox set status = p_status, provider_ref = p_ref, error = left(p_error, 500),
         sent_at = case when p_status in ('sent', 'delivered') then now() else sent_at end where id = p_id;
  if p_status in ('sent', 'delivered') and m.entity_type = 'installment_item' then
    select plan_id into v_item from installment_items where id = m.entity_id;
    if found then
      insert into installment_reminder_log(business_id, plan_id, item_id, customer_id, kind, channel, message, sent_by)
      values (m.business_id, v_item.plan_id, m.entity_id, m.customer_id, replace(m.event_type, 'installment_', ''), m.channel, m.body, null);
    end if;
  end if;
end $$;

create or replace function public.register_device_token(p_token text, p_platform text) returns void
language plpgsql security definer set search_path = public as $$
declare v_biz uuid := app.current_business_id();
begin
  if v_biz is null then raise exception 'You are not part of a business yet.'; end if;
  if nullif(trim(coalesce(p_token, '')), '') is null then raise exception 'Missing device token.'; end if;
  insert into device_tokens(business_id, user_id, token, platform) values (v_biz, auth.uid(), p_token, p_platform)
  on conflict (user_id, token) do update set last_seen = now(), business_id = excluded.business_id, platform = excluded.platform;
end $$;

create or replace function public.unregister_device_token(p_token text) returns void
language sql security definer set search_path = public as $$
  delete from device_tokens where user_id = auth.uid() and token = p_token
$$;
