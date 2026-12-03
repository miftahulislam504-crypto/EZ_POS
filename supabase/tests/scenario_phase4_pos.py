"""Phase 4 scenario C: the calls the finished POS makes, in the order the app makes them. Price list prices, then the preview,
then the sale; the preview must equal the sale. Also what the sale detail screen reads as a cashier, a bundle with serial
items, gift card plus cash, and the exchange completion amounts the screen works out. Run after apply_migrations.py."""
from p4_common import *

t = setup('c')
owner, manager, cashier, keeper = t['owner'], t['manager'], t['cashier'], t['keeper']
biz, main, unit, cash, sup = t['biz'], t['main'], t['unit'], t['cash'], t['sup']

as_user(owner)
P1 = product(biz, 'Router', 1000, 1500, unit)
P2 = product(biz, 'Cable', 50, 100, unit)
P3 = product(biz, 'Charger', 200, 300, unit)
PH = product(biz, 'Phone', 8000, 10000, unit, tracking_type='serial')
rpc("create_purchase", {"supplier_id": sup, "items": [
    {"product_id": P1, "quantity": 20, "unit_cost": 1000}, {"product_id": P2, "quantity": 200, "unit_cost": 50},
    {"product_id": P3, "quantity": 50, "unit_cost": 200},
    {"product_id": PH, "quantity": 3, "unit_cost": 8000, "serials": ["IMEI-1", "IMEI-2", "IMEI-3"]}],
    "payments": [{"account_id": cash, "amount": 64000}]})

W = fn("create_customer", json.dumps({"name": "Wholesale Wali", "phone": "0171", "customer_group": "wholesale"}))
L = fn("create_customer", json.dumps({"name": "Loyal Lina", "phone": "0174"}))
pl = fn("save_price_list", json.dumps({"name": "Wholesale A", "kind": "wholesale", "customer_groups": ["wholesale"]}))
fn("set_price_list_items", pl, json.dumps([{"product_id": P2, "min_qty": 1, "price": 90}, {"product_id": P2, "min_qty": 10, "price": 80}]), False)


def ev(items, cust=None, codes=None, pts=0, inv=0):
    return rpc("evaluate_program", {"customer_id": cust, "branch_id": main, "coupon_codes": codes or [], "redeem_points": pts,
                                    "invoice_discount": inv, "items": items})


print("---- price list, then preview, then sale (the order the POS uses)")
as_user(cashier)
lp = fn("price_list_prices", W, json.dumps([{"product_id": P2, "quantity": 12}]), main)
chk("the POS gets a list price for the wholesale customer", lp[0]['price'], 80)
listed = ev([{"product_id": P2, "quantity": 12, "unit_price": lp[0]['price'], "discount": 0}], cust=W)
chk("preview at the list price", listed['estimated_total'], 960)
chk("preview names the price list", listed['items'][0].get('_list_name'), 'Wholesale A')
plain = ev([{"product_id": P2, "quantity": 12, "unit_price": 100, "discount": 0}], cust=W)
chk("showing the shelf price would not use the list, which is why the POS asks first", plain['estimated_total'], 1200)
s = rpc("create_sale", {"customer_id": W, "items": [{"product_id": P2, "quantity": 12, "unit_price": lp[0]['price'], "discount": 0}],
                        "payments": [{"account_id": cash, "amount": 960}]})
chk("the sale equals the preview", s['total'], listed['estimated_total'])
chk("a cashier can send the list price", s['paid'], 960)
none = fn("price_list_prices", L, json.dumps([{"product_id": P2, "quantity": 12}]), main)
chk("a customer with no list gets no list price", len(none), 0)

print("---- coupon, membership and points: preview equals sale")
as_user(owner)
rpc("save_loyalty_settings", {"is_enabled": True, "earn_amount": 100, "earn_points": 1, "redeem_value": 0.5, "min_redeem_points": 10,
                              "max_redeem_percent": 50, "expiry_months": 12, "welcome_bonus_points": 100})
gold = fn("save_membership_plan", json.dumps({"name": "Gold", "fee": 0, "duration_months": 12, "discount_percent": 10, "points_multiplier": 2, "rank": 2}))
rpc("enroll_membership", {"customer_id": L, "plan_id": gold, "payments": []})
promo = fn("save_promotion", json.dumps({"name": "Welcome 15", "kind": "percent", "percent_off": 15, "trigger": "coupon"}))
rpc("generate_coupons", {"promotion_id": promo, "code": "hello15", "usage_limit": 5})
as_user(cashier)
first = rpc("create_sale", {"customer_id": L, "items": [{"product_id": P3, "quantity": 2}], "payments": [{"account_id": cash, "amount": 540}]})
bal = fn("loyalty_summary", L)['balance']
chk("welcome bonus gives the customer points to spend", bal >= 100, True)
items = [{"product_id": P1, "quantity": 1, "unit_price": 1500, "discount": 0}]
e = ev(items, cust=L, codes=["HELLO15"], pts=20)
chk("preview reports the points discount", e['program']['loyalty']['discount'], 10)
chk("preview carries what points can cover", e['program']['loyalty']['payable_before'] > 0, True)
sale = rpc("create_sale", {"customer_id": L, "coupon_codes": ["HELLO15"], "redeem_points": 20, "items": items,
                           "payments": [{"account_id": cash, "amount": e['estimated_total']}]})
