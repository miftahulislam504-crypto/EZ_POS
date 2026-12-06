import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';

import '../../core/data/providers.dart';
import '../../core/errors.dart';
import '../../core/export/report_export.dart';
import '../../core/models/app_user.dart';
import '../../core/theme/app_colors.dart';
import '../../core/utils/format.dart';
import '../../core/utils/json.dart';
import '../../core/widgets/date_range_bar.dart';
import '../../core/widgets/feedback.dart';
import '../../core/widgets/layout.dart';
import '../../core/widgets/report_view.dart';
import '../../core/widgets/surfaces.dart';
import 'report_pages_data.dart';

// ---------------------------------------------------------------- shared frame

class ReportData {
  const ReportData({required this.summary, required this.table, this.note, this.extra = const []});
  final List<SummaryItem> summary;
  final ExportTable table;
  final String? note;
  final List<Widget> extra;
}

/// Date range, branch filter, options, figures, table and export, in one layout every report shares.
class ReportFrame extends ConsumerWidget {
  const ReportFrame({
    super.key,
    required this.title,
    required this.data,
    required this.onRetry,
    this.range,
    this.onRange,
    this.controls = const [],
    this.showBranch = true,
    this.onRowTap,
    this.subtitle,
    this.presets,
  });

  final String title;
  final String? subtitle;
  final AsyncValue<ReportData> data;
  final VoidCallback onRetry;
  final DateRange? range;
  final ValueChanged<DateRange>? onRange;
  final List<RangePreset>? presets;
  final List<Widget> controls;
  final bool showBranch;
  final void Function(Map<String, dynamic> row)? onRowTap;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    return PageScaffold(
      title: title,
      subtitle: subtitle,
      body: ListView(
        padding: const EdgeInsets.fromLTRB(16, 8, 16, 40),
        children: [
          if (range != null && onRange != null) ...[
            DateRangeBar(
              value: range!,
              onChanged: onRange!,
              presets: presets ?? const [RangePreset.today, RangePreset.yesterday, RangePreset.last7, RangePreset.last30, RangePreset.thisMonth, RangePreset.custom],
            ),
            const SizedBox(height: 12),
          ],
          if (showBranch) ...[const BranchFilter(), const SizedBox(height: 12)],
          for (final w in controls) ...[w, const SizedBox(height: 12)],
          data.when(
            loading: () => const Padding(padding: EdgeInsets.only(top: 60), child: Center(child: CircularProgressIndicator())),
            error: (e, _) => ErrorState(message: friendlyError(e), onRetry: onRetry),
            data: (r) => Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                if (r.summary.isNotEmpty) ...[SummaryStrip(r.summary), const SizedBox(height: 14)],
                for (final w in r.extra) ...[w, const SizedBox(height: 14)],
                ReportTable(table: r.table, onRowTap: onRowTap),
                if (r.note != null) Padding(padding: const EdgeInsets.only(top: 10), child: Text(r.note!, style: context.text.bodySmall?.copyWith(color: context.colors.textMuted))),
                const SizedBox(height: 14),
                ExportBar(table: r.table),
              ],
            ),
          ),
        ],
      ),
    );
  }
}

RangeKey _key(DateRange? r, String? branch, [String opt = '']) =>
    (from: r?.fromIso ?? '', to: r?.toIso ?? '', branch: branch, opt: opt);

String _subtitle(DateRange? r) => r == null ? 'As of today' : r.label;

// ---------------------------------------------------------------- simple dated reports

/// A report that is a summary plus one table, with an optional option bar (grouping).
class SimpleReportPage extends ConsumerStatefulWidget {
  const SimpleReportPage({
    super.key,
    required this.title,
    required this.provider,
    required this.mapper,
    this.options = const [],
    this.initialOption = '',
    this.dated = true,
    this.onRowTap,
    this.presets,
  });

  final String title;
  final AutoDisposeFutureProviderFamily<Map<String, dynamic>, RangeKey> provider;
  final ReportData Function(Map<String, dynamic> json, String option, String subtitle) mapper;
  final List<(String, String)> options;
  final String initialOption;
  final bool dated;
  final void Function(BuildContext context, Map<String, dynamic> row)? onRowTap;
  final List<RangePreset>? presets;

  @override
  ConsumerState<SimpleReportPage> createState() => _SimpleReportPageState();
}

class _SimpleReportPageState extends ConsumerState<SimpleReportPage> {
  DateRange _range = DateRange.of(RangePreset.thisMonth);
  late String _option = widget.initialOption;

  @override
  Widget build(BuildContext context) {
    final branch = ref.watch(reportBranchProvider);
    final key = _key(widget.dated ? _range : null, branch, _option);
    final value = ref.watch(widget.provider(key));
    final sub = _subtitle(widget.dated ? _range : null);
    return ReportFrame(
      title: widget.title,
      subtitle: sub,
      range: widget.dated ? _range : null,
      onRange: (r) => setState(() => _range = r),
      presets: widget.presets,
      onRetry: () => ref.invalidate(widget.provider(key)),
      controls: [
        if (widget.options.isNotEmpty) ChoiceBar<String>(options: widget.options, value: _option, onChanged: (v) => setState(() => _option = v)),
      ],
      data: value.whenData((j) => widget.mapper(j, _option, sub)),
      onRowTap: widget.onRowTap == null ? null : (row) => widget.onRowTap!(context, row),
    );
  }
}

String _optLabel(List<(String, String)> options, String value) => options.firstWhere((o) => o.$1 == value, orElse: () => (value, value)).$2;

const _salesDims = <(String, String)>[
  ('day', 'Daily'),
  ('week', 'Weekly'),
  ('month', 'Monthly'),
  ('year', 'Yearly'),
  ('product', 'Product'),
  ('category', 'Category'),
  ('brand', 'Brand'),
  ('customer', 'Customer'),
  ('cashier', 'Cashier'),
  ('branch', 'Branch'),
  ('payment_method', 'Payment method'),
];

