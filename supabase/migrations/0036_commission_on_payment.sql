-- EZ POS - 0036: sales commission is earned when the customer pays, not when the sale is rung up.
-- Applies on top of 0035. Decision: commission follows the money that has actually been collected.
--
-- How it works
--   * At the sale, the rate and basis of every line are kept in commission_sale_basis (the most the sale can earn).
--   * The amount earned so far on a sale = what the sale could earn after returns x the share of the sale the customer has paid.
--     The share is 1 - (still due / what the customer owes on the sale after returns), so a part payment earns a part.
--   * app.sync_commission() works out that amount and writes one signed entry for the difference to what was booked before.
--     It can be run any number of times: when nothing changed, nothing is written.
--   * A trigger on sales runs it whenever the paid, due, returned or status figures change, so every way of getting paid
--     (customer payment, installment collection, payment reversal, return that settles a due, void) is covered without
--     touching the functions that do those things.
--   * Fully paid sales (cash, mobile, card) earn all of their commission at once, as before.
--   * A payment that is reversed takes its share of the commission back. Commission already paid out stays paid; the
--     take-back shows as a negative open amount that is netted in the next payout.
--
-- Entry types: sale (written before this change, kept), collection (earned on payment), return, void, correction (a payment was
-- reversed). The amount's sign tells earned from taken back. Nothing from 0031 is dropped.

alter table public.commission_entries drop constraint if exists commission_entries_entry_type_check;
alter table public.commission_entries add constraint commission_entries_entry_type_check
  check (entry_type in ('sale', 'collection', 'return', 'void', 'correction'));

-- What a sale can earn at most, with the rate and basis of each line (a later return uses the same rate).
create table if not exists public.commission_sale_basis (
  sale_id uuid primary key references public.sales(id) on delete cascade,
  business_id uuid not null references public.businesses(id) on delete cascade,
  branch_id uuid references public.branches(id) on delete set null,
  user_id uuid not null,
  potential numeric(14,2) not null,
  basis_total numeric(14,2) not null default 0,
  details jsonb not null default '[]'::jsonb,
  created_at timestamptz not null default now()
);
create index if not exists commission_sale_basis_user on public.commission_sale_basis(business_id, user_id);

alter table public.commission_sale_basis enable row level security;
drop policy if exists commission_sale_basis_sel on public.commission_sale_basis;
create policy commission_sale_basis_sel on public.commission_sale_basis for select to authenticated
  using (business_id = app.current_business_id() and (app.has_perm('commission.view') or user_id = auth.uid()));

-- What the sale can earn after returns (each returned line takes back its commission at the rate it earned).
create or replace function app.commission_potential(p_sale uuid) returns numeric
language plpgsql stable security definer set search_path = public as $$
declare b record; ri record; d jsonb; v numeric; v_base numeric;
begin
  select * into b from commission_sale_basis where sale_id = p_sale;
  if not found then return 0; end if;
  v := b.potential;
  for ri in select i.* from sales_return_items i join sales_returns r on r.id = i.return_id where r.sale_id = p_sale loop
    select x into d from jsonb_array_elements(b.details) x where (x->>'sale_item_id')::uuid = ri.sale_item_id limit 1;
    continue when d is null;
    v_base := case when d->>'basis' = 'gross_profit' then greatest(ri.net_amount - ri.cost_amount, 0) else ri.net_amount end;
    v := v - round(v_base * (d->>'rate')::numeric / 100, 2);
  end loop;
  return greatest(round(v, 2), 0);
end $$;

-- The share of a sale the customer has paid, from 0 to 1. A voided sale has none. What the customer owes on the sale is the
-- total plus the installment service charge, less what came back as returns.
create or replace function app.commission_collected_share(p_sale uuid) returns numeric
language plpgsql stable security definer set search_path = public as $$
declare s record; v_owed numeric;
begin
  select * into s from sales where id = p_sale;
  if not found or s.status = 'void' then return 0; end if;
  if s.due_amount <= 0.004 then return 1; end if;
  v_owed := s.total + coalesce(s.finance_charge, 0) - s.returned_amount;
  if v_owed <= 0.004 then return 1; end if;
  return greatest(0, least(1, 1 - s.due_amount / v_owed));
end $$;

