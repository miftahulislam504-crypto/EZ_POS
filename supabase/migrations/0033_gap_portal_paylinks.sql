-- EZ POS - Gap pass - 0033: customer portal and online payment links.
-- Applies on top of 0032.
--
-- Security design
--   A link carries a random token (two random UUIDs, 244 bits). Only the SHA-256 hash of the token is stored, so a database
--   read cannot reveal a working link; the token is shown once, when the link is created. The public functions
--   (portal_data, payment_link_public, submit_payment_claim) are the only things the anonymous role may run, and each of them
--   answers only for the one customer or payment the token belongs to. A revoked, expired or unknown token gets the same answer.
--
-- Payment links and real gateways
--   A link can be settled three ways: (1) a staff member confirms a payment they have seen (cash book entry is made by the
--   existing payment functions); (2) the customer sends their transaction ID on the link page and staff confirm it; (3) a
--   payment gateway calls the payment-webhook function, which checks a signature and settles the link. Creating a gateway
--   checkout session needs the merchant's own gateway account and keys, which this project does not have.

create or replace function app.token_hash(p_token text) returns text
language sql immutable as $$ select encode(sha256(convert_to(coalesce(p_token, ''), 'UTF8')), 'hex') $$;

create or replace function app.new_token() returns text
language sql volatile as $$ select replace(gen_random_uuid()::text || gen_random_uuid()::text, '-', '') $$;

-- Run existing per-person functions as the business owner inside one transaction (used by the webhook and the shop channel).
-- Returns the previous identity so app.restore_identity can put it back.
create or replace function app.impersonate_owner(p_biz uuid) returns text[]
language plpgsql security definer set search_path = public as $$
declare v_owner uuid; v_prev text[] := array[coalesce(current_setting('request.jwt.claim.sub', true), ''), coalesce(current_setting('request.jwt.claims', true), '')];
begin
  select user_id into v_owner from business_members where business_id = p_biz and role = 'owner' and is_active order by created_at limit 1;
  if v_owner is null then raise exception 'This business has no active owner.'; end if;
  perform set_config('request.jwt.claim.sub', v_owner::text, true);
  perform set_config('request.jwt.claims', jsonb_build_object('sub', v_owner, 'role', 'authenticated')::text, true);
  return v_prev;
end $$;
create or replace function app.restore_identity(p_prev text[]) returns void
language plpgsql security definer set search_path = public as $$
begin
  perform set_config('request.jwt.claim.sub', p_prev[1], true);
  perform set_config('request.jwt.claims', p_prev[2], true);
end $$;

-- Secrets for integrations (webhook signing keys). No select policy exists, so only the service role and the functions below can read them.
create table if not exists public.integration_secrets (
  business_id uuid not null references public.businesses(id) on delete cascade,
  kind text not null,
  secret text not null,
  rotated_at timestamptz not null default now(),
  primary key (business_id, kind)
);
alter table public.integration_secrets enable row level security;

-- ---------------------------------------------------------------- customer portal
create table if not exists public.portal_links (
  id uuid primary key default gen_random_uuid(),
  business_id uuid not null references public.businesses(id) on delete cascade,
  customer_id uuid not null references public.customers(id) on delete cascade,
  token_hash text not null unique,
  label text,
  expires_at timestamptz not null,
  revoked_at timestamptz,
  revoked_by uuid,
  last_used_at timestamptz,
  use_count integer not null default 0,
  created_by uuid,
  created_at timestamptz not null default now()
);
create index if not exists portal_links_customer on public.portal_links(business_id, customer_id);
alter table public.portal_links enable row level security;
drop policy if exists portal_links_sel on public.portal_links;
create policy portal_links_sel on public.portal_links for select to authenticated
  using (business_id = app.current_business_id() and app.has_perm('portal.manage'));

