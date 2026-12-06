"""Gap pass scenario E (migration 0036): sales commission is earned when the customer pays.
Run after apply_migrations.py:  python3 run_dhaka.py scenario_commission_payment.py"""
import datetime
from p4_common import *

today = datetime.date.today()
t = setup('ge')
owner, manager, cashier = t['owner'], t['manager'], t['cashier']
biz, main, unit, cash, sup = t['biz'], t['main'], t['unit'], t['cash'], t['sup']

as_user(owner)
P = product(biz, "Phone", 600, 1000, unit)
rpc("create_purchase", {"supplier_id": sup, "items": [{"product_id": P, "quantity": 60, "unit_cost": 600}], "payments": [{"account_id": cash, "amount": 36000}]})
C = fn("create_customer", json.dumps({"name": "Credit Cathy", "phone": "01711"}))
D = fn("create_customer", json.dumps({"name": "Credit Dipu", "phone": "01722"}))
E = fn("create_customer", json.dumps({"name": "Credit Eva", "phone": "01733"}))
as_user(manager)
fn("save_commission_rule", json.dumps({"name": "Everything 10 percent", "scope": "all", "basis": "net_sales", "rate_percent": 10}))


def booked(sale):
    return float(one("select coalesce(sum(amount), 0) from commission_entries where sale_id=%s", (sale,)))


def pending_for(user):
    rows = q("select pending_commission from public.commission_pending(%s)", (str(user),))
    return float(rows[0][0]) if rows else 0.0


# ------------------------------------------------------------------ a credit sale earns nothing until it is paid
as_user(cashier)
s1 = rpc("create_sale", {"customer_id": C, "items": [{"product_id": P, "quantity": 1}], "payments": []})
chk("credit sale owes the full amount", s1['due'], 1000)
chk("what the sale can earn is kept", one("select potential from commission_sale_basis where sale_id=%s", (s1['id'],)), 100)
chk("nothing is earned at the sale", booked(s1['id']), 0)
chk("no entry is written for it", one("select count(*) from commission_entries where sale_id=%s", (s1['id'],)), 0)
chk("the salesperson sees it as waiting for payment", pending_for(cashier), 100)

# ------------------------------------------------------------------ the customer pays in parts
as_user(manager)
p1 = rpc("record_customer_payment", {"customer_id": C, "amount": 400, "account_id": cash})
chk("a part payment earns a part (40 percent of 100)", booked(s1['id']), 40)
chk("the entry says collection", one("select entry_type from commission_entries where sale_id=%s", (s1['id'],)), "collection")
as_user(cashier)
chk("still waiting for the rest", pending_for(cashier), 60)
as_user(manager)
p2 = rpc("record_customer_payment", {"customer_id": C, "amount": 600, "account_id": cash})
chk("paid in full earns all of it", booked(s1['id']), 100)
chk("two collection entries", one("select count(*) from commission_entries where sale_id=%s and entry_type='collection'", (s1['id'],)), 2)
as_user(cashier)
chk("nothing is waiting any more", pending_for(cashier), 0)

# ------------------------------------------------------------------ a reversed payment takes its share back
as_user(owner)
fn("reverse_customer_payment", p2['id'], "Wrong customer", None)
chk("reversing the 600 payment takes back 60", booked(s1['id']), 40)
chk("the take-back is a correction", one("select count(*) from commission_entries where sale_id=%s and entry_type='correction' and amount=-60", (s1['id'],)), 1)

# ------------------------------------------------------------------ a payout, then a later reversal leaves a negative open amount
as_user(manager)
open_before = float(q("select open_commission from public.commission_summary(null, null, %s)", (str(cashier),))[0][0])
chk("open commission equals what was earned and kept", open_before, 40)
pay = rpc("pay_commission", {"user_id": str(cashier), "account_id": cash})
chk("payout is what was open", pay['amount'], 40)
as_user(owner)
fn("reverse_customer_payment", p1['id'], "Cheque bounced", None)
chk("nothing is earned any more on that sale", booked(s1['id']), 0)
as_user(manager)
chk("the take-back after a payout shows as a negative open amount", float(q("select open_commission from public.commission_summary(null, null, %s)", (str(cashier),))[0][0]), -40)
expect_err("nothing to pay while the balance is negative", lambda: rpc("pay_commission", {"user_id": str(cashier), "account_id": cash}), contains="Nothing is open")
p3 = rpc("record_customer_payment", {"customer_id": C, "amount": 1000, "account_id": cash})
chk("paying again earns it again", booked(s1['id']), 100)
chk("open amount is back above zero (100 - 40 already paid)", float(q("select open_commission from public.commission_summary(null, null, %s)", (str(cashier),))[0][0]), 60)

# ------------------------------------------------------------------ a sale part paid at the counter
as_user(cashier)
s2 = rpc("create_sale", {"customer_id": D, "items": [{"product_id": P, "quantity": 1}], "payments": [{"account_id": cash, "amount": 250}]})
chk("a quarter paid at the counter earns a quarter", booked(s2['id']), 25)
as_user(manager)
rpc("record_customer_payment", {"customer_id": D, "amount": 750, "account_id": cash})
chk("the rest earns the rest", booked(s2['id']), 100)

