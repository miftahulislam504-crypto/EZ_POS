import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../core/data/common_data.dart';
import '../../core/data/providers.dart';
import '../../core/errors.dart';
import '../../core/export/report_export.dart';
import '../../core/models/app_user.dart';
import '../../core/theme/app_colors.dart';
import '../../core/utils/format.dart';
import '../../core/widgets/buttons.dart';
import '../../core/widgets/date_range_bar.dart';
import '../../core/widgets/feedback.dart';
import '../../core/widgets/layout.dart';
import '../../core/widgets/surfaces.dart';
import 'integrations_data.dart';

const _fixedKeys = <(String, String)>[
  ('sales_revenue', 'Sales revenue'),
  ('sales_returns', 'Sales returns'),
  ('vat_payable', 'VAT payable'),
  ('vat_input', 'VAT on purchases'),
  ('cogs', 'Cost of goods sold'),
  ('inventory', 'Inventory'),
  ('receivable', 'Accounts receivable (customers)'),
  ('payable', 'Accounts payable (suppliers)'),
  ('finance_income', 'Installment service charge income'),
  ('late_fee_income', 'Late fee income'),
  ('customer_advance', 'Customer advances'),
  ('sales_adjustment', 'Sales adjustment (credit applied)'),
  ('general_expense', 'General expense'),
];

/// Hands the shop's documents to a bookkeeper as balanced debit and credit voucher lines, using the account codes of
/// their accounting software. EZ POS keeps its own books; this is an export, not a replacement.
class AccountingPage extends ConsumerStatefulWidget {
  const AccountingPage({super.key});

  @override
  ConsumerState<AccountingPage> createState() => _AccountingPageState();
}

class _AccountingPageState extends ConsumerState<AccountingPage> {
  DateRange _range = DateRange.of(RangePreset.thisMonth);
  ExportCheck? _check;
  bool _busy = false;

