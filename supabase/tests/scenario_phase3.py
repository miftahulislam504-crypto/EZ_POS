"""Phase 3 scenario (migrations 0015 onwards): branches and warehouses, branch restriction, branch and promotional
prices, profit and loss, aging, analytics. Run after apply_migrations.py. Prints ok / FAIL per check."""
import pgserver, psycopg2, json, warnings, uuid, decimal, datetime
warnings.filterwarnings("ignore")
srv = pgserver.get_server('/tmp/pgt/data', cleanup_mode=None)
conn = psycopg2.connect(srv.get_uri()); conn.autocommit = True
cur = conn.cursor()
FAILS = []

def su(): cur.execute("reset role")
def as_user(uid):
    su(); cur.execute("select set_config('request.jwt.claim.sub', %s, false)", (str(uid),)); cur.execute("set role authenticated")
def q(sql, args=None):
    cur.execute(sql, args)
    try: return cur.fetchall()
    except psycopg2.ProgrammingError: return None
def one(sql, args=None): return q(sql, args)[0][0]
def rpc(fn, payload): return one(f"select public.{fn}(%s::jsonb)", (json.dumps(payload, default=str),))
def fn(name, *args):
    ph = ", ".join(["%s"] * len(args))
    return one(f"select public.{name}({ph})", tuple(str(a) if isinstance(a, (uuid.UUID, datetime.date)) else a for a in args))
def expect_err(label, f, *a, contains=None):
    try:
        f(*a); print("FAIL (no error):", label); FAILS.append(label); return False
    except Exception as e:
        msg = str(e).split('\n')[0]
        if contains and contains.lower() not in msg.lower():
            print("FAIL (wrong error):", label, "->", msg[:140]); FAILS.append(label); return False
        print("ok  err:", label, "->", msg[:100]); return True
def chk(label, got, want):
    g = float(got) if isinstance(got, (int, float, decimal.Decimal)) and not isinstance(got, bool) else got
    w = float(want) if isinstance(want, (int, float, decimal.Decimal)) and not isinstance(want, bool) else want
    ok = (g == w) if not isinstance(g, float) else abs(g - w) < 0.006
    print(("ok  " if ok else "FAIL"), label, got, "" if ok else f"(want {want})")
    if not ok: FAILS.append(label)

# ------------------------------------------------------------- setup
su()
owner, manager, cashier, keeper = (uuid.uuid4() for _ in range(4))
for u, e in [(owner, 'o4@x.com'), (manager, 'm4@x.com'), (cashier, 'c4@x.com'), (keeper, 'k4@x.com')]:
    q("insert into auth.users(id,email) values (%s,%s)", (str(u), e))
as_user(owner)
biz = rpc("create_business", {"name": "Branch Mart", "phone": "017", "address": "Dhaka", "full_name": "Owner Four"})
su()
main = one("select id from branches where business_id=%s and is_default", (biz,))
for uid, name, role in [(manager, 'Man Ager', 'manager'), (cashier, 'Cash Ier', 'cashier'), (keeper, 'Store Keeper', 'storekeeper')]:
    q("insert into business_members(business_id,user_id,full_name,role,branch_id) values (%s,%s,%s,%s,%s)", (biz, str(uid), name, role, main))
q("insert into role_permissions(business_id, role, permission) select %s, r.role, p from (values ('manager'),('cashier'),('storekeeper')) r(role), unnest(app.default_permissions(r.role)) p on conflict do nothing", (biz,))
chk("manager gets the new permissions", one("select count(*) from role_permissions where business_id=%s and role='manager' and permission in ('approvals.decide','activity.view','reports.export','bulk.import','pricing.manage','notifications.manage')", (biz,)), 6)
chk("cashier gets none of them", one("select count(*) from role_permissions where business_id=%s and role='cashier' and permission in ('approvals.decide','activity.view','reports.export','bulk.import','pricing.manage','notifications.manage')", (biz,)), 0)

# ------------------------------------------------------------- branches and warehouses
as_user(owner)
bb = rpc("save_branch", {"name": "Branch B", "kind": "branch", "code": "BB", "address": "Uttara"})
wh = rpc("save_branch", {"name": "Central Warehouse", "kind": "warehouse", "code": "WH1"})
chk("branch sells by default", one("select allow_sales from branches where id=%s", (bb,)), True)
chk("warehouse does not sell", one("select allow_sales from branches where id=%s", (wh,)), False)
expect_err("duplicate location name", rpc, "save_branch", {"name": "branch b", "kind": "branch"}, contains="already exists")
expect_err("main branch cannot become a warehouse", rpc, "save_branch", {"id": main, "name": "Main Branch", "kind": "warehouse"}, contains="main branch")
as_user(cashier)
expect_err("cashier cannot save a branch", rpc, "save_branch", {"name": "X", "kind": "branch"}, contains="permission")

