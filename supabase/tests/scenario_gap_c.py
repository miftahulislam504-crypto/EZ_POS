"""Gap pass scenario C (migration 0032): automatic late fees and the scheduled jobs.
Run after apply_migrations.py:  python3 run_dhaka.py scenario_gap_c.py"""
from p4_common import *

t = setup('gc')
owner, manager, cashier = t['owner'], t['manager'], t['cashier']
biz, main, unit, cash, sup = t['biz'], t['main'], t['unit'], t['cash'], t['sup']
today = datetime.date.today()

as_user(owner)
TV = product(biz, "Smart TV", 30000, 40000, unit)
rpc("create_purchase", {"supplier_id": sup, "items": [{"product_id": TV, "quantity": 10, "unit_cost": 30000}], "payments": [{"account_id": cash, "amount": 300000}]})
A = fn("create_customer", json.dumps({"name": "Late Latif", "phone": "01711"}))
B = fn("create_customer", json.dumps({"name": "Late Bilkis", "phone": "01722"}))

def plan_for(cust, down=10000, count=3):
    r = rpc("create_installment_sale", {"customer_id": cust, "items": [{"product_id": TV, "quantity": 1}], "payments": [{"account_id": cash, "amount": down}],
            "client_ref": str(uuid.uuid4()), "installment": {"count": count, "frequency": "monthly", "first_due_date": str(today + datetime.timedelta(days=30))}})
    return r['plan_id']

PA = plan_for(A)                    # financed 30000, three items of 10000
items = [r[0] for r in q("select id from installment_items where plan_id=%s order by seq", (PA,))]

# a plan with a service charge must still work next to the late fee ledger type (guards the ledger type list)
as_user(owner)
SC = rpc("create_installment_sale", {"customer_id": A, "items": [{"product_id": TV, "quantity": 1}], "payments": [{"account_id": cash, "amount": 10000}], "client_ref": str(uuid.uuid4()),
         "installment": {"count": 3, "frequency": "monthly", "first_due_date": str(today + datetime.timedelta(days=30)), "service_charge": 10, "service_charge_mode": "percent"}})
chk("service charge plan is created", SC['service_charge'], 3000)
chk("service charge is on the customer account", one("select count(*) from customer_ledger where customer_id=%s and entry_type='finance_charge'", (A,)), 1)
su(); q("update installment_plans set late_fee_exempt = true where id=%s", (SC['plan_id'],)); as_user(owner)

# ------------------------------------------------------------------ off by default
su()
chk("late fee is off until the owner sets it", one("select app.accrue_late_fees(%s, %s)", (biz, today + datetime.timedelta(days=400))), 0)
as_user(manager)
expect_err("manager cannot change settings", lambda: fn("save_late_fee_settings", json.dumps({"late_fee_enabled": False})), contains="settings.manage")
as_user(owner)
expect_err("enabled without a type", lambda: fn("save_late_fee_settings", json.dumps({"late_fee_enabled": True, "late_fee_rate": 50})), contains="flat amount or percent")
expect_err("enabled without a rate", lambda: fn("save_late_fee_settings", json.dumps({"late_fee_enabled": True, "late_fee_type": "flat"})), contains="rate")
expect_err("percent above 100", lambda: fn("save_late_fee_settings", json.dumps({"late_fee_enabled": True, "late_fee_type": "percent", "late_fee_rate": 150})), contains="100")
expect_err("bad period", lambda: fn("save_late_fee_settings", json.dumps({"late_fee_period": "daily"})), contains="repeat period")
as_user(cashier)
expect_err("cashier cannot change settings", lambda: fn("save_late_fee_settings", json.dumps({"late_fee_enabled": True, "late_fee_type": "flat", "late_fee_rate": 5})), contains="permission")

# ------------------------------------------------------------------ flat fee, grace days, once
as_user(owner)
fn("save_late_fee_settings", json.dumps({"late_fee_enabled": True, "late_fee_type": "flat", "late_fee_rate": 50, "late_fee_grace_days": 3, "late_fee_period": "once", "late_fee_cap": 200}))
su()
q("update installment_items set due_date=%s where id=%s", (today - datetime.timedelta(days=3), items[0]))
chk("inside the grace days nothing is charged", one("select app.accrue_late_fees(%s, %s)", (biz, today)), 0)
q("update installment_items set due_date=%s where id=%s", (today - datetime.timedelta(days=10), items[0]))
bal0 = float(one("select coalesce(sum(debit-credit),0) from customer_ledger where customer_id=%s", (A,)))
chk("one fee after the grace days", one("select app.accrue_late_fees(%s, %s)", (biz, today)), 1)
chk("fee amount", one("select amount from installment_late_fees where item_id=%s", (items[0],)), 50)
chk("fee base is the unpaid installment", one("select base_amount from installment_late_fees where item_id=%s", (items[0],)), 10000)
chk("customer account is debited", float(one("select coalesce(sum(debit-credit),0) from customer_ledger where customer_id=%s", (A,))) - bal0, 50)
chk("ledger entry type", one("select count(*) from customer_ledger where customer_id=%s and entry_type='late_fee' and debit=50", (A,)), 1)
chk("running it again charges nothing", one("select app.accrue_late_fees(%s, %s)", (biz, today)), 0)
chk("a once fee is not repeated later", one("select app.accrue_late_fees(%s, %s)", (biz, today + datetime.timedelta(days=5))), 0)
chk("rule is stored with the fee", one("select rule_snapshot->>'grace_days' from installment_late_fees where item_id=%s", (items[0],)), "3")