# ------------------------------------------------------------------ a sale paid in full earns everything at once
as_user(cashier)
s3 = rpc("create_sale", {"items": [{"product_id": P, "quantity": 2}], "payments": [{"account_id": cash, "amount": 2000}]})
chk("paid in full earns all at the sale", booked(s3['id']), 200)

# ------------------------------------------------------------------ an installment sale earns as the money comes in
as_user(cashier)
i1 = rpc("create_installment_sale", {"customer_id": E, "items": [{"product_id": P, "quantity": 1}], "payments": [{"account_id": cash, "amount": 200}],
         "client_ref": str(uuid.uuid4()), "installment": {"count": 4, "frequency": "monthly", "first_due_date": str(today + datetime.timedelta(days=30))}})
chk("down payment earns its share (200 of 1000)", booked(i1['id']), 20)
as_user(manager)
rpc("collect_installment", {"plan_id": i1['plan_id'], "amount": 200, "account_id": cash, "client_ref": str(uuid.uuid4())})
chk("first installment adds its share", booked(i1['id']), 40)
rpc("collect_installment", {"plan_id": i1['plan_id'], "amount": 600, "account_id": cash, "client_ref": str(uuid.uuid4())})
chk("a finished plan has earned everything", booked(i1['id']), 100)

as_user(cashier)
i2 = rpc("create_installment_sale", {"customer_id": E, "items": [{"product_id": P, "quantity": 1}], "payments": [{"account_id": cash, "amount": 200}],
         "client_ref": str(uuid.uuid4()), "installment": {"count": 3, "frequency": "monthly", "service_charge": 100, "first_due_date": str(today + datetime.timedelta(days=30))}})
owed = float(one("select total + finance_charge from sales where id=%s", (i2['id'],)))
chk("the service charge is part of what the customer owes", owed, 1100)
chk("down payment earns its share of 1100 owed", booked(i2['id']), round(100 * 200 / 1100, 2))
as_user(manager)
rpc("collect_installment", {"plan_id": i2['plan_id'], "amount": 220, "account_id": cash, "client_ref": str(uuid.uuid4())})
chk("after 420 of 1100", booked(i2['id']), round(100 * 420 / 1100, 2))
rpc("collect_installment", {"plan_id": i2['plan_id'], "amount": 680, "account_id": cash, "client_ref": str(uuid.uuid4())})
chk("service charge paid too, full commission", booked(i2['id']), 100)

# ------------------------------------------------------------------ returns
as_user(cashier)
s4 = rpc("create_sale", {"customer_id": C, "items": [{"product_id": P, "quantity": 2}], "payments": [{"account_id": cash, "amount": 500}]})
chk("a quarter of 2000 paid earns a quarter of 200", booked(s4['id']), 50)
as_user(manager)
item = one("select id from sale_items where sale_id=%s", (s4['id'],))
rpc("create_sales_return", {"sale_id": s4['id'], "reason": "Faulty", "refund_mode": "credit", "items": [{"sale_item_id": item, "quantity": 1, "condition": "resellable"}]})
chk("returning half against the due keeps the same paid share of what is left", booked(s4['id']), 50)
chk("what the sale can still earn halves", float(one("select app.commission_potential(%s)", (s4['id'],))), 100)
rpc("record_customer_payment", {"customer_id": C, "amount": 500, "account_id": cash})
chk("paying the rest earns the rest", booked(s4['id']), 100)

as_user(cashier)
s5 = rpc("create_sale", {"customer_id": D, "items": [{"product_id": P, "quantity": 1}], "payments": []})
as_user(manager)
item5 = one("select id from sale_items where sale_id=%s", (s5['id'],))
rpc("create_sales_return", {"sale_id": s5['id'], "reason": "Changed mind", "refund_mode": "credit", "items": [{"sale_item_id": item5, "quantity": 1, "condition": "resellable"}]})
chk("an unpaid sale that is returned earns nothing", booked(s5['id']), 0)
as_user(cashier)
chk("and nothing is waiting for it", pending_for(cashier), 0)

# ------------------------------------------------------------------ void
as_user(cashier)
s6 = rpc("create_sale", {"customer_id": E, "items": [{"product_id": P, "quantity": 1}], "payments": [{"account_id": cash, "amount": 300}]})
chk("30 percent paid earns 30", booked(s6['id']), 30)
as_user(manager)
fn("void_sale", s6['id'], "Wrong customer", None)
chk("a void takes back what was earned", booked(s6['id']), 0)
chk("the void entry exists", one("select count(*) from commission_entries where sale_id=%s and entry_type='void'", (s6['id'],)), 1)

# ------------------------------------------------------------------ the sync is safe to repeat
su()
before = one("select count(*) from commission_entries")
for sid in (s1['id'], s2['id'], i2['id'], s4['id'], s6['id']):
    chk("a second sync writes nothing", float(one("select app.sync_commission(%s)", (sid,))), 0)