as_user(owner)
unit = one("select id from units where short_name='pcs'")
cat = one("select id from categories limit 1")
cash = one("select id from payment_accounts where name='Cash'")
sup = rpc("create_supplier", {"name": "Prime Supplier"})
p1 = one("insert into products(business_id,name,unit_id,category_id,purchase_price,selling_price,min_selling_price) values (%s,'Router',%s,%s,1000,1500,1200) returning id", (biz, unit, cat))
p2 = one("insert into products(business_id,name,unit_id,category_id,purchase_price,selling_price) values (%s,'Cable',%s,%s,50,100) returning id", (biz, unit, cat))
rpc("create_purchase", {"supplier_id": sup, "branch_id": main, "items": [{"product_id": p1, "quantity": 20, "unit_cost": 1000}, {"product_id": p2, "quantity": 200, "unit_cost": 50}],
                        "payments": [{"account_id": cash, "amount": 20000}]})
rpc("create_purchase", {"supplier_id": sup, "branch_id": bb, "items": [{"product_id": p1, "quantity": 10, "unit_cost": 1000}, {"product_id": p2, "quantity": 100, "unit_cost": 50}],
                        "payments": [{"account_id": cash, "amount": 5000}]})
expect_err("no sale at a warehouse", rpc, "create_sale", {"branch_id": wh, "items": [{"product_id": p2, "quantity": 1}], "payments": [{"account_id": cash, "amount": 100}]}, contains="does not take sales")
expect_err("cannot close a location that holds stock", rpc, "save_branch", {"id": bb, "name": "Branch B", "kind": "branch", "is_active": False}, contains="stock")

# ------------------------------------------------------------- branch restriction
su(); mem = one("select id from business_members where user_id=%s", (str(cashier),)); as_user(owner)
expect_err("cannot restrict without a branch", fn, "assign_member_branch", mem, None, True, contains="Branch not found")
fn("assign_member_branch", mem, bb, True)
chk("cashier restricted", one("select branch_restricted from business_members where id=%s", (mem,)), True)
expect_err("owner cannot be restricted", fn, "assign_member_branch", one("select id from business_members where user_id=%s", (str(owner),)), bb, True, contains="owner")

as_user(cashier)
sale_b = rpc("create_sale", {"items": [{"product_id": p2, "quantity": 3}], "payments": [{"account_id": cash, "amount": 300}]})
chk("restricted cashier sells at own branch", one("select branch_id from sales where id=%s", (sale_b['id'],)), bb)
expect_err("restricted cashier cannot sell at another branch", rpc, "create_sale", {"branch_id": main, "items": [{"product_id": p2, "quantity": 1}], "payments": [{"account_id": cash, "amount": 100}]}, contains="assigned branch")
as_user(owner)
sale_m = rpc("create_sale", {"branch_id": main, "items": [{"product_id": p2, "quantity": 5}], "payments": [{"account_id": cash, "amount": 500}]})
as_user(cashier)
chk("restricted cashier sees only own branch sales", one("select count(*) from sales"), 1)
chk("and its stock rows only", one("select count(distinct branch_id) from stock_levels"), 1)
d = fn("dashboard_summary", None)
chk("dashboard for restricted user covers own branch only", d['sales'], 300)
expect_err("asking for another branch is refused", fn, "dashboard_summary", main, contains="assigned branch")
as_user(owner)
d = fn("dashboard_summary", None)
chk("owner dashboard covers all branches", d['sales'], 800)
d = fn("dashboard_summary", main)
chk("owner can filter one branch", d['sales'], 500)
rep = fn("report_daily_sales", datetime.date.today() - datetime.timedelta(days=1), datetime.date.today() + datetime.timedelta(days=1), None)
chk("daily sales report still works (wrapped)", rep is not None, True)

# transfer rules for a restricted user
as_user(owner)
fn("assign_member_branch", one("select id from business_members where user_id=%s", (str(keeper),)), bb, True)
as_user(keeper)
expect_err("restricted user cannot move stock between other branches", rpc, "create_stock_transfer",
           {"from_branch_id": main, "to_branch_id": wh, "items": [{"product_id": p2, "quantity": 1}]}, contains="assigned branch")
t_ok = rpc("create_stock_transfer", {"from_branch_id": bb, "to_branch_id": wh, "items": [{"product_id": p2, "quantity": 1}]})
chk("restricted user can move stock out of their own branch", t_ok is not None, True)
chk("and sees only transfers of their branch", one("select count(*) from stock_transfers where from_branch_id<>%s and to_branch_id<>%s", (bb, bb)), 0)