-- Payload: {customer_id, days? (default 30, at most 365), label?}. The token is returned once and is not stored.
create or replace function public.create_portal_link(p jsonb) returns jsonb
language plpgsql security definer set search_path = public as $$
declare v_biz uuid; v_days integer := coalesce(nullif(p->>'days', '')::integer, 30); v_tok text := app.new_token(); v_id uuid; v_exp timestamptz;
begin
  v_biz := app.require_perm('portal.manage');
  if v_days < 1 or v_days > 365 then raise exception 'A link can last from 1 to 365 days.'; end if;
  if not exists (select 1 from customers where id = (p->>'customer_id')::uuid and business_id = v_biz) then raise exception 'Customer not found.'; end if;
  v_exp := now() + make_interval(days => v_days);
  insert into portal_links(business_id, customer_id, token_hash, label, expires_at, created_by)
  values (v_biz, (p->>'customer_id')::uuid, app.token_hash(v_tok), nullif(btrim(coalesce(p->>'label', '')), ''), v_exp, auth.uid()) returning id into v_id;
  perform app.log(v_biz, 'portal.create', 'portal_link', v_id, jsonb_build_object('customer', p->>'customer_id', 'days', v_days));
  return jsonb_build_object('id', v_id, 'token', v_tok, 'path', '/portal/' || v_tok, 'expires_at', v_exp);
end $$;

create or replace function public.revoke_portal_link(p_id uuid) returns void
language plpgsql security definer set search_path = public as $$
declare v_biz uuid;
begin
  v_biz := app.require_perm('portal.manage');
  update portal_links set revoked_at = now(), revoked_by = auth.uid() where id = p_id and business_id = v_biz and revoked_at is null;
  if not found then raise exception 'Link not found, or already revoked.'; end if;
  perform app.log(v_biz, 'portal.revoke', 'portal_link', p_id);
end $$;

-- What a person sees in the staff screen: links without tokens.
create or replace function public.portal_links_for(p_customer uuid) returns table(id uuid, label text, expires_at timestamptz, revoked_at timestamptz, last_used_at timestamptz, use_count integer, created_at timestamptz, status text)
language plpgsql stable security definer set search_path = public as $$
declare v_biz uuid;
begin
  v_biz := app.require_perm('portal.manage');
  return query select l.id, l.label, l.expires_at, l.revoked_at, l.last_used_at, l.use_count, l.created_at,
    case when l.revoked_at is not null then 'revoked' when l.expires_at <= now() then 'expired' else 'active' end
  from portal_links l where l.business_id = v_biz and l.customer_id = p_customer order by l.created_at desc;
end $$;

-- Public: everything one customer may see about their own account. No personal documents (NID, photos) are ever included.
create or replace function public.portal_data(p_token text) returns jsonb
language plpgsql security definer set search_path = public as $$
declare l record; b record; c record; v_bal numeric; v_tz text;
begin
  select * into l from portal_links where token_hash = app.token_hash(p_token) and revoked_at is null and expires_at > now();
  if not found then raise exception 'This link is not valid or has expired.'; end if;
  update portal_links set last_used_at = now(), use_count = use_count + 1 where id = l.id;
  select name, logo_url, phone, address, currency, settings into b from businesses where id = l.business_id;
  select name, code, phone into c from customers where id = l.customer_id;
  v_bal := app.customer_balance(l.business_id, l.customer_id);
  return jsonb_build_object(
    'business', jsonb_build_object('name', b.name, 'logo_url', b.logo_url, 'phone', b.phone, 'address', b.address, 'currency', b.currency),
    'customer', jsonb_build_object('name', c.name, 'code', c.code, 'phone', c.phone),
    'owed', greatest(v_bal, 0), 'advance', greatest(-v_bal, 0), 'as_of', now(), 'expires_at', l.expires_at,
    'pay_info', b.settings->'online_payment'->'instructions',
    'invoices', coalesce((select jsonb_agg(jsonb_build_object('invoice_no', s.invoice_no, 'date', s.sale_date, 'total', s.total, 'paid', s.paid_amount,
                'due', s.due_amount, 'type', s.sale_type) order by s.sale_date desc)
        from (select * from sales where business_id = l.business_id and customer_id = l.customer_id and status = 'completed' order by sale_date desc limit 50) s), '[]'::jsonb),
    'payments', coalesce((select jsonb_agg(jsonb_build_object('receipt_no', x.receipt_no, 'date', x.payment_date, 'amount', x.amount) order by x.payment_date desc)
        from (select receipt_no, payment_date, amount from customer_payments where business_id = l.business_id and customer_id = l.customer_id and status = 'active'
              union all select receipt_no, payment_date, amount from installment_payments where business_id = l.business_id and customer_id = l.customer_id
              order by payment_date desc limit 30) x), '[]'::jsonb),
    'plans', coalesce((select jsonb_agg(jsonb_build_object(
          'plan_no', pl.plan_no, 'status', pl.status, 'total_payable', pl.total_payable, 'paid', pl.paid_amount,
          'remaining', coalesce((select sum(i.amount - i.paid_amount) from installment_items i where i.plan_id = pl.id and i.status in ('pending', 'partial')), 0),
          'overdue', coalesce((select sum(i.amount - i.paid_amount) from installment_items i where i.plan_id = pl.id and i.status in ('pending', 'partial') and i.due_date < current_date), 0),
          'late_fee_open', coalesce((select sum(f.amount - f.paid_amount) from installment_late_fees f where f.plan_id = pl.id and f.status = 'open'), 0),
          'next_due', (select jsonb_build_object('due_date', i.due_date, 'amount', i.amount - i.paid_amount) from installment_items i
                       where i.plan_id = pl.id and i.status in ('pending', 'partial') order by i.due_date limit 1),
          'schedule', coalesce((select jsonb_agg(jsonb_build_object('no', i.seq, 'due_date', i.due_date, 'amount', i.amount, 'paid', i.paid_amount, 'status', i.status) order by i.seq)
                                from installment_items i where i.plan_id = pl.id), '[]'::jsonb)) order by pl.created_at desc)
        from installment_plans pl where pl.business_id = l.business_id and pl.customer_id = l.customer_id and pl.status in ('active', 'completed')), '[]'::jsonb));
