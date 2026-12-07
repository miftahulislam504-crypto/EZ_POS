# EZ POS - Progress

Last updated: 6 Dec 2026 (first run on a phone). Stack: Flutter (Android, iOS, Web) and Supabase (Postgres, Auth, Storage).

## How to read this file

| Mark | Meaning |
|------|---------|
| DONE | Built and checked as described in "Verification" |
| UI WRITTEN | Screen is written but has not been compiled or run (see "Verification") |
| TODO | Not started |

## First compile result (GitHub Actions web build, 6 Dec 2026)

The first real compile (`flutter build web`) reported 9 errors in 5 files. All are fixed; nothing else was touched.

| File | Error | Fix |
|------|-------|-----|
| `features/inventory/inventory_page.dart` | `context.push` not defined (4 places) | Added the `go_router` import |
| `features/pos/pos_page.dart` | `Category` imported from both `common_data.dart` and Flutter's foundation library | `foundation.dart` import now `hide Category` |
| `features/products/product_form_page.dart` | `widget.productId` does not exist on `_ProductForm` (2 places) | Uses `_isEdit` and `widget.product!.id` |
| `features/reports/report_pages.dart` | `friendlyError` not defined | Added the `core/errors.dart` import |
| `features/pos/checkout_sheet.dart` | `ProgramPreview` has no `total` | Uses `Cents.toDouble(fresh!.totalC)`, the same conversion `CartPricing.total` uses |

A static sweep of all of `lib` found no other missing `go_router` or `errors.dart` imports, no other `Category` clash and
no other `widget.<field>` that its widget class does not declare. The build also prints a WebAssembly dry-run warning from
the `image` package; it is only a warning and does not stop the normal web build. `flutter analyze` and `flutter test`
still need to be run on a machine with the Flutter SDK.

## First run on a phone (web build, 6 Dec 2026)

The compiled app was opened on a phone. Two kinds of problem showed up. Both are fixed; nothing else was touched.

| What was seen | Cause | Fix |
|---------------|-------|-----|
| Cash register, Installments, Stock transfers, Exchange requests, Message log, Approvals and Notifications all said "Could not find the table or function ... in the schema cache" | The Supabase database only had the Phase 1 files (0001 to 0005), because the old README setup step listed only those. Every table, view and function used by Phases 2 to 4 and the gap pass was missing | `tool/migrate.sh` applies every file in `supabase/migrations/` once, in order, and records what ran; a manual GitHub workflow, `Migrate Database`, runs it. README setup step corrected. New `0037_reload_schema_cache.sql` tells the API to reload |
| Add customer, Add supplier and every other form showed only the green save button at the top of a blank page | The save bar of `FormScaffold` was wrapped in `ResponsiveCenter`, which uses `Align`. A Scaffold offers its bottom bar the full screen height, so the bar grew to the full height and covered the form | `ResponsiveCenter` has a new `fitHeight` option and the save bar uses it. One change fixes all 22 form screens that use `FormScaffold` |

Checked here: `tool/migrate.sh` was run against a scratch Postgres twice (a database that already had 0001 to 0004, and an empty one).
After it, every object named in the error screens exists, and a second run applies nothing. New widget test
`test/form_layout_test.dart` covers the form layout. Not checked here: the Flutter SDK is not available in this environment, so
`flutter test` and the web build still need to run on your side (the GitHub workflow does the build).

To apply the database files: add the repository secret `SUPABASE_DB_URL` (Session pooler connection string), then Actions,
`Migrate Database`, Run workflow. Details are in the README, step 2.

## Desktop web layout: glass canvas, no sidebar (7 Dec 2026) - UI WRITTEN, not compiled

Phones and narrow windows (under 900 px) are unchanged. At 900 px and wider the sidebar is gone.

- `features/shell/desktop_frame.dart`: three floating glass capsules above the page. Left: shop mark and name. Centre: the navigation island (Home, POS, Transactions, Inventory, Customers, Reports, then All apps). The page you are on grows into a dark pill with its name. Right: search, working location, alerts, account menu.
- `features/shell/command_center.dart`: one glass sheet that lists every screen by group and filters as you type. Opened by All apps, the search pill, or Ctrl or Cmd + / (Ctrl + K stays with POS search).
- `features/shell/app_directory.dart`: every screen the person may open, with the same permission checks as `more_page.dart`. If a screen is added to the phone More menu, add it here too.
- `core/widgets/glass.dart`: `GlassScope`, `AuroraBackdrop`, `GlassPanel`, `Glass` colours. Real blur only on floating chrome and dialogs; cards are translucent without blur.
- `app.dart` wraps the router in the glass scope and the aurora on wide screens. The widget tree has the same shape at every width, so resizing does not reset the router.
- `AppCard`, the form save bar, the POS cart panel, wide dialogs (`showAppSheet`) and the location chip pick up the glass look through `GlassScope`. `AppTheme.glass` makes page backgrounds transparent.
- Full-screen routes (`full(...)` in the router) still open outside the shell, as they did with the sidebar, so they show the aurora and glass cards but not the header capsules.

## Verification (be aware of this)