ReportData _salesByMapper(Map<String, dynamic> j, String option, String sub) {
  final s = asMap(j['summary']);
  final cols = [
    ExportColumn('label', _optLabel(_salesDims, option)),
    const ExportColumn('invoices', 'Invoices', type: ColType.number),
    const ExportColumn('quantity', 'Quantity', type: ColType.number),
    const ExportColumn('sales', 'Sales', type: ColType.money),
    const ExportColumn('returns', 'Returns', type: ColType.money),
    const ExportColumn('net_sales', 'Net sales', type: ColType.money),
    const ExportColumn('profit', 'Gross profit', type: ColType.money),
  ];
  return ReportData(
    summary: [
      SummaryItem('Sales', s['sales']),
      if (option != 'payment_method') SummaryItem('Returns', s['returns'], tone: Tone.warning),
      if (option != 'payment_method') SummaryItem('Net sales', s['net_sales'], tone: Tone.brand),
      if (option != 'payment_method') SummaryItem('Gross profit', s['profit'], tone: Tone.success),
      SummaryItem('Invoices', s['invoices'], type: ColType.number),
    ],
    table: ExportTable(title: 'Sales by ${_optLabel(_salesDims, option).toLowerCase()}', subtitle: sub, columns: cols, rows: asRows(j['rows']), totals: option == 'payment_method' ? null : {'invoices': s['invoices'], 'quantity': s['quantity'], 'sales': s['sales'], 'returns': s['returns'], 'net_sales': s['net_sales'], 'profit': s['profit']}),
    note: option == 'payment_method' ? (j['note'] as String?) : null,
  );
}

ReportData _discountsMapper(Map<String, dynamic> j, String option, String sub) {
  final s = asMap(j['summary']);
  return ReportData(
    summary: [
      SummaryItem('Discounted invoices', s['invoices'], type: ColType.number),
      SummaryItem('Item discounts', s['item_discount']),
      SummaryItem('Invoice discounts', s['invoice_discount']),
      SummaryItem('Total discount', s['discount'], tone: Tone.warning),
      SummaryItem('Average discount', s['avg_percent'], type: ColType.percent),
    ],
    table: ExportTable(title: 'Discount report', subtitle: sub, columns: const [
      ExportColumn('invoice_no', 'Invoice'),
      ExportColumn('date', 'Date', type: ColType.date),
      ExportColumn('customer', 'Customer'),
      ExportColumn('cashier', 'Cashier'),
      ExportColumn('branch', 'Branch'),
      ExportColumn('subtotal', 'Subtotal', type: ColType.money),
      ExportColumn('discount', 'Discount', type: ColType.money),
      ExportColumn('percent', 'Discount %', type: ColType.percent),
      ExportColumn('total', 'Total', type: ColType.money),
    ], rows: asRows(j['rows'])),
  );
}

ReportData _taxMapper(Map<String, dynamic> j, String option, String sub) {
  final s = asMap(j['summary']);
  return ReportData(
    summary: [
      SummaryItem('Taxable sales', s['taxable_sales']),
      SummaryItem('Tax collected', s['tax_collected']),
      SummaryItem('Tax returned', s['tax_returned'], tone: Tone.warning),
      SummaryItem('Net tax', s['net_tax'], tone: Tone.brand),
    ],
    table: ExportTable(title: 'Tax and VAT report', subtitle: sub, columns: const [
      ExportColumn('rate', 'Rate', type: ColType.percent),
      ExportColumn('taxable', 'Taxable', type: ColType.money),
      ExportColumn('tax', 'Tax', type: ColType.money),
      ExportColumn('returned_taxable', 'Returned taxable', type: ColType.money),
      ExportColumn('returned_tax', 'Returned tax', type: ColType.money),
      ExportColumn('net_tax', 'Net tax', type: ColType.money),
    ], rows: asRows(j['rows'])),
  );
}

ReportData _returnsMapper(Map<String, dynamic> j, String option, String sub) {
  final s = asMap(j['summary']);
  return ReportData(
    summary: [
      SummaryItem('Returns', s['returns'], type: ColType.number),
      SummaryItem('Value returned', s['total'], tone: Tone.warning),
      SummaryItem('Refunded', s['refunded']),
      SummaryItem('Taken off the due', s['adjusted_against_due']),
      SummaryItem('Kept as credit', s['kept_as_credit']),
    ],
    table: ExportTable(title: 'Returns and refunds', subtitle: sub, columns: const [
      ExportColumn('return_no', 'Return'),
      ExportColumn('date', 'Date', type: ColType.date),
      ExportColumn('invoice_no', 'Invoice'),
      ExportColumn('customer', 'Customer'),
      ExportColumn('by', 'By'),
      ExportColumn('branch', 'Branch'),
      ExportColumn('total', 'Value', type: ColType.money),
      ExportColumn('refund_amount', 'Refunded', type: ColType.money),
      ExportColumn('mode', 'Mode'),
      ExportColumn('reason', 'Reason'),
    ], rows: asRows(j['rows'])),
  );
}

const _collectionGroups = <(String, String)>[('day', 'Daily'), ('method', 'Payment method'), ('user', 'Collected by'), ('source', 'Type'), ('branch', 'Branch')];

ReportData _collectionsMapper(Map<String, dynamic> j, String option, String sub) {
  final s = asMap(j['summary']);
  return ReportData(
    summary: [SummaryItem('Collected', s['collected'], tone: Tone.success), SummaryItem('Transactions', s['transactions'], type: ColType.number)],
    table: ExportTable(title: 'Collections by ${_optLabel(_collectionGroups, option).toLowerCase()}', subtitle: sub, columns: [
      ExportColumn('label', _optLabel(_collectionGroups, option)),
      const ExportColumn('transactions', 'Transactions', type: ColType.number),
      const ExportColumn('amount', 'Amount', type: ColType.money),
    ], rows: asRows(j['rows']), totals: {'transactions': s['transactions'], 'amount': s['collected']}),
    note: 'Money received at the counter, due payments and installments, less refunds paid back on voided sales and reversed payments.',
  );
}

const _purchaseDims = <(String, String)>[('supplier', 'Supplier'), ('product', 'Product'), ('day', 'Daily'), ('month', 'Monthly'), ('branch', 'Branch')];