end $$;

-- ---------------------------------------------------------------- online payment links
create table if not exists public.payment_links (
  id uuid primary key default gen_random_uuid(),
  business_id uuid not null references public.businesses(id) on delete cascade,
  customer_id uuid not null references public.customers(id) on delete cascade,
  link_type text not null check (link_type in ('invoice', 'installment', 'amount')),
  sale_id uuid references public.sales(id) on delete set null,
  plan_id uuid references public.installment_plans(id) on delete set null,
  amount numeric(14,2) not null check (amount > 0),
  description text,
  token_hash text not null unique,
  status text not null default 'active' check (status in ('active', 'claimed', 'paid', 'cancelled', 'expired')),
  expires_at timestamptz not null,
  opened_at timestamptz,
  claim_ref text,
  claim_name text,
  claim_phone text,
  claimed_at timestamptz,
  provider text,
  provider_ref text,
  review_note text,
  paid_at timestamptz,
  receipt_no text,
  created_by uuid,
  created_at timestamptz not null default now()
);
create index if not exists payment_links_biz on public.payment_links(business_id, status, created_at desc);
alter table public.payment_links enable row level security;
drop policy if exists payment_links_sel on public.payment_links;
create policy payment_links_sel on public.payment_links for select to authenticated
  using (business_id = app.current_business_id() and app.has_perm('paylinks.manage'));

create or replace view public.payment_links_view with (security_invoker = true) as
select l.id, l.business_id, l.customer_id, c.name as customer_name, c.phone as customer_phone, l.link_type, l.sale_id, s.invoice_no, l.plan_id, pl.plan_no,
       l.amount, l.description, l.expires_at, l.opened_at, l.claim_ref, l.claim_name, l.claim_phone, l.claimed_at, l.provider, l.provider_ref,
       l.review_note, l.paid_at, l.receipt_no, l.created_at,
       case when l.status in ('active') and l.expires_at <= now() then 'expired' else l.status end as status
from public.payment_links l join public.customers c on c.id = l.customer_id
left join public.sales s on s.id = l.sale_id left join public.installment_plans pl on pl.id = l.plan_id;

-- Payload: {customer_id, amount, sale_id? | plan_id?, description?, days? (default 7, at most 90)}
-- A link for an invoice or a plan cannot ask for more than is still owed. The token is returned once.
create or replace function public.create_payment_link(p jsonb) returns jsonb
language plpgsql security definer set search_path = public as $$
declare v_biz uuid; v_cust uuid := nullif(p->>'customer_id', '')::uuid; v_amt numeric := round(coalesce(nullif(p->>'amount', '')::numeric, 0), 2);
        v_sale uuid := nullif(p->>'sale_id', '')::uuid; v_plan uuid := nullif(p->>'plan_id', '')::uuid; v_days integer := coalesce(nullif(p->>'days', '')::integer, 7);
        v_type text; v_owed numeric; v_tok text := app.new_token(); v_id uuid; v_exp timestamptz; v_desc text := nullif(btrim(coalesce(p->>'description', '')), '');