- Database: all migrations (0001 to 0036) apply on a clean PostgreSQL 16. Thirteen scenario suites pass with no failures
  (1259 checks: the eight below, 898, plus five gap-pass suites, 361, listed under "Gap pass"): `scenario_phase1.py` (41), `scenario_phase2.py` (145), `scenario_phase2_finish.py` (80),
  `scenario_phase3.py` (182), `scenario_phase3_tools.py` (152), `scenario_phase4.py` (132: combos, price lists,
  promotions, coupons, membership, loyalty, gift cards, warranties, supplier catalogue, purchase orders),
  `scenario_phase4_b.py` (112: warranty look-up, service tickets and billing, exchange workflow, CRM, segments, campaigns) and
  `scenario_phase4_pos.py` (54: the calls the finished POS, sale detail, exchange and CRM screens make, in the order the app
  makes them; the preview must equal the sale; every key the new screens read must exist).
  Run `python3 apply_migrations.py` first, then `python3 run_dhaka.py scenario_x.py`. The older suites build their date
  ranges from the Python date while the database works in the business time zone (Asia/Dhaka, UTC+6). Between 18:00 and
  24:00 UTC the two dates differ and a few date checks fail by one day, with or without Phase 4. `run_dhaka.py` runs a suite
  with the Dhaka date so this does not happen. The password check runs against a stand-in for `crypt()` because the scratch
  database has no pgcrypto.
- Flutter: this build environment has no Flutter SDK, so the app was **not compiled and not run**. All 169 Dart files in
  `lib` and the 7 files in `test` parse without syntax errors (checked with a Dart parser, which is lenient about structure).
  For the Phase 4 files these static checks were also run: every named argument in a widget call matches the widget's
  constructor, every relative import exists, and every database function, table, view, permission and provider the new
  code uses exists. None of this replaces a compiler: expect a few analyzer fixes on the first `flutter analyze`. Run:
  `flutter pub get`, `flutter analyze`, `flutter test`, then try each screen on a device. `test/phase3_test.dart`,
  `test/phase3_complete_test.dart`, `test/phase4_test.dart` and `test/commission_pos_test.dart` have **not been run**.
- The Edge Function `send-messages`, direct thermal printing, file upload and the camera and file pickers were **never run
  against a real provider, device or printer**.

## Phase 1 - Core POS: DONE
Login and setup, roles, dashboard, products, customers, suppliers, POS, split and due sales, purchases, ledgers,
returns, expenses, reports, invoices and PDF. See docs/ROADMAP.md.

## Phase 2 - Installments and advanced inventory: COMPLETE (code written, waiting for the first compile and device test)

### Installments
| Feature | Database | Screen |
|---------|----------|--------|
| Sell on installment from POS (down payment, count, weekly / 2-weekly / monthly) | DONE | UI WRITTEN |
| Custom schedule (own dates and amounts, must add up to the total) | DONE | UI WRITTEN |
| Service charge (fixed or percent), minimum down payment rule | DONE | UI WRITTEN |
| Guarantor, reference and emergency contact per plan | DONE | UI WRITTEN |
| Collect: partial, several at once, pay ahead, advance when overpaid | DONE | UI WRITTEN |
| Receipt per payment (PDF) and agreement and schedule (PDF) | n/a | UI WRITTEN |
| Change a due date (reason required, old date kept) | DONE | UI WRITTEN |
| Due lists: today, 7, 15, 30 days, overdue, all plans | DONE | UI WRITTEN |
| Reminder rules, templates, no repeat to the same customer, send log | DONE | UI WRITTEN |
| Send reminder through WhatsApp, SMS or call (opens the app with the text filled) | n/a | UI WRITTEN |
| Follow-up tasks | DONE | UI WRITTEN |
| Installment report (sales, collections, performance, by customer, by product) | DONE | UI WRITTEN |
| Dashboard cards and quick actions | DONE | UI WRITTEN |
| Installment settings (defaults, reminder schedule, templates, agreement terms) | DONE | UI WRITTEN |
| Void an installment sale (only while nothing is collected) | DONE | existing screen |
| Automatic SMS or WhatsApp sending through a provider | DONE in Phase 3 (message queue, templates; delivery by the `send-messages` Edge Function, untested) | CODE WRITTEN, needs a provider |
| Automatic late fee charging (rate, grace days and cap from settings) | DONE in the gap pass and tested | UI WRITTEN |
| Return on an installment sale (unpaid schedule shrinks from the last installment, excess refunded or kept as credit) | DONE | UI WRITTEN |
| Exchange on an installment sale | DONE | UI WRITTEN |
| Customer profile: installment plans tab and plan cards | n/a | UI WRITTEN |
| Signed agreement and guarantor NID copies on the plan page | DONE | UI WRITTEN |

### Serial, IMEI, batch and expiry
| Feature | Database | Screen |
|---------|----------|--------|
| Tracking type on product (IMEI, serial, batch, expiry) | DONE | UI WRITTEN |
| Capture numbers or batches at purchase | DONE | UI WRITTEN |
| IMEI check (15 digits, check digit), duplicate protection | DONE | UI WRITTEN |
| Choose units at POS, one number per unit sold, warranty date stored | DONE | UI WRITTEN |
| Earliest-expiry-first selling, restore on void and return | DONE | n/a |
| Adjust stock with numbers or batch (damage, loss, expired) | DONE | UI WRITTEN |
| Serial and IMEI lookup with full history | DONE | UI WRITTEN |
| Expiry alerts | DONE | UI WRITTEN |
| Warranty claims and service tickets | DONE in Phase 4 (service tickets, warranty look-up, billing) | UI WRITTEN |

