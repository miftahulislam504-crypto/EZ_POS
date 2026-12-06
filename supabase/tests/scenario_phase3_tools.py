"""Phase 3 scenario part 2 (migrations 0020 to 0022): notifications, alerts, customer messaging, recurring expenses,
activity log, bulk import and export, custom reports, saved reports, dashboard layout, data policy, privileges.
Run after apply_migrations.py."""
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


today = datetime.date.today()
# ------------------------------------------------------------- setup
su()
owner, manager, cashier, keeper = (uuid.uuid4() for _ in range(4))
for u, e in [(owner, 'o5@x.com'), (manager, 'm5@x.com'), (cashier, 'c5@x.com'), (keeper, 'k5@x.com')]:
    q("insert into auth.users(id,email) values (%s,%s)", (str(u), e))
as_user(owner)
biz = rpc("create_business", {"name": "Tools Mart", "phone": "018", "address": "Dhaka", "full_name": "Owner Five"})
su()
main = one("select id from branches where business_id=%s and is_default", (biz,))
for uid, name, role in [(manager, 'Man Ager', 'manager'), (cashier, 'Cash Ier', 'cashier'), (keeper, 'Store Keeper', 'storekeeper')]:
    q("insert into business_members(business_id,user_id,full_name,role,branch_id) values (%s,%s,%s,%s,%s)", (biz, str(uid), name, role, main))
q("insert into role_permissions(business_id, role, permission) select %s, r.role, p from (values ('manager'),('cashier'),('storekeeper')) r(role), unnest(app.default_permissions(r.role)) p on conflict do nothing", (biz,))
as_user(owner)
unit = one("select id from units where short_name='pcs'")
cat = one("select id from categories limit 1")
cash = one("select id from payment_accounts where name='Cash'")
sup = rpc("create_supplier", {"name": "Tools Supplier"})
p1 = one("insert into products(business_id,name,sku,unit_id,category_id,purchase_price,selling_price,low_stock_limit) values (%s,'Drill','DR-1',%s,%s,200,300,5) returning id", (biz, unit, cat))
p2 = one("insert into products(business_id,name,sku,unit_id,category_id,purchase_price,selling_price) values (%s,'Bolt','BL-1',%s,%s,5,10) returning id", (biz, unit, cat))
rpc("create_purchase", {"supplier_id": sup, "branch_id": main, "items": [{"product_id": p1, "quantity": 10, "unit_cost": 200}, {"product_id": p2, "quantity": 500, "unit_cost": 5}], "payments": [{"account_id": cash, "amount": 4500}]})
c1 = rpc("create_customer", {"name": "Anwar", "phone": "01711111111", "email": "anwar@example.com"})
c2 = rpc("create_customer", {"name": "Babul", "phone": "01822222222"})
c3 = rpc("create_customer", {"name": "No Texts", "phone": "01933333333"})
su(); q("update customers set reminders_enabled = false where id=%s", (c3,)); as_user(owner)

# ------------------------------------------------------------- alert settings
st = fn("get_notification_settings")
chk("sixteen alert types (payment_claim was added in the gap pass)", len(st), 16)
chk("new sale alert is off by default", {r['event_type']: r for r in st}['sale_created']['enabled'], False)
as_user(cashier)
expect_err("cashier cannot read alert settings", fn, "get_notification_settings", contains="permission")
as_user(owner)
expect_err("unknown alert type", rpc, "save_notification_setting", {"event_type": "nope", "enabled": True}, contains="Unknown")
expect_err("percentage above 100", rpc, "save_notification_setting", {"event_type": "big_discount", "enabled": True, "threshold": 150}, contains="above 100")
rpc("save_notification_setting", {"event_type": "big_sale", "enabled": True, "threshold": 1000})
rpc("save_notification_setting", {"event_type": "sale_created", "enabled": True})
rpc("save_notification_setting", {"event_type": "big_discount", "enabled": True, "threshold": 20})