# ------------------------------------------------------------------ weekly repeat with a cap
as_user(owner)
fn("save_late_fee_settings", json.dumps({"late_fee_enabled": True, "late_fee_type": "flat", "late_fee_rate": 50, "late_fee_grace_days": 3, "late_fee_period": "weekly", "late_fee_cap": 200}))
su()
# overdue 10 days + 14 = 24 days, minus 3 grace = 21 days -> periods 1 + 20/7 = 3 -> two more
chk("weekly: two more fees two weeks later", one("select app.accrue_late_fees(%s, %s)", (biz, today + datetime.timedelta(days=14))), 2)
chk("fees on item one", one("select count(*) from installment_late_fees where item_id=%s", (items[0],)), 3)
# far in the future: the cap of 200 stops the fees (50 x 4)
q("update installment_items set due_date=%s where id in (%s, %s)", (today + datetime.timedelta(days=500), items[1], items[2]))
one("select app.accrue_late_fees(%s, %s)", (biz, today + datetime.timedelta(days=60)))
chk("the cap holds", one("select sum(amount) from installment_late_fees where item_id=%s", (items[0],)), 200)
chk("no fee beyond the cap", one("select app.accrue_late_fees(%s, %s)", (biz, today + datetime.timedelta(days=120))), 0)
chk("items that are not overdue have no fee", one("select count(*) from installment_late_fees where item_id in (%s, %s)", (items[1], items[2])), 0)

# ------------------------------------------------------------------ collecting
as_user(cashier)
pl = fn("plan_late_fees", PA)
chk("open fees on the plan", pl['open'], 200)
expect_err("cannot collect more than is due", lambda: rpc("collect_late_fee", {"plan_id": PA, "amount": 250, "account_id": cash}), contains="only 200")
expect_err("amount must be positive", lambda: rpc("collect_late_fee", {"plan_id": PA, "amount": 0, "account_id": cash}), contains="greater than zero")
ref = str(uuid.uuid4())
su(); cashbefore = float(one("select coalesce(sum(case direction when 'in' then amount else -amount end),0) from account_transactions where account_id=%s", (cash,)))
as_user(cashier)
c1 = rpc("collect_late_fee", {"plan_id": PA, "amount": 75, "account_id": cash, "client_ref": ref})
chk("receipt number", c1['receipt_no'].startswith('LFR'), True)
su(); chk("cash came in", float(one("select coalesce(sum(case direction when 'in' then amount else -amount end),0) from account_transactions where account_id=%s", (cash,))) - cashbefore, 75)
as_user(cashier)
chk("oldest fee paid first (50 paid, next 25)", [float(x[0]) for x in q("select paid_amount from installment_late_fees where item_id=%s order by period_no", (items[0],))][:2], [50.0, 25.0])
chk("first fee is paid", one("select status from installment_late_fees where item_id=%s and period_no=1", (items[0],)), "paid")
chk("second fee stays open", one("select status from installment_late_fees where item_id=%s and period_no=2", (items[0],)), "open")
dup = rpc("collect_late_fee", {"plan_id": PA, "amount": 75, "account_id": cash, "client_ref": ref})
chk("a retried request is not charged twice", dup['duplicate'], True)
chk("open after the payment", fn("plan_late_fees", PA)['open'], 125)
c2 = rpc("collect_late_fee", {"plan_id": PA, "amount": 125, "account_id": cash})
chk("all fees paid", fn("plan_late_fees", PA)['open'], 0)
expect_err("nothing left to collect", lambda: rpc("collect_late_fee", {"plan_id": PA, "amount": 10, "account_id": cash}), contains="no late fee")