### Stock movement
| Feature | Database | Screen |
|---------|----------|--------|
| Branches and warehouses (basic add and edit) | DONE | UI WRITTEN |
| Transfer: request, send, partial receive, close short, cancel (units and batches follow) | DONE | UI WRITTEN |
| Transfer note (PDF) | n/a | UI WRITTEN |
| Physical stock count (draft, finish, one adjustment per difference) | DONE | UI WRITTEN |
| Purchase return (credit or cash refund, units and batches) | DONE | UI WRITTEN |
| Sales return with chosen serial numbers | DONE | UI WRITTEN |
| Exchange (returned value becomes credit, pay or refund the difference) | DONE | UI WRITTEN |
| Return policy time limit (setting, manager override permission, logged) | DONE | UI WRITTEN |
| Refund and return receipt print (after saving a return, and again from the invoice) | n/a | UI WRITTEN |

### Cash and accounts
| Feature | Database | Screen |
|---------|----------|--------|
| Counters, open and close cashier shift, expected vs counted cash | DONE | UI WRITTEN |
| Cash in and cash out | DONE | UI WRITTEN |
| Deposit, withdrawal, transfer between cash, bank and mobile banking | DONE | UI WRITTEN |
| Account statement with running balance (PDF) | DONE | UI WRITTEN |
| Day closing (blocked while a shift is open), difference posted, report (PDF) | DONE | UI WRITTEN |
| Reopen a closed day (owner permission, reason, history kept) | DONE | UI WRITTEN |

### Finished in this step (were open in Phase 2)
| Item | Database | Screen |
|------|----------|--------|
| Customer form: workplace, emergency contact, reminders on or off (the profile view was missing these columns, fixed in 0014) | DONE | UI WRITTEN |
| Upload and view NID copies and agreements (private bucket, signed links that expire in 2 minutes, 10 MB limit) | DONE | UI WRITTEN |
| Attachments on purchases, suppliers and expenses (same reusable section) | DONE | UI WRITTEN |
| Direct thermal printing over Bluetooth, USB and network, per device, with test print, cut and cash drawer | n/a | UI WRITTEN |
| Keyboard shortcuts on the POS screen (F1, F2, F4, F6, F7, F9, Ctrl+K, Ctrl+Enter, Esc) | n/a | UI WRITTEN |
| Password confirmation before sensitive actions (setting on by default) | DONE | UI WRITTEN |
| SKU and barcode numbering rules (prefix, digits, start number, barcode prefix) | DONE | UI WRITTEN |

### Not part of Phase 2
| Item | Where it goes |
|------|---------------|
| Payment correction with approval | Phase 3 approval workflow |
| Automatic SMS or WhatsApp sending through a provider | Phase 3 |
| Warranty claims and service tickets | Phase 4 |

### Test on a device first
1. Printer: Settings > Printer on this device. Try your real printer, press Print test receipt. Bluetooth needs the
   printer paired in the phone settings first. Web cannot print directly (it uses the browser dialog).
2. Upload: open a customer > Details > Documents > Add. Check the file opens, and that a user without document
   access cannot see it.
3. Installment return: sell on installment, collect one installment, return part of it, read the plan.
4. Password confirmation: void a sale. Turn it off in Settings > Sales and stock rules > Security to compare.

### Decisions for you
- Late fee on overdue installments: built later, in the gap pass (rate, grace days and cap are set in Settings).
- Return after the return period: now needs a user with "Approve returns after the return period". Managers have it by
  default; cashiers do not.

## Phase 3 - Intelligence and multi-branch: COMPLETE (code written, waiting for the first compile and device test)

Every Phase 3 item now has its database side (tested) and its screen (written, not compiled). Push notifications were
written later, in the gap pass, and need your Firebase project.