begin
  v_biz := app.require_perm('paylinks.manage');
  if v_amt <= 0 then raise exception 'Enter an amount greater than zero.'; end if;
  if v_days < 1 or v_days > 90 then raise exception 'A payment link can last from 1 to 90 days.'; end if;
  if v_sale is not null and v_plan is not null then raise exception 'Choose an invoice or an installment plan, not both.'; end if;
  if v_sale is not null then
    select due_amount, customer_id, invoice_no into v_owed, v_cust, v_desc from sales where id = v_sale and business_id = v_biz and status = 'completed';
    if not found then raise exception 'Invoice not found.'; end if;
    if v_owed <= 0 then raise exception 'This invoice has nothing due.'; end if;
    if v_amt > v_owed + 0.004 then raise exception 'The invoice due is only %.', v_owed; end if;
    v_type := 'invoice'; v_desc := 'Invoice ' || v_desc;
  elsif v_plan is not null then
    select pl.customer_id, pl.plan_no into v_cust, v_desc from installment_plans pl where pl.id = v_plan and pl.business_id = v_biz and pl.status = 'active';
    if not found then raise exception 'Active installment plan not found.'; end if;
    select coalesce(sum(amount - paid_amount), 0) into v_owed from installment_items where plan_id = v_plan and status in ('pending', 'partial');
    if v_amt > v_owed + 0.004 then raise exception 'The plan balance is only %.', v_owed; end if;
    v_type := 'installment'; v_desc := 'Installment ' || v_desc;
  else
    if not exists (select 1 from customers where id = v_cust and business_id = v_biz) then raise exception 'Customer not found.'; end if;
    v_type := 'amount'; v_desc := coalesce(nullif(btrim(coalesce(p->>'description', '')), ''), 'Payment');
  end if;
  v_exp := now() + make_interval(days => v_days);
  insert into payment_links(business_id, customer_id, link_type, sale_id, plan_id, amount, description, token_hash, expires_at, created_by)
  values (v_biz, v_cust, v_type, v_sale, v_plan, v_amt, v_desc, app.token_hash(v_tok), v_exp, auth.uid()) returning id into v_id;
  perform app.log(v_biz, 'paylink.create', 'payment_link', v_id, jsonb_build_object('type', v_type, 'amount', v_amt));
  return jsonb_build_object('id', v_id, 'token', v_tok, 'path', '/pay/' || v_tok, 'expires_at', v_exp);
end $$;

create or replace function public.cancel_payment_link(p_id uuid, p_reason text default null) returns void
language plpgsql security definer set search_path = public as $$
declare v_biz uuid;
begin
  v_biz := app.require_perm('paylinks.manage');
  update payment_links set status = 'cancelled', review_note = coalesce(nullif(btrim(coalesce(p_reason, '')), ''), review_note)
  where id = p_id and business_id = v_biz and status in ('active', 'claimed');
  if not found then raise exception 'Link not found, or it is already paid or closed.'; end if;
  perform app.log(v_biz, 'paylink.cancel', 'payment_link', p_id, jsonb_build_object('reason', p_reason));
end $$;

-- Public page data. Shows no more than the link needs.
create or replace function public.payment_link_public(p_token text) returns jsonb
language plpgsql security definer set search_path = public as $$
declare l record; b record; c record; v_status text;
begin
  select * into l from payment_links where token_hash = app.token_hash(p_token);
  if not found then raise exception 'This link is not valid or has expired.'; end if;
  v_status := case when l.status = 'active' and l.expires_at <= now() then 'expired' else l.status end;
  if l.opened_at is null then update payment_links set opened_at = now() where id = l.id; end if;
  select name, logo_url, phone, settings into b from businesses where id = l.business_id;
  select name into c from customers where id = l.customer_id;
  return jsonb_build_object('status', v_status, 'amount', l.amount, 'description', l.description, 'expires_at', l.expires_at,
    'customer_name', c.name, 'business', jsonb_build_object('name', b.name, 'logo_url', b.logo_url, 'phone', b.phone),
    'instructions', b.settings->'online_payment'->'instructions', 'accounts', coalesce(b.settings->'online_payment'->'accounts', '[]'::jsonb),
    'claimed', l.status = 'claimed', 'paid_at', l.paid_at, 'receipt_no', l.receipt_no);