# ------------------------------------------------------------------ percent fee with a percent cap, waiver, exemption
as_user(owner)
fn("save_late_fee_settings", json.dumps({"late_fee_enabled": True, "late_fee_type": "percent", "late_fee_rate": 10, "late_fee_grace_days": 0, "late_fee_period": "once", "late_fee_cap_percent": 5}))
PB = plan_for(B)
ib = [r[0] for r in q("select id from installment_items where plan_id=%s order by seq", (PB,))]
su(); q("update installment_items set due_date=%s where id=%s", (today - datetime.timedelta(days=2), ib[0]))
one("select app.accrue_late_fees(%s, %s)", (biz, today))
chk("10 percent of 10000 is 1000 but the 5 percent cap makes it 500", one("select amount from installment_late_fees where item_id=%s", (ib[0],)), 500)
FB = one("select id from installment_late_fees where item_id=%s", (ib[0],))
as_user(cashier)
expect_err("cashier cannot waive", lambda: fn("waive_late_fee", FB, "kind"), contains="permission")
as_user(manager)
expect_err("a waiver needs a reason", lambda: fn("waive_late_fee", FB, "  "), contains="reason")
before = float(one("select coalesce(sum(debit-credit),0) from customer_ledger where customer_id=%s", (B,)))
fn("waive_late_fee", FB, "Customer was in hospital")
chk("fee waived", one("select status from installment_late_fees where id=%s", (FB,)), "waived")
chk("the customer account is credited back", before - float(one("select coalesce(sum(debit-credit),0) from customer_ledger where customer_id=%s", (B,))), 500)
expect_err("cannot waive twice", lambda: fn("waive_late_fee", FB, "again"), contains="already waived")
# paying down the unpaid installment lowers the next fee base; a paid installment gets none
as_user(cashier)
rpc("collect_installment", {"plan_id": PB, "amount": 10000, "account_id": cash})
su()
q("update installment_items set due_date=%s where plan_id=%s", (today - datetime.timedelta(days=50), PB))
as_user(manager); fn("set_plan_late_fee_exempt", PB, True); su()
chk("an exempt plan gets no fees", one("select app.accrue_late_fees(%s, %s)", (biz, today)), 0)
as_user(manager); fn("set_plan_late_fee_exempt", PB, False); su()
n = one("select app.accrue_late_fees(%s, %s)", (biz, today))
chk("the paid installment gets none, the other two do", n, 2)
chk("no fee on the paid installment", one("select count(*) from installment_late_fees where item_id=%s and status<>'waived'", (ib[0],)), 0)

# ------------------------------------------------------------------ report
as_user(manager)
rep = fn("late_fee_report", None, None)
chk("report collected", rep['collected'], 200)
chk("report waived", rep['waived'], 500)
chk("report open", rep['open'], float(one("select coalesce(sum(amount-paid_amount),0) from installment_late_fees where status='open'")))
as_user(cashier)
chk("cashier may view the report", fn("late_fee_report", None, None)['collected'], 200)

# ------------------------------------------------------------------ scheduled jobs
as_user(owner)
cat = one("insert into expense_categories(business_id, name) values (%s, 'Rent') returning id", (biz,))
RE = rpc("save_recurring_expense", {"title": "Shop rent", "amount": 20000, "category_id": cat, "account_id": cash, "frequency": "monthly", "next_run": str(today - datetime.timedelta(days=1))})
su()
chk("the hourly and daily runners exist", one("select count(*) from pg_proc p join pg_namespace n on n.oid=p.pronamespace where n.nspname='app' and p.proname in ('run_daily_all','run_hourly_all')"), 2)
cnt = one("select app.run_daily_all()")
chk("daily runner visited every business", cnt >= 1, True)
log = q("select job, ok from scheduled_job_log where business_id=%s order by id", (biz,))
chk("each daily job logged", sorted(set(j for j, _ in log)), ['alerts', 'late_fees', 'loyalty_membership', 'recurring_expenses', 'reservations'])
chk("no job failed", [j for j, ok in log if not ok], [])
chk("the job posted the rent that was due", one("select count(*) from expenses where title='Shop rent' and amount=20000 and business_id=%s", (biz,)), 1)
chk("and moved the next date forward", one("select next_run > current_date from recurring_expenses where id=%s", (RE,)), True)
one("select app.run_daily_all()")
chk("a second run does not post it again", one("select count(*) from expenses where title='Shop rent' and amount=20000 and business_id=%s", (biz,)), 1)
as_user(owner)
st = fn("scheduler_status")
chk("status tells whether pg_cron is installed", isinstance(st['pg_cron_installed'], bool), True)
chk("status shows the last daily run", st['last_daily'] is not None, True)
as_user(owner)
now = fn("run_scheduled_now")
chk("manual run works without pg_cron", now['ran'], True)
as_user(cashier)
expect_err("cashier cannot run jobs", lambda: fn("run_scheduled_now"), contains="permission")
expect_err("cashier cannot read job status", lambda: fn("scheduler_status"), contains="permission")
su()
chk("the session identity is restored after the jobs", (one("select coalesce(current_setting('request.jwt.claim.sub', true), '')") in ('', str(cashier))), True)

summary()