| Feature | Database | Screen |
|---------|----------|--------|
| Branch and warehouse management (code, manager, allow sales, close checks) | DONE | UI WRITTEN (branches page shows and edits the new fields) |
| Limit a user to one branch (reads, POS, reports, voids, returns, transfers) | DONE | UI WRITTEN (branch and "limit to this branch" on the team member sheet) |
| Working-location choice (branch-wise POS and stock) | DONE | UI WRITTEN (switcher in the sidebar, dashboard header and More). The app now sends the working branch with sales, purchases, expenses, stock adjustments, opening stock, stock counts and day closing |
| Branch and promotional prices, price history, per-product discount limit | DONE | UI WRITTEN (Prices page per product, POS uses `effective_prices`, offer tag on product tiles, discount limit field on the product form) |
| Branch comparison, stock by location, consolidated figures | DONE | UI WRITTEN |
| Profit and loss (statement, by product, category, brand, branch, day, month) | DONE | UI WRITTEN |
| Customer aging, invoice dues, supplier aging, supplier payables with payment dates | DONE | UI WRITTEN |
| Sales by day, week, month, year, product, category, brand, customer, cashier, branch, payment method | DONE | UI WRITTEN |
| Discount, tax, returns, collection, purchase and expense reports, top customers | DONE | UI WRITTEN |
| Analytics (against the last period, weekday, hour, category share, ABC, unsold stock, stock turns) | DONE | UI WRITTEN |
| Export of every new report to PDF, Excel, CSV and print, logged in the activity log | DONE | UI WRITTEN |
| Approval workflow (discount, void, return, exchange, stock adjustment and count, expense, payment correction) | DONE | UI WRITTEN. `ApprovalHelper.guard` now wraps void, return, exchange, checkout (discount), expense, stock adjustment, stock count and payment reversal; a stopped action offers to ask for approval |
| Correct a customer payment (reverse with reason and approval) | DONE | UI WRITTEN (Payments tab on the customer screen) |
| Employee activity log (feed with filters, login log, export log) | DONE | UI WRITTEN (Activity log; sign-in is recorded once per launch) |
| In-app alerts and alert settings | DONE | UI WRITTEN (bell with unread count, notification centre, Alerts settings) |
| Customer messages: queue, templates, quiet hours, daily limit, installment and due reminders, retry, cancel | DONE | UI WRITTEN (Customer messages settings, Message templates, Message log) |
| Delivery of SMS, WhatsApp, email | Edge Function written, **untested** | n/a |
| Push notifications | Written in the gap pass (who gets which push, tested) | CODE WRITTEN, needs your Firebase project, never run |
| Recurring expenses (posted automatically when due) | DONE | UI WRITTEN (Recurring expenses page; due items are posted when the app opens) |
| Bulk import (products, customers, suppliers, price update) with dry run and row errors | DONE | UI WRITTEN (CSV file reader, template download, check then import, problem list) |
| Export of products, customers, suppliers and all business data in pages | DONE | UI WRITTEN (Import and export, Export tab) |
| Report builder and saved reports with saved copies | DONE | UI WRITTEN (Report builder, Saved reports, Saved copies) |
| Dashboard widget layout per person, monthly and yearly series | DONE | UI WRITTEN (Arrange this screen; chart has Week, Month and Year) |
| Data retention, purge of working data, account closure request | DONE | UI WRITTEN (Data and backup in Settings) |
| Offline draft and sync queue on mobile | n/a | UI WRITTEN (see the limits below) |

### What was built in this pass
1. Branch switcher, branch fields, branch assignment on the team screen.
2. Approvals wired into the eight actions above, Reverse payment, branch and promotional prices in the POS, Prices page.
3. Notification bell and centre, alert settings, messaging settings, templates, message log.
4. Activity log, import and export, report builder with saved reports and saved copies, recurring expenses, data policy.
5. Dashboard layout and the Week, Month and Year chart.
6. Offline queue for sales and customer payments.

### Things to know
- **A gap was found and fixed.** The database can place a sale, purchase, expense, adjustment, count or day closing in a
  branch given in the request, but the app never sent one, so choosing another branch would have changed what you saw
  and not where records were kept. The app now sends the working branch. A person limited to one branch is always held to
  that branch by the database. Stock transfers name their branches in the form, and the dashboard still shows the
  consolidated figures by design.
- **Offline queue limits.** Only cash, mobile and credit sales and customer payments are kept on the device (both carry a
  client reference, so sending twice never records twice). Installment sales, returns, exchanges, purchases, supplier
  payments and approvals need a connection. A sale made offline has no invoice number or receipt until it is sent. The
  queue is stored on the device per signed-in person and is sent in order every 30 seconds and when the app opens. If the
  server refuses an item (for example stock ran out, or a manager approval is needed) it stays under "Saved on this device"
  as "Needs attention" with the reason, and is never dropped by itself.
- **Recurring expenses** had no server scheduler in Phase 3. They are posted when someone with expense rights opens the app, and from
  the play button on the Recurring expenses page. The gap pass added a scheduled database job (pg_cron) that makes this independent of the app.
- **Alerts** are checked when the notification centre is opened and the bell count refreshes every minute. Live push was
  added in the gap pass and needs a Firebase project.
- **Messages** wait in the Message log until a delivery provider is connected to the `send-messages` Edge Function.
- **Bulk import** reads CSV (save Excel sheets as CSV UTF-8). Up to 5,000 rows per file. Exports offer CSV and Excel.

### Decisions for you
- Push notifications: written in the gap pass. They need a Firebase project (google-services files).
- Late fee on overdue installments: built in the gap pass.
- Scheduled database job for recurring expenses and alert checks: built in the gap pass (pg_cron must be switched on in Supabase).

## Phase 4 - Advanced retail features: COMPLETE (code written, waiting for the first compile and device test)

Database tested. Every screen is written, including the POS checkout, the exchange workflow and the CRM. See "Things to know" and "Test on a device first".