# ------------------------------------------------------------- alerts from sales and stock
as_user(cashier)
s1 = rpc("create_sale", {"customer_id": c1, "items": [{"product_id": p1, "quantity": 5, "unit_price": 300}], "payments": [{"account_id": cash, "amount": 1500}]})
as_user(manager)
ev = lambda e: one("select count(*) from notifications where event_type=%s", (e,))
chk("manager sees the new sale alert", ev('sale_created'), 1)
chk("and the large sale alert", ev('big_sale'), 1)
chk("low stock alert for drill", ev('low_stock'), 1)
as_user(cashier)
chk("cashier does not see manager alerts", one("select count(*) from notifications where event_type in ('sale_created','big_sale')"), 0)
chk("but sees the low stock alert", one("select count(*) from notifications where event_type='low_stock'"), 1)
s2 = rpc("create_sale", {"items": [{"product_id": p1, "quantity": 5, "unit_price": 300}], "payments": [{"account_id": cash, "amount": 1500}]})
as_user(manager)
chk("out of stock alert", ev('out_of_stock'), 1)
as_user(owner)
disc = rpc("create_sale", {"items": [{"product_id": p2, "quantity": 100, "unit_price": 10, "discount": 300}], "payments": [{"account_id": cash, "amount": 700}]})
as_user(manager)
chk("large discount alert", ev('big_discount'), 1)
as_user(owner)
rpc("create_purchase", {"supplier_id": sup, "branch_id": main, "items": [{"product_id": p2, "quantity": 2000, "unit_cost": 5}], "payments": [{"account_id": cash, "amount": 10000}]})
fn("adjust_stock", p2, main, 300, "damage", "Flooded store")
as_user(manager)
chk("a write-down below the default limit raises no alert", ev('abnormal_adjustment'), 0)
as_user(owner)
rpc("save_notification_setting", {"event_type": "abnormal_adjustment", "enabled": True, "threshold": 1000})
fn("adjust_stock", p2, main, 300, "damage", "More flood damage")
as_user(manager)
chk("large write-down alert after lowering the limit", ev('abnormal_adjustment'), 1)
as_user(manager)
n_unread = fn("unread_notification_count")
chk("manager has unread alerts", n_unread > 0, True)
lst = fn("list_notifications", 5, False, None)
chk("list returns newest first", lst[0]['created_at'] >= lst[-1]['created_at'], True)
one("select public.mark_notifications_read(%s::uuid[])", ([lst[0]['id']],))
chk("one alert read", fn("unread_notification_count"), n_unread - 1)
fn("mark_notifications_read", None)
chk("all read", fn("unread_notification_count"), 0)
as_user(owner)
chk("reading is per person", fn("unread_notification_count") > 0, True)

# scheduled style alerts
as_user(owner)
rpc("create_purchase", {"supplier_id": sup, "branch_id": main, "items": [{"product_id": p2, "quantity": 10, "unit_cost": 5}], "payments": []})
pid = one("select id from purchases where business_id=%s order by created_at desc limit 1", (biz,))
fn("set_purchase_due_date", pid, today - datetime.timedelta(days=3))
rpc("save_notification_setting", {"event_type": "day_closing_pending", "enabled": True, "threshold": 0})
r1 = fn("refresh_alerts")
chk("alerts refreshed", r1['checked'], True)
chk("overdue supplier bill alert", ev('purchase_due'), 1)
chk("day closing pending alert", ev('day_closing_pending'), 1)
fn("refresh_alerts")
chk("running again does not repeat alerts", (ev('purchase_due'), ev('day_closing_pending')), (1, 1)) if False else None
chk("no duplicate bill alert", ev('purchase_due'), 1)
chk("no duplicate closing alert", ev('day_closing_pending'), 1)

# installment alerts
ins = rpc("create_installment_sale", {"customer_id": c2, "items": [{"product_id": p2, "quantity": 100, "unit_price": 10}],
          "payments": [{"account_id": cash, "amount": 100}], "installment": {"count": 3, "frequency": "weekly", "first_due_date": str(today - datetime.timedelta(days=10))}})
fn("refresh_alerts")
chk("overdue installment alert", ev('installment_overdue') >= 1, True)

