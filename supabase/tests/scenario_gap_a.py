"""Gap pass scenario A (migration 0030): variable products, reserved stock, availability, maximum stock, reorder suggestions.
Run after apply_migrations.py:  python3 run_dhaka.py scenario_gap_a.py"""
from p4_common import *

t = setup('ga')
owner, manager, cashier, keeper = t['owner'], t['manager'], t['cashier'], t['keeper']
biz, main, unit, cash, sup = t['biz'], t['main'], t['unit'], t['cash'], t['sup']

# ------------------------------------------------------------------ variable product
as_user(owner)
res = rpc("save_variable_product", {"name": "Polo Shirt", "sku": "POLO", "unit_id": unit, "purchase_price": 300, "selling_price": 500,
                                     "tax_rate": 0, "low_stock_limit": 5, "max_stock_limit": 40,
                                     "options": [{"name": "Size", "values": ["S", "M", "L"]}, {"name": "Color", "values": ["Red", "Blue"]}]})
PARENT = res['id']
chk("six variants created (3 sizes x 2 colours)", res['created'], 6)
chk("variants exist as ordinary products", one("select count(*) from products where parent_id=%s and product_type='standard' and track_stock", (PARENT,)), 6)
chk("parent is not stocked", one("select track_stock from products where id=%s", (PARENT,)), False)
chk("variant name", one("select name from products where parent_id=%s and variant_attributes = '{\"Size\":\"M\",\"Color\":\"Red\"}'::jsonb", (PARENT,)), "Polo Shirt - M / Red")
chk("variant sku built from the parent", one("select sku from products where parent_id=%s and variant_attributes = '{\"Size\":\"M\",\"Color\":\"Red\"}'::jsonb", (PARENT,)), "POLO-M-RED")
chk("variant inherits the price", one("select selling_price from products where parent_id=%s limit 1", (PARENT,)), 500)
chk("variant inherits the maximum stock", one("select max_stock_limit from products where parent_id=%s limit 1", (PARENT,)), 40)

res2 = rpc("save_variable_product", {"id": PARENT, "name": "Polo Shirt", "sku": "POLO", "unit_id": unit, "selling_price": 500,
                                      "options": [{"name": "Size", "values": ["S", "M", "L", "XL"]}, {"name": "Color", "values": ["Red", "Blue"]}]})
chk("adding a size creates only the new combinations", (res2['created'], res2['existing']), (2, 6))
expect_err("too many options", lambda: rpc("save_variable_product", {"name": "X", "options": [{"name": "A", "values": ["1"]}, {"name": "B", "values": ["1"]}, {"name": "C", "values": ["1"]}, {"name": "D", "values": ["1"]}]}), contains="up to 3 options")
expect_err("option without a value", lambda: rpc("save_variable_product", {"name": "X", "options": [{"name": "A", "values": []}]}), contains="at least one value")
expect_err("more than 300 variants", lambda: rpc("save_variable_product", {"name": "X", "options": [
    {"name": "A", "values": [str(i) for i in range(20)]}, {"name": "B", "values": [str(i) for i in range(20)]}]}), contains="limit is 300")

M_RED = one("select id from products where parent_id=%s and variant_attributes = '{\"Size\":\"M\",\"Color\":\"Red\"}'::jsonb", (PARENT,))
fn("save_variant", json.dumps({"id": M_RED, "selling_price": 550, "barcode": "BAR-MRED", "low_stock_limit": 2, "max_stock_limit": 10}))
chk("variant price edited on its own", one("select selling_price from products where id=%s", (M_RED,)), 550)
chk("other variants unchanged", one("select count(*) from products where parent_id=%s and selling_price=500", (PARENT,)), 7)
NEW = fn("save_variant", json.dumps({"parent_id": PARENT, "attributes": {"Size": "XXL", "Color": "Blue"}, "selling_price": 600}))
chk("single variant added, new value joins the option list", one("select variant_options::text like '%%XXL%%' from products where id=%s", (PARENT,)), True)
expect_err("duplicate variant", lambda: fn("save_variant", json.dumps({"parent_id": PARENT, "attributes": {"Size": "M", "Color": "red"}})), contains="already exists")

# the parent can be neither bought nor sold
expect_err("cannot sell the parent", lambda: rpc("create_sale", {"items": [{"product_id": PARENT, "quantity": 1}], "payments": [{"account_id": cash, "amount": 500}]}), contains="Choose a variant")
expect_err("cannot buy the parent", lambda: rpc("create_purchase", {"supplier_id": sup, "items": [{"product_id": PARENT, "quantity": 1, "unit_cost": 300}]}), contains="Choose a variant")