| Feature | Database (tested) | Screens |
|---------|-------------------|---------|
| Loyalty points: owner-set earn rate, point value, minimum, bill limit, expiry, welcome and birthday bonus; earn on the paid share of a sale; spend as an invoice discount; reverse on void and return; expiry; daily job | DONE | UI WRITTEN (rules, report, any customer's points and ledger, adjust) |
| Customer membership: plans with discount, points multiplier, optional joining fee (sold as a real invoice), duration, automatic enrolment by 12-month spend, expiry | DONE | UI WRITTEN (plans, enrol, ending soon) |
| Gift cards: sell, reload, check, spend at sale (also split with cash), refund on void, void unused, write off expired; kept apart from sales income | DONE | UI WRITTEN (sell, list, detail, history, report) |
| Coupons and promotions: percent, amount, buy-and-get; automatic or code; scope by product, category, brand; dates, weekdays, groups, plans; caps, limits, stacking; best single offer plus stackable ones | DONE | UI WRITTEN (promotions, coupons, batches) |
| Combo and bundle products: one price, stock taken per item, serial numbers per item, returns work per item | DONE | UI WRITTEN (bundle editor and list) |
| Wholesale and group price lists: by group or named customers, quantity tiers, group discount, dates | DONE | UI WRITTEN (lists, prices, customers) |
| Purchase orders: draft, approval above an owner-set amount, sent, partial and over receipt through the normal purchase, close short, cancel, supplier performance report | DONE | UI WRITTEN (list, form, detail, receive, PDF) |
| Supplier-wise product catalogue: agreed cost, minimum order, lead time, preferred, cost history, filled by every purchase | DONE | UI WRITTEN (per supplier) |
| Warranty: records made at sale (per serial number or per line), look-up, extend, void; void on sale void and return | DONE | UI WRITTEN (look-up, extend, void) |
| Service tickets: kinds, workflow, technician, warranty decision, parts, billing as a real sale, delivery, report | DONE | UI WRITTEN (list, new, detail, billing) |
| Product exchange workflow: request, approve, receive, inspect, complete through the existing exchange | DONE | UI WRITTEN (list, request from a sale, detail, inspect, complete with the amounts worked out first) |
| Advanced CRM: insight per customer, RFM groups, rule-based segments, tags, notes and tasks, consent, campaigns through the message queue, birthdays | DONE | UI WRITTEN (overview, segments, follow-ups, campaigns, customer insight tab, consent switch) |

### What was finished in the last pass
1. **POS checkout is connected.** The cart asks the database for the exact total before the sale (`price_list_prices`, then
   `evaluate_program`) and shows what comes back: price list prices, bundles, offers, the membership discount, coupons and
   points. It has a coupon entry, a "Use points" sheet (balance, value, minimum, the most the bill can take) and gift card
   payment lines (code, Check, amount; also split with cash and other methods). Bundles are added from the product list with
   an availability check and the serial or IMEI number of every tracked item inside. Just before saving, the sale is priced
   once more: if the total changed, or a coupon or the points are refused, the sale stops and shows why instead of charging
   a different amount. The sale sends the same list prices that were shown. The success dialog shows points earned,
   offers applied and what is left on a gift card. Files: `pos/program_preview.dart`, `pos/offers_panel.dart`,
   `pos/bundle_picker.dart`; edits to `pos_controller`, `cart_panel`, `checkout_sheet`, `pos_page`.
2. **Exchange workflow screens**: `service/exchange_requests_page.dart` (list), `exchange_request_form_page.dart` (request from
   a sale, opened by "Request exchange" on the sale), `exchange_request_page.dart` (detail, approve, reject, goods received,
   inspect, complete, cancel, history). Completing shows what comes back, the new goods priced the way a sale is priced,
   and the difference to pay or refund; it goes through the same approval check as a return.
3. **CRM screens**: `crm/crm_page.dart` (overview with buying patterns and birthdays, saved segments, follow-ups, campaigns),
   `segment_builder.dart` (rules with a live count, save, tag everyone, send a campaign), `campaign_form.dart` (audience counts,
   message with placeholders, review before sending), `crm_activity_form.dart`, and the insight tab on the customer profile
   (`crm_customer_tab.dart`). The customer form has the marketing consent switch.
4. **Customer profile** has Warranty, Rewards (points, membership, ledger) and Insight tabs, each shown only to people who
   have the permission.
5. **Invoice, receipt and sale detail** print the bundle name on bundle lines, offers and savings, points used, points earned,
   and the gift card code on the payment line.
6. Fixed on the way: a held cart lost the product type, so a bundle in a held cart would have been treated as a plain product.

### Things to know
- **Offline.** Without a connection the cart shows the plain totals and a notice. The sale is queued and the server applies
  offers, coupons and points when it arrives, so the final total can be lower than the one shown. Gift cards need a
  connection and are refused while offline.
- A price list price is used only when it is not higher than the price the cart already shows (for example a wholesale
  price), and never replaces a price the cashier typed. The Charge button waits for the pricing to finish.
- A coupon the server refuses, or points that cannot be used, stop the sale with the reason. A coupon that is valid but gives
  nothing on this cart ("Not applied.") does not stop it.
- A bundle quantity with serial items must be chosen again when it changes, so the numbers always match the units.
- Campaigns need a message channel switched on in the message settings, and only go to customers who agreed to marketing.
- The Phase 4 permissions appear in the role editor and in the default roles. Existing businesses get them through 0023.

### Test on a device first
- Sell to a wholesale customer with a price list and compare the cart total with the invoice.
- Sell with a coupon, with points, and with part of the bill paid by a gift card.
- Add a bundle with an IMEI item, change its quantity, hold the cart and bring it back.
- Switch the phone to flight mode, sell, and check what the invoice says when the sale is sent.
- Request an exchange from a sale, approve it, receive, inspect and complete it, once with money to pay and once with a refund.
- Open a customer profile with each role and check which tabs appear. Build a segment, tag it, send a campaign to a test number.
- Print a receipt with a bundle, an offer and points on a thermal printer.

### Rules worth knowing
- Order of discounts on a sale: manual discounts, then promotions (the best single non-stacking offer plus any stacking
  ones), then the membership discount, then loyalty points as an invoice discount. A bundle line and a price list line are
  final prices: promotions and membership discounts are not added on top.
- A cashier without the discount right can never be taken below a product's minimum price by an offer (the offer is cut
  back). Bundles are checked against minimum prices when saved. Warranty repair billing is free by design.