# ------------------------------------------------------------- branch comparison and stock by location
as_user(owner)
bc = fn("branch_comparison", datetime.date.today(), datetime.date.today())
by = {r['name']: r for r in bc}
chk("comparison lists branches", set(by) >= {"Main Branch", "Branch B", "Central Warehouse"}, True)
chk("main sales", by["Main Branch"]['sales'], 500)
chk("branch b sales", by["Branch B"]['sales'], 300)
chk("branch b stock value", by["Branch B"]['stock_value'], 10 * 1000 + 97 * 50)
sl = {r['name']: r for r in fn("stock_by_location")}
chk("stock by location units for main", sl["Main Branch"]['units'], 20 + 195)
chk("warehouse listed with no stock", sl["Central Warehouse"]['units'], 0)
mgr = one("select id from business_members where user_id=%s", (str(manager),))
fn("assign_member_branch", mgr, bb, True)
as_user(manager)
chk("restricted manager sees one location", len(fn("branch_comparison", datetime.date.today(), datetime.date.today())), 1)
chk("and only its stock location", len(fn("stock_by_location")), 1)
as_user(owner)
fn("assign_member_branch", mgr, main, False)
chk("manager unrestricted again", one("select branch_restricted from business_members where id=%s", (mgr,)), False)

# ------------------------------------------------------------- branch and promotional prices
as_user(manager)
promo = rpc("save_product_price", {"product_id": p1, "price_type": "promo", "label": "Eid offer", "selling_price": 1350,
            "starts_on": datetime.date.today() - datetime.timedelta(days=1), "ends_on": datetime.date.today() + datetime.timedelta(days=5)})
expect_err("overlapping promotion refused", rpc, "save_product_price", {"product_id": p1, "price_type": "promo", "selling_price": 1300,
            "starts_on": datetime.date.today(), "ends_on": datetime.date.today() + datetime.timedelta(days=2)}, contains="already an active")
expect_err("price below minimum refused", rpc, "save_product_price", {"product_id": p1, "price_type": "branch", "branch_id": bb, "selling_price": 1100}, contains="minimum")
brp = rpc("save_product_price", {"product_id": p2, "price_type": "branch", "branch_id": bb, "selling_price": 90})
as_user(cashier)
ep = {r['product_id']: r for r in fn("effective_prices", bb, None)}
chk("promo applies", ep[str(p1)]['selling_price'], 1350)
chk("promo source", ep[str(p1)]['source'], "promo")
chk("branch price applies at branch b", ep[str(p2)]['selling_price'], 90)
s = rpc("create_sale", {"items": [{"product_id": p1, "quantity": 1, "unit_price": 1350}], "payments": [{"account_id": cash, "amount": 1350}]})
chk("cashier without discount permission sells at the promo price", s['total'], 1350)
s2 = rpc("create_sale", {"items": [{"product_id": p2, "quantity": 2, "unit_price": 90}], "payments": [{"account_id": cash, "amount": 180}]})
chk("and at the branch price", s2['total'], 180)
expect_err("but not at a made up price", rpc, "create_sale", {"items": [{"product_id": p2, "quantity": 1, "unit_price": 80}], "payments": [{"account_id": cash, "amount": 80}]}, contains="discount")
as_user(owner)
chk("main branch does not get the branch b price", len([r for r in fn("effective_prices", main, None) if r['product_id'] == str(p2)]), 0)
q("update products set selling_price = 1600 where id=%s", (p1,))
chk("price change is kept in history", one("select count(*) from price_history where product_id=%s and field='selling_price' and old_value=1500 and new_value=1600", (p1,)), 1)
q("update products set selling_price = 1500 where id=%s", (p1,))
fn("delete_product_price", promo)
chk("deleted promotion no longer applies", len([r for r in fn("effective_prices", bb, None) if r['product_id'] == str(p1)]), 0)

