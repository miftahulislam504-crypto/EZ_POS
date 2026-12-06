# Accounting rules (single source of truth)

Every report, dashboard figure and printed document follows these rules. Change them here and in `supabase/migrations/0004_reports.sql` together.

## Sale

- Line gross = quantity x unit price.
- Line net before invoice discount = gross - line discount.
- The invoice discount is spread across lines in proportion to their net value.
- Tax per line = line net after discounts x product tax rate. Tax is added on top (tax exclusive prices).
- Invoice total = sum of line net + sum of line tax.
- All amounts are rounded half up to the paisa at line level. The app uses integer paisa to match.
- Cost snapshot: each sale line stores the product's average cost at that moment. History does not change when costs change later.

## Payments and dues

- Paid = sum of payments taken at the sale. Due = total - paid. A due needs a customer and the "sell on credit" permission.
- Later collections are allocated to invoices oldest first, or to invoices the user chooses. Any excess stays as customer advance.
- A payment's reference is unique per payment record, so one payment is never counted twice.

## Returns

- Return value = the line's net and tax in proportion to the quantity returned.
- Item condition decides where stock goes: resellable adds to available stock, damaged to damaged stock, needs inspection to inspection stock.
- The return first reduces the invoice's due. The rest is refunded in money or kept as customer credit.

## Void

- Voiding restores stock, reverses payments taken at the sale and removes the sale from reports. A sale with returns cannot be voided.

## Purchase

- Items total = sum of (quantity x unit cost - line discount).
- Total = items total - purchase discount + VAT + other charges.
- Landed cost per unit = line value + that line's share of (VAT + other charges - discount), divided by quantity.
- Average cost after a purchase = (on-hand quantity x current average + received quantity x landed unit cost) / (on-hand + received).

## Reports

| Figure | Definition |
|---|---|
| Sales | Sum of completed sale totals (tax included). Returns are shown separately. |
| Net sales | Sales - sales returns |
| Revenue ex tax | Sale line net - returned line net |
| Cost of goods sold | Sale line cost snapshot - returned cost snapshot |
| Gross profit | Revenue ex tax - cost of goods sold |
| Net profit (Phase 3) | Gross profit - approved expenses |
| Collected | Receipts at sale + due collections - payments refunded by voided sales |
| Customer due | Sum of positive customer balances |
| Supplier payable | Sum of positive supplier balances |
| Stock value | Positive on-hand quantity x average cost |

Dates use the business time zone (default Asia/Dhaka). A day runs midnight to midnight in that zone.


## Phase 2 rules

### Installment sales (business rules 3, 4 and 14)
- The invoice total is the value of the goods. Revenue is recognised at the sale, like any sale.
- Down payment = payments taken at the sale. Financed amount = total - down payment.
- Service charge is extra on top of the goods. It is stored on the sale (`finance_charge`) and posted to the customer
  ledger as `finance_charge`. Plan total payable = financed amount + service charge, split into the schedule.
- `sales.due_amount` = total + service charge - paid. Collections add to `paid_amount`.
- The schedule is equal parts rounded down to the paisa, with the remainder on the last installment, or a custom list that
  must add up exactly to the total payable.
- A collection pays the oldest unpaid installments first (or the ones chosen). Money beyond the plan stays on the customer
  account as advance.
- Changing a due date needs a reason and keeps the old date. The original date is never overwritten.
- Generic customer payments never allocate to installment invoices.
- An installment sale can be voided only while no installment has been collected.

### Returns on installment sales
- The returned value (price after discount, plus tax, pro-rata per unit) is credited to the customer. The part up to the
  sale's remaining due (`min(due, returned value)`) is taken off the unpaid schedule: unpaid installments are reduced
  starting from the last due date, a fully covered installment with nothing paid is cancelled, one with a part paid is
  closed at the amount paid. Installments already paid are never changed.
- The plan's total payable drops by that amount and `returned_amount` records it, so outstanding = total payable - paid
  stays correct everywhere (lists, reports, customer ledger).
- Anything the customer has already paid beyond the new total is refunded (cash, from the chosen account) or kept as
  customer credit, exactly like a normal return.
- The service charge is not reduced by a return. It is part of what the customer agreed to pay.
- When every unit on the sale is back and the plan still asks for more than the goods credit covered (the service charge
  is larger than what the customer paid), the rest is written off as an `adjustment` entry in the customer ledger, so a
  returned product never leaves a debt. The shop therefore keeps the service charge only up to what the customer paid.
- When the schedule has nothing left to pay: the plan is `completed` after a partial return, `cancelled` after a full
  return. Collecting on either is blocked.
- Exchange on an installment sale uses the same rule; only credit beyond the plan's remaining due is available for the new
  items.