ReportData _purchasesMapper(Map<String, dynamic> j, String option, String sub) {
  final s = asMap(j['summary']);
  return ReportData(
    summary: [
      SummaryItem('Purchases', s['purchases'], type: ColType.number),
      SummaryItem('Total', s['total'], tone: Tone.brand),
      SummaryItem('Paid', s['paid'], tone: Tone.success),
      SummaryItem('Still to pay', s['due'], tone: Tone.warning),
      SummaryItem('Returned to suppliers', s['returns']),
    ],
    table: ExportTable(title: 'Purchases by ${_optLabel(_purchaseDims, option).toLowerCase()}', subtitle: sub, columns: [
      ExportColumn('label', _optLabel(_purchaseDims, option)),
      const ExportColumn('purchases', 'Purchases', type: ColType.number),
      if (option == 'product') const ExportColumn('quantity', 'Quantity', type: ColType.number),
      const ExportColumn('total', 'Total', type: ColType.money),
      if (option != 'product') const ExportColumn('paid', 'Paid', type: ColType.money),
      if (option != 'product') const ExportColumn('due', 'Due', type: ColType.money),
    ], rows: asRows(j['rows'])),
  );
}

const _expenseDims = <(String, String)>[('category', 'Category'), ('branch', 'Branch'), ('employee', 'Entered by'), ('account', 'Paid from'), ('month', 'Monthly'), ('day', 'Daily')];

ReportData _expensesMapper(Map<String, dynamic> j, String option, String sub) {
  final s = asMap(j['summary']);
  return ReportData(
    summary: [
      SummaryItem('Approved expenses', s['total'], tone: Tone.warning),
      SummaryItem('Entries', s['count'], type: ColType.number),
      SummaryItem('Waiting for approval', s['pending']),
      SummaryItem('Voided', s['void']),
    ],
    table: ExportTable(title: 'Expenses by ${_optLabel(_expenseDims, option).toLowerCase()}', subtitle: sub, columns: [
      ExportColumn('label', _optLabel(_expenseDims, option)),
      const ExportColumn('count', 'Entries', type: ColType.number),
      const ExportColumn('amount', 'Amount', type: ColType.money),
    ], rows: asRows(j['rows']), totals: {'count': s['count'], 'amount': s['total']}),
  );
}

ReportData _topCustomersMapper(Map<String, dynamic> j, String option, String sub) {
  final s = asMap(j['summary']);
  return ReportData(
    summary: [SummaryItem('Customers who bought', s['customers'], type: ColType.number), SummaryItem('Net sales', s['net_sales'], tone: Tone.brand)],
    table: ExportTable(title: 'Top customers', subtitle: sub, columns: const [
      ExportColumn('name', 'Customer'),
      ExportColumn('phone', 'Phone'),
      ExportColumn('invoices', 'Invoices', type: ColType.number),
      ExportColumn('sales', 'Sales', type: ColType.money),
      ExportColumn('returns', 'Returns', type: ColType.money),
      ExportColumn('net_sales', 'Net sales', type: ColType.money),
      ExportColumn('profit', 'Profit', type: ColType.money),
      ExportColumn('avg_ticket', 'Average invoice', type: ColType.money),
      ExportColumn('last_sale', 'Last purchase', type: ColType.date),
      ExportColumn('balance', 'Balance', type: ColType.money),
      ExportColumn('share_pct', 'Share', type: ColType.percent),
    ], rows: asRows(j['rows'])),
  );
}

ReportData _agingMapper(Map<String, dynamic> j, String option, String sub) {
  final s = asMap(j['summary']);
  return ReportData(
    summary: [
      SummaryItem('Total due', s['total_due'], tone: Tone.warning),
      SummaryItem('Not yet due', s['not_due']),
      SummaryItem('0 to 30 days', s['d0_30']),
      SummaryItem('31 to 60 days', s['d31_60']),
      SummaryItem('61 to 90 days', s['d61_90'], tone: Tone.warning),
      SummaryItem('Over 90 days', s['d90_plus'], tone: Tone.danger),
      SummaryItem('Other on ledger', s['other']),
      SummaryItem('Advances held', s['advance'], tone: Tone.info),
    ],
    table: ExportTable(title: 'Customer due aging', subtitle: 'As of ${j['as_of']}', columns: const [
      ExportColumn('name', 'Customer'),
      ExportColumn('phone', 'Phone'),
      ExportColumn('not_due', 'Not due', type: ColType.money),
      ExportColumn('d0_30', '0-30', type: ColType.money),
      ExportColumn('d31_60', '31-60', type: ColType.money),
      ExportColumn('d61_90', '61-90', type: ColType.money),
      ExportColumn('d90_plus', '90+', type: ColType.money),
      ExportColumn('other', 'Other', type: ColType.money),
      ExportColumn('total', 'Total due', type: ColType.money),
      ExportColumn('oldest_days', 'Oldest (days)', type: ColType.number),
    ], rows: asRows(j['rows']), totals: {'not_due': s['not_due'], 'd0_30': s['d0_30'], 'd31_60': s['d31_60'], 'd61_90': s['d61_90'], 'd90_plus': s['d90_plus'], 'other': s['other'], 'total': s['total_due']}),
    note: 'Invoices age from the invoice date. Installments age from each unpaid installment\'s due date and stay in "Not due" until then. '
        '"Other" is ledger balance that is not an open invoice, such as an opening balance. With a branch selected only that branch\'s invoices are counted.',
  );
}

ReportData _invoiceDuesMapper(Map<String, dynamic> j, String option, String sub) {
  final s = asMap(j['summary']);
  return ReportData(
    summary: [SummaryItem('Open invoices', s['invoices'], type: ColType.number), SummaryItem('Total due', s['total_due'], tone: Tone.warning)],
    table: ExportTable(title: 'Invoice dues', subtitle: 'As of ${j['as_of']}', columns: const [
      ExportColumn('invoice_no', 'Invoice'),
      ExportColumn('date', 'Date', type: ColType.date),
      ExportColumn('customer', 'Customer'),
      ExportColumn('phone', 'Phone'),
      ExportColumn('branch', 'Branch'),
      ExportColumn('total', 'Total', type: ColType.money),
      ExportColumn('paid', 'Paid', type: ColType.money),
      ExportColumn('due', 'Due', type: ColType.money),
      ExportColumn('age_days', 'Age (days)', type: ColType.number),
      ExportColumn('bucket', 'Bucket'),
    ], rows: asRows(j['rows']), totals: {'total': null, 'due': s['total_due']}),
  );
}

