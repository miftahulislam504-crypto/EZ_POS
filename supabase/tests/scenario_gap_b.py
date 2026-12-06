"""Gap pass scenario B (migration 0031): customer credit limit and credit approval, sales commission, reservations used up by sales.
Run after apply_migrations.py:  python3 run_dhaka.py scenario_gap_b.py"""
from p4_common import *

t = setup('gb')
owner, manager, cashier, keeper = t['owner'], t['manager'], t['cashier'], t['keeper']
biz, main, unit, cash, sup = t['biz'], t['main'], t['unit'], t['cash'], t['sup']

as_user(owner)
cat = fn("create_category", json.dumps({"name": "Phones"})) if False else one("insert into categories(business_id, name) values (%s, 'Phones') returning id", (biz,))
P = product(biz, "Router", 1000, 1500, unit)
Q = product(biz, "Cable", 50, 100, unit, category_id=cat)
rpc("create_purchase", {"supplier_id": sup, "items": [{"product_id": P, "quantity": 50, "unit_cost": 1000}, {"product_id": Q, "quantity": 200, "unit_cost": 50}],
                        "payments": [{"account_id": cash, "amount": 60000}]})
C = fn("create_customer", json.dumps({"name": "Limited Lina", "phone": "01711"}))
D = fn("create_customer", json.dumps({"name": "Free Fahim", "phone": "01722"}))

# ------------------------------------------------------------------ credit limit
as_user(manager)
fn("set_credit_limit", json.dumps({"customer_id": C, "credit_limit": 3000, "credit_note": "Reviewed in December"}))
st = fn("customer_credit_status", C)
chk("limit read back", st['limit'], 3000)
chk("nothing owed yet", st['balance'], 0)
chk("manager may override", st['can_override'], True)

as_user(cashier)
expect_err("cashier cannot set a limit", lambda: fn("set_credit_limit", json.dumps({"customer_id": C, "credit_limit": 99999})), contains="permission")
chk("cashier does not have the override right", fn("customer_credit_status", C)['can_override'], False)
s1 = rpc("create_sale", {"customer_id": C, "items": [{"product_id": P, "quantity": 1}], "payments": [{"account_id": cash, "amount": 500}]})
chk("credit sale inside the limit (1000 owed)", s1['due'], 1000)
chk("balance after", fn("customer_credit_status", C)['balance'], 1000)
chk("available credit", fn("customer_credit_status", C)['available'], 2000)

# 1000 + 4500 = 5500 > 3000
err = None
try:
    rpc("create_sale", {"customer_id": C, "items": [{"product_id": P, "quantity": 3}], "payments": []})
except Exception as e:
    err = str(e).split('\n')[0]
chk("cashier is stopped above the limit", (err or '').startswith('APPROVAL_REQUIRED|credit_limit|5500'), True)
su()
chk("the stopped sale left no trace", one("select count(*) from sales where customer_id=%s", (C,)), 1)
chk("stock was not taken", one("select quantity from stock_levels where product_id=%s and branch_id=%s", (P, main)), 49)

# approval flow
as_user(cashier)
ap = rpc("request_approval", {"action_type": "credit_limit", "summary": "Sell 3 routers on credit to Lina", "amount": 5500, "entity_type": "customer", "entity_id": C})
chk("request is pending", ap['status'], "pending")
expect_err("approval id is not usable while pending", lambda: rpc("create_sale", {"customer_id": C, "credit_approval_id": ap['id'], "items": [{"product_id": P, "quantity": 3}], "payments": []}), contains="waiting")
as_user(manager)
fn("decide_approval", ap['id'], True, "ok for this customer")
as_user(cashier)
expect_err("approval for another amount is refused", lambda: rpc("create_sale", {"customer_id": C, "credit_approval_id": ap['id'], "items": [{"product_id": P, "quantity": 5}], "payments": []}), contains="more than what was approved")
big = rpc("create_sale", {"customer_id": C, "credit_approval_id": ap['id'], "items": [{"product_id": P, "quantity": 3}], "payments": []})
chk("sale above the limit goes through with approval", big['due'], 4500)
chk("approval is used up", one("select status from approval_requests where id=%s", (ap['id'],)), "used")
expect_err("an approval is single use", lambda: rpc("create_sale", {"customer_id": C, "credit_approval_id": ap['id'], "items": [{"product_id": P, "quantity": 3}], "payments": []}), contains="already been used")