- Points are earned on the paid share of a sale at the time of sale. A credit or installment balance paid later does not
  earn points. A return takes back its share of the points; a void takes back all points and gives back spent points.
- Gift card money is not sales income. Selling a card puts the money into the account the customer paid and takes the same
  amount out of the system account "Gift card", so the two cancel. Spending a card puts the amount into that account. Its
  balance is therefore minus what is still owed to card holders. Writing off an expired card is not counted as income.
- A sale paid in part with a gift card cannot be refunded in cash (return as customer credit instead).
- Service billing makes a normal sale: parts come from stock when billed, labour is a service item, covered parts are on the
  invoice with the full amount discounted so their cost shows as warranty cost.
- The loyalty program stays off until the owner enters the rates. Gift card validity (`gift_card_validity_months`) and the
  purchase order approval amount (`po_approval_amount`) are business settings entered by the owner (Offers and loyalty,
  settings button). Nothing is assumed.
- Marketing messages go only to customers with marketing consent (off by default) and through the Phase 3 message queue.
- The daily job (`app.daily_programs_all()`) is scheduled at 00:10 UTC only if pg_cron is switched on. Otherwise a manager
  can run it from the loyalty rules sheet.

### Decisions already given
- Late fee on overdue installments (rate, grace days and cap from settings) and the pg_cron jobs: built in the gap pass below.

## Gap pass - features that were missing from the plan: DATABASE DONE AND TESTED, APP SCREENS WRITTEN (not compiled)

This pass built what was still missing against the feature plan (parts 9.2, 10.1, 10.4, 20.4 and 24), the pg_cron jobs and push.