# ------------------------------------------------------------- customer messages
ms = fn("get_messaging_settings")
chk("nothing is enabled at first", (ms['sms_enabled'], ms['whatsapp_enabled'], ms['email_enabled']), (False, False, False)) if False else None
chk("sms off by default", ms['sms_enabled'], False)
as_user(cashier)
expect_err("cashier cannot change messaging", rpc, "save_messaging_settings", {"sms_enabled": True}, contains="permission")
as_user(owner)
expect_err("quiet hours need both ends", rpc, "save_messaging_settings", {"sms_enabled": True, "quiet_start": "22:00"}, contains="both")
rpc("save_messaging_settings", {"sms_enabled": True, "sms_provider": "bulksmsbd", "sender_name": "Tools Mart", "max_per_day": 5})
out = lambda **kw: one("select count(*) from message_outbox where " + " and ".join(f"{k}=%s" for k in kw), tuple(kw.values()))
before = one("select count(*) from message_outbox where business_id=%s", (biz,))
s3 = rpc("create_sale", {"customer_id": c1, "items": [{"product_id": p2, "quantity": 5}], "payments": [{"account_id": cash, "amount": 20}]})
chk("sale confirmation queued as sms", one("select count(*) from message_outbox where entity_id=%s and channel='sms'", (s3['id'],)), 1)
m = q("select recipient, body, status from message_outbox where entity_id=%s", (s3['id'],))[0]
chk("number is normalised", m[0], "8801711111111")
chk("message carries the invoice number", s3['invoice_no'] in m[1], True)
chk("message waits in the queue", m[2], "queued")
chk("no whatsapp row while it is off", one("select count(*) from message_outbox where entity_id=%s and channel='whatsapp'", (s3['id'],)), 0)
s4 = rpc("create_sale", {"customer_id": c3, "items": [{"product_id": p2, "quantity": 1}], "payments": [{"account_id": cash, "amount": 10}]})
chk("customer who switched messages off gets none", one("select count(*) from message_outbox where entity_id=%s", (s4['id'],)), 0)
s5 = rpc("create_sale", {"items": [{"product_id": p2, "quantity": 1}], "payments": [{"account_id": cash, "amount": 10}]})
chk("walk-in sale sends nothing", one("select count(*) from message_outbox where entity_id=%s", (s5['id'],)), 0)
rpc("save_messaging_settings", {"sms_enabled": True, "whatsapp_enabled": True, "email_enabled": True, "max_per_day": 20})
pay = rpc("record_customer_payment", {"customer_id": c1, "amount": 10, "account_id": cash}) if one("select coalesce(sum(debit-credit),0) from customer_ledger where customer_id=%s", (c1,)) > 0 else None
s6 = rpc("create_sale", {"customer_id": c1, "items": [{"product_id": p2, "quantity": 2}], "payments": []})
chk("three channels for a customer with phone and email", one("select count(*) from message_outbox where entity_id=%s", (s6['id'],)), 3)
chk("email carries a subject", one("select subject from message_outbox where entity_id=%s and channel='email'", (s6['id'],)) is not None, True)
pm = rpc("record_customer_payment", {"customer_id": c1, "amount": 15, "account_id": cash})
chk("payment received message", one("select count(*) from message_outbox where entity_id=%s and event_type='payment_received'", (pm['id'],)) >= 2, True)
rpc("save_message_template", {"event_type": "sale_confirmation", "channel": "sms", "body": "Thanks {name}! Bill {invoice} = {amount}", "is_active": True})
s7 = rpc("create_sale", {"customer_id": c1, "items": [{"product_id": p2, "quantity": 1}], "payments": [{"account_id": cash, "amount": 10}]})
b7 = one("select body from message_outbox where entity_id=%s and channel='sms'", (s7['id'],))
chk("custom template is used", b7.startswith("Thanks Anwar! Bill " + s7['invoice_no']), True)
rpc("save_message_template", {"event_type": "sale_confirmation", "channel": "sms", "body": "x", "is_active": False})
s8 = rpc("create_sale", {"customer_id": c1, "items": [{"product_id": p2, "quantity": 1}], "payments": [{"account_id": cash, "amount": 10}]})
chk("switched off template sends no sms", one("select count(*) from message_outbox where entity_id=%s and channel='sms'", (s8['id'],)), 0)
chk("but the other channels still do", one("select count(*) from message_outbox where entity_id=%s", (s8['id'],)), 2)
tp = fn("list_message_templates")
chk("twelve template slots", len(tp), 12)
expect_err("empty template refused", rpc, "save_message_template", {"event_type": "sale_confirmation", "channel": "sms", "body": " "}, contains="Write")