ReportData _supplierAgingMapper(Map<String, dynamic> j, String option, String sub) {
  final s = asMap(j['summary']);
  return ReportData(
    summary: [
      SummaryItem('Total payable', s['total_payable'], tone: Tone.warning),
      SummaryItem('0 to 30 days', s['d0_30']),
      SummaryItem('31 to 60 days', s['d31_60']),
      SummaryItem('61 to 90 days', s['d61_90'], tone: Tone.warning),
      SummaryItem('Over 90 days', s['d90_plus'], tone: Tone.danger),
      SummaryItem('Past the payment date', s['past_due_date'], tone: Tone.danger),
      SummaryItem('Advances paid', s['advance'], tone: Tone.info),
    ],
    table: ExportTable(title: 'Supplier payable aging', subtitle: 'As of ${j['as_of']}', columns: const [
      ExportColumn('name', 'Supplier'),
      ExportColumn('phone', 'Phone'),
      ExportColumn('d0_30', '0-30', type: ColType.money),
      ExportColumn('d31_60', '31-60', type: ColType.money),
      ExportColumn('d61_90', '61-90', type: ColType.money),
      ExportColumn('d90_plus', '90+', type: ColType.money),
      ExportColumn('other', 'Other', type: ColType.money),
      ExportColumn('past_due_date', 'Past payment date', type: ColType.money),
      ExportColumn('total', 'Total payable', type: ColType.money),
    ], rows: asRows(j['rows']), totals: {'d0_30': s['d0_30'], 'd31_60': s['d31_60'], 'd61_90': s['d61_90'], 'd90_plus': s['d90_plus'], 'other': s['other'], 'past_due_date': s['past_due_date'], 'total': s['total_payable']}),
    note: 'Bills age from the purchase date. "Other" is supplier ledger balance that is not an open bill, such as an opening balance.',
  );
}

ReportData _payablesMapper(Map<String, dynamic> j, String option, String sub) {
  final s = asMap(j['summary']);
  return ReportData(
    summary: [
      SummaryItem('Open bills', s['bills'], type: ColType.number),
      SummaryItem('Total due', s['total_due'], tone: Tone.warning),
      SummaryItem('Overdue', s['overdue'], tone: Tone.danger),
      SummaryItem('Due in 7 days', s['due_in_7_days']),
      SummaryItem('No payment date', s['no_date']),
    ],
    table: ExportTable(title: 'Supplier payables', subtitle: 'As of ${j['as_of']}', columns: const [
      ExportColumn('supplier', 'Supplier'),
      ExportColumn('purchase_no', 'Purchase'),
      ExportColumn('supplier_invoice_no', 'Supplier invoice'),
      ExportColumn('purchase_date', 'Bought on', type: ColType.date),
      ExportColumn('due_date', 'Pay by', type: ColType.date),
      ExportColumn('total', 'Total', type: ColType.money),
      ExportColumn('paid', 'Paid', type: ColType.money),
      ExportColumn('due', 'Due', type: ColType.money),
      ExportColumn('days_late', 'Days late', type: ColType.number),
    ], rows: asRows(j['rows'])),
    note: 'Days late is negative while the payment date is still ahead. Set a payment date on a purchase or give the supplier credit days to fill this in.',
  );
}

void _openCustomer(BuildContext context, Map<String, dynamic> row) {
  final id = row['customer_id'];
  if (id != null) context.push('/customers/$id');
}

class SalesByPage extends StatelessWidget {
  const SalesByPage({super.key, this.initial = 'day'});
  final String initial;
  @override
  Widget build(BuildContext context) => SimpleReportPage(title: 'Sales reports', provider: salesByProvider, mapper: _salesByMapper, options: _salesDims, initialOption: initial);
}

class DiscountReportPage extends StatelessWidget {
  const DiscountReportPage({super.key});
  @override
  Widget build(BuildContext context) => SimpleReportPage(title: 'Discount report', provider: discountsReportProvider, mapper: _discountsMapper);
}

class TaxReportPage extends StatelessWidget {
  const TaxReportPage({super.key});
  @override
  Widget build(BuildContext context) => SimpleReportPage(title: 'Tax and VAT report', provider: taxReportProvider, mapper: _taxMapper);
}

class ReturnsReportPage extends StatelessWidget {
  const ReturnsReportPage({super.key});
  @override
  Widget build(BuildContext context) => SimpleReportPage(title: 'Returns and refunds', provider: returnsReportProvider, mapper: _returnsMapper);
}

class CollectionsReportPage extends StatelessWidget {
  const CollectionsReportPage({super.key});
  @override
  Widget build(BuildContext context) => SimpleReportPage(title: 'Collection report', provider: collectionsReportProvider, mapper: _collectionsMapper, options: _collectionGroups, initialOption: 'day');
}

class PurchasesReportPage extends StatelessWidget {
  const PurchasesReportPage({super.key});
  @override
  Widget build(BuildContext context) => SimpleReportPage(title: 'Purchase report', provider: purchasesReportProvider, mapper: _purchasesMapper, options: _purchaseDims, initialOption: 'supplier');
}

class ExpensesReportPage extends StatelessWidget {
  const ExpensesReportPage({super.key});
  @override
  Widget build(BuildContext context) => SimpleReportPage(title: 'Expense report', provider: expensesReportProvider, mapper: _expensesMapper, options: _expenseDims, initialOption: 'category');
}

class TopCustomersPage extends StatelessWidget {
  const TopCustomersPage({super.key});
  @override
  Widget build(BuildContext context) => SimpleReportPage(title: 'Top customers', provider: topCustomersProvider, mapper: _topCustomersMapper, onRowTap: _openCustomer);
}

class CustomerAgingPage extends StatelessWidget {
  const CustomerAgingPage({super.key});
  @override
  Widget build(BuildContext context) => SimpleReportPage(title: 'Customer due aging', provider: customerAgingProvider, mapper: _agingMapper, dated: false, onRowTap: _openCustomer);
}