chk("sale total equals the preview", sale['total'], e['estimated_total'])
chk("sale is fully paid by the previewed amount", sale['due'], 0)
chk("sale reports points spent", sale['points_redeemed'], 20)
chk("sale reports offers applied", len(sale['offers']) >= 1, True)

print("---- error texts the POS recognises as a points problem")
for label, pts in (("too many points", 100000), ("below the minimum", 5)):
    try:
        ev(items, cust=L, pts=pts)
        print("FAIL", label); FAILS.append(label)
    except Exception as ex:
        m = str(ex).split('\n')[0].lower()
        chk(label + " says points", any(w in m for w in ('points', 'loyalty', 'redeem')), True)
try:
    ev(items, cust=None, pts=20)
    print("FAIL no customer"); FAILS.append("no customer")
except Exception as ex:
    m = str(ex).split('\n')[0].lower()
    chk("points without a customer say redeem", 'redeem' in m or 'points' in m, True)

print("---- gift card plus cash, the way the checkout sends it")
gc = rpc("issue_gift_card", {"amount": 500, "account_id": cash})
code = gc['code'].lower()
chk("lookup works with any letter case once uppercased", fn("gift_card_lookup", code.upper())['balance'], 500)
g = rpc("create_sale", {"items": [{"product_id": P1, "quantity": 1}], "payments": [{"gift_card_code": code.upper(), "amount": 500}, {"account_id": cash, "amount": 1000}]})
chk("gift card and cash pay the sale", g['paid'], 1500)
chk("response lists the card and what is left on it", float(g['gift_cards'][0]['balance']), 0)

print("---- a bundle with a serial item, the way the cart sends it")
as_user(owner)
kit = fn("save_combo", json.dumps({"name": "Phone Kit", "selling_price": 10300, "items": [{"product_id": PH, "quantity": 1}, {"product_id": P3, "quantity": 1}]}))
as_user(cashier)
expect_err("a bundle needs the serial of its phone", rpc, "create_sale", {"items": [{"product_id": kit, "quantity": 1}], "payments": [{"account_id": cash, "amount": 10300}]}, contains="serial")
ek = ev([{"product_id": kit, "quantity": 1, "unit_price": 10300, "discount": 0}])
chk("bundle preview", ek['estimated_total'], 10300)
chk("bundle preview expands into its items", len(ek['items']), 2)
chk("bundle lines carry the bundle name", ek['items'][0].get('_bundle_name'), 'Phone Kit')
chk("bundle lines carry one shared bundle id", len({i['_bundle_id'] for i in ek['items']}), 1)
bs = rpc("create_sale", {"items": [{"product_id": kit, "quantity": 1, "unit_price": 10300, "component_serials": {str(PH): ["IMEI-1"]}}],
                         "payments": [{"account_id": cash, "amount": 10300}]})
chk("bundle sale equals the preview", bs['total'], ek['estimated_total'])

print("---- what the sale detail screen reads, as a cashier")
chk("sale columns for the receipt", len(q("select program_discount, loyalty_discount, loyalty_points_earned, loyalty_points_redeemed from sales where id=%s", (sale['id'],))), 1)
row = q("select program_discount, loyalty_discount, loyalty_points_earned, loyalty_points_redeemed from sales where id=%s", (sale['id'],))[0]
chk("receipt shows points spent", row[3], 20)
chk("receipt shows the points discount", row[1], 10)
chk("applied offers are readable by a cashier", len(q("select label, status from promotion_applications where sale_id=%s", (sale['id'],))) >= 1, True)
bl = q("select bundle_name, bundle_qty, program_discount from sale_items where sale_id=%s", (bs['id'],))
chk("bundle lines are readable with their bundle", {r[0] for r in bl}, {'Phone Kit'})
chk("bundle lines carry the quantity sold", float(bl[0][1]), 1)

print("---- exchange: the amounts the screen works out are the amounts the database takes")
as_user(manager)
ex_sale = rpc("create_sale", {"customer_id": L, "items": [{"product_id": P3, "quantity": 2, "unit_price": 300, "discount": 0}], "payments": [{"account_id": cash, "amount": 540}]})
item = one("select id from sale_items where sale_id=%s", (ex_sale['id'],))
req = rpc("request_exchange", {"sale_id": ex_sale['id'], "reason_code": "defective", "items": [{"sale_item_id": item, "quantity": 1}], "new_items": [{"product_id": P1, "quantity": 1}]})
fn("decide_exchange", req['id'], True, None)
fn("receive_exchange_goods", req['id'], None)
ri = one("select id from exchange_request_items where request_id=%s", (req['id'],))
rpc("inspect_exchange", {"id": req['id'], "items": [{"id": ri, "condition": "resellable"}]})
# the screen's estimate: share of the line coming back, against the preview of the new goods
net, tax, qty = q("select net_amount, tax_amount, quantity from sale_items where id=%s", (item,))[0]
returned = round(float(net) * 1 / float(qty), 2) + round(float(tax) * 1 / float(qty), 2)
new_total = ev([{"product_id": P1, "quantity": 1, "unit_price": 1500, "discount": 0}], cust=L)['estimated_total']
diff = round(float(new_total) - returned, 2)
done = rpc("complete_exchange_request", {"id": req['id'], "refund_mode": "cash", "refund_account_id": cash,
                                          "payments": [{"account_id": cash, "amount": diff}]})