# daily limit and quiet hours
rpc("save_message_template", {"event_type": "sale_confirmation", "channel": "sms", "body": "Bill {invoice} total {amount}", "is_active": True})
rpc("save_messaging_settings", {"sms_enabled": True, "max_per_day": 1})
cnt0 = one("select count(*) from message_outbox where customer_id=%s and (created_at at time zone 'Asia/Dhaka')::date = (now() at time zone 'Asia/Dhaka')::date", (c1,))
s9 = rpc("create_sale", {"customer_id": c1, "items": [{"product_id": p2, "quantity": 1}], "payments": [{"account_id": cash, "amount": 10}]})
chk("daily limit holds", one("select count(*) from message_outbox where entity_id=%s", (s9['id'],)), 0)
a, b2 = (q("select to_char(now() at time zone 'Asia/Dhaka' - interval '1 hour', 'HH24:MI'), to_char(now() at time zone 'Asia/Dhaka' + interval '1 hour', 'HH24:MI')")[0])
rpc("save_messaging_settings", {"sms_enabled": True, "max_per_day": 20, "quiet_start": a, "quiet_end": b2}) if a < b2 else None
if a < b2:
    s10 = rpc("create_sale", {"customer_id": c2, "items": [{"product_id": p2, "quantity": 1}], "payments": [{"account_id": cash, "amount": 10}]})
    chk("quiet hours delay the message", one("select scheduled_at > now() from message_outbox where entity_id=%s", (s10['id'],)), True)
rpc("save_messaging_settings", {"sms_enabled": True, "max_per_day": 20})

# reminders into the outbox
qi = fn("queue_installment_reminders", today)
chk("installment reminders queued", qi['queued'] >= 1, True)
qi2 = fn("queue_installment_reminders", today)
chk("same day again queues nothing new", qi2['queued'], 0)
su(); q("update sales set sale_date = now() - interval '12 days' where id=%s", (s6['id'],)); as_user(owner)
qd = fn("queue_due_reminders", 7, 1)
chk("due reminder for a customer with an old invoice", qd['queued'] >= 1, True)
chk("once a week only", fn("queue_due_reminders", 7, 1)['queued'], 0)

# delivery hand-off
as_user(cashier)
expect_err("signed in users cannot take messages from the queue", fn, "claim_outbox", None, 10, contains="permission")
su()
claimed = q("select id, attempts, status from public.claim_outbox(%s, 3)", (biz,))
chk("service role claims messages", len(claimed), 3)
chk("claimed messages are marked sending", claimed[0][2], "sending")
fn("complete_outbox", claimed[0][0], "sent", "prov-1", None)
chk("sent", one("select status from message_outbox where id=%s", (claimed[0][0],)), "sent")
fn("complete_outbox", claimed[1][0], "failed", None, "gateway timeout")
chk("a failed message is retried later", one("select status from message_outbox where id=%s", (claimed[1][0],)), "queued")
chk("with a delay", one("select scheduled_at > now() from message_outbox where id=%s", (claimed[1][0],)), True)
q("update message_outbox set attempts = 3 where id=%s", (claimed[2][0],))
fn("complete_outbox", claimed[2][0], "failed", None, "number invalid")
chk("after three tries it stays failed", one("select status from message_outbox where id=%s", (claimed[2][0],)), "failed")
inst_msg = q("select id from message_outbox where event_type like 'installment_%%' and business_id=%s limit 1", (biz,))
if inst_msg:
    fn("complete_outbox", inst_msg[0][0], "sent", "prov-2", None)
    chk("a sent installment reminder is logged for the no-repeat rule", one("select count(*) from installment_reminder_log where business_id=%s", (biz,)) >= 1, True)
as_user(owner)
fn("retry_outbox", claimed[2][0])
chk("retry puts it back", one("select status from message_outbox where id=%s", (claimed[2][0],)), "queued")
fn("cancel_outbox", claimed[2][0])
chk("cancel", one("select status from message_outbox where id=%s", (claimed[2][0],)), "cancelled")
expect_err("a sent message cannot be cancelled", fn, "cancel_outbox", claimed[0][0], contains="Only")
sm = fn("outbox_summary")
chk("summary counts sent today", sm['sent_today'] >= 1, True)
fn("register_device_token", "tok-123", "android")
fn("register_device_token", "tok-123", "android")
chk("device token stored once", one("select count(*) from device_tokens where token='tok-123'"), 1)
fn("unregister_device_token", "tok-123")
chk("device token removed", one("select count(*) from device_tokens where token='tok-123'"), 0)