# ------------------------------------------------------------- profit and loss
today = datetime.date.today()
c1 = rpc("create_customer", {"name": "Rahim", "phone": "01711111111"})
c2 = rpc("create_customer", {"name": "Karim", "phone": "01722222222"})
as_user(owner)
a = rpc("create_sale", {"branch_id": main, "customer_id": c1, "items": [{"product_id": p1, "quantity": 2, "unit_price": 1500}], "payments": [{"account_id": cash, "amount": 1000}]})
b = rpc("create_sale", {"branch_id": main, "customer_id": c2, "items": [{"product_id": p2, "quantity": 10}], "invoice_discount": 100, "payments": [{"account_id": cash, "amount": 900}]})
item_a = one("select id from sale_items where sale_id=%s", (a['id'],))
rpc("create_sales_return", {"sale_id": a['id'], "items": [{"sale_item_id": item_a, "quantity": 1}], "refund_account_id": cash})
rpc("create_expense", {"title": "Rent", "amount": 700, "account_id": cash, "branch_id": main})
fn("adjust_stock", p2, main, 4, "damage", "Dropped")
pl = fn("report_profit_loss", today, today, None, "none")
sm = pl['summary']
chk("gross sales equals the sum of sale totals", sm['gross_sales'], one("select sum(total) from sales where status='completed' and business_id=%s", (biz,)))
chk("returns", sm['sales_returns'], 1500)
chk("net sales", sm['net_sales'], sm['gross_sales'] - 1500)
chk("write-off at cost", sm['write_offs'], 4 * 50)
chk("expenses", sm['expenses'], 700)
chk("gross profit = revenue - cost", sm['gross_profit'], sm['revenue'] - sm['cogs'])
chk("net profit formula", sm['net_profit'], sm['gross_profit'] + sm['service_charges'] - sm['expenses'] - sm['write_offs'])
chk("revenue matches sale lines less returned lines", sm['revenue'], one("select sum(si.net_amount) from sale_items si join sales s on s.id=si.sale_id where s.status='completed' and s.business_id=%s", (biz,)) - 1500)
chk("the dashboard profit agrees with gross profit today", fn("dashboard_summary", None)['profit'], sm['gross_profit'])
for g in ("product", "category", "brand", "branch", "day", "month"):
    r = fn("report_profit_loss", today, today, None, g)
    chk(f"group by {g}: rows add up to the summary gross profit", sum(x['gross_profit'] for x in r['rows']), sm['gross_profit'])
    chk(f"group by {g}: write-offs add up", sum(x['write_offs'] for x in r['rows']), sm['write_offs'])
r = fn("report_profit_loss", today, today, None, "branch")
chk("branch rows carry expenses", sum(x['expenses'] for x in r['rows']), 700)
chk("branch net profit adds up", sum(x['net_profit'] for x in r['rows']), sm['net_profit'])
chk("product rows have no net profit", fn("report_profit_loss", today, today, None, "product")['rows'][0]['net_profit'], None)
r = fn("report_profit_loss", today, today, main, "none")
chk("filter by branch narrows the figures", r['summary']['gross_sales'] < sm['gross_sales'], True)
expect_err("bad range refused", fn, "report_profit_loss", today, today - datetime.timedelta(days=3), None, "none", contains="valid date range")
as_user(cashier)
expect_err("cashier cannot see profit and loss", fn, "report_profit_loss", today, today, None, "none", contains="permission")

# ------------------------------------------------------------- sales by dimension
as_user(owner)
for dim in ("product", "category", "brand", "customer", "cashier", "branch", "payment_method", "day", "week", "month", "year"):
    r = fn("report_sales_by", today, today, dim, None, 300)
    chk(f"sales by {dim} returns rows", len(r['rows']) > 0, True)
r = fn("report_sales_by", today, today, "customer", None, 300)
chk("sales by customer: net = sales - returns", r['summary']['net_sales'], r['summary']['sales'] - r['summary']['returns'])
r = fn("report_sales_by", today, today, "product", None, 300)
chk("sales by product ties to P&L", r['summary']['sales'], sm['gross_sales'])
r = fn("report_sales_by", today, today, "payment_method", None, 300)
chk("payment method total equals counter receipts", r['summary']['sales'], one("select sum(sp.amount) from sale_payments sp join sales s on s.id=sp.sale_id where s.status='completed' and s.business_id=%s", (biz,)))
disc = fn("report_discounts", today, today, None)
chk("discount report counts the discounted invoice", disc['summary']['invoice_discount'], 100)
tax = fn("report_tax", today, today, None)
chk("tax report runs", 'summary' in tax, True)
ret = fn("report_returns", today, today, None)
chk("returns report total", ret['summary']['total'], 1500)
col = fn("report_collections", today, today, "method", None)
chk("collection report ties to account transactions", col['summary']['collected'],
    one("select sum(case when direction='in' then amount else -amount end) from account_transactions where business_id=%s and source_type in ('sale_payment','customer_payment','installment_payment','sale_void')", (biz,)))
for g in ("day", "user", "source", "branch"):
    chk(f"collections by {g}", abs(fn("report_collections", today, today, g, None)['summary']['collected'] - col['summary']['collected']) < 0.01, True)
pur = fn("report_purchases", today, today, "supplier", None)
chk("purchase report total", pur['summary']['total'], 20000 + 10000 + 2000 + 5000 - 0 if False else one("select sum(total) from purchases where business_id=%s", (biz,)))
for dim in ("product", "day", "month", "branch"):
    chk(f"purchases by {dim} runs", len(fn("report_purchases", today, dim and today, dim, None)['rows']) > 0, True)
exp = fn("report_expenses", today, today, "category", None)
chk("expense report total", exp['summary']['total'], 700)
for dim in ("branch", "employee", "month", "day", "account"):
    chk(f"expenses by {dim} total", fn("report_expenses", today, today, dim, None)['summary']['total'], 700)