  Future<void> _runCheck() async {
    setState(() => _busy = true);
    try {
      final r = await ref.read(integrationsRepoProvider).exportCheck(_range.from, _range.to);
      if (mounted) setState(() => _check = r);
    } catch (e) {
      if (mounted) showToast(context, friendlyError(e), error: true);
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  Future<void> _export(ExportFormat format) async {
    setState(() => _busy = true);
    try {
      final lines = await ref.read(integrationsRepoProvider).exportVouchers(_range.from, _range.to);
      if (lines.isEmpty) {
        if (mounted) showToast(context, 'There are no vouchers in this period.', error: true);
        return;
      }
      final table = ExportTable(
        title: 'Accounting vouchers',
        subtitle: '${Fmt.date(_range.from)} to ${Fmt.date(_range.to)}',
        columns: const [
          ExportColumn('date', 'Date', type: ColType.date),
          ExportColumn('voucher_no', 'Voucher no'),
          ExportColumn('voucher_type', 'Type'),
          ExportColumn('line_no', 'Line', type: ColType.number),
          ExportColumn('account_code', 'Account code'),
          ExportColumn('account_name', 'Account'),
          ExportColumn('debit', 'Debit', type: ColType.money),
          ExportColumn('credit', 'Credit', type: ColType.money),
          ExportColumn('narration', 'Narration'),
        ],
        rows: [
          for (final l in lines)
            {
              'date': l.date == null ? null : Fmt.iso(l.date!),
              'voucher_no': l.voucherNo,
              'voucher_type': l.voucherType,
              'line_no': l.lineNo,
              'account_code': l.accountCode ?? '',
              'account_name': l.accountName,
              'debit': l.debit,
              'credit': l.credit,
              'narration': l.narration,
            },
        ],
        totals: {'debit': lines.fold<double>(0, (s, l) => s + l.debit), 'credit': lines.fold<double>(0, (s, l) => s + l.credit)},
      );
      if (mounted) await runExport(context, ref, table, format);
    } catch (e) {
      if (mounted) showToast(context, friendlyError(e), error: true);
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    final user = ref.watch(currentUserProvider);
    final c = context.colors;
    final k = _check;
    return PageScaffold(
      title: 'Accounting export',
      subtitle: 'Voucher lines for your bookkeeper',
      maxWidth: 900,
      body: ListView(
        padding: const EdgeInsets.fromLTRB(16, 8, 16, 40),
        children: [
          if (user.can(Perm.accountingExport)) ...[
            const SectionHeader('Export', subtitle: 'Sales, returns, purchases, expenses, receipts, payments and late fees'),
            DateRangeBar(
              value: _range,
              presets: const [RangePreset.today, RangePreset.last7, RangePreset.last30, RangePreset.thisMonth, RangePreset.custom],
              onChanged: (r) => setState(() {
                _range = r;
                _check = null;
              }),
            ),
            const SizedBox(height: 12),
            AppCard(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Wrap(
                    spacing: 8,
                    runSpacing: 8,
                    children: [
                      AppButton('Check first', icon: Icons.fact_check_outlined, kind: ButtonKind.secondary, dense: true, loading: _busy, onPressed: _runCheck),
                      AppButton('CSV', icon: Icons.table_chart_outlined, dense: true, onPressed: _busy ? null : () => _export(ExportFormat.csv)),
                      AppButton('Excel', icon: Icons.grid_on_rounded, dense: true, kind: ButtonKind.secondary, onPressed: _busy ? null : () => _export(ExportFormat.excel)),
                      AppButton('PDF', icon: Icons.picture_as_pdf_outlined, dense: true, kind: ButtonKind.secondary, onPressed: _busy ? null : () => _export(ExportFormat.pdf)),
                    ],
                  ),
                  if (k != null) ...[
                    const SizedBox(height: 14),
                    InfoRow('Vouchers', '${k.vouchers}'),
                    InfoRow('Total debit', Fmt.money(k.totalDebit)),
                    InfoRow('Total credit', Fmt.money(k.totalCredit)),
                    InfoRow('Vouchers that do not balance', '${k.unbalanced}', valueColor: k.unbalanced > 0 ? c.danger : c.success, bold: true),
                    InfoRow('Accounts without a code', k.unmappedKeys.isEmpty ? 'None' : '${k.unmappedKeys.length}', valueColor: k.unmappedKeys.isEmpty ? c.success : c.warning),
                    if (k.unmappedKeys.isNotEmpty)
                      Padding(
                        padding: const EdgeInsets.only(top: 4),
                        child: Text('Exported under plain names until you give them a code below: ${k.unmappedKeys.map(_keyLabel).join(', ')}.', style: context.text.bodySmall?.copyWith(color: c.textMuted)),
                      ),
                  ],
                ],
              ),
            ),
            const SizedBox(height: 8),
            Text(
              'Not included: stock adjustments and transfers, account transfers, deposits and withdrawals, opening balances, gift cards, loyalty points, cash register differences and voided documents. These need a journal entry made by your bookkeeper.',
              style: context.text.bodySmall?.copyWith(color: c.textMuted),
            ),
            const SizedBox(height: 20),
          ],
          if (user.can(Perm.integrationsManage)) const _MapEditor(),
        ],
      ),
    );
  }

  String _keyLabel(String key) {
    for (final f in _fixedKeys) {
      if (f.$1 == key) return f.$2;
    }
    if (key.startsWith('cash:')) return 'a cash or bank account';
    if (key.startsWith('expense_cat:')) return 'an expense category';
    return key;
  }
}

class _MapEditor extends ConsumerStatefulWidget {
  const _MapEditor();

  @override
  ConsumerState<_MapEditor> createState() => _MapEditorState();
}

class _MapEditorState extends ConsumerState<_MapEditor> {
  final Map<String, (TextEditingController, TextEditingController)> _fields = {};
  final Set<String> _wasMapped = {};
  bool _loaded = false;
  bool _saving = false;

  (TextEditingController, TextEditingController) _f(String key) => _fields.putIfAbsent(key, () => (TextEditingController(), TextEditingController()));