-- Brings the commission booked on one sale in line with what has been collected. Returns the change that was booked.
-- p_cause names the reason on the entry (collection, return, void, correction); when empty it is collection for an increase
-- and correction for a decrease.
create or replace function app.sync_commission(p_sale uuid, p_cause text default null, p_return uuid default null) returns numeric
language plpgsql security definer set search_path = public as $$
declare b record; v_pot numeric; v_share numeric; v_target numeric; v_have numeric; v_delta numeric; v_type text;
begin
  select * into b from commission_sale_basis where sale_id = p_sale for update;
  if not found then return 0; end if;
  v_pot := app.commission_potential(p_sale);
  v_share := app.commission_collected_share(p_sale);
  v_target := round(v_pot * v_share, 2);
  select coalesce(sum(amount), 0) into v_have from commission_entries where sale_id = p_sale;
  v_delta := round(v_target - v_have, 2);
  if abs(v_delta) < 0.005 then return 0; end if;
  v_type := coalesce(nullif(p_cause, ''), case when v_delta > 0 then 'collection' else 'correction' end);
  if v_type not in ('collection', 'return', 'void', 'correction') then v_type := case when v_delta > 0 then 'collection' else 'correction' end; end if;
  insert into commission_entries(business_id, branch_id, user_id, sale_id, return_id, entry_type, basis_amount, amount, details)
  values (b.business_id, b.branch_id, b.user_id, p_sale, p_return, v_type,
          case when b.potential > 0 then round(b.basis_total * v_delta / b.potential, 2) else 0 end, v_delta,
          jsonb_build_array(jsonb_build_object('potential', v_pot, 'share', round(v_share, 4), 'target', v_target)));
  return v_delta;
end $$;

-- Called by the sale layer from 0031 right after a sale is written. It now records what the sale can earn and books the part
-- that is already paid (all of it for a sale paid in full, nothing for a sale entirely on credit).
create or replace function app.accrue_commission(p_biz uuid, p_sale uuid, p_user uuid) returns numeric
language plpgsql security definer set search_path = public as $$
declare s record; it record; rl record; v_total numeric := 0; v_basis_total numeric := 0; v_amt numeric; v_base numeric; v_det jsonb := '[]'::jsonb;
begin
  select * into s from sales where id = p_sale;
  for it in select * from sale_items where sale_id = p_sale loop
    select * into rl from app.commission_rule_for(p_biz, p_user, it.product_id);
    continue when not found;
    v_base := case when rl.basis = 'gross_profit' then greatest(it.net_amount - it.cost_amount, 0) else it.net_amount end;
    v_amt := round(v_base * rl.rate / 100, 2);
    v_total := v_total + v_amt; v_basis_total := v_basis_total + v_base;
    v_det := v_det || jsonb_build_array(jsonb_build_object('sale_item_id', it.id, 'rule_id', rl.rule_id, 'rate', rl.rate, 'basis', rl.basis, 'amount', v_amt));
  end loop;
  if jsonb_array_length(v_det) = 0 then return 0; end if;
  insert into commission_sale_basis(sale_id, business_id, branch_id, user_id, potential, basis_total, details)
  values (p_sale, p_biz, s.branch_id, p_user, v_total, v_basis_total, v_det)
  on conflict (sale_id) do nothing;
  return app.sync_commission(p_sale);
end $$;

-- The return and void layers from 0031 still call these two; they now only run the same sync.
create or replace function app.reverse_commission_for_return(p_biz uuid, p_return uuid) returns numeric
language plpgsql security definer set search_path = public as $$
declare v_sale uuid;
begin
  select sale_id into v_sale from sales_returns where id = p_return;
  if v_sale is null then return 0; end if;
  return -app.sync_commission(v_sale, 'return', p_return);
end $$;

create or replace function app.reverse_commission_for_void(p_biz uuid, p_sale uuid) returns numeric
language plpgsql security definer set search_path = public as $$
begin
  return -app.sync_commission(p_sale, 'void');
end $$;

-- Runs the sync whenever what has been paid, what is due, what was returned or the status of a sale changes.
create or replace function app.commission_sales_trg() returns trigger
language plpgsql security definer set search_path = public as $$
declare v_cause text; v_ret uuid;
begin
  if new.status = 'void' and old.status <> 'void' then
    v_cause := 'void';
  elsif new.returned_amount > old.returned_amount then
    v_cause := 'return';
    select id into v_ret from sales_returns where sale_id = new.id order by created_at desc limit 1;
  elsif new.paid_amount < old.paid_amount then
    v_cause := 'correction';
  end if;
  perform app.sync_commission(new.id, v_cause, v_ret);
  return null;
end $$;