class InvoiceDuesPage extends StatelessWidget {
  const InvoiceDuesPage({super.key});
  @override
  Widget build(BuildContext context) => SimpleReportPage(title: 'Invoice dues', provider: invoiceDuesProvider, mapper: _invoiceDuesMapper, dated: false);
}

class SupplierAgingPage extends StatelessWidget {
  const SupplierAgingPage({super.key});
  @override
  Widget build(BuildContext context) => SimpleReportPage(title: 'Supplier payable aging', provider: supplierAgingProvider, mapper: _supplierAgingMapper, dated: false);
}

class SupplierPayablesPage extends StatelessWidget {
  const SupplierPayablesPage({super.key});
  @override
  Widget build(BuildContext context) => SimpleReportPage(title: 'Supplier payables', provider: supplierPayablesProvider, mapper: _payablesMapper, dated: false);
}

// ---------------------------------------------------------------- profit and loss

const _plGroups = <(String, String)>[
  ('none', 'Statement'),
  ('product', 'Product'),
  ('category', 'Category'),
  ('brand', 'Brand'),
  ('branch', 'Branch'),
  ('day', 'Daily'),
  ('month', 'Monthly'),
];

class ProfitLossPage extends ConsumerStatefulWidget {
  const ProfitLossPage({super.key});
  @override
  ConsumerState<ProfitLossPage> createState() => _ProfitLossPageState();
}

class _ProfitLossPageState extends ConsumerState<ProfitLossPage> {
  DateRange _range = DateRange.of(RangePreset.thisMonth);
  String _group = 'none';

  ReportData _map(Map<String, dynamic> j, String sub) {
    final s = asMap(j['summary']);
    final lines = <(String, dynamic, bool)>[
      ('Gross sales (tax included)', s['gross_sales'], false),
      ('Less: sales returns', -dbl(s['sales_returns']), false),
      ('Net sales', s['net_sales'], true),
      ('Tax included in net sales', s['tax'], false),
      ('Revenue (excluding tax)', s['revenue'], true),
      ('Less: cost of goods sold', -dbl(s['cogs']), false),
      ('Gross profit', s['gross_profit'], true),
      ('Add: installment service charges', s['service_charges'], false),
      ('Less: operating expenses', -dbl(s['expenses']), false),
      ('Less: stock written off (damage, loss, expiry)', -dbl(s['write_offs']), false),
      ('Net profit', s['net_profit'], true),
    ];
    final statement = ExportTable(
      title: 'Profit and loss',
      subtitle: sub,
      columns: const [ExportColumn('line', 'Line'), ExportColumn('amount', 'Amount', type: ColType.money)],
      rows: [for (final l in lines) {'line': l.$1, 'amount': l.$2}],
    );
    final table = _group == 'none'
        ? statement
        : ExportTable(
            title: 'Profit and loss by ${_optLabel(_plGroups, _group).toLowerCase()}',
            subtitle: sub,
            columns: [
              ExportColumn('label', _optLabel(_plGroups, _group)),
              const ExportColumn('sales', 'Sales', type: ColType.money),
              const ExportColumn('returns', 'Returns', type: ColType.money),
              const ExportColumn('net_sales', 'Net sales', type: ColType.money),
              const ExportColumn('cogs', 'Cost', type: ColType.money),
              const ExportColumn('gross_profit', 'Gross profit', type: ColType.money),
              const ExportColumn('margin_pct', 'Margin', type: ColType.percent),
              if (!['product', 'category', 'brand'].contains(_group)) const ExportColumn('expenses', 'Expenses', type: ColType.money),
              const ExportColumn('write_offs', 'Written off', type: ColType.money),
              if (!['product', 'category', 'brand'].contains(_group)) const ExportColumn('net_profit', 'Net profit', type: ColType.money),
            ],
            rows: asRows(j['rows']),
            totals: {'sales': s['gross_sales'], 'returns': s['sales_returns'], 'net_sales': s['net_sales'], 'cogs': s['cogs'], 'gross_profit': s['gross_profit'], 'margin_pct': s['margin_pct'], 'expenses': s['expenses'], 'write_offs': s['write_offs'], 'net_profit': s['net_profit']},
          );
    return ReportData(
      summary: [
        SummaryItem('Net sales', s['net_sales'], tone: Tone.brand),
        SummaryItem('Gross profit', s['gross_profit'], tone: Tone.success),
        SummaryItem('Margin', s['margin_pct'], type: ColType.percent),
        SummaryItem('Expenses', s['expenses'], tone: Tone.warning),
        SummaryItem('Net profit', s['net_profit'], tone: dbl(s['net_profit']) >= 0 ? Tone.success : Tone.danger),
      ],
      table: table,
      note: 'Cost of goods sold uses the cost recorded at the time of each sale. Returns reduce sales and cost. '
          'Product, category and brand views stop at gross profit less write-offs because expenses cannot be traced to a product.',
    );
  }

  @override
  Widget build(BuildContext context) {
    final branch = ref.watch(reportBranchProvider);
    final key = _key(_range, branch, _group);
    final value = ref.watch(profitLossProvider(key));
    final sub = _range.label;
    return ReportFrame(
      title: 'Profit and loss',
      subtitle: sub,
      range: _range,
      onRange: (r) => setState(() => _range = r),
      onRetry: () => ref.invalidate(profitLossProvider(key)),
      controls: [ChoiceBar<String>(options: _plGroups, value: _group, onChanged: (v) => setState(() => _group = v))],
      data: value.whenData((j) => _map(j, sub)),
    );
  }
}

// ---------------------------------------------------------------- location reports

class BranchComparisonPage extends ConsumerStatefulWidget {
  const BranchComparisonPage({super.key});
  @override
  ConsumerState<BranchComparisonPage> createState() => _BranchComparisonPageState();
}

class _BranchComparisonPageState extends ConsumerState<BranchComparisonPage> {
  DateRange _range = DateRange.of(RangePreset.thisMonth);