### Return period
- Business setting `return_window_days` (0 = no limit) counts calendar days in the business time zone from the invoice
  date, for returns and exchanges. After it, the return needs the permission `returns.override_window` (managers have it
  by default). A return made under the override is logged as `sale.return_override`.

### SKU rules
- Business settings `sku_prefix` (letters and digits, up to 8, default P) and `sku_digits` (3 to 10, default 6) shape the
  SKU made for a product saved without one: `PREFIX-000001`. A SKU that is already taken is skipped, so saving never
  fails on a clash. The counter can only be moved forward (`set_sku_start`), so a number is never issued twice.
- `barcode_prefix` (2 to 6 digits, default 20) is the start of generated EAN-13 barcodes. Codes starting with 2 are
  reserved for in-store use and cannot clash with manufacturer barcodes.

### Serial, IMEI and batches
- IMEI = 15 digits with a valid check digit, unique across the business. A serial is unique per product.
- Quantity of a serial or IMEI product always equals the number of units. Every sale, return, void, transfer and
  adjustment moves the same units, and each move is kept as a history event.
- Batches are consumed earliest expiry first. Stock that pre-dates batch tracking has no batch and is consumed last.
- Cost of goods sold still uses the product average cost snapshot, also for IMEI products.

### Transfers, purchase return, exchange
- Stock leaves the sending location when the transfer is sent and arrives when it is received. Missing quantity is written
  off with a reason when a transfer is closed short.
- Purchase return credit = line total pro-rata. Header discount, tax and other charges are not credited. The credit first
  reduces the purchase due; the rest is refunded in cash or kept as supplier credit.
- Exchange: the returned value becomes `exchange_credit` on the new invoice, so only the difference moves money.
  Any leftover is refunded or kept as customer credit. Exchange invoices cannot be voided.

### Cash register and day closing (business rule 15)
- Shift expected cash = opening cash + all cash movements by that cashier in that branch during the shift. A shift
  difference is recorded for review and is not posted.
- A day cannot be closed while a shift of that branch is open. The cash figure is final only after closing.
- Closing compares counted cash with the system cash balance and posts the difference as a `cash_difference` movement at
  the end of that day. Reopening reverses that movement and keeps the old record.
- Cash accounts may go negative (shops often start without an opening balance). Bank and mobile banking accounts cannot.

## Phase 3 rules

### Profit and loss (`report_profit_loss`)
- Gross sales = sum of the line totals of completed sales in the period, tax included (it equals the sum of the invoice totals).
- Sales returns = value of returns made in the period, by return date. Net sales = gross sales less returns.
- Revenue = line net amounts after discount, without tax, less the net amounts of returned lines.
- Cost of goods sold = the cost snapshot stored on each sold line, less the cost of returned lines (returns reverse cost).
- Gross profit = revenue less cost of goods sold. This is the "profit" the dashboard shows, and the two always agree.
- Service charges on installment sales are shown as their own line and recognised at the sale date.
- Operating expenses = approved expenses by expense date. Pending and void expenses are not counted.
- Stock written off = damage, loss, expiry and downward corrections valued at the product's average cost at the time.
  Upward corrections are not income.
- Net profit = gross profit + service charges - operating expenses - stock written off.
- Grouped by product, category or brand the report stops at gross profit less write-offs. Expenses and service charges
  cannot be traced to a product, so net profit is shown only in the summary and for branch, day and month groups.

### Aging (`report_customer_aging`, `report_supplier_aging`)
- Regular invoices age from the invoice date. Installments age from each unpaid installment's due date and are "not due"
  until that date.
- Buckets: 0-30, 31-60, 61-90 and over 90 days. Anything on the ledger that is not an open invoice or installment
  (opening balance, adjustments) is shown as "other" so the total always equals the ledger balance. Advances (a negative
  balance) are shown apart and are not netted against dues.
- With a branch filter only that branch's invoices count, so there is no "other" and no advance column.
- Supplier bills age from the purchase date. A bill with a payment date in the past is also counted as past its payment
  date. When a supplier has credit days, new purchases get that payment date automatically.

### Collections (`report_collections`)
Money received from customers: at the counter, due payments and installments, less money paid back on voided sales and
on reversed customer payments. It reads the account transactions, so it always agrees with the cash and account balances.

### Branch limits
- A user can be limited to one branch (never an owner). The limit applies to what the user can read (sales, purchases,
  stock, expenses, payments, cash, installments and transfers of that branch only), to the branch used for new sales,
  purchases, adjustments and expenses, to voids and returns of a sale, and to every report (the branch argument is forced).
- Customers and suppliers stay shared: a restricted cashier sees every customer, and a customer payment may settle invoices
  of other branches (oldest first), because the customer's account is one account.
- Locations of kind warehouse, or with "allow sales" off, refuse sales.
- A location that still holds stock or has open transfers cannot be closed.