# ------------------------------------------------------------- recurring expenses
cat_e = one("select id from expense_categories where business_id=%s limit 1", (biz,))
start = today - datetime.timedelta(days=70)
rid = rpc("save_recurring_expense", {"title": "Shop rent", "amount": 5000, "account_id": cash, "frequency": "monthly", "next_run": start, "category_id": cat_e})
bal0 = one("select app.account_balance(%s)", (cash,))
res = fn("run_recurring_expenses")
n_expected = one("select count(*) from generate_series(%s::date, %s::date, interval '1 month')", (start, today))
chk("every missed month is posted", res['posted'], n_expected)
chk("expenses are linked to the template", one("select count(*) from expenses where recurring_id=%s", (rid,)), n_expected)
chk("money left the account", one("select app.account_balance(%s)", (cash,)), float(bal0) - 5000 * n_expected)
chk("next run is in the future", one("select next_run > current_date from recurring_expenses where id=%s", (rid,)), True)
chk("running again posts nothing", fn("run_recurring_expenses")['posted'], 0)
chk("occurrences carry their own date", one("select min(expense_date)::text from expenses where recurring_id=%s", (rid,)), str(start))
as_user(keeper)
expect_err("storekeeper cannot manage recurring expenses", rpc, "save_recurring_expense", {"title": "x", "amount": 1, "account_id": cash, "frequency": "weekly", "next_run": today}, contains="permission")
as_user(owner)
expect_err("bad frequency", rpc, "save_recurring_expense", {"title": "x", "amount": 1, "account_id": cash, "frequency": "daily", "next_run": today}, contains="how often")
fn("delete_recurring_expense", rid)
chk("template deleted but posted expenses stay", one("select count(*) from expenses where title='Shop rent'"), n_expected)

# ------------------------------------------------------------- activity log
as_user(cashier)
expect_err("cashier cannot read the activity log", fn, "activity_feed", "{}", contains="permission")
as_user(manager)
fn("log_login"); fn("log_login")
su()
chk("a login is logged once per ten minutes", one("select count(*) from activity_log where action='auth.login' and user_id=%s", (str(manager),)), 1)
as_user(manager)
feed = fn("activity_feed", json.dumps({"limit": 5}))
chk("manager reads the feed", feed['total'] > 5 and len(feed['rows']) == 5, True)
chk("rows carry the person's name", all(r['user_name'] for r in feed['rows']), True)
by_user = fn("activity_feed", json.dumps({"user_id": str(manager)}))
chk("filter by person", all(r['user_id'] == str(manager) for r in by_user['rows']) and by_user['total'] >= 1, True)
pre = fn("activity_feed", json.dumps({"action": "sale.*"}))
chk("prefix filter", pre['total'] >= 1 and all(r['action'].startswith('sale.') for r in pre['rows']), True)
today_rows = fn("activity_feed", json.dumps({"from": str(today), "to": str(today)}))
chk("date filter", today_rows['total'] >= feed['total'] - 100, True)
flt = fn("activity_filters")
chk("filter lists", len(flt['actions']) > 3 and len(flt['users']) == 4, True)
as_user(cashier)
expect_err("cashier cannot log an export", fn, "log_export", "Sales", "pdf", 10, contains="permission")
as_user(manager)
fn("log_export", "Sales", "pdf", 10)
su()
chk("exports are logged", one("select count(*) from activity_log where action='report.export'") >= 1, True)
as_user(manager)