  @override
  Widget build(BuildContext context) {
    final key = _key(_range, null);
    final value = ref.watch(branchComparisonProvider(key));
    final sub = _range.label;
    return ReportFrame(
      title: 'Branch comparison',
      subtitle: sub,
      range: _range,
      onRange: (r) => setState(() => _range = r),
      showBranch: false,
      onRetry: () => ref.invalidate(branchComparisonProvider(key)),
      data: value.whenData((rows) {
        double sum(String k) => rows.fold<double>(0, (a, r) => a + dbl(r[k]));
        return ReportData(
          summary: [
            SummaryItem('Sales', sum('sales'), tone: Tone.brand),
            SummaryItem('Gross profit', sum('gross_profit'), tone: Tone.success),
            SummaryItem('Expenses', sum('expenses'), tone: Tone.warning),
            SummaryItem('Customer due', sum('customer_due')),
            SummaryItem('Stock value', sum('stock_value')),
          ],
          table: ExportTable(title: 'Branch comparison', subtitle: sub, columns: const [
            ExportColumn('name', 'Location'),
            ExportColumn('kind', 'Type'),
            ExportColumn('invoices', 'Invoices', type: ColType.number),
            ExportColumn('sales', 'Sales', type: ColType.money),
            ExportColumn('returns', 'Returns', type: ColType.money),
            ExportColumn('gross_profit', 'Gross profit', type: ColType.money),
            ExportColumn('expenses', 'Expenses', type: ColType.money),
            ExportColumn('purchases', 'Purchases', type: ColType.money),
            ExportColumn('customer_due', 'Customer due', type: ColType.money),
            ExportColumn('stock_value', 'Stock value', type: ColType.money),
          ], rows: rows, totals: {'invoices': sum('invoices'), 'sales': sum('sales'), 'returns': sum('returns'), 'gross_profit': sum('gross_profit'), 'expenses': sum('expenses'), 'purchases': sum('purchases'), 'customer_due': sum('customer_due'), 'stock_value': sum('stock_value')}),
          note: 'Customer due is the unpaid part of invoices made at each location. Expenses are those entered for the location; expenses with no location are not listed here.',
        );
      }),
    );
  }
}

class StockByLocationPage extends ConsumerWidget {
  const StockByLocationPage({super.key});

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final value = ref.watch(stockByLocationProvider);
    return ReportFrame(
      title: 'Stock by location',
      showBranch: false,
      onRetry: () => ref.invalidate(stockByLocationProvider),
      data: value.whenData((rows) {
        double sum(String k) => rows.fold<double>(0, (a, r) => a + dbl(r[k]));
        return ReportData(
          summary: [
            SummaryItem('Stock value', sum('stock_value'), tone: Tone.brand),
            SummaryItem('Units', sum('units'), type: ColType.number),
            SummaryItem('Out of stock lines', sum('out_of_stock'), type: ColType.number, tone: Tone.danger),
            SummaryItem('Low stock lines', sum('low_stock'), type: ColType.number, tone: Tone.warning),
          ],
          table: ExportTable(title: 'Stock by location', columns: const [
            ExportColumn('name', 'Location'),
            ExportColumn('kind', 'Type'),
            ExportColumn('products_in_stock', 'Products in stock', type: ColType.number),
            ExportColumn('units', 'Units', type: ColType.number),
            ExportColumn('stock_value', 'Stock value (cost)', type: ColType.money),
            ExportColumn('low_stock', 'Low stock', type: ColType.number),
            ExportColumn('out_of_stock', 'Out of stock', type: ColType.number),
            ExportColumn('damaged_units', 'Damaged units', type: ColType.number),
          ], rows: rows, totals: {'products_in_stock': sum('products_in_stock'), 'units': sum('units'), 'stock_value': sum('stock_value'), 'low_stock': sum('low_stock'), 'out_of_stock': sum('out_of_stock'), 'damaged_units': sum('damaged_units')}),
        );
      }),
    );
  }
}

// ---------------------------------------------------------------- analytics

class AnalyticsPage extends ConsumerStatefulWidget {
  const AnalyticsPage({super.key});
  @override
  ConsumerState<AnalyticsPage> createState() => _AnalyticsPageState();
}

class _AnalyticsPageState extends ConsumerState<AnalyticsPage> {
  DateRange _range = DateRange.of(RangePreset.last30);
  int _tab = 0;