| Item | Database | App |
|------|----------|-----|
| Variable products (size, colour, model) | DONE and tested | UI WRITTEN |
| Reserved stock (hold for a customer; sales respect it) | DONE and tested | UI WRITTEN |
| Maximum stock and the stock availability list | DONE and tested | UI WRITTEN |
| Reorder suggestions and draft purchase orders (this is also the plan's "purchase suggestion") | DONE and tested | UI WRITTEN |
| Automatic late fee (rate, grace days, cap from settings), collection, waiver, report | DONE and tested | UI WRITTEN |
| Scheduled jobs: recurring expenses, alerts, late fees, held stock, loyalty (pg_cron) | DONE and tested (the jobs); pg_cron needs the extension switched on | UI WRITTEN (status and run-now page) |
| Customer credit limit and credit approval | DONE and tested | UI WRITTEN (customer profile, POS approval) |
| Sales commission (rules, earned when the customer pays, returns, voids, reversed payments, payout) | DONE and tested | UI WRITTEN |
| POS salesperson picker and "credit left" line | DONE and tested (the salesperson reaches the sale and earns the commission) | UI WRITTEN |
| Customer portal (link, public page) | DONE and tested | UI WRITTEN |
| Online payment link (create, claim, confirm, gateway settle) | DONE and tested | UI WRITTEN |
| E-commerce channel (API key, catalogue with live stock, order import) | DONE and tested | UI WRITTEN |
| Accounting export (account codes, balanced vouchers, CSV, Excel, PDF) | DONE and tested | UI WRITTEN |
| Push notifications | DONE and tested (who gets which push) | CODE WRITTEN, needs a Firebase project, never run |
| Edge Functions `payment-webhook`, `ecommerce-api`, `send-push` | n/a | CODE WRITTEN, never run (no Deno here) |

### Gap pass test suites (run with `run_dhaka.py`)
`scenario_gap_a.py` (60: variants, reservations, availability, reorder), `scenario_gap_b.py` (51: credit limit and approval,
commission, reservations used up by a sale), `scenario_gap_c.py` (61: late fees, scheduled jobs), `scenario_gap_d.py` (124: portal,
payment links, shop channel, accounting vouchers, push targets, tenant isolation, anonymous access) and
`scenario_commission_payment.py` (65: commission earned on payment, see below).
One older expectation was changed on purpose: `scenario_phase3_tools.py` now expects 16 alert types (the new `payment_claim`).

### What changed in older code
- Layers, not rewrites: `create_sale`, `void_sale` and `create_sales_return` have one more thin layer in front (the Phase 4 versions are
  now `app.create_sale_programs`, `app.void_sale_programs` and `app.create_sales_return_programs`). The layer checks the credit limit,
  uses up the buyer's reservations and records commission.
- Commission follows payment (migration 0036): `app.accrue_commission`, `app.reverse_commission_for_return` and
  `app.reverse_commission_for_void` were replaced by thin versions with the same names and arguments, so the sale, return and void
  layers did not change. A trigger on `sales` keeps the commission in line with what has been paid. `public.commission_summary` keeps
  its columns (earned is now what was booked as earned, returned is what was taken back).
- Two text patches that fail loudly if the text is not found: the stock check inside `create_sale` counts stock reserved for other
  customers, and two Phase 3 approval functions accept the new type `credit_limit`. One alert type (`payment_claim`) was added to
  `app.event_default`.
- The customer ledger entry type list gained `late_fee` (and keeps `finance_charge`; an early version of this pass dropped it, a
  service-charge installment sale caught it, and a test now guards it).
- App: the product query has a `sellable` flag (selling and buying screens leave out the variable parent), the product form has a
  Maximum stock field and sends variable parents to their own editor, the inventory page has an Availability tab, the approval guard
  can ask for a credit approval, the plan, invoice and customer screens have the new link and fee sections.
- Dark mode was removed: you asked for light only, and the app still offered Light, Dark and System. The app is now always light.

### Things to know
- Variants are ordinary products named like "Polo Shirt - M / Red". The POS lists each variant as its own tile; there is no
  size-and-colour picker grid yet. CSV import does not create variants.
- Reserved stock is enforced when selling (including exchanges and online orders), not when moving stock or adjusting it.
- A late fee is charged to the customer account, collected on its own receipt, and reported in the late fee report. It is not in the
  profit and loss statement. The fee base is the unpaid part of the installment when the fee is charged.
- Credit limit means the total a customer may owe (credit sales, installments, late fees). It applies to installment sales as well.
  The POS shows a "Credit left" line once a customer is chosen (cart and checkout), turns amber when the part of the sale that goes on
  credit is above what is left, and still offers an approval request when the sale is refused.
- Commission is earned when the customer pays. The most a sale can earn is kept when it is rung up (the rate and basis of each line).
  What has been earned so far is that amount, after returns, times the share of the sale that has been paid: one minus what is
  still due divided by what the customer owes on the sale (total plus installment service charge, less returns). A sale paid in
  full earns everything at once; a credit sale earns nothing until money comes in; a part payment earns a part. This covers the
  payment at the counter, customer payments, installment collections and the down payment.
- A reversed payment takes its share back as a `correction` entry; a return or void takes its share back as `return` or `void`. A
  return that is set against the due keeps the same paid share of what is left. Commission that was already paid out is never
  changed: a later take-back shows as a negative open amount and is netted in the next payout (a payout is refused while the
  balance is not above zero).
- Sales that were booked before this change earned their whole commission at the sale. Migration 0036 moves them over: an unpaid
  sale gets a `correction` entry taking the commission back until the customer pays. If some of it was already paid out, the open
  amount can show negative until later payments make up for it.
- "Waiting for payment" on the Commission page is commission on open sales that is not earned yet. It is not limited by the date
  range. A person without `commission.view` sees only their own figures.
- Paying it out records an expense called "Sales commission". The sale is credited to whoever rings it up unless a salesperson is
  chosen at the POS; any person who can use the POS can choose any active team member. Someone who is not an active team member
  earns nothing.
- A late fee is not commission and is not part of any commission.
- The accounting export lists what it does not cover (stock adjustments, transfers, account transfers, opening balances, gift cards,
  loyalty points, register differences, voided documents). See `docs/INTEGRATIONS.md`.
- Settings are owner-only (`settings.manage`): late fee, scheduled jobs. Integrations need `integrations.manage` (owner by default).
- Setup for gateways, the shop API, push and pg_cron: `docs/INTEGRATIONS.md` and `docs/PUSH_SETUP.md`.

### Test on a device first
- Make a variable product with two options, buy one variant, sell it, and look at the Availability tab.
- Reserve stock for a customer, then try to sell it to someone else (it must be refused) and to that customer (it must work).
- Switch the late fee on with a small rate, backdate an installment, press "Check for late fees now", then collect and waive one.
- Set a credit limit, sell above it as a cashier (approval request), approve as a manager, sell again.
- Create a portal link and a payment link and open both in a private browser window without signing in.
- Make a commission rule, sell on credit with a salesperson chosen at the POS, and check the Commission page shows it as waiting for
  payment; then collect part of the money and see the commission rise by the same share, and reverse that payment to see it fall.
- Choose a customer with a credit limit at the POS and check the "Credit left" line in the cart and again at checkout, including the
  amber warning when the sale goes above what is left.
- Pass `flutter pub get` first: `firebase_core` and `firebase_messaging` were added to `pubspec.yaml`. If push is not wanted yet, leave
  `PUSH_ENABLED` off and the app never touches Firebase.

### Decisions given
- Commission is earned when the customer pays (not at the sale): built, migration 0036.
- Late fee income stays out of the profit and loss statement and in its own report: no change.
- The POS gets a salesperson picker and a "credit left" line: built.

## Database migrations added in the gap pass
| File | What it holds |
|------|---------------|
| 0030_gap_inventory.sql | New permissions, variable products and variants, reserved stock, availability, reorder suggestions |
| 0031_gap_credit_commission.sql | Credit limit and approval, commission rules, accrual and payout, the sale layer |
| 0032_gap_late_fee_jobs.sql | Late fee settings, charging, collection, waiver, report; scheduled jobs and the pg_cron schedule |
| 0033_gap_portal_paylinks.sql | Customer portal links, online payment links, gateway settle, integration secrets |
| 0034_gap_integrations.sql | Sales channels and order import, accounting export, push targets |
| 0035_gap_grants.sql | Function privileges (what anonymous visitors, signed-in staff and the service role may run) |
| 0036_commission_on_payment.sql | Commission follows payment: basis table, share paid, sync function and trigger on sales, pending figures, move of older commission |
| 0037_reload_schema_cache.sql | Tells the Supabase API to reload its schema cache (run last, so new tables and functions are visible at once) |

## Database migrations added in Phase 2
| File | Content |
|------|---------|
| 0006_phase2_schema.sql | New permissions, tables, views, row level security |
| 0007_phase2_helpers.sql | Serial, IMEI and batch helpers |
| 0008_phase2_core.sql | Phase 1 functions extended (sale, void, return, purchase, adjust, reports) |
| 0009_installments.sql | Installment sale, collection, reschedule, reminders, reports |
| 0010_stock_returns.sql | Branches, transfers, purchase return, exchange, stock count, lookups, documents |
| 0011_cash.sql | Registers, shifts, entries, statements, day closing |
| 0012_phase2_grants.sql | Function privileges |
| 0013_documents_storage.sql | Private documents bucket (Supabase only) |
| 0014_phase2_finish.sql | Customer and plan views rebuilt, installment returns, return period, SKU rules, password check |

## Database migrations added in Phase 3
| File | Content |
|------|---------|
| 0015_phase3_schema.sql | New permissions, branch restriction, branch fields, pricing, approvals, notifications, messaging, saved reports, recurring expenses, import log, row level security for branch limits, report functions put behind the branch limit |
| 0016_phase3_branches_pricing.sql | Branch save, member branch assignment, branch and promo prices, effective prices, branch comparison, stock by location |
| 0017_phase3_reports.sql | Profit and loss, sales by dimension, discount, tax, returns, collections, purchases, expenses |
| 0018_phase3_aging_analytics.sql | Customer and supplier aging, payables with payment dates, top customers, analytics, sales series |
| 0019_phase3_approvals.sql | Approval rules, requests and decisions, gated functions (void, return, exchange, adjust, count, expense, sale), payment reversal |
| 0020_phase3_notifications.sql | Alert catalogue and settings, alert generation, customer message queue, templates, reminders, delivery hand-off |
| 0021_phase3_tools.sql | Recurring expenses, activity feed, bulk import and export, report builder, saved reports, layout, data policy |
| 0022_phase3_grants.sql | Function privileges, service-role only delivery functions |

Phase 1 and 2 functions were not rewritten. Where a rule had to sit in front of one (approvals, branch limits) the old
function was renamed into the `app` schema (`name_raw`) and a function with the same name was put in front of it.
Two small text patches were applied with a check that fails loudly if the target text changes: `create_sale` (listed
promotional prices do not need the discount permission) and the collection figures (reversed payments count).

## Database migrations added in Phase 4
| File | Content |
|------|---------|
| 0023_phase4_schema.sql | New permissions and default roles, columns on sales, sale lines, customers and accounts (system accounts), views rebuilt, all new tables, row level security |
| 0024_phase4_catalog_orders.sql | Bundles, price lists, supplier catalogue (filled by purchases), purchase orders and their report |
| 0025_phase4_programs.sql | Loyalty, membership, gift cards, promotions and coupons, the pricing engine |
| 0026_phase4_sale_integration.sql | `create_sale`, `void_sale`, `create_sales_return` extended; `evaluate_program` preview; warranties; daily upkeep |
| 0027_phase4_service_exchange.sql | Warranty look-up, service tickets and billing, exchange workflow, exchange guard for gift card sales |
| 0028_phase4_crm.sql | Customer insight, RFM, segments, tags, tasks, consent, campaigns |
| 0029_phase4_grants.sql | Function privileges and the optional pg_cron schedule |

Phase 1 to 3 functions were not rewritten. `create_sale`, `void_sale`, `create_sales_return` and `create_exchange` were put
behind a thin function of the same name (the Phase 3 versions are now `app.create_sale_gate`, `app.void_sale_gate`,
`app.create_sales_return_gate` and `app.create_exchange_gate`). Two small changes to older code: `app.is_listed_price` also
accepts prices the sale function has just authorised, and `app.check_account` refuses system accounts as a payment method.
One text patch (with a check that fails loudly): the minimum price rule in `create_sale` can be switched off for bundles and
warranty billing, only inside those transactions. Frontend: new files under `lib/features/marketing`, `orders`, `service`, `crm` and `pos`;
small edits to the router, More menu, product list, product form (bundles open their own editor), supplier page, role editor
and the account model (system accounts are hidden from payment pickers). Last pass: edits to the cart, checkout, customer profile and form, sale detail and invoice, plus `scenario_phase4_pos.py`. No migration changed.
