import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../core/data/common_data.dart';
import '../../core/data/providers.dart';
import '../../core/data/refresh.dart';
import '../../core/errors.dart';
import '../../core/models/app_user.dart';
import '../../core/theme/app_colors.dart';
import '../../core/utils/format.dart';
import '../../core/utils/json.dart';
import '../../core/widgets/buttons.dart';
import '../../core/widgets/feedback.dart';
import '../../core/widgets/inputs.dart';
import '../../core/widgets/layout.dart';
import '../../core/widgets/surfaces.dart';

class RecurringExpense {
  const RecurringExpense({
    required this.id,
    required this.title,
    required this.amount,
    required this.frequency,
    required this.nextRun,
    required this.isActive,
    required this.accountId,
    this.endDate,
    this.categoryId,
    this.categoryName,
    this.accountName,
    this.branchId,
    this.paidBy,
    this.note,
    this.lastRunOn,
  });

  final String id;
  final String title;
  final double amount;

  /// weekly, monthly or yearly
  final String frequency;
  final DateTime nextRun;
  final DateTime? endDate;
  final DateTime? lastRunOn;
  final bool isActive;
  final String accountId;
  final String? accountName;
  final String? categoryId;
  final String? categoryName;
  final String? branchId;
  final String? paidBy;
  final String? note;

  String get frequencyLabel => switch (frequency) {
        'weekly' => 'Every week',
        'yearly' => 'Every year',
        _ => 'Every month',
      };

  factory RecurringExpense.fromJson(Map<String, dynamic> j) => RecurringExpense(
        id: j['id'] as String,
        title: j['title'] as String,
        amount: dbl(j['amount']),
        frequency: j['frequency'] as String,
        nextRun: parseDate(j['next_run']) ?? DateTime.now(),
        endDate: parseDate(j['end_date']),
        lastRunOn: parseDate(j['last_run_on']),
        isActive: j['is_active'] != false,
        accountId: j['account_id'] as String,
        accountName: (j['payment_accounts'] as Map?)?['name'] as String?,
        categoryId: j['category_id'] as String?,
        categoryName: (j['expense_categories'] as Map?)?['name'] as String?,
        branchId: j['branch_id'] as String?,
        paidBy: j['paid_by'] as String?,
        note: j['note'] as String?,
      );
}

final recurringExpensesProvider = FutureProvider.autoDispose<List<RecurringExpense>>((ref) async {
  final rows = await ref.watch(supabaseProvider).from('recurring_expenses').select('*, payment_accounts(name), expense_categories(name)').order('next_run');
  return [for (final r in rows) RecurringExpense.fromJson(r)];
});

/// Rent, bills and salaries that post themselves on their due date.
class RecurringExpensesPage extends ConsumerWidget {
  const RecurringExpensesPage({super.key});

  Future<void> _edit(BuildContext context, RecurringExpense? e) => showAppSheet<void>(context, title: e == null ? 'New recurring expense' : 'Edit recurring expense', builder: (_) => _RecurringForm(existing: e));

  Future<void> _runNow(BuildContext context, WidgetRef ref) async {
    try {
      final res = asMap(await ref.read(supabaseProvider).rpc('run_recurring_expenses'));
      final n = intOf(res['posted']);
      ref.invalidate(recurringExpensesProvider);
      refreshAfterTransaction(ref);
      if (context.mounted) showToast(context, n == 0 ? 'Nothing is due yet' : '$n expense(s) posted');
    } catch (e) {
      if (context.mounted) showToast(context, friendlyError(e), error: true);
    }
  }