  Widget _delta(BuildContext context, String label, dynamic now, dynamic before, {bool money = true, bool percent = false, bool higherIsBetter = true}) {
    final c = context.colors;
    final a = dbl(now), b = dbl(before);
    final change = b == 0 ? (a == 0 ? 0.0 : null) : (a - b) / b.abs() * 100;
    final good = change == null || change == 0 ? null : ((change > 0) == higherIsBetter);
    final color = good == null ? c.textMuted : (good ? c.success : c.danger);
    return AppCard(
      padding: const EdgeInsets.all(14),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Text(label, style: context.text.labelMedium?.copyWith(color: c.textMuted)),
          const SizedBox(height: 6),
          Text(percent ? Fmt.pct(a) : (money ? Fmt.money(a) : Fmt.whole(a.round())), style: context.text.titleMedium?.copyWith(fontWeight: FontWeight.w800)),
          const SizedBox(height: 4),
          Text(
            change == null ? 'New' : '${change >= 0 ? '+' : ''}${change.toStringAsFixed(1)}% vs previous',
            style: context.text.bodySmall?.copyWith(color: color, fontWeight: FontWeight.w700),
          ),
        ],
      ),
    );
  }

  Widget _bars(BuildContext context, List<Map<String, dynamic>> rows, String labelKey, {String Function(dynamic)? label}) {
    final c = context.colors;
    final maxV = rows.fold<double>(0, (m, r) => dbl(r['sales']) > m ? dbl(r['sales']) : m);
    return SizedBox(
      height: 150,
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.end,
        children: [
          for (final r in rows)
            Expanded(
              child: Tooltip(
                message: '${label != null ? label(r[labelKey]) : r[labelKey]}: ${Fmt.money(dbl(r['sales']))} (${r['invoices']} invoices)',
                child: Column(
                  mainAxisAlignment: MainAxisAlignment.end,
                  children: [
                    Container(
                      margin: const EdgeInsets.symmetric(horizontal: 2),
                      height: maxV <= 0 ? 2 : (110 * dbl(r['sales']) / maxV).clamp(2, 110).toDouble(),
                      decoration: BoxDecoration(color: c.primary, borderRadius: const BorderRadius.vertical(top: Radius.circular(4))),
                    ),
                    const SizedBox(height: 4),
                    Text(label != null ? label(r[labelKey]) : '${r[labelKey]}', style: context.text.labelSmall?.copyWith(color: c.textMuted), maxLines: 1, overflow: TextOverflow.clip),
                  ],
                ),
              ),
            ),
        ],
      ),
    );
  }

  Widget _overview(BuildContext context, Map<String, dynamic> j) {
    final cur = asMap(j['current']);
    final prev = asMap(j['previous']);
    final c = context.colors;
    final category = asRows(j['category_share']);
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        LayoutBuilder(builder: (context, box) {
          final per = box.maxWidth >= 900 ? 4 : (box.maxWidth >= 560 ? 3 : 2);
          final w = (box.maxWidth - (per - 1) * 10) / per;
          Widget cell(Widget child) => SizedBox(width: w, child: child);
          return Wrap(spacing: 10, runSpacing: 10, children: [
            cell(_delta(context, 'Sales', cur['sales'], prev['sales'])),
            cell(_delta(context, 'Net sales', cur['net_sales'], prev['net_sales'])),
            cell(_delta(context, 'Invoices', cur['invoices'], prev['invoices'], money: false)),
            cell(_delta(context, 'Average invoice', cur['avg_basket'], prev['avg_basket'])),
            cell(_delta(context, 'Gross profit', cur['gross_profit'], prev['gross_profit'])),
            cell(_delta(context, 'Margin', cur['margin_pct'], prev['margin_pct'], percent: true)),
            cell(_delta(context, 'Discounts given', cur['discount'], prev['discount'], higherIsBetter: false)),
            cell(_delta(context, 'Items sold', cur['items'], prev['items'], money: false)),
            cell(_delta(context, 'New customers', cur['new_customers'], prev['new_customers'], money: false)),
            cell(_delta(context, 'Customers who bought', cur['active_customers'], prev['active_customers'], money: false)),
            cell(_delta(context, 'Repeat customers', cur['repeat_customers'], prev['repeat_customers'], money: false)),
          ]);
        }),
        const SizedBox(height: 6),
        Text('Compared with ${j['previous_from']} to ${j['previous_to']}.', style: context.text.bodySmall?.copyWith(color: c.textMuted)),
        const SizedBox(height: 16),
        const SectionHeader('Sales by weekday', padding: EdgeInsets.zero),
        const SizedBox(height: 8),
        AppCard(child: _bars(context, asRows(j['by_weekday']), 'label')),
        const SizedBox(height: 16),
        const SectionHeader('Sales by hour of day', padding: EdgeInsets.zero),
        const SizedBox(height: 8),
        AppCard(child: _bars(context, asRows(j['by_hour']), 'hour', label: (h) => '$h')),
        const SizedBox(height: 16),
        const SectionHeader('Category share', padding: EdgeInsets.zero),
        const SizedBox(height: 8),
        if (category.isEmpty)
          const EmptyState(icon: Icons.pie_chart_outline_rounded, title: 'No sales in this period')
        else
          AppCard(
            child: Column(
              children: [
                for (final r in category.take(10))
                  Padding(
                    padding: const EdgeInsets.symmetric(vertical: 6),
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Row(children: [
                          Expanded(child: Text('${r['label']}', style: context.text.bodyMedium?.copyWith(fontWeight: FontWeight.w700))),
                          Text('${Fmt.money(dbl(r['sales']))}  |  ${Fmt.pct(dbl(r['pct']))}', style: context.text.bodySmall?.copyWith(color: c.textMuted)),
                        ]),
                        const SizedBox(height: 4),
                        ClipRRect(borderRadius: BorderRadius.circular(4), child: LinearProgressIndicator(value: (dbl(r['pct']) / 100).clamp(0.0, 1.0), minHeight: 6, backgroundColor: c.surfaceMuted, color: c.primary)),
                      ],
                    ),
                  ),
              ],
            ),
          ),
      ],
    );
  }

  Widget _products(BuildContext context, Map<String, dynamic> j, String sub) {
    final t = asMap(j['turnover']);
    final abc = asRows(j['abc']);
    final dead = asRows(j['dead_stock']);
    final abcTable = ExportTable(title: 'Product ABC analysis', subtitle: sub, columns: const [
      ExportColumn('class', 'Class'),
      ExportColumn('name', 'Product'),
      ExportColumn('quantity', 'Quantity', type: ColType.number),
      ExportColumn('revenue', 'Revenue', type: ColType.money),
      ExportColumn('profit', 'Profit', type: ColType.money),
      ExportColumn('share_pct', 'Share', type: ColType.percent),
      ExportColumn('cumulative_pct', 'Cumulative', type: ColType.percent),
    ], rows: abc);
    final deadTable = ExportTable(title: 'Unsold stock', subtitle: sub, columns: const [
      ExportColumn('name', 'Product'),
      ExportColumn('sku', 'SKU'),
      ExportColumn('quantity', 'On hand', type: ColType.number),
      ExportColumn('stock_value', 'Stock value', type: ColType.money),
      ExportColumn('last_sale', 'Last sold', type: ColType.date),
      ExportColumn('days_since_sale', 'Days since sale', type: ColType.number),
    ], rows: dead);
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        SummaryStrip([
          SummaryItem('Cost of goods sold', t['cogs']),
          SummaryItem('Stock value', t['stock_value']),
          SummaryItem('Stock turns', t['turns'], type: ColType.number, tone: Tone.brand),
          SummaryItem('Days of stock', t['days_of_stock'], type: ColType.number),
        ]),
        const SizedBox(height: 16),
        const SectionHeader('ABC analysis', subtitle: 'A makes the first 80% of revenue, B the next 15%, C the rest.', padding: EdgeInsets.zero),
        const SizedBox(height: 8),
        ReportTable(table: abcTable, emptyMessage: 'No sales in this period.'),
        const SizedBox(height: 10),
        ExportBar(table: abcTable),
        const SizedBox(height: 20),
        const SectionHeader('Stock that is not selling', subtitle: 'In stock with no sale for 60 days or more.', padding: EdgeInsets.zero),
        const SizedBox(height: 8),
        ReportTable(table: deadTable, emptyMessage: 'Everything in stock has sold recently.'),
        const SizedBox(height: 10),
        ExportBar(table: deadTable),
      ],
    );
  }

  @override
  Widget build(BuildContext context) {
    final branch = ref.watch(reportBranchProvider);
    final key = _key(_range, branch, '60');
    final sub = _range.label;
    return PageScaffold(
      title: 'Analytics',
      subtitle: sub,
      body: ListView(
        padding: const EdgeInsets.fromLTRB(16, 8, 16, 40),
        children: [
          DateRangeBar(value: _range, onChanged: (r) => setState(() => _range = r)),
          const SizedBox(height: 12),
          const BranchFilter(),
          const SizedBox(height: 12),
          ChoiceBar<int>(options: const [(0, 'Overview'), (1, 'Products and stock')], value: _tab, onChanged: (v) => setState(() => _tab = v)),
          const SizedBox(height: 14),
          if (_tab == 0)
            AsyncBody<Map<String, dynamic>>(
              value: ref.watch(analyticsOverviewProvider(key)),
              onRetry: () => ref.invalidate(analyticsOverviewProvider(key)),
              loading: const Padding(padding: EdgeInsets.only(top: 60), child: Center(child: CircularProgressIndicator())),
              builder: (j) => _overview(context, j),
            )
          else
            AsyncBody<Map<String, dynamic>>(
              value: ref.watch(analyticsProductsProvider(key)),
              onRetry: () => ref.invalidate(analyticsProductsProvider(key)),
              loading: const Padding(padding: EdgeInsets.only(top: 60), child: Center(child: CircularProgressIndicator())),
              builder: (j) => _products(context, j, sub),
            ),
        ],
      ),
    );
  }
}