chk("no new entries", one("select count(*) from commission_entries"), before)

# ------------------------------------------------------------------ sales booked under the old rule are moved over
as_user(cashier)
s7 = rpc("create_sale", {"customer_id": C, "items": [{"product_id": P, "quantity": 1}], "payments": []})
su()
bd = q("select business_id, branch_id, user_id, potential, basis_total, details from commission_sale_basis where sale_id=%s", (s7['id'],))[0]
q("delete from commission_sale_basis where sale_id=%s", (s7['id'],))
q("insert into commission_entries(business_id, branch_id, user_id, sale_id, entry_type, basis_amount, amount, details) values (%s,%s,%s,%s,'sale',%s,%s,%s::jsonb)",
  (bd[0], bd[1], bd[2], s7['id'], bd[4], bd[3], json.dumps(bd[5])))
chk("old style: the whole commission was booked at the sale", booked(s7['id']), 100)
q("""insert into commission_sale_basis(sale_id, business_id, branch_id, user_id, potential, basis_total, details, created_at)
     select e.sale_id, e.business_id, e.branch_id, e.user_id, e.amount, e.basis_amount, e.details, e.created_at
     from commission_entries e where e.entry_type = 'sale' on conflict (sale_id) do nothing""")
q("select app.sync_commission(sale_id) from commission_sale_basis")
chk("after the move an unpaid sale holds nothing", booked(s7['id']), 0)
chk("the take-back is written as a correction", one("select count(*) from commission_entries where sale_id=%s and entry_type='correction' and amount=-100", (s7['id'],)), 1)
as_user(manager)
rpc("record_customer_payment", {"customer_id": C, "amount": 1000, "account_id": cash})
chk("and it is earned when paid", booked(s7['id']), 100)

# ------------------------------------------------------------------ the salesperson chosen at the POS gets the commission
as_user(manager)
sp1 = rpc("create_sale", {"salesperson_id": str(cashier), "customer_id": C, "items": [{"product_id": P, "quantity": 1}], "payments": [{"account_id": cash, "amount": 400}]})
chk("the chosen salesperson is credited", one("select user_id::text from commission_sale_basis where sale_id=%s", (sp1['id'],)), str(cashier))
chk("and earns on what was paid", booked(sp1['id']), 40)
rpc("record_customer_payment", {"customer_id": C, "amount": 600, "account_id": cash})
chk("and on what is paid later", booked(sp1['id']), 100)
chk("the entries belong to the salesperson, not to the cashier who rang it up", one("select count(*) from commission_entries where sale_id=%s and user_id=%s", (sp1['id'], str(manager))), 0)
sp2 = rpc("create_installment_sale", {"salesperson_id": str(cashier), "customer_id": E, "items": [{"product_id": P, "quantity": 1}], "payments": [{"account_id": cash, "amount": 500}],
          "client_ref": str(uuid.uuid4()), "installment": {"count": 2, "frequency": "monthly", "first_due_date": str(today + datetime.timedelta(days=30))}})
chk("an installment sale credits the chosen salesperson too", one("select user_id::text from commission_sale_basis where sale_id=%s", (sp2['id'],)), str(cashier))
chk("and earns the paid half", booked(sp2['id']), 50)
sp3 = rpc("create_sale", {"salesperson_id": str(uuid.uuid4()), "items": [{"product_id": P, "quantity": 1}], "payments": [{"account_id": cash, "amount": 1000}]})
chk("someone who is not on the team earns nothing", one("select count(*) from commission_sale_basis where sale_id=%s", (sp3['id'],)), 0)

# ------------------------------------------------------------------ what people see
as_user(cashier)
mine = q("select sales_commission, returned_commission, net_commission from public.commission_summary(null, null, null)")
chk("a cashier sees only their own line", len(mine), 1)
chk("earned minus taken back equals the net", float(mine[0][0]) - float(mine[0][1]), float(mine[0][2]))
chk("net equals the sum of every entry", float(mine[0][2]), float(one("select coalesce(sum(amount), 0) from commission_entries where user_id=%s", (str(cashier),))))
chk("taken back is not negative", float(mine[0][1]) >= 0, True)
chk("a cashier sees only their own pending rows", len(q("select 1 from public.commission_pending(null)")) <= 1, True)
as_user(manager)
chk("a manager can see everyone's", len(q("select 1 from public.commission_summary(null, null, null)")) >= 1, True)

# ------------------------------------------------------------------ isolation
t2 = setup('ge2')
as_user(t2['owner'])
chk("another business sees no commission basis", one("select count(*) from commission_sale_basis"), 0)
chk("another business sees no entries", one("select count(*) from commission_entries"), 0)
chk("another business has nothing pending", len(q("select 1 from public.commission_pending(null)")), 0)

su()
print()
print("ALL CHECKS PASSED" if not FAILS else f"{len(FAILS)} FAILED: {FAILS}")