### Approvals (business rule 10)
- Rules are set per action: discount, void, return or exchange, stock adjustment or count, expense, correction of a
  customer payment. Each has an on/off switch and a limit (a percentage for discounts, money for the rest; empty = always).
- Without a saved rule only the correction of a customer payment needs approval.
- A person with the approval permission (owners always) who also holds the permission for the action is never stopped.
  Everyone else is stopped when the rule is on and the amount reaches the limit, or when they lack the permission itself.
- An approval is for one person, one record, up to the approved amount, usable once, and valid for 24 hours
  (setting `approval_ttl_hours`). The requester performs the action, so both people appear in the activity log.
  Nobody approves their own request, except an owner.
- A product can carry its own maximum discount percent. Going above it needs approval even when the discount rule is off.
- Recurring expenses are approved once, by whoever saves the template, and not again for each occurrence.

### Correcting a customer payment (`reverse_customer_payment`)
The payment is kept as void with its reason. Invoices it settled become due again, the customer ledger gets a reversing
entry, and the money leaves the account it went into. The collection report and the dashboard count the reversal.
Installment payments are corrected on the installment plan, not here.

### Customer messages
- A message is queued only when the channel is switched on in Settings, the customer has not switched reminders off, and
  the customer has a number (SMS, WhatsApp) or an email. At most `max_per_day` messages per customer per day.
- Messages created inside the quiet hours wait until they end. Each message has a key, so the same event never queues twice.
- A failed message is tried again later, up to three times. A sent installment reminder is also written to the installment
  reminder log, so the no-repeat rule of Phase 2 keeps working.

### Data policy
- Financial records (sales, payments, stock, ledgers) are never deleted by any retention or purge function.
- Only working data past its retention is purged: activity entries (default 730 days, minimum 365), read alerts (90 days),
  finished messages (180 days), import records and used or expired approvals (365 days).
- Closing a business is requested by the owner and waits 30 days. Nothing is deleted by the request itself.

## Phase 4 rules

### Gift cards (liability, not income)
Selling a card: money in on the account the customer paid, the same amount out on the system account "Gift card". Nothing
is sales income. Spending a card: the sale is paid into the "Gift card" account, so revenue is recognised then. The balance
of the "Gift card" account is minus what is still owed to holders. Void of an unused card reverses both entries. A write-off
of an expired card removes the liability and is not counted as income in the profit report. A sale paid in part with a card
cannot be refunded in cash.

### Discounts from programs
Promotions, the membership discount and bundle savings are discounts on the sale lines, so net sales, tax and profit already
reflect them (tax is on the discounted amount). Loyalty points spent are an invoice discount. The amount each offer gave is
stored in `promotion_applications` and on the sale (`program_discount`, `loyalty_discount`).

### Loyalty points
Points are a liability tracked in `loyalty_ledger` (value = points x the point value). Earned on the paid share of the sale
at the time of sale, on the amount before tax unless the owner chose the total. A return takes back its proportional
share, a void takes back all earned points and returns spent points. Expired points leave the balance when read or by the
daily job.

### Bundles
A bundle is sold as one line per component. The bundle price is shared in proportion to the components' normal prices, the
difference is stored as the line's program discount. Cost, stock, serial numbers and returns therefore work per component.

### Warranty and service
A warranty record is made at sale for every product with warranty months (one per serial unit, or one per line). Service
billing is a normal sale. Covered parts are on the invoice at their price with the full amount discounted, so their cost is
the warranty cost; labour is waived. Parts leave stock when the ticket is billed.

### Purchase orders
An order is a promise, not a purchase: stock and supplier balance change only when goods are received, and receiving goes
through `create_purchase`. Receiving more or less than ordered is recorded on the order.


## Gap pass rules

### Sales commission (earned when the customer pays)
- A sale keeps, when it is rung up, the most it can earn: the rate and basis of each line from the commission rule that applied.
- What has been earned so far = what the sale can earn after returns x the share of the sale that has been paid. The share is
  1 - (still due / what the customer owes on the sale). What the customer owes is the total plus the installment service charge,
  less goods returned. A voided sale has no share.
- Each change is booked as one signed entry for the difference: `collection` (earned as money comes in), `return`, `void`, or
  `correction` (a payment was reversed). Entries of type `sale` were written before this rule and are kept.
- The booking runs from a trigger on `sales` whenever paid, due, returned, status, finance charge or total changes, so every way
  of being paid is covered and running it twice writes nothing the second time.
- Paid-out commission is never changed. A later take-back shows as a negative open amount, netted in the next payout.
- Commission is a cost of the sale only when it is paid out: the payout is an expense called "Sales commission". Late fees do not
  earn commission and are not in the profit and loss statement.