// ---------------------------------------------------------------- the report hub

class ReportsHubPage extends ConsumerWidget {
  const ReportsHubPage({super.key});

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final user = ref.watch(currentUserProvider);
    final c = context.colors;
    Widget tile(String title, String sub, IconData icon, String route) => AppCard(
          onTap: () => context.push(route),
          padding: const EdgeInsets.all(14),
          child: Row(
            children: [
              IconBadge(icon, size: 38),
              const SizedBox(width: 12),
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(title, style: context.text.titleSmall?.copyWith(fontWeight: FontWeight.w800)),
                    Text(sub, style: context.text.bodySmall?.copyWith(color: c.textMuted)),
                  ],
                ),
              ),
              Icon(Icons.chevron_right_rounded, color: c.textMuted),
            ],
          ),
        );
    Widget group(String title, List<Widget> tiles) => Padding(
          padding: const EdgeInsets.only(bottom: 18),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              SectionHeader(title, padding: EdgeInsets.zero),
              const SizedBox(height: 8),
              for (final t in tiles) Padding(padding: const EdgeInsets.only(bottom: 8), child: t),
            ],
          ),
        );
    return PageScaffold(
      title: 'Reports',
      maxWidth: 760,
      body: ListView(
        padding: const EdgeInsets.fromLTRB(16, 8, 16, 40),
        children: [
          group('Sales', [
            tile('Daily sales and stock value', 'The Phase 1 daily sheet and stock valuation', Icons.today_outlined, '/reports'),
            tile('Sales reports', 'By day, week, month, year, product, category, brand, customer, cashier, branch, payment method', Icons.bar_chart_rounded, '/reports/sales'),
            tile('Discount report', 'Every discounted invoice and who gave it', Icons.percent_rounded, '/reports/discounts'),
            tile('Late fee report', 'Late fees charged, collected, waived and open', Icons.timer_outlined, '/reports/late-fees'),
            tile('Tax and VAT', 'Tax collected and returned by rate', Icons.receipt_long_outlined, '/reports/tax'),
            tile('Returns and refunds', 'Returns, refunds and credits', Icons.assignment_return_outlined, '/reports/returns'),
            tile('Top customers', 'Who buys the most, and what they owe', Icons.emoji_events_outlined, '/reports/top-customers'),
          ]),
          group('Profit', [
            tile('Profit and loss', 'Statement, or by product, category, brand, branch, day, month', Icons.account_balance_outlined, '/reports/profit-loss'),
            tile('Analytics', 'Trends against the last period, busiest days and hours, ABC, unsold stock', Icons.insights_outlined, '/reports/analytics'),
          ]),
          group('Money owed and received', [
            tile('Customer due aging', '0-30, 31-60, 61-90 and over 90 days', Icons.hourglass_bottom_rounded, '/reports/aging'),
            tile('Invoice dues', 'Every unpaid invoice with its age', Icons.request_quote_outlined, '/reports/invoice-dues'),
            tile('Collection report', 'What was collected, by day, method, person and type', Icons.payments_outlined, '/reports/collections'),
            tile('Supplier payables', 'Bills to pay, by payment date', Icons.event_note_outlined, '/reports/payables'),
            tile('Supplier payable aging', 'What you owe suppliers, by age', Icons.account_balance_wallet_outlined, '/reports/supplier-aging'),
          ]),
          group('Purchases and expenses', [
            tile('Purchase report', 'By supplier, product, day, month, branch', Icons.shopping_bag_outlined, '/reports/purchases'),
            tile('Expense report', 'By category, branch, person, account, month', Icons.money_off_csred_outlined, '/reports/expenses'),
          ]),
          group('Your own reports', [
            tile('Report builder', 'Choose what to group by and which numbers to show', Icons.dashboard_customize_outlined, '/reports/builder'),
            tile('Saved reports', 'Reports you saved and copies of figures you kept', Icons.bookmarks_outlined, '/reports/saved'),
          ]),
          group('Locations', [
            tile('Branch comparison', 'Sales, profit, due and stock side by side', Icons.compare_arrows_rounded, '/reports/branches'),
            tile('Stock by location', 'Stock value and alerts for every branch and warehouse', Icons.warehouse_outlined, '/reports/locations'),
          ]),
        ],
      ),
    );
  }
}