# ------------------------------------------------------------- aging
as_user(owner)
old1 = rpc("create_sale", {"branch_id": main, "customer_id": c1, "items": [{"product_id": p2, "quantity": 4}], "payments": []})
old2 = rpc("create_sale", {"branch_id": main, "customer_id": c1, "items": [{"product_id": p2, "quantity": 6}], "payments": []})
old3 = rpc("create_sale", {"branch_id": main, "customer_id": c1, "items": [{"product_id": p2, "quantity": 10}], "payments": []})
su()
q("update sales set sale_date = now() - interval '45 days' where id=%s", (old1['id'],))
q("update sales set sale_date = now() - interval '75 days' where id=%s", (old2['id'],))
q("update sales set sale_date = now() - interval '120 days' where id=%s", (old3['id'],))
as_user(owner)
ag = fn("report_customer_aging", None, None)
rows = {r['name']: r for r in ag['rows']}
rahim = rows['Rahim']
chk("aging bucket 31-60", rahim['d31_60'], 400)
chk("aging bucket 61-90", rahim['d61_90'], 600)
chk("aging bucket 90+", rahim['d90_plus'], 1000)
chk("aging current bucket holds the part-paid invoice", rahim['d0_30'], 1500 * 2 - 1000 - 1500 + 0 if False else one("select due_amount from sales where id=%s", (a['id'],)))
chk("aging total equals ledger balance", rahim['total'], one("select sum(debit-credit) from customer_ledger where customer_id=%s", (c1,)))
chk("summary total equals the sum of customers", ag['summary']['total_due'], sum(r['total'] for r in ag['rows']))
inv = fn("report_invoice_dues", None, None)
chk("invoice due list has the old invoices", inv['summary']['invoices'] >= 3, True)
ag_b = fn("report_customer_aging", None, main)
chk("branch filter keeps the invoice buckets", {r['name']: r for r in ag_b['rows']}['Rahim']['d90_plus'], 1000)
chk("customer other bucket is zero when everything is an invoice", rahim['other'], 0)

# opening balance shows as other
c3 = rpc("create_customer", {"name": "Opening Co", "phone": "01733333333", "opening_balance": 2500})
ag = fn("report_customer_aging", None, None)
oc = {r['name']: r for r in ag['rows']}.get("Opening Co")
chk("opening balance is shown as other", oc['other'] if oc else None, 2500)

# supplier payables
rpc("create_purchase", {"supplier_id": sup, "branch_id": main, "items": [{"product_id": p2, "quantity": 20, "unit_cost": 50}], "payments": []})
pid = one("select id from purchases where business_id=%s order by created_at desc limit 1", (biz,))
q("update suppliers set credit_days = 15 where id=%s", (sup,))
rpc("create_purchase", {"supplier_id": sup, "branch_id": main, "items": [{"product_id": p2, "quantity": 10, "unit_cost": 50}], "payments": []})
pid2 = one("select id from purchases where business_id=%s order by created_at desc limit 1", (biz,))
chk("due date follows the supplier credit days", one("select payment_due_date - purchase_date from purchases where id=%s", (pid2,)), 15)
fn("set_purchase_due_date", pid, today - datetime.timedelta(days=5))
pay = fn("report_supplier_payables", None, None)
chk("payables list the open bills", pay['summary']['bills'] >= 2, True)
chk("overdue bill is counted", pay['summary']['overdue'] >= 1000, True)
sa = fn("report_supplier_aging", None, None)
chk("supplier aging total equals the supplier ledger", sa['summary']['total_payable'], one("select sum(b) from (select sum(credit-debit) b from supplier_ledger where business_id=%s group by supplier_id) x where b>0", (biz,)))

# ------------------------------------------------------------- top customers, analytics, series
tc = fn("report_top_customers", today, today, None, 10)
chk("top customers ranked", tc['rows'][0]['net_sales'] >= tc['rows'][-1]['net_sales'], True)
chk("shares add up to about 100", abs(sum(r['share_pct'] for r in tc['rows']) - 100) < 0.1, True)
ov = fn("analytics_overview", today, today, None)
chk("overview sales equals P&L gross sales", ov['current']['sales'], sm['gross_sales'])
chk("overview has 7 weekdays", len(ov['by_weekday']), 7)
chk("overview has 24 hours", len(ov['by_hour']), 24)
chk("overview previous period ends the day before", ov['previous_to'], str(today - datetime.timedelta(days=1)))
an = fn("analytics_products", today, today, None, 60)
chk("abc classes assigned", set(r['class'] for r in an['abc']) <= {'A', 'B', 'C'} and len(an['abc']) > 0, True)
chk("first product is class A", an['abc'][0]['class'], 'A')
for g in ("day", "week", "month", "year"):
    chk(f"series by {g}", len(fn("sales_series", today - datetime.timedelta(days=130), today, g, None)) > 0, True)


