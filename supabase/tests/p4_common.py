"""Shared helpers for the Phase 4 scenarios: database connection, check helpers, a business with four users and a product helper."""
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


def setup(tag):
    """A business with an owner, manager, cashier and storekeeper. Returns a dict of ids."""
    su()
    ids = {k: uuid.uuid4() for k in ('owner', 'manager', 'cashier', 'keeper')}
    for k, u in ids.items():
        q("insert into auth.users(id,email) values (%s,%s)", (str(u), f"{k}_{tag}@x.com"))
    as_user(ids['owner'])
    biz = rpc("create_business", {"name": f"Shop {tag}", "phone": "017", "address": "Dhaka", "full_name": f"Owner {tag}"})
    su()
    main = one("select id from branches where business_id=%s and is_default", (biz,))
    for k, role in (('manager', 'manager'), ('cashier', 'cashier'), ('keeper', 'storekeeper')):
        q("insert into business_members(business_id,user_id,full_name,role,branch_id) values (%s,%s,%s,%s,%s)", (biz, str(ids[k]), k.title(), role, main))
    q("insert into role_permissions(business_id, role, permission) select %s, r.role, p from (values ('manager'),('cashier'),('storekeeper')) r(role), unnest(app.default_permissions(r.role)) p on conflict do nothing", (biz,))
    ids.update(biz=biz, main=main)
    as_user(ids['owner'])
    ids['unit'] = one("select id from units where short_name='pcs'")
    ids['cash'] = one("select id from payment_accounts where name='Cash'")
    ids['sup'] = rpc("create_supplier", {"name": f"Supplier {tag}"})
    return ids

def product(biz, name, cost, price, unit, **extra):
    cols = {"business_id": biz, "name": name, "purchase_price": cost, "selling_price": price, "unit_id": unit}
    cols.update(extra)
    keys = ", ".join(cols); ph = ", ".join(["%s"] * len(cols))
    return one(f"insert into products({keys}) values ({ph}) returning id", tuple(cols.values()))

def summary():
    print("\nFAILED:" if FAILS else "\nALL CHECKS PASSED", len(FAILS) if FAILS else "")
    for f in FAILS: print("  -", f)