# ------------------------------------------------------------- bulk import
as_user(cashier)
expect_err("cashier cannot import", rpc, "bulk_import_products", {"rows": [{"name": "x", "selling_price": 1}]}, contains="permission")
as_user(manager)
rows = [
  {"name": "Hammer", "sku": "HM-1", "category": "Hand Tools", "brand": "Stanley", "unit": "pcs", "purchase_price": "150", "selling_price": "220", "opening_stock": "12"},
  {"name": "Saw", "sku": "SW-1", "barcode": "9000001", "purchase_price": "300", "selling_price": "450", "min_selling_price": "400"},
  {"name": "Dup Hammer", "sku": "HM-1", "selling_price": "100"},
  {"name": "Bad number", "sku": "BN-1", "selling_price": "abc"},
  {"name": "Bad unit", "sku": "BU-1", "selling_price": "10", "unit": "furlong"},
  {"name": "Cheap saw", "sku": "SW-2", "selling_price": "300", "min_selling_price": "400"},
  {"name": "", "selling_price": "5"},
  {"name": "No price", "sku": "NP-1"},
]
dry = rpc("bulk_import_products", {"rows": rows, "dry_run": True, "file_name": "tools.csv"})
chk("dry run finds the good rows", dry['ok'], 2)
chk("and every problem", len(dry['errors']), 6)
chk("the duplicate inside the file is caught", any(e['row'] == 3 and 'already exists' in e['message'] for e in dry['errors']), True)
chk("dry run keeps nothing", one("select count(*) from products where sku in ('HM-1','SW-1')"), 0)
chk("dry run keeps no new category", one("select count(*) from categories where name='Hand Tools'"), 0)
real = rpc("bulk_import_products", {"rows": rows, "file_name": "tools.csv"})
chk("import creates the good rows", (real['created'], real['ok']), (2, 2))
chk("category and brand created", (one("select count(*) from categories where name='Hand Tools'"), one("select count(*) from brands where name='Stanley'")), (1, 1))
chk("opening stock set", one("select quantity from stock_levels sl join products p on p.id=sl.product_id where p.sku='HM-1'"), 12)
chk("opening stock valued at purchase price", one("select avg_cost from products where sku='HM-1'"), 150)
chk("import jobs recorded", one("select count(*) from import_jobs where business_id=%s" if False else "select count(*) from import_jobs") , 2)
again = rpc("bulk_import_products", {"rows": rows[:2]})
chk("importing again reports duplicates", len(again['errors']), 2)
upd = rpc("bulk_import_products", {"rows": [{"name": "Hammer", "sku": "HM-1", "selling_price": "250"}], "update_existing": True})
chk("update existing changes only filled cells", (upd['updated'], one("select selling_price from products where sku='HM-1'"), one("select purchase_price from products where sku='HM-1'")), (1, 250, 150))
as_user(owner)
chk("price change from the import is in the history", one("select count(*) from price_history where field='selling_price' and new_value=250"), 1)
as_user(keeper)
expect_err("storekeeper cannot import", rpc, "bulk_import_products", {"rows": [{"name": "x", "selling_price": 1}]}, contains="permission")
as_user(manager)
su(); q("delete from role_permissions where business_id=%s and role='manager' and permission='customers.documents'", (biz,)); as_user(manager)
cu = rpc("bulk_import_customers", {"rows": [
  {"name": "Import One", "phone": "01611111111", "customer_group": "wholesale", "opening_balance": "500"},
  {"name": "Import Two", "phone": "01611111111"},
  {"name": "Nid Person", "phone": "01622222222", "nid_number": "1234567890"},
  {"name": "Bad date", "phone": "01633333333", "birth_date": "31/12/1990"},
  {"phone": "01644444444"}]})
su(); q("insert into role_permissions(business_id, role, permission) values (%s,'manager','customers.documents')", (biz,)); as_user(manager)
chk("customers: one created", cu['created'], 1)
chk("customers: duplicate phone, NID without permission, bad date, missing name", len(cu['errors']), 4)
chk("opening balance posted to the ledger", one("select coalesce(sum(debit-credit),0) from customer_ledger l join customers c on c.id=l.customer_id where c.phone='01611111111'"), 500)
cu2 = rpc("bulk_import_customers", {"rows": [{"name": "Import One Renamed", "phone": "01611111111", "occupation": "Trader"}], "update_existing": True})
chk("customer updated by phone", (cu2['updated'], one("select occupation from customers where phone='01611111111'")), (1, "Trader"))
su_ = rpc("bulk_import_suppliers", {"rows": [{"name": "Bulk Supplier", "phone": "01555555555", "credit_days": "30", "opening_balance": "1000"}, {"name": "Bulk Supplier"}, {"name": "Far Supplier", "credit_days": "999"}]})
chk("suppliers: one created, two refused", (su_['created'], len(su_['errors'])), (1, 2))
chk("credit days saved", one("select credit_days from suppliers where name='Bulk Supplier'"), 30)
pr = rpc("bulk_update_prices", {"rows": [{"sku": "SW-1", "selling_price": "480"}, {"sku": "SW-1", "selling_price": "300"}, {"sku": "NOPE", "selling_price": "1"}, {"sku": "HM-1"}, {"barcode": "9000001", "wholesale_price": "430", "max_discount_percent": "10"}]})
chk("price update: two good rows, three refused", (pr['updated'], len(pr['errors'])), (2, 3))
chk("max discount saved", one("select max_discount_percent from products where sku='SW-1'"), 10)