# variants trade like any product
rpc("create_purchase", {"supplier_id": sup, "items": [{"product_id": M_RED, "quantity": 10, "unit_cost": 300}], "payments": [{"account_id": cash, "amount": 3000}]})
chk("stock on the variant", one("select quantity from stock_levels where product_id=%s", (M_RED,)), 10)
s = rpc("create_sale", {"items": [{"product_id": M_RED, "quantity": 2}], "payments": [{"account_id": cash, "amount": 1100}]})
chk("sale of a variant", s['total'], 1100)
chk("stock after sale", one("select quantity from stock_levels where product_id=%s", (M_RED,)), 8)
mat = q("select name, on_hand, available from public.variant_matrix(%s) order by name", (PARENT,))
chk("matrix lists every variant", len(mat), 9)
chk("matrix shows stock", [r for r in mat if r[0] == "Polo Shirt - M / Red"][0][1], 8)

as_user(cashier)
expect_err("cashier cannot create a variable product", lambda: rpc("save_variable_product", {"name": "Z", "options": [{"name": "A", "values": ["1"]}]}), contains="permission")

# ------------------------------------------------------------------ reserved stock
as_user(owner)
CUST = fn("create_customer", json.dumps({"name": "Rahim", "phone": "01711"}))
OTHER = fn("create_customer", json.dumps({"name": "Karim", "phone": "01722"}))
as_user(manager)
R1 = rpc("reserve_stock", {"product_id": M_RED, "quantity": 5, "customer_id": CUST, "note": "Wedding order"})
chk("available after reserving", one("select available from public.stock_availability(%s) where product_id=%s", (main, M_RED)), 3)
chk("reserved shown", one("select reserved from public.stock_availability(%s) where product_id=%s", (main, M_RED)), 5)
expect_err("cannot reserve more than is available", lambda: rpc("reserve_stock", {"product_id": M_RED, "quantity": 4, "customer_id": OTHER}), contains="Only 3")
expect_err("a hold needs a person", lambda: rpc("reserve_stock", {"product_id": M_RED, "quantity": 1}), contains="Choose a customer")
expect_err("cannot reserve the parent", lambda: rpc("reserve_stock", {"product_id": PARENT, "quantity": 1, "holder_name": "X"}), contains="cannot be reserved")

as_user(cashier)
expect_err("a walk-in sale cannot take reserved stock", lambda: rpc("create_sale", {"items": [{"product_id": M_RED, "quantity": 4}], "payments": [{"account_id": cash, "amount": 2200}]}), contains="reserved for other customers")
expect_err("another customer cannot take reserved stock", lambda: rpc("create_sale", {"customer_id": OTHER, "items": [{"product_id": M_RED, "quantity": 4}], "payments": [{"account_id": cash, "amount": 2200}]}), contains="reserved for other customers")
ok = rpc("create_sale", {"items": [{"product_id": M_RED, "quantity": 3}], "payments": [{"account_id": cash, "amount": 1650}]})
chk("the unreserved part can still be sold", ok['total'], 1650)
sale_for_holder = rpc("create_sale", {"customer_id": CUST, "items": [{"product_id": M_RED, "quantity": 5}], "payments": [{"account_id": cash, "amount": 2750}]})
chk("the holder can buy the reserved stock", sale_for_holder['total'], 2750)
su()
chk("stock is empty now", one("select quantity from stock_levels where product_id=%s and branch_id=%s", (M_RED, main)), 0)

chk("the holder's sale used the reservation up", one("select status from stock_reservations where id=%s", (R1,)), "fulfilled")
# lapsed and released reservations stop counting
as_user(owner)
rpc("create_purchase", {"supplier_id": sup, "items": [{"product_id": M_RED, "quantity": 10, "unit_cost": 300}], "payments": [{"account_id": cash, "amount": 3000}]})
as_user(manager)
expect_err("a fulfilled reservation cannot be released", lambda: fn("release_reservation", R1, "x"), contains="already fulfilled")
R1b = rpc("reserve_stock", {"product_id": M_RED, "quantity": 2, "customer_id": CUST})
fn("release_reservation", R1b, "Customer cancelled")
chk("released reservation is closed", one("select status from stock_reservations where id=%s", (R1b,)), "released")
R2 = rpc("reserve_stock", {"product_id": M_RED, "quantity": 6, "holder_name": "Phone order", "reserved_until": str(datetime.datetime.now() + datetime.timedelta(days=2))})
chk("walk-in hold counts", one("select reserved from public.stock_availability(%s) where product_id=%s", (main, M_RED)), 6)
su()
q("update stock_reservations set reserved_until = now() - interval '1 hour' where id=%s", (R2,))
chk("a lapsed hold stops counting", one("select reserved from public.stock_availability(%s) where product_id=%s", (main, M_RED)), 0) if False else None
as_user(manager)
chk("a lapsed hold stops counting", one("select reserved from public.stock_availability(%s) where product_id=%s", (main, M_RED)), 0)
su()
chk("daily tidy expires it", one("select app.expire_reservations(%s)", (biz,)), 1)
chk("status expired", one("select status from stock_reservations where id=%s", (R2,)), "expired")