# manager does not need to ask
as_user(manager)
m = rpc("create_sale", {"customer_id": C, "items": [{"product_id": P, "quantity": 1}], "payments": []})
chk("manager with the override right sells above the limit", m['due'], 1500)
# paying the whole sale is always fine, even over the limit
as_user(cashier)
ok = rpc("create_sale", {"customer_id": C, "items": [{"product_id": Q, "quantity": 2}], "payments": [{"account_id": cash, "amount": 200}]})
chk("fully paid sale is not stopped", ok['due'], 0)
# customer without a limit
free = rpc("create_sale", {"customer_id": D, "items": [{"product_id": P, "quantity": 2}], "payments": []})
chk("no limit saved means no check", free['due'], 3000)
# default limit from settings
as_user(owner)
su(); q("update businesses set settings = settings || jsonb_build_object('credit_limit_default', 2000) where id=%s", (biz,)); as_user(cashier)
E = None
as_user(owner); E = fn("create_customer", json.dumps({"name": "Default Dina", "phone": "01733"})); as_user(cashier)
chk("business default limit applies", fn("customer_credit_status", E)['limit'], 2000)
expect_err("default limit stops a large credit sale", lambda: rpc("create_sale", {"customer_id": E, "items": [{"product_id": P, "quantity": 2}], "payments": []}), contains="APPROVAL_REQUIRED")
# credit hold
as_user(manager); fn("set_credit_limit", json.dumps({"customer_id": D, "credit_hold": True})); as_user(cashier)
expect_err("credit hold stops credit sales for a cashier", lambda: rpc("create_sale", {"customer_id": D, "items": [{"product_id": Q, "quantity": 1}], "payments": []}), contains="credit hold")
paid = rpc("create_sale", {"customer_id": D, "items": [{"product_id": Q, "quantity": 1}], "payments": [{"account_id": cash, "amount": 100}]})
chk("a customer on hold can still pay in full", paid['due'], 0)
# retry with the same client_ref returns the first result without checking again
ref = str(uuid.uuid4())
r1 = rpc("create_sale", {"client_ref": ref, "customer_id": D, "items": [{"product_id": Q, "quantity": 1}], "payments": [{"account_id": cash, "amount": 100}]})
r2 = rpc("create_sale", {"client_ref": ref, "customer_id": D, "items": [{"product_id": Q, "quantity": 1}], "payments": [{"account_id": cash, "amount": 100}]})
chk("duplicate retry returns the same sale", (r1['id'] == r2['id'], r2.get('duplicate')), (True, True))

# ------------------------------------------------------------------ commission
as_user(manager)
r_all = rpc("save_commission_rule", {"name": "Everything 2 percent", "scope": "all", "basis": "net_sales", "rate_percent": 2})
r_cat = rpc("save_commission_rule", {"name": "Phones 5 percent of profit", "scope": "category", "scope_id": cat, "basis": "gross_profit", "rate_percent": 5}) if False else fn("save_commission_rule", json.dumps({"name": "Cables 5 percent of profit", "scope": "category", "scope_id": cat, "basis": "gross_profit", "rate_percent": 5}))
as_user(cashier)
expect_err("cashier cannot save a rule", lambda: fn("save_commission_rule", json.dumps({"name": "X", "scope": "all", "rate_percent": 50})), contains="permission")
as_user(manager)
expect_err("rate above 100", lambda: fn("save_commission_rule", json.dumps({"name": "X", "scope": "all", "rate_percent": 150})), contains="0 to 100")
expect_err("scope needs a target", lambda: fn("save_commission_rule", json.dumps({"name": "X", "scope": "brand", "rate_percent": 1})), contains="Choose the brand")

as_user(cashier)
s = rpc("create_sale", {"items": [{"product_id": P, "quantity": 2}, {"product_id": Q, "quantity": 10}], "payments": [{"account_id": cash, "amount": 4000}]})
# Router line 3000 net x 2% = 60 ; Cable line 1000 net, profit 500 x 5% = 25 ; total 85
e = q("select amount, basis_amount, entry_type from commission_entries where sale_id=%s", (s['id'],))
chk("one entry for the sale", len(e), 1)
chk("commission amount (2% of 3000 + 5% of the cable profit 500)", e[0][0], 85)
mine = q("select net_commission, open_commission, sale_count from public.commission_summary(null, null, null)")
chk("cashier sees only their own total", (len(mine), float(mine[0][0])), (1, 85.0 + float(one("select coalesce(sum(amount),0) from commission_entries where user_id=%s and sale_id<>%s", (str(cashier), s['id'])))))