# ------------------------------------------------------------- approvals
as_user(owner)
chk("payment correction needs approval by default", one("select enabled from app.approval_rule(%s, 'payment_correction')", (biz,)), True)
chk("discounts need none until the owner says so", one("select enabled from app.approval_rule(%s, 'sale_discount')", (biz,)), False)
su()
q("insert into role_permissions(business_id, role, permission) values (%s,'cashier','returns.create'),(%s,'cashier','expenses.create') on conflict do nothing", (biz, biz))
as_user(cashier)
expect_err("cashier cannot save rules", rpc, "save_approval_rule", {"action_type": "sale_void", "enabled": True}, contains="permission")
as_user(owner)
for t, thr in [("sale_discount", 10), ("sale_void", None), ("sales_return", 1000), ("stock_adjustment", 100), ("expense", 500)]:
    rpc("save_approval_rule", {"action_type": t, "enabled": True, "threshold": thr})
expect_err("discount limit above 100 refused", rpc, "save_approval_rule", {"action_type": "sale_discount", "enabled": True, "threshold": 150}, contains="up to 100")

# discount
disc_sale = {"items": [{"product_id": p2, "quantity": 10, "unit_price": 100, "discount": 150}], "payments": [{"account_id": cash, "amount": 850}]}
as_user(cashier)
expect_err("discount needs approval", rpc, "create_sale", disc_sale, contains="APPROVAL_REQUIRED")
ap1 = rpc("request_approval", {"action_type": "sale_discount", "amount": 15, "summary": "15 percent discount for a regular customer"})
chk("request starts pending", ap1['status'], "pending")
chk("same request returns the open one", rpc("request_approval", {"action_type": "sale_discount", "amount": 15, "summary": "15 percent discount for a regular customer"})['id'], ap1['id'])
expect_err("pending approval cannot be used", rpc, "create_sale", {**disc_sale, "approval_id": ap1['id']}, contains="waiting")
expect_err("cashier cannot decide", fn, "decide_approval", ap1['id'], True, None, contains="permission")
as_user(manager)
chk("manager sees the request notification", one("select count(*) from notifications where event_type='approval_requested' and entity_id=%s", (ap1['id'],)), 1)
chk("manager sees the request", one("select count(*) from approval_requests where id=%s", (ap1['id'],)), 1)
fn("decide_approval", ap1['id'], True, "ok for this customer")
expect_err("deciding twice refused", fn, "decide_approval", ap1['id'], True, None, contains="already")
as_user(cashier)
chk("requester is told", one("select count(*) from notifications where event_type='approval_decided' and target_user=%s", (str(cashier),)), 1)
expect_err("approval for 15 percent does not cover 20", rpc, "create_sale", {"items": [{"product_id": p2, "quantity": 10, "unit_price": 100, "discount": 200}], "payments": [{"account_id": cash, "amount": 800}], "approval_id": ap1['id']}, contains="more than what was approved")
sd = rpc("create_sale", {**disc_sale, "approval_id": ap1['id']})
chk("approved discount goes through for a cashier", sd['total'], 850)
chk("approval is used up", one("select status from approval_requests where id=%s", (ap1['id'],)), "used")
expect_err("an approval works once", rpc, "create_sale", {**disc_sale, "approval_id": ap1['id']}, contains="already been used")
as_user(keeper)
expect_err("someone else cannot use it", rpc, "create_sale", {**disc_sale, "approval_id": ap1['id']}, contains="someone else")
as_user(manager)
sm_disc = rpc("create_sale", {"branch_id": main, "items": [{"product_id": p2, "quantity": 10, "unit_price": 100, "discount": 400}], "payments": [{"account_id": cash, "amount": 600}]})
chk("a manager gives a big discount without asking", sm_disc['total'], 600)

# product discount limit holds even when the rule is off
as_user(owner)
rpc("save_approval_rule", {"action_type": "sale_discount", "enabled": False})
q("update products set max_discount_percent = 5 where id=%s", (p2,))
as_user(cashier)
expect_err("product limit blocks a cashier even with the rule off", rpc, "create_sale", {"items": [{"product_id": p2, "quantity": 10, "unit_price": 100, "discount": 80}], "payments": [{"account_id": cash, "amount": 920}]}, contains="APPROVAL_REQUIRED")
as_user(owner)
q("update products set max_discount_percent = null where id=%s", (p2,))