chk("value of the goods coming back equals the screen's estimate", done['return_total'], returned)
chk("value of the new goods equals the preview", done['new_total'], new_total)
chk("the customer paid the estimated difference", done['customer_paid'], diff)
chk("completion left nothing due", done['due'], 0)
chk("exchange is completed", one("select status from exchange_requests where id=%s", (req['id'],)), 'completed')

print("---- what the exchange and CRM screens read (every key the screens use must exist)")
def has(label, got, keys):
    missing = [k for k in keys if k not in got]
    chk(label, missing, [])

as_user(manager)
ev_cols = q("select * from exchange_request_events where request_id=%s limit 1", (req['id'],))
cols = [d[0] for d in cur.description]
has("exchange event columns", cols, ['event_type', 'note', 'created_at'])
q("select * from exchange_requests_view where id=%s", (req['id'],))
has("exchange request view columns", [d[0] for d in cur.description],
    ['request_no', 'status', 'reason_code', 'reason', 'invoice_no', 'customer_name', 'customer_phone', 'requested_at', 'requested_by_name', 'decided_by_name',
     'decision_note', 'inspection_note', 'new_sale_id', 'new_invoice_no', 'return_units', 'new_units', 'sale_id'])
has("exchange item columns", [d[0] for d in q("select * from exchange_request_items limit 0") or cur.description], ['id', 'sale_item_id', 'product_name', 'quantity', 'serials', 'inspected_condition'])

ov = fn("crm_overview")
has("overview numbers", ov, ['customers', 'buyers', 'active_90', 'new_30', 'repeat_rate', 'avg_spend', 'with_membership', 'opted_in', 'with_due', 'birthdays_7', 'open_tasks', 'overdue_tasks', 'segments'])
if ov['segments']:
    has("overview segment rows", ov['segments'][0], ['segment', 'customers', 'spend'])
as_user(owner)
fn("set_marketing_opt_in", L, True)
fn("add_customer_tag", L, 'vip-eid')
rpc("log_crm_activity", {"customer_id": L, "kind": "task", "subject": "Call Lina", "due_on": str(one("select app.today(%s)", (biz,))), "body": "about the warranty"})
prof = fn("customer_profile", L)
has("customer profile blocks", prof, ['insight', 'activities', 'top_products', 'open_tickets', 'active_warranties', 'open_exchanges'])
has("customer insight keys", prof['insight'], ['segment', 'orders', 'spend', 'avg_order', 'first_purchase', 'last_purchase', 'days_since', 'r', 'f', 'm', 'assigned_to', 'tags', 'marketing_opt_in'])
has("activity keys", prof['activities'][0], ['id', 'kind', 'subject', 'body', 'status', 'due_on', 'created_at', 'outcome', 'by_name', 'assigned_name'])
if prof['top_products']:
    has("top product keys", prof['top_products'][0], ['product_name', 'qty', 'value'])
seg = fn("segment_customers", json.dumps({"opt_in_only": True, "tags": ["vip-eid"]}), 'spend', 50, 0)
has("segment result", seg, ['total', 'total_spend', 'rows'])
chk("segment finds the tagged customer who agreed", seg['total'], 1)
has("segment row keys", seg['rows'][0], ['customer_id', 'name', 'segment', 'orders', 'spend', 'last_purchase', 'due'])
q("select * from crm_tasks_view limit 1")
has("task view columns", [d[0] for d in cur.description], ['id', 'customer_id', 'customer_name', 'customer_phone', 'subject', 'kind', 'body', 'status', 'due_on', 'is_overdue', 'assigned_name', 'outcome'])
q("select * from crm_campaigns limit 0")
has("campaign columns", [d[0] for d in cur.description], ['name', 'body', 'created_at', 'audience_count', 'queued_count', 'skipped_optout', 'skipped_other'])
bd = fn("upcoming_birthdays", 30)
chk("birthday list is a list", isinstance(bd, list), True)
su(); q("insert into messaging_settings(business_id, sms_enabled, max_per_day) values (%s, true, 5) on conflict (business_id) do update set sms_enabled=true, max_per_day=5, quiet_start=null, quiet_end=null", (biz,)); as_user(owner)
camp = rpc("launch_campaign", {"name": "Eid offer", "rules": {"opt_in_only": True, "tags": ["vip-eid"]}, "body": "Hello {name}, Eid offer at {shop}."})
has("campaign result keys", camp, ['audience', 'queued', 'skipped_not_opted_in', 'skipped_other'])
chk("the campaign reached the customer who agreed", camp['queued'], 1)

summary()