# a specific rule for one person beats the general one
as_user(manager)
fn("save_commission_rule", json.dumps({"name": "Lina's router rate", "scope": "product", "scope_id": P, "user_id": str(cashier), "basis": "net_sales", "rate_percent": 10}))
as_user(cashier)
s2 = rpc("create_sale", {"items": [{"product_id": P, "quantity": 1}], "payments": [{"account_id": cash, "amount": 1500}]})
chk("product and person rule wins (10% of 1500)", one("select amount from commission_entries where sale_id=%s", (s2['id'],)), 150)
as_user(manager)
s3 = rpc("create_sale", {"items": [{"product_id": P, "quantity": 1}], "payments": [{"account_id": cash, "amount": 1500}]})
chk("the same sale by the manager uses the general rule (2%)", one("select amount from commission_entries where sale_id=%s", (s3['id'],)), 30)
s4 = rpc("create_sale", {"salesperson_id": str(cashier), "items": [{"product_id": P, "quantity": 1}], "payments": [{"account_id": cash, "amount": 1500}]})
chk("a salesperson can be named on the sale", one("select user_id::text from commission_entries where sale_id=%s", (s4['id'],)), str(cashier))
chk("and gets their rate", one("select amount from commission_entries where sale_id=%s", (s4['id'],)), 150)

# return and void
as_user(manager)
item = one("select id from sale_items where sale_id=%s and product_id=%s", (s2['id'], P))
ret = rpc("create_sales_return", {"sale_id": s2['id'], "reason": "Faulty", "refund_mode": "cash", "refund_account_id": cash, "items": [{"sale_item_id": item, "quantity": 1, "condition": "resellable"}]})
chk("return takes commission back at the rate it earned", one("select amount from commission_entries where sale_id=%s and entry_type='return'", (s2['id'],)), -150)
chk("net on that sale is zero", one("select sum(amount) from commission_entries where sale_id=%s", (s2['id'],)), 0)
fn("void_sale", s3['id'], "Wrong customer", None)
chk("void takes back what is left", one("select sum(amount) from commission_entries where sale_id=%s", (s3['id'],)), 0)
chk("void entry exists", one("select count(*) from commission_entries where sale_id=%s and entry_type='void'", (s3['id'],)), 1)

# payout
sm = q("select user_id::text, net_commission, open_commission from public.commission_summary(null, null, %s)", (str(cashier),))
open_amt = float(sm[0][2])
chk("cashier has something open", open_amt > 0, True)
before = float(one("select coalesce(sum(case direction when 'in' then amount else -amount end),0) from account_transactions where account_id=%s", (cash,)))
pay = rpc("pay_commission", {"user_id": str(cashier), "account_id": cash})
chk("payout equals what was open", pay['amount'], open_amt)
chk("nothing left open", float(q("select open_commission from public.commission_summary(null, null, %s)", (str(cashier),))[0][0]), 0)
chk("cash left the account", float(one("select coalesce(sum(case direction when 'in' then amount else -amount end),0) from account_transactions where account_id=%s", (cash,))), before - open_amt)
chk("it is an expense in the books", one("select count(*) from expenses e join expense_categories c on c.id=e.category_id where c.name='Sales commission' and e.amount=%s", (open_amt,)), 1)
expect_err("second payout has nothing to pay", lambda: rpc("pay_commission", {"user_id": str(cashier), "account_id": cash}), contains="Nothing is open")
as_user(cashier)
expect_err("cashier cannot pay out", lambda: rpc("pay_commission", {"user_id": str(cashier), "account_id": cash}), contains="permission")

# ------------------------------------------------------------------ reservations are used up by the buyer's sale
as_user(owner)
W = product(biz, "Wedding Lamp", 400, 800, unit)
rpc("create_purchase", {"supplier_id": sup, "items": [{"product_id": W, "quantity": 10, "unit_cost": 400}], "payments": [{"account_id": cash, "amount": 4000}]})
as_user(manager)
R = rpc("reserve_stock", {"product_id": W, "quantity": 6, "customer_id": C})
as_user(cashier)
rpc("create_sale", {"customer_id": C, "items": [{"product_id": W, "quantity": 4}], "payments": [{"account_id": cash, "amount": 3200}]})
r = q("select quantity, status from stock_reservations where id=%s", (R,))[0]
chk("reservation shrinks by what the buyer took", (float(r[0]), r[1]), (2.0, 'active'))
rpc("create_sale", {"customer_id": C, "items": [{"product_id": W, "quantity": 2}], "payments": [{"account_id": cash, "amount": 1600}]})
r = q("select quantity, status from stock_reservations where id=%s", (R,))[0]
chk("reservation is fulfilled when used up", (float(r[0]), r[1]), (0.0, 'fulfilled'))
chk("sale is linked to the reservation", one("select sale_id is not null from stock_reservations where id=%s", (R,)), True)

# ------------------------------------------------------------------ other business sees nothing
t2 = setup('gc'); as_user(t2['owner'])
chk("rules are private to the business", one("select count(*) from commission_rules"), 0)
chk("entries are private to the business", one("select count(*) from commission_entries"), 0)

summary()