  Future<void> _delete(BuildContext context, WidgetRef ref, RecurringExpense e) async {
    final ok = await showDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: Text('Stop ${e.title}?'),
        content: const Text('Expenses already posted stay as they are. No new ones will be posted.'),
        actions: [
          TextButton(onPressed: () => Navigator.pop(ctx, false), child: const Text('Keep')),
          TextButton(onPressed: () => Navigator.pop(ctx, true), child: const Text('Stop and remove')),
        ],
      ),
    );
    if (ok != true) return;
    try {
      await ref.read(supabaseProvider).rpc('delete_recurring_expense', params: {'p_id': e.id});
      ref.invalidate(recurringExpensesProvider);
      if (context.mounted) showToast(context, 'Recurring expense removed');
    } catch (err) {
      if (context.mounted) showToast(context, friendlyError(err), error: true);
    }
  }

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final c = context.colors;
    final canCreate = ref.watch(currentUserProvider).can(Perm.expensesCreate);
    final value = ref.watch(recurringExpensesProvider);
    return PageScaffold(
      title: 'Recurring expenses',
      subtitle: 'Posted automatically when due',
      maxWidth: 820,
      actions: [if (canCreate) IconButton(tooltip: 'Post what is due now', icon: const Icon(Icons.play_circle_outline_rounded), onPressed: () => _runNow(context, ref))],
      floatingActionButton: canCreate ? FloatingActionButton.extended(onPressed: () => _edit(context, null), icon: const Icon(Icons.add_rounded), label: const Text('Add')) : null,
      body: AsyncBody<List<RecurringExpense>>(
        value: value,
        onRetry: () => ref.invalidate(recurringExpensesProvider),
        builder: (items) {
          if (items.isEmpty) {
            return EmptyState(
              icon: Icons.event_repeat_rounded,
              title: 'No recurring expenses',
              message: 'Add the shop rent, internet bill or salaries once and they are posted every week, month or year.',
              actionLabel: canCreate ? 'Add a recurring expense' : null,
              onAction: canCreate ? () => _edit(context, null) : null,
            );
          }
          return ListView(
            padding: const EdgeInsets.fromLTRB(16, 8, 16, 100),
            children: [
              for (final e in items)
                Padding(
                  padding: const EdgeInsets.only(bottom: 10),
                  child: AppCard(
                    onTap: canCreate ? () => _edit(context, e) : null,
                    child: Row(
                      children: [
                        IconBadge(Icons.event_repeat_rounded, tone: e.isActive ? Tone.brand : Tone.neutral, size: 42),
                        const SizedBox(width: 12),
                        Expanded(
                          child: Column(
                            crossAxisAlignment: CrossAxisAlignment.start,
                            children: [
                              Wrap(
                                spacing: 8,
                                crossAxisAlignment: WrapCrossAlignment.center,
                                children: [
                                  Text(e.title, style: const TextStyle(fontWeight: FontWeight.w800)),
                                  if (!e.isActive) const StatusPill('Stopped', dense: true),
                                ],
                              ),
                              Text(
                                [e.frequencyLabel, if (e.isActive) 'Next ${Fmt.date(e.nextRun)}', if (e.categoryName != null) e.categoryName!, if (e.accountName != null) e.accountName!].join('  |  '),
                                style: context.text.bodySmall?.copyWith(color: c.textMuted),
                              ),
                              if (e.endDate != null) Text('Ends ${Fmt.date(e.endDate)}', style: context.text.bodySmall?.copyWith(color: c.textMuted)),
                            ],
                          ),
                        ),
                        MoneyText(e.amount, style: context.text.titleSmall?.copyWith(fontWeight: FontWeight.w800)),
                        if (canCreate) IconButton(tooltip: 'Remove', icon: const Icon(Icons.delete_outline_rounded), onPressed: () => _delete(context, ref, e)),
                      ],
                    ),
                  ),
                ),
            ],
          );
        },
      ),
    );
  }
}

class _RecurringForm extends ConsumerStatefulWidget {
  const _RecurringForm({this.existing});

  final RecurringExpense? existing;

  @override
  ConsumerState<_RecurringForm> createState() => _RecurringFormState();
}

class _RecurringFormState extends ConsumerState<_RecurringForm> {
  late final _title = TextEditingController(text: widget.existing?.title);
  late final _amount = TextEditingController(text: widget.existing == null ? '' : widget.existing!.amount.toStringAsFixed(2));
  late final _paidBy = TextEditingController(text: widget.existing?.paidBy);
  late final _note = TextEditingController(text: widget.existing?.note);
  late String _frequency = widget.existing?.frequency ?? 'monthly';
  late DateTime _nextRun = widget.existing?.nextRun ?? DateTime.now();
  late DateTime? _end = widget.existing?.endDate;
  late String? _accountId = widget.existing?.accountId;
  late String? _categoryId = widget.existing?.categoryId;
  late bool _active = widget.existing?.isActive ?? true;
  bool _saving = false;
  String? _error;

  @override
  void dispose() {
    _title.dispose();
    _amount.dispose();
    _paidBy.dispose();
    _note.dispose();
    super.dispose();
  }