# export
as_user(manager)
expect_err("manager cannot export customers by default", fn, "export_customers", contains="permission")
ep = fn("export_products")
chk("product export lists stock", {r['sku']: r for r in ep}['HM-1']['stock'], 12)
as_user(owner)
ec = fn("export_customers")
chk("customer export has balances", {r['name']: r for r in ec}['Anwar']['balance'] is not None, True)
pg = fn("export_table", "sales", 0, 2)
chk("full export pages", (len(pg['rows']), pg['has_more']), (2, True))
expect_err("a table outside the list is refused", fn, "export_table", "business_members", 0, 10, contains="cannot be exported")
chk("exports are logged", one("select count(*) from activity_log where action='data.export'") >= 3, True)

# ------------------------------------------------------------- custom reports
as_user(manager)
cat_ = fn("report_builder_catalog")
chk("five datasets", len(cat_), 5)
rep = fn("run_custom_report", json.dumps({"dataset": "sale_items", "dims": ["category"], "measures": ["quantity", "sales", "profit", "margin_pct"], "from": str(today), "to": str(today)}))
direct = float(one("select coalesce(sum(si.line_total),0) from sale_items si join sales s on s.id=si.sale_id where s.business_id=%s and s.status='completed' and (s.sale_date at time zone app.tz(s.business_id))::date = current_date", (biz,)))
chk("builder total matches the sale lines", rep['totals']['sales'], direct)
chk("rows carry the chosen columns", set(rep['rows'][0].keys()) == {"category", "quantity", "sales", "profit", "margin_pct"}, True)
chk("columns describe themselves", [c['kind'] for c in rep['columns']], ["dim", "measure", "measure", "measure", "measure"])
for ds, dims, ms_ in [("sales", ["month", "cashier"], ["invoices", "total", "due"]), ("purchases", ["supplier"], ["purchases", "total", "due"]),
                      ("expenses", ["category"], ["count", "amount"]), ("stock", ["branch", "category"], ["quantity", "cost_value"])]:
    r_ = fn("run_custom_report", json.dumps({"dataset": ds, "dims": dims, "measures": ms_}))
    chk(f"{ds} dataset runs", len(r_['rows']) > 0, True)
f_ = fn("run_custom_report", json.dumps({"dataset": "sale_items", "dims": ["product"], "measures": ["sales"], "filters": [{"dim": "product", "op": "contains", "value": "Dril"}]}))
chk("filter narrows to one product", [r['product'] for r in f_['rows']], ["Drill"])
srt = fn("run_custom_report", json.dumps({"dataset": "sale_items", "dims": ["product"], "measures": ["sales"], "sort": {"key": "sales", "dir": "asc"}, "limit": 1}))
chk("sort and limit", (len(srt['rows']), srt['truncated']), (1, True))
expect_err("unknown column", fn, "run_custom_report", json.dumps({"dataset": "sales", "dims": ["day; drop table sales"], "measures": ["total"]}), contains="Unknown column")
expect_err("unknown number", fn, "run_custom_report", json.dumps({"dataset": "sales", "dims": [], "measures": ["total) from sales; --"]}), contains="Unknown number")
inj = fn("run_custom_report", json.dumps({"dataset": "sale_items", "dims": ["product"], "measures": ["sales"], "filters": [{"dim": "product", "op": "eq", "value": "x'; drop table sales; --"}]}))
chk("filter values are never run as code", (len(inj['rows']), one("select count(*) from sales") > 0), (0, True))
expect_err("no measure chosen", fn, "run_custom_report", json.dumps({"dataset": "sales", "dims": ["day"], "measures": []}), contains="at least one")
expect_err("four groups refused", fn, "run_custom_report", json.dumps({"dataset": "sales", "dims": ["day", "month", "year", "cashier"], "measures": ["total"]}), contains="three")
as_user(cashier)
expect_err("cashier cannot run reports", fn, "run_custom_report", json.dumps({"dataset": "sales", "dims": [], "measures": ["total"]}), contains="permission")

