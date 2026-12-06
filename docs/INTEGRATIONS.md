# Integrations

Everything here is optional. Nothing changes for a shop that does not use it.

## Customer portal and payment links

Staff create the link from a customer, an invoice or an installment plan. The customer opens it without signing in:

- Portal link: `<web address>/#/portal/<token>` shows that customer's invoices, payments, balance and installment schedule.
  National ID details and documents are never included.
- Payment link: `<web address>/#/pay/<token>` shows the amount and how to pay. The customer sends the transaction ID; staff
  confirm it under More > Online payment links. Nothing is booked until a person confirms it or a gateway reports it.

Set `WEB_APP_URL` when building the phone apps (for example `--dart-define=WEB_APP_URL=https://pos.example.com`). The web
build uses the address it is opened from.

Links carry a random token. Only its hash is stored, so the address is shown once when it is made. A link can be revoked
(portal) or cancelled (payment) at any time and stops working when it expires.

## Payment gateway

`payment-webhook` records a payment when a gateway reports it. It does not create gateway checkout sessions: that needs the
shop's own gateway account and keys, which are not part of this project.

1. Settings > Online payments: choose the account online money lands in and create the signing key.
2. Deploy: `supabase functions deploy payment-webhook --no-verify-jwt`.
3. The gateway (or a small relay you write) sends `POST <supabase url>/functions/v1/payment-webhook` with a JSON body
   `{"reference": "<payment link token>", "provider": "bkash", "provider_ref": "<transaction id>", "amount": 2000}` and a header
   `x-signature` that is the hex HMAC-SHA256 of the raw body keyed with the signing key.
4. Exact amount: the link is paid and the payment is recorded once. Wrong amount, no account set, or a cancelled link: the link
   goes to "To confirm" with a note, and nothing is booked.

This was tested in the database (the settle function, repeat calls, wrong amounts). The Edge Function itself and a real gateway
were not run.

## Online shop (sales channels)

Settings > Sales channels > Connect a shop gives an API key (shown once). Deploy `supabase functions deploy ecommerce-api --no-verify-jwt`.

- `GET <supabase url>/functions/v1/ecommerce-api/catalog?limit=500&offset=0` with header `x-api-key`: products with price and
  live available stock (on hand minus stock reserved for customers) at the channel's branch.
- `POST .../orders` with `{"external_id", "customer": {"name", "phone", "email", "address"}, "items": [{"sku" | "barcode" | "product_id", "quantity", "unit_price"?}], "paid"?, "payment_reference"?, "note"?}`.
  The order becomes an ordinary sale (stock, customer account, commission and reports all apply). The same `external_id` never
  makes two sales. A failed order (unknown product, not enough stock) is kept and shown under Sales channels; send it again after fixing.

The shop asks for stock when it needs it; EZ POS does not push stock to the shop.

## Accounting export

Settings > Accounting export. Give each EZ POS account the code your bookkeeper uses, pick a period, press Check, then export
CSV, Excel or PDF. Each document becomes a balanced voucher: sales (and cost of sales), sales returns, purchases, expenses,
customer receipts, installment receipts, supplier payments and late fees. A sale voucher uses the amounts at the time of the sale.

Not included: stock adjustments and transfers, account transfers, deposits and withdrawals, opening balances, gift cards,
loyalty points, cash register differences and voided documents. A bookkeeper makes a journal entry for these. Late fee income is
exported but is not in the EZ POS profit and loss statement.

## Scheduled jobs

Turn on pg_cron in Supabase (Database > Extensions). The daily jobs (recurring expenses, alert check, late fees, held-stock
tidy-up, loyalty and membership) run at 00:20 UTC (06:20 in Dhaka) and the alert check every hour. If pg_cron was turned on after
the migrations were applied, run these two lines once in the SQL editor:

```sql
select cron.schedule('ezpos-daily-jobs', '20 0 * * *', 'select app.run_daily_all()');
select cron.schedule('ezpos-hourly-alerts', '5 * * * *', 'select app.run_hourly_all()');
```

Settings > Scheduled jobs shows when they last ran, any failures, and runs the daily jobs by hand.