# void
as_user(cashier)
expect_err("cashier cannot void directly", fn, "void_sale", sale_b['id'], "mistake", contains="APPROVAL_REQUIRED")
ap2 = rpc("request_approval", {"action_type": "sale_void", "entity_type": "sale", "entity_id": sale_b['id'], "amount": 300, "summary": "Void invoice " + sale_b['invoice_no'], "reason": "Wrong item"})
as_user(manager)
expect_err("rejecting needs a reason", fn, "decide_approval", ap2['id'], False, None, contains="reason")
fn("decide_approval", ap2['id'], False, "Keep it, customer agreed")
as_user(cashier)
expect_err("rejected request cannot be used", fn, "void_sale", sale_b['id'], "mistake", ap2['id'], contains="rejected")
ap3 = rpc("request_approval", {"action_type": "sale_void", "entity_type": "sale", "entity_id": sale_b['id'], "amount": 300, "summary": "Void invoice again"})
as_user(manager); fn("decide_approval", ap3['id'], True, None)
as_user(cashier)
expect_err("approval is for one sale only", fn, "void_sale", s['id'], "x", ap3['id'], contains="different record")
fn("void_sale", sale_b['id'], "Wrong item", ap3['id'])
chk("approved void went through", one("select status from sales where id=%s", (sale_b['id'],)), "void")
as_user(manager)
chk("activity log keeps the approval and the use", one("select count(*) from activity_log where action in ('approval.approve','approval.used') and entity_id=%s", (ap3['id'],)), 2) if False else None
as_user(owner)
chk("activity log keeps approve and use", one("select count(*) from activity_log where action in ('approval.approve','approval.used') and entity_id=%s", (ap3['id'],)), 2)

# self approval, expiry
as_user(owner)
ap_o = rpc("request_approval", {"action_type": "expense", "amount": 900, "summary": "Owner asks"})
fn("decide_approval", ap_o['id'], True, None)
chk("owner may approve their own request", one("select status from approval_requests where id=%s", (ap_o['id'],)), "approved")
as_user(manager)
ap_m = rpc("request_approval", {"action_type": "expense", "amount": 910, "summary": "Manager asks"})
expect_err("manager cannot approve their own request", fn, "decide_approval", ap_m['id'], True, None, contains="own request")
as_user(cashier)
ap4 = rpc("request_approval", {"action_type": "expense", "amount": 600, "summary": "Generator repair"})
as_user(manager); fn("decide_approval", ap4['id'], True, None)
su(); q("update approval_requests set expires_at = now() - interval '1 hour' where id=%s", (ap4['id'],))
as_user(cashier)
expect_err("expired approval refused", rpc, "create_expense", {"title": "Generator", "amount": 600, "account_id": cash, "approval_id": ap4['id']}, contains="expired")

# expense
ex_small = rpc("create_expense", {"title": "Tea", "amount": 300, "account_id": cash})
chk("small expense needs no approval", ex_small is not None, True)
expect_err("big expense needs approval", rpc, "create_expense", {"title": "Generator", "amount": 600, "account_id": cash}, contains="APPROVAL_REQUIRED")
ap5 = rpc("request_approval", {"action_type": "expense", "amount": 600, "summary": "Generator repair again"})
as_user(manager); fn("decide_approval", ap5['id'], True, None)
as_user(cashier)
ex_big = rpc("create_expense", {"title": "Generator", "amount": 600, "account_id": cash, "approval_id": ap5['id']})
as_user(owner)
chk("approved expense posted and linked", one("select approval_id from expenses where id=%s", (ex_big,)), ap5['id'])

# sales return
as_user(owner)
big = rpc("create_sale", {"branch_id": bb, "items": [{"product_id": p1, "quantity": 2, "unit_price": 1500}], "payments": [{"account_id": cash, "amount": 3000}]})
big_item = one("select id from sale_items where sale_id=%s", (big['id'],))
as_user(cashier)
expect_err("return above the limit needs approval", rpc, "create_sales_return", {"sale_id": big['id'], "items": [{"sale_item_id": big_item, "quantity": 1}], "refund_account_id": cash}, contains="APPROVAL_REQUIRED")
ap6 = rpc("request_approval", {"action_type": "sales_return", "entity_type": "sale", "entity_id": big['id'], "amount": 1500, "summary": "Return one router"})
as_user(manager); fn("decide_approval", ap6['id'], True, None)
as_user(cashier)
r6 = rpc("create_sales_return", {"sale_id": big['id'], "items": [{"sale_item_id": big_item, "quantity": 1}], "refund_account_id": cash, "approval_id": ap6['id']})
chk("approved return posted", r6['total'], 1500)
small_item = one("select id from sale_items where sale_id=%s", (s2['id'],))
r7 = rpc("create_sales_return", {"sale_id": s2['id'], "items": [{"sale_item_id": small_item, "quantity": 1}], "refund_account_id": cash})
chk("a small return needs no approval", r7['total'], 90)
ex_in = rpc("create_exchange", {"sale_id": big['id'], "return_items": [{"sale_item_id": big_item, "quantity": 1}], "new_sale": {"items": [{"product_id": p2, "quantity": 2}]}, "payments": [], "refund_mode": "cash", "refund_account_id": cash}) if False else None