end $$;

-- Public: the customer says they have paid and gives the transaction ID. Nothing is recorded in the books until staff confirm.
create or replace function public.submit_payment_claim(p_token text, p_txn_ref text, p_payer_phone text default null, p_payer_name text default null) returns void
language plpgsql security definer set search_path = public as $$
declare l record;
begin
  if nullif(btrim(coalesce(p_txn_ref, '')), '') is null then raise exception 'Enter the transaction ID from your payment.'; end if;
  if length(p_txn_ref) > 80 then raise exception 'That transaction ID is too long.'; end if;
  select * into l from payment_links where token_hash = app.token_hash(p_token) for update;
  if not found or l.status not in ('active', 'claimed') or l.expires_at <= now() then raise exception 'This link is not valid or has expired.'; end if;
  update payment_links set status = 'claimed', claim_ref = btrim(p_txn_ref), claim_phone = left(nullif(btrim(coalesce(p_payer_phone, '')), ''), 20),
         claim_name = left(nullif(btrim(coalesce(p_payer_name, '')), ''), 80), claimed_at = now() where id = l.id;
  perform app.notify(l.business_id, null, 'payment_claim', 'info', 'Online payment to confirm',
    'A customer sent transaction ID ' || btrim(p_txn_ref) || ' for ' || l.description || ' (' || l.amount || ').', 'payment_link', l.id, 'managers', null, 'claim:' || l.id || ':' || btrim(p_txn_ref));
end $$;

-- Records the payment through the existing payment functions. client_ref is the link id, so the same link can never be booked twice.
create or replace function app.settle_payment_link(p_link uuid, p_account uuid, p_ref text) returns jsonb
language plpgsql security definer set search_path = public as $$
declare l record; r jsonb;
begin
  select * into l from payment_links where id = p_link for update;
  if not found then raise exception 'Payment link not found.'; end if;
  if l.status = 'paid' then return jsonb_build_object('receipt_no', l.receipt_no, 'duplicate', true); end if;
  if l.status = 'cancelled' then raise exception 'This link was cancelled.'; end if;
  if l.link_type = 'invoice' then
    r := public.record_customer_payment(jsonb_build_object('customer_id', l.customer_id, 'amount', l.amount, 'account_id', p_account, 'reference', p_ref,
          'note', 'Online payment link', 'client_ref', l.id, 'allocations', jsonb_build_array(jsonb_build_object('sale_id', l.sale_id, 'amount', l.amount))));
  elsif l.link_type = 'installment' then
    r := public.collect_installment(jsonb_build_object('plan_id', l.plan_id, 'amount', l.amount, 'account_id', p_account, 'reference', p_ref, 'note', 'Online payment link', 'client_ref', l.id));
  else
    r := public.record_customer_payment(jsonb_build_object('customer_id', l.customer_id, 'amount', l.amount, 'account_id', p_account, 'reference', p_ref,
          'note', 'Online payment link', 'client_ref', l.id));
  end if;
  update payment_links set status = 'paid', paid_at = now(), receipt_no = r->>'receipt_no', provider_ref = coalesce(provider_ref, p_ref) where id = l.id;
  return r;
end $$;

-- Staff confirm a payment they have seen (a claim, or money that arrived another way).
create or replace function public.confirm_payment_link(p_id uuid, p_account uuid, p_reference text default null) returns jsonb
language plpgsql security definer set search_path = public as $$
declare v_biz uuid; l record; r jsonb;
begin
  v_biz := app.require_perm('paylinks.manage');
  select * into l from payment_links where id = p_id and business_id = v_biz;
  if not found then raise exception 'Payment link not found.'; end if;
  if l.status not in ('active', 'claimed') then raise exception 'This link is already %.', l.status; end if;
  r := app.settle_payment_link(p_id, p_account, coalesce(nullif(btrim(coalesce(p_reference, '')), ''), l.claim_ref));
  perform app.log(v_biz, 'paylink.confirm', 'payment_link', p_id, jsonb_build_object('receipt_no', r->>'receipt_no'));
  return r;