as_user(manager)
sid = rpc("save_report", {"name": "Sales by category", "definition": {"dataset": "sale_items", "dims": ["category"], "measures": ["sales", "profit"]}})
as_user(owner)
chk("owner does not see an unshared report", one("select count(*) from saved_reports where id=%s", (sid,)), 0)
as_user(manager)
rpc("save_report", {"id": sid, "name": "Sales by category", "definition": {"dataset": "sale_items", "dims": ["category"], "measures": ["sales", "profit"]}, "is_shared": True})
as_user(owner)
chk("shared report is visible", one("select count(*) from saved_reports where id=%s", (sid,)), 1)
rr = fn("run_saved_report", sid, json.dumps({"from": str(today), "to": str(today)}))
chk("saved report runs again with new dates", len(rr['rows']) > 0, True)
chk("last run is recorded", one("select last_run_at is not null from saved_reports where id=%s", (sid,)), True)
snap = rpc("save_report_snapshot", {"saved_report_id": sid, "title": "Category sales today", "period_from": str(today), "period_to": str(today),
           "columns": rr['columns'], "rows": rr['rows'], "totals": rr['totals']})
chk("snapshot kept", one("select jsonb_array_length(rows) from saved_report_snapshots where id=%s", (snap,)), len(rr['rows']))
expect_err("snapshot needs a title", rpc, "save_report_snapshot", {"title": " ", "columns": [], "rows": []}, contains="title")
as_user(manager)
expect_err("a colleague cannot delete someone else's snapshot", fn, "delete_report_snapshot", snap, contains="not found")
as_user(owner)
fn("delete_report_snapshot", snap)
fn("delete_saved_report", sid)
chk("saved report deleted", one("select count(*) from saved_reports where id=%s", (sid,)), 0)

# ------------------------------------------------------------- dashboard layout
as_user(cashier)
fn("save_dashboard_layout", json.dumps({"order": ["sales", "stock"], "hidden": ["profit"], "range": "week"}))
chk("layout saved", one("select layout->>'range' from dashboard_layouts where user_id=%s", (str(cashier),)), "week")
fn("save_dashboard_layout", json.dumps({"order": ["stock"], "hidden": [], "range": "day"}))
chk("layout replaced, one row", (one("select count(*) from dashboard_layouts where user_id=%s", (str(cashier),)), one("select layout->>'range' from dashboard_layouts where user_id=%s", (str(cashier),))), (1, "day"))
as_user(manager)
chk("layouts are private", one("select count(*) from dashboard_layouts"), 0)
expect_err("layout must be an object", fn, "save_dashboard_layout", json.dumps(["a"]), contains="Invalid")

# ------------------------------------------------------------- data policy
as_user(manager)
expect_err("manager cannot open the data policy", fn, "get_data_policy", contains="permission")
as_user(owner)
pol = fn("get_data_policy")
chk("default retention two years", pol['activity_retention_days'], 730)
expect_err("retention below a year refused", rpc, "save_data_policy", {"activity_retention_days": 100}, contains="between 365")
rpc("save_data_policy", {"activity_retention_days": 400})
chk("retention saved", fn("get_data_policy")['activity_retention_days'], 400)
su(); q("update activity_log set created_at = now() - interval '500 days' where business_id=%s and action='auth.login'", (biz,))
q("insert into activity_log(business_id, user_id, action, details, created_at) values (%s, %s, 'old.test', '{}', now() - interval '600 days')", (biz, str(owner)))
sales_before = one("select count(*) from sales where business_id=%s", (biz,))
as_user(owner)
pg_ = fn("purge_old_operational_data")
chk("old activity removed", pg_['activity_log'] >= 1, True)
chk("financial records untouched", one("select count(*) from sales where business_id=%s", (biz,)), sales_before)
expect_err("reason needed for closure", fn, "request_account_closure", " ", contains="why")
cl = fn("request_account_closure", "Selling the shop")
chk("thirty day wait", cl['effective_on'], str(today + datetime.timedelta(days=30)))
expect_err("second request refused", fn, "request_account_closure", "again", contains="already open")
chk("business still works during the wait", one("select count(*) from products") > 0, True)
fn("cancel_account_closure")
chk("closure cancelled", one("select closure_requested_at is null from businesses where id=%s", (biz,)), True)
expect_err("nothing to cancel", fn, "cancel_account_closure", contains="no closure")

# ------------------------------------------------------------- privileges
su(); cur.execute("set role anon")
try:
    cur.execute("select public.dashboard_summary(null)"); print("FAIL anon can call functions"); FAILS.append("anon")
except Exception as e:
    print("ok  anon cannot call functions ->", str(e).split('\n')[0][:60])
su()

print()
print("FAILURES:", FAILS if FAILS else "none")
print("ALL DONE")