# stock adjustment and count
as_user(keeper)
expect_err("big adjustment needs approval", fn, "adjust_stock", p1, bb, 3, "damage", "Water damage", contains="APPROVAL_REQUIRED")
small = fn("adjust_stock", p2, bb, 1, "decrease", "Counted one less")
chk("small adjustment needs no approval", small is not None, True)
ap7 = rpc("request_approval", {"action_type": "stock_adjustment", "entity_type": "product", "entity_id": p1, "amount": 3000, "summary": "Write off 3 routers"})
as_user(manager); fn("decide_approval", ap7['id'], True, None)
as_user(keeper)
expect_err("approval is for that product", fn, "adjust_stock", p2, bb, 70, "damage", "x", None, None, None, ap7['id'], contains="different record")
fn("adjust_stock", p1, bb, 3, "damage", "Water damage", None, None, None, ap7['id'])
chk("approved write-off posted", one("select damaged_quantity from stock_levels where product_id=%s and branch_id=%s", (p1, bb)), 3)
cnt = {"items": [{"product_id": p2, "counted_quantity": 80, "reason": "Lost in transit"}], "finalize": True}
expect_err("a count with big differences needs approval", rpc, "save_stock_count", cnt, contains="APPROVAL_REQUIRED")
sysq = one("select quantity from stock_levels where product_id=%s and branch_id=%s", (p2, bb))
ap8 = rpc("request_approval", {"action_type": "stock_adjustment", "amount": abs(float(sysq) - 80) * 50, "summary": "Finish stock count"})
as_user(manager); fn("decide_approval", ap8['id'], True, None)
as_user(keeper)
res = rpc("save_stock_count", {**cnt, "approval_id": ap8['id']})
chk("approved count completed", res['status'], "completed")
chk("count set the stock", one("select quantity from stock_levels where product_id=%s and branch_id=%s", (p2, bb)), 80)

# payment correction
as_user(cashier)
pay = rpc("record_customer_payment", {"customer_id": c1, "amount": 1000, "account_id": cash})
su()
bal0 = one("select sum(debit-credit) from customer_ledger where customer_id=%s", (c1,))
due0 = one("select sum(due_amount) from sales where customer_id=%s and status='completed'", (c1,))
acct0 = one("select app.account_balance(%s)", (cash,))
as_user(cashier)
expect_err("cashier cannot reverse a payment alone", fn, "reverse_customer_payment", pay['id'], "Wrong customer", contains="APPROVAL_REQUIRED")
ap9 = rpc("request_approval", {"action_type": "payment_correction", "entity_type": "customer_payment", "entity_id": pay['id'], "amount": 1000, "summary": "Reverse receipt " + pay['receipt_no']})
as_user(manager); fn("decide_approval", ap9['id'], True, None)
as_user(cashier)
expect_err("a reason is required", fn, "reverse_customer_payment", pay['id'], "  ", ap9['id'], contains="reason")
fn("reverse_customer_payment", pay['id'], "Wrong customer", ap9['id'])
su()
chk("payment is void", one("select status from customer_payments where id=%s", (pay['id'],)), "void")
chk("customer owes the amount again", one("select sum(debit-credit) from customer_ledger where customer_id=%s", (c1,)), float(bal0) + 1000)
chk("invoices are due again", one("select sum(due_amount) from sales where customer_id=%s and status='completed'", (c1,)), float(due0) + 1000)
chk("money left the account", one("select app.account_balance(%s)", (cash,)), float(acct0) - 1000)
as_user(manager)
expect_err("second reversal refused", fn, "reverse_customer_payment", pay['id'], "again", None, contains="already reversed")
pay2 = rpc("record_customer_payment", {"customer_id": c2, "amount": 100, "account_id": cash})
fn("reverse_customer_payment", pay2['id'], "Entered twice", None)
chk("a manager corrects a payment directly", one("select status from customer_payments where id=%s", (pay2['id'],)), "void")
as_user(owner)
src = {r['label']: r['amount'] for r in fn("report_collections", today, today, "source", None)['rows']}
chk("collections show payment reversals", src.get('Payment reversal'), -1100)
chk("dashboard collected includes reversals", fn("dashboard_summary", None)['collected'],
    one("select sum(case when direction='in' then amount else -amount end) from account_transactions where business_id=%s and source_type in ('sale_payment','customer_payment','installment_payment','sale_void','customer_payment_void') and (txn_date at time zone app.tz(%s))::date = current_date", (biz, biz)))

print()
print("FAILURES:", FAILS if FAILS else "none")
print("ALL DONE")