  @override
  void dispose() {
    for (final f in _fields.values) {
      f.$1.dispose();
      f.$2.dispose();
    }
    super.dispose();
  }

  void _load(Map<String, String> saved) {
    if (_loaded) return;
    _loaded = true;
    saved.forEach((key, v) {
      final parts = v.split('|');
      final f = _f(key);
      f.$1.text = parts.first;
      f.$2.text = parts.length > 1 ? parts.sublist(1).join('|') : '';
      _wasMapped.add(key);
    });
  }

  Future<void> _save() async {
    final items = <Map<String, String>>[];
    for (final e in _fields.entries) {
      final code = e.value.$1.text.trim();
      if (code.isNotEmpty || _wasMapped.contains(e.key)) items.add({'key': e.key, 'code': code, 'name': e.value.$2.text.trim()});
    }
    if (items.isEmpty) {
      showToast(context, 'Enter at least one account code.', error: true);
      return;
    }
    setState(() => _saving = true);
    try {
      await ref.read(integrationsRepoProvider).saveAccountingMap(items);
      _wasMapped
        ..clear()
        ..addAll([for (final i in items) if (i['code']!.isNotEmpty) i['key']!]);
      ref.invalidate(accountingMapProvider);
      if (mounted) showToast(context, 'Account codes saved');
    } catch (e) {
      if (mounted) showToast(context, friendlyError(e), error: true);
    } finally {
      if (mounted) setState(() => _saving = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    final c = context.colors;
    final saved = ref.watch(accountingMapProvider);
    final accounts = (ref.watch(paymentAccountsProvider).valueOrNull ?? const <PaymentAccount>[]).where((a) => a.isActive).toList();
    final cats = ref.watch(expenseCategoriesProvider).valueOrNull ?? const <ExpenseCategory>[];
    return saved.when(
      loading: () => const ListSkeleton(rows: 4),
      error: (e, _) => ErrorState(message: friendlyError(e), onRetry: () => ref.invalidate(accountingMapProvider)),
      data: (m) {
        _load(m);
        Widget row(String key, String label) {
          final f = _f(key);
          return Padding(
            padding: const EdgeInsets.only(bottom: 10),
            child: Row(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Expanded(flex: 3, child: Padding(padding: const EdgeInsets.only(top: 14), child: Text(label, style: context.text.bodyMedium))),
                const SizedBox(width: 8),
                Expanded(flex: 2, child: TextField(controller: f.$1, decoration: const InputDecoration(labelText: 'Code', isDense: true))),
                const SizedBox(width: 8),
                Expanded(flex: 3, child: TextField(controller: f.$2, decoration: const InputDecoration(labelText: 'Name in your software', isDense: true))),
              ],
            ),
          );
        }

        return Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            const SectionHeader('Account codes', subtitle: 'Match each EZ POS account to the code your bookkeeper uses'),
            AppCard(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  for (final f in _fixedKeys) row(f.$1, f.$2),
                  if (accounts.isNotEmpty) ...[
                    Padding(padding: const EdgeInsets.only(top: 6, bottom: 8), child: Text('Cash, bank and mobile accounts', style: context.text.titleSmall?.copyWith(fontWeight: FontWeight.w800))),
                    for (final a in accounts) row('cash:${a.id}', a.name),
                  ],
                  if (cats.isNotEmpty) ...[
                    Padding(padding: const EdgeInsets.only(top: 6, bottom: 8), child: Text('Expense categories', style: context.text.titleSmall?.copyWith(fontWeight: FontWeight.w800))),
                    for (final ct in cats) row('expense_cat:${ct.id}', ct.name),
                  ],
                  const SizedBox(height: 4),
                  AppButton('Save account codes', expand: true, loading: _saving, onPressed: _save),
                  const SizedBox(height: 6),
                  Text('An account without a code is still exported, under a plain name such as Sales Revenue.', style: context.text.bodySmall?.copyWith(color: c.textMuted)),
                ],
              ),
            ),
          ],
        );
      },
    );
  }
}