  Future<void> _save() async {
    if (_title.text.trim().isEmpty) return setState(() => _error = 'Enter a name, for example Shop rent.');
    if (Fmt.parse(_amount.text) <= 0) return setState(() => _error = 'Enter the amount.');
    if (_accountId == null) return setState(() => _error = 'Choose the account it is paid from.');
    if (_end != null && _end!.isBefore(_nextRun)) return setState(() => _error = 'The end date is before the first date.');
    setState(() {
      _saving = true;
      _error = null;
    });
    try {
      await ref.read(supabaseProvider).rpc('save_recurring_expense', params: {
        'p': {
          if (widget.existing != null) 'id': widget.existing!.id,
          'title': _title.text.trim(),
          'amount': Fmt.parse(_amount.text),
          'account_id': _accountId,
          'category_id': _categoryId,
          'branch_id': ref.read(currentUserProvider).branchId,
          'frequency': _frequency,
          'next_run': Fmt.iso(_nextRun),
          'end_date': _end == null ? null : Fmt.iso(_end!),
          'paid_by': _paidBy.text.trim(),
          'note': _note.text.trim(),
          'is_active': _active,
        }
      });
      ref.invalidate(recurringExpensesProvider);
      if (mounted) {
        Navigator.pop(context);
        showToast(context, 'Recurring expense saved');
      }
    } catch (e) {
      if (mounted) {
        setState(() {
          _saving = false;
          _error = friendlyError(e);
        });
      }
    }
  }

  @override
  Widget build(BuildContext context) {
    final accounts = ref.watch(paymentAccountsProvider).valueOrNull ?? const <PaymentAccount>[];
    final categories = ref.watch(expenseCategoriesProvider).valueOrNull ?? const <ExpenseCategory>[];
    return Column(
      mainAxisSize: MainAxisSize.min,
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        AppTextField(controller: _title, label: 'Name', hint: 'Shop rent'),
        const SizedBox(height: 14),
        FieldRow([
          MoneyField(controller: _amount, label: 'Amount'),
          PickerField<String>(
            label: 'Repeats',
            value: _frequency,
            options: const [PickerOption('weekly', 'Every week'), PickerOption('monthly', 'Every month'), PickerOption('yearly', 'Every year')],
            onChanged: (v) => setState(() => _frequency = v ?? 'monthly'),
          ),
        ]),
        const SizedBox(height: 14),
        FieldRow([
          DateField(label: widget.existing == null ? 'First date' : 'Next date', value: _nextRun, onChanged: (d) => setState(() => _nextRun = d ?? _nextRun), firstDate: DateTime(2020), lastDate: DateTime(2100)),
          DateField(label: 'Ends (optional)', value: _end, allowClear: true, hint: 'No end', onChanged: (d) => setState(() => _end = d), firstDate: DateTime(2020), lastDate: DateTime(2100)),
        ]),
        const SizedBox(height: 14),
        PickerField<String>(label: 'Paid from', hint: 'Choose an account', value: _accountId, options: [for (final a in accounts.where((a) => a.isActive)) PickerOption(a.id, a.name)], onChanged: (v) => setState(() => _accountId = v)),
        const SizedBox(height: 14),
        PickerField<String>(label: 'Category', hint: 'None', value: _categoryId, allowClear: true, options: [for (final c in categories) PickerOption(c.id, c.name)], onChanged: (v) => setState(() => _categoryId = v)),
        const SizedBox(height: 14),
        AppTextField(controller: _paidBy, label: 'Paid by (optional)'),
        const SizedBox(height: 14),
        AppTextField(controller: _note, label: 'Note (optional)', maxLines: 2),
        SwitchListTile(contentPadding: EdgeInsets.zero, value: _active, onChanged: (v) => setState(() => _active = v), title: const Text('Active', style: TextStyle(fontWeight: FontWeight.w700)), subtitle: const Text('Saving this lets it post on its own without asking for approval each time.')),
        if (_error != null) Padding(padding: const EdgeInsets.only(bottom: 10), child: Text(_error!, style: TextStyle(color: context.colors.danger, fontWeight: FontWeight.w600))),
        AppButton('Save', icon: Icons.check_rounded, loading: _saving, expand: true, onPressed: _save),
      ],
    );
  }
}

/// Posts recurring expenses that have come due. The database has no scheduler of its own, so this runs when the app opens.
final autoPostRecurringProvider = FutureProvider<void>((ref) async {
  final user = ref.watch(currentUserProvider);
  if (!user.can(Perm.expensesCreate)) return;
  try {
    final res = asMap(await ref.read(supabaseProvider).rpc('run_recurring_expenses'));
    if (intOf(res['posted']) > 0) ref.invalidate(recurringExpensesProvider);
  } catch (_) {
    // A failure here must never block the app from opening. The Post what is due now button shows the error.
  }
});