end $$;

-- Online payment settings. Payload: {account_id (where online money lands), instructions, accounts: [{label, number}]}
create or replace function public.save_online_payment_settings(p jsonb) returns void
language plpgsql security definer set search_path = public as $$
declare v_biz uuid;
begin
  v_biz := app.require_perm('integrations.manage');
  if nullif(p->>'account_id', '') is not null then perform app.check_account(v_biz, (p->>'account_id')::uuid); end if;
  if jsonb_typeof(coalesce(p->'accounts', '[]'::jsonb)) <> 'array' then raise exception 'Accounts must be a list.'; end if;
  update businesses set settings = settings || jsonb_build_object(
    'online_payment_account_id', nullif(p->>'account_id', ''),
    'online_payment', jsonb_build_object('instructions', nullif(btrim(coalesce(p->>'instructions', '')), ''), 'accounts', coalesce(p->'accounts', '[]'::jsonb)))
  where id = v_biz;
  perform app.log(v_biz, 'settings.online_payment', 'business', v_biz, p);
end $$;

-- The signing key a payment gateway uses when it calls payment-webhook. Shown once; rotating replaces it.
create or replace function public.rotate_webhook_secret(p_kind text default 'payment') returns text
language plpgsql security definer set search_path = public as $$
declare v_biz uuid; v_secret text := app.new_token();
begin
  v_biz := app.require_perm('integrations.manage');
  if p_kind not in ('payment') then raise exception 'Unknown secret kind.'; end if;
  insert into integration_secrets(business_id, kind, secret) values (v_biz, p_kind, v_secret)
  on conflict (business_id, kind) do update set secret = excluded.secret, rotated_at = now();
  perform app.log(v_biz, 'integration.secret_rotate', 'business', v_biz, jsonb_build_object('kind', p_kind));
  return v_secret;
end $$;

-- Service role only (called by the payment-webhook function after it has checked the signature).
-- The link token travels in the gateway's merchant reference. Returns {ok, status, reason?}.
create or replace function public.settle_payment_link_system(p_token text, p_provider text, p_provider_ref text, p_amount numeric) returns jsonb
language plpgsql security definer set search_path = public as $$
declare l record; v_acc uuid; v_prev text[]; r jsonb; v_set jsonb;
begin
  select * into l from payment_links where token_hash = app.token_hash(p_token) for update;
  if not found then return jsonb_build_object('ok', false, 'reason', 'unknown_link'); end if;
  if l.status = 'paid' then return jsonb_build_object('ok', true, 'status', 'paid', 'duplicate', true); end if;
  if l.status = 'cancelled' then
    update payment_links set provider = p_provider, provider_ref = p_provider_ref, review_note = 'Money received for a cancelled link: ' || p_amount where id = l.id;
    return jsonb_build_object('ok', false, 'reason', 'link_cancelled');
  end if;
  if abs(coalesce(p_amount, 0) - l.amount) > 0.004 then
    update payment_links set status = 'claimed', provider = p_provider, provider_ref = p_provider_ref, claimed_at = now(),
           review_note = 'Gateway reported ' || coalesce(p_amount::text, 'no amount') || ' but the link asks for ' || l.amount where id = l.id;
    return jsonb_build_object('ok', false, 'reason', 'amount_mismatch', 'status', 'claimed');
  end if;
  select settings into v_set from businesses where id = l.business_id;
  v_acc := nullif(v_set->>'online_payment_account_id', '')::uuid;
  if v_acc is null then
    update payment_links set status = 'claimed', provider = p_provider, provider_ref = p_provider_ref, claimed_at = now(), review_note = 'No online payment account is set; confirm by hand.' where id = l.id;
    return jsonb_build_object('ok', false, 'reason', 'no_account', 'status', 'claimed');
  end if;
  v_prev := app.impersonate_owner(l.business_id);
  r := app.settle_payment_link(l.id, v_acc, p_provider_ref);
  perform app.restore_identity(v_prev);
  update payment_links set provider = p_provider, provider_ref = p_provider_ref where id = l.id;
  return jsonb_build_object('ok', true, 'status', 'paid', 'receipt_no', r->>'receipt_no');
end $$;