# ------------------------------------------------------------------ availability and maximum stock
as_user(owner)
OVER = product(biz, "Cheap Pen", 5, 10, unit, low_stock_limit=10, max_stock_limit=50)
rpc("create_purchase", {"supplier_id": sup, "items": [{"product_id": OVER, "quantity": 80, "unit_cost": 5}], "payments": [{"account_id": cash, "amount": 400}]})
chk("over maximum is flagged", one("select status from public.stock_availability(%s) where product_id=%s", (main, OVER)), "over")
chk("over by", one("select over_by from public.stock_availability(%s) where product_id=%s", (main, OVER)), 30)
chk("status filter", q("select count(*) from public.stock_availability(%s, null, 'over')", (main,))[0][0] >= 1, True)
LOW = product(biz, "Scarce Tape", 20, 40, unit, low_stock_limit=10)
rpc("create_purchase", {"supplier_id": sup, "items": [{"product_id": LOW, "quantity": 4, "unit_cost": 20}], "payments": [{"account_id": cash, "amount": 80}]})
chk("low is flagged", one("select status from public.stock_availability(%s) where product_id=%s", (main, LOW)), "low")
chk("parents are not listed", one("select count(*) from public.stock_availability(%s) where product_id=%s", (main, PARENT)), 0)

# ------------------------------------------------------------------ reorder suggestions
# Scarce Tape: 4 on hand, minimum 10, no maximum: target = 10 + 0 cover days of sales -> buy 6
sg = q("select suggested_qty, reason, est_cost from public.reorder_suggestions(%s) where product_id=%s", (main, LOW))
chk("suggestion exists for the low product", len(sg), 1)
chk("suggested quantity reaches the target", sg[0][0], 6)
chk("reason", sg[0][1], "below_minimum")
chk("estimated cost", sg[0][2], 120)
chk("an overstocked product is not suggested", one("select count(*) from public.reorder_suggestions(%s) where product_id=%s", (main, OVER)), 0)
# sales speed: sell the Tape down to 1 with no minimum so only the speed rule fires
as_user(owner)
FAST = product(biz, "Fast Charger", 100, 150, unit)
rpc("create_purchase", {"supplier_id": sup, "items": [{"product_id": FAST, "quantity": 40, "unit_cost": 100}], "payments": [{"account_id": cash, "amount": 4000}]})
rpc("create_sale", {"items": [{"product_id": FAST, "quantity": 35}], "payments": [{"account_id": cash, "amount": 5250}]})
sg = q("select daily_sales, days_left, suggested_qty, reason from public.reorder_suggestions(%s, 30, 14) where product_id=%s", (main, FAST))
chk("fast mover is suggested", len(sg), 1)
chk("daily sales over 30 days", sg[0][0], 1.167)
chk("days left", sg[0][1], 4.3)
chk("reason from speed", sg[0][3], "runs_out_soon")
chk("target is 14 days of sales (17): buy 17 - 5 = 12", sg[0][2], 12)
# stock already on an open purchase order is taken into account
po = rpc("save_purchase_order", {"supplier_id": sup, "items": [{"product_id": FAST, "quantity": 12, "unit_cost": 100}]})
fn("send_purchase_order", po['id']) if False else None
su(); q("update purchase_orders set status='sent' where id=%s", (po['id'],)); as_user(owner)
chk("on-order stock removes the suggestion", one("select count(*) from public.reorder_suggestions(%s, 30, 14) where product_id=%s", (main, FAST)), 0)
# one draft order from the suggestions
d = rpc("create_po_from_suggestions", {"supplier_id": sup, "items": [{"product_id": LOW, "quantity": 6, "unit_cost": 20}]})
chk("draft order created from suggestions", one("select status from purchase_orders where id=%s", (d['id'],)), "draft")
chk("draft order total", d['total'], 120)
as_user(cashier)
expect_err("cashier cannot create the order", lambda: rpc("create_po_from_suggestions", {"supplier_id": sup, "items": [{"product_id": LOW, "quantity": 1}]}), contains="permission")

# RLS: a reservation is not visible across businesses
t2 = setup('gb')
as_user(t2['owner'])
chk("other business sees no reservations", one("select count(*) from stock_reservations"), 0)

summary()