drop trigger if exists commission_sales_sync on public.sales;
create trigger commission_sales_sync
  after update of paid_amount, due_amount, returned_amount, status, finance_charge, total on public.sales
  for each row
  when (old.paid_amount is distinct from new.paid_amount or old.due_amount is distinct from new.due_amount
        or old.returned_amount is distinct from new.returned_amount or old.status is distinct from new.status
        or old.finance_charge is distinct from new.finance_charge or old.total is distinct from new.total)
  execute function app.commission_sales_trg();

-- Totals per person for a period. Earned = what was booked as earned, Returned = what was taken back (returns, voids,
-- reversed payments). Open = booked and not yet paid out. A person without commission.view sees only themselves.
create or replace function public.commission_summary(p_from date default null, p_to date default null, p_user uuid default null)
returns table(user_id uuid, full_name text, role text, sales_commission numeric, returned_commission numeric, net_commission numeric,
              paid_commission numeric, open_commission numeric, sale_count bigint)
language plpgsql stable security definer set search_path = public as $$
declare v_biz uuid := app.current_business_id(); v_all boolean; v_tz text;
begin
  if v_biz is null then raise exception 'You are not part of a business yet.'; end if;
  v_all := app.has_perm('commission.view'); v_tz := app.tz(v_biz);
  return query
  select e.user_id, coalesce(m.full_name, 'Unknown'), m.role,
         coalesce(sum(e.amount) filter (where e.amount > 0), 0),
         coalesce(-sum(e.amount) filter (where e.amount < 0), 0),
         coalesce(sum(e.amount), 0),
         coalesce(sum(e.amount) filter (where e.payout_id is not null), 0),
         coalesce(sum(e.amount) filter (where e.payout_id is null), 0),
         count(distinct e.sale_id) filter (where e.entry_type in ('sale', 'collection'))
  from commission_entries e left join business_members m on m.user_id = e.user_id and m.business_id = e.business_id
  where e.business_id = v_biz and (v_all or e.user_id = auth.uid()) and (p_user is null or e.user_id = p_user)
    and (p_from is null or (e.created_at at time zone v_tz)::date >= p_from) and (p_to is null or (e.created_at at time zone v_tz)::date <= p_to)
  group by e.user_id, m.full_name, m.role order by 6 desc;
end $$;

-- Commission that is not earned yet because the customer has not paid: per person, for sales still open. Not limited by date.
create or replace function public.commission_pending(p_user uuid default null)
returns table(user_id uuid, full_name text, pending_commission numeric, sale_count bigint)
language plpgsql stable security definer set search_path = public as $$
declare v_biz uuid := app.current_business_id(); v_all boolean;
begin
  if v_biz is null then raise exception 'You are not part of a business yet.'; end if;
  v_all := app.has_perm('commission.view');
  return query
  with per_sale as (
    select b.user_id, b.sale_id,
           app.commission_potential(b.sale_id) - coalesce((select sum(e.amount) from commission_entries e where e.sale_id = b.sale_id), 0) as pend
    from commission_sale_basis b join sales s on s.id = b.sale_id and s.status = 'completed'
    where b.business_id = v_biz and (v_all or b.user_id = auth.uid()) and (p_user is null or b.user_id = p_user)
  )
  select p.user_id, coalesce(m.full_name, 'Unknown'), round(sum(p.pend), 2), count(*)
  from per_sale p left join business_members m on m.user_id = p.user_id and m.business_id = v_biz
  where p.pend > 0.004
  group by p.user_id, m.full_name order by 3 desc;
end $$;

-- Sales written before this change booked their whole commission at the sale. Move them to the new rule: keep what each sale
-- can earn, then book the difference to what has been collected. Paid-out commission is never touched; a take-back for a
-- credit sale that has not been paid shows as a negative open amount and is netted in the next payout.
insert into public.commission_sale_basis(sale_id, business_id, branch_id, user_id, potential, basis_total, details, created_at)
select e.sale_id, e.business_id, e.branch_id, e.user_id, e.amount, e.basis_amount, e.details, e.created_at
from public.commission_entries e where e.entry_type = 'sale'
on conflict (sale_id) do nothing;

do $$
declare r record;
begin
  for r in select sale_id from public.commission_sale_basis loop
    perform app.sync_commission(r.sale_id);
  end loop;
end $$;

-- Privileges for what this file added (0035 only covers what existed when it ran).
revoke all on function public.commission_pending(uuid) from public, anon;
grant execute on function public.commission_pending(uuid) to authenticated;
grant execute on function app.commission_potential(uuid) to authenticated;
grant execute on function app.commission_collected_share(uuid) to authenticated;
grant execute on function app.sync_commission(uuid, text, uuid) to authenticated;
grant execute on function app.commission_sales_trg() to authenticated;
