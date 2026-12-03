import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../core/errors.dart';
import '../../core/theme/app_colors.dart';
import '../../core/utils/format.dart';
import '../../core/widgets/buttons.dart';
import '../../core/widgets/feedback.dart';
import '../../core/widgets/inputs.dart';
import '../../core/widgets/layout.dart';
import '../marketing/p4_ui.dart';
import '../settings/settings_data.dart';
import 'crm_data.dart';

/// Logs something about a customer: a note, a call, a visit, a message, a complaint, or a follow-up task with a due date.
/// Returns true when it was saved.
Future<bool?> showActivityForm(BuildContext context, {required String customerId, required String customerName, bool startAsTask = false}) {
  return showAppSheet<bool>(
    context,
    title: startAsTask ? 'New follow-up' : 'Add to $customerName',
    maxWidth: 520,
    builder: (_) => _ActivityForm(customerId: customerId, customerName: customerName, startAsTask: startAsTask),
  );
}

class _ActivityForm extends ConsumerStatefulWidget {
  const _ActivityForm({required this.customerId, required this.customerName, required this.startAsTask});

  final String customerId;
  final String customerName;
  final bool startAsTask;

  @override
  ConsumerState<_ActivityForm> createState() => _ActivityFormState();
}

class _ActivityFormState extends ConsumerState<_ActivityForm> {
  final _subject = TextEditingController();
  final _body = TextEditingController();
  late String _kind = widget.startAsTask ? 'task' : 'note';
  DateTime? _due;
  String? _assignee;
  bool _saving = false;
  String? _error;

  @override
  void dispose() {
    _subject.dispose();
    _body.dispose();
    super.dispose();
  }

  Future<void> _save() async {
    if (_subject.text.trim().isEmpty) return setState(() => _error = 'Enter a subject.');
    if (_kind == 'task' && _due == null) return setState(() => _error = 'Set a due date for the follow-up.');
    setState(() {
      _saving = true;
      _error = null;
    });
    try {
      await ref.read(crmRepoProvider).logActivity({
        'customer_id': widget.customerId,
        'kind': _kind,
        'subject': _subject.text.trim(),
        'body': _body.text.trim().isEmpty ? null : _body.text.trim(),
        'due_on': _due == null ? null : Fmt.iso(_due!),
        'assigned_to': _assignee,
      });
      ref.invalidate(customerCrmProvider(widget.customerId));
      if (mounted) Navigator.pop(context, true);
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
    final c = context.colors;
    final members = (ref.watch(membersProvider).valueOrNull ?? const <Member>[]).where((m) => m.isActive).toList();
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Wrap(spacing: 8, runSpacing: 8, children: [
          for (final e in crmActivityKinds.entries) ChoiceChip(label: Text(e.value), selected: _kind == e.key, onSelected: (_) => setState(() => _kind = e.key)),
        ]),
        const SizedBox(height: 12),
        AppTextField(controller: _subject, label: 'Subject', hint: _kind == 'task' ? 'For example call about the due balance' : null, textCapitalization: TextCapitalization.sentences),
        const SizedBox(height: 10),
        AppTextField(controller: _body, label: 'Details (optional)', maxLines: 3, textCapitalization: TextCapitalization.sentences),
        const SizedBox(height: 10),
        DateField(
          label: _kind == 'task' ? 'Due on' : 'Follow up on (optional)',
          value: _due,
          allowClear: _kind != 'task',
          firstDate: DateTime.now().subtract(const Duration(days: 1)),
          lastDate: DateTime.now().add(const Duration(days: 730)),
          onChanged: (d) => setState(() => _due = d),
        ),
        if (members.isNotEmpty) ...[
          const SizedBox(height: 10),
          PickerField<String>(
            label: 'Assign to',
            hint: 'Me',
            value: _assignee,
            allowClear: true,
            options: [for (final m in members) PickerOption(m.userId, m.name)],
            onChanged: (v) => setState(() => _assignee = v),
          ),
        ],
        if (_kind != 'task' && _due != null)
          Padding(
            padding: const EdgeInsets.only(top: 6),
            child: Text('With a date, this stays open as a follow-up until it is finished.', style: context.text.bodySmall?.copyWith(color: c.textMuted)),
          ),
        const SizedBox(height: 14),
        if (_error != null) ErrorBox(_error!),
        AppButton('Save', icon: Icons.check_rounded, loading: _saving, expand: true, onPressed: _save),
      ],
    );
  }
}

/// Finishes (or cancels) an open follow-up, with an optional outcome. Returns true when it changed.
Future<bool> finishTask(BuildContext context, WidgetRef ref, String taskId) async {
  final outcome = TextEditingController();
  final choice = await showDialog<String>(
    context: context,
    builder: (ctx) => AlertDialog(
      title: const Text('Finish follow-up'),
      content: AppTextField(controller: outcome, label: 'What happened (optional)', maxLines: 3, autofocus: true, textCapitalization: TextCapitalization.sentences),
      actions: [
        TextButton(onPressed: () => Navigator.pop(ctx), child: const Text('Back')),
        TextButton(onPressed: () => Navigator.pop(ctx, 'cancel'), child: const Text('Cancel the task')),
        FilledButton(onPressed: () => Navigator.pop(ctx, 'done'), child: const Text('Mark as done')),
      ],
    ),
  );
  final text = outcome.text.trim();
  outcome.dispose();
  if (choice == null || !context.mounted) return false;
  return runAction(
    context,
    () => ref.read(crmRepoProvider).completeTask(taskId, outcome: text.isEmpty ? null : text, cancel: choice == 'cancel'),
    done: choice == 'cancel' ? 'Follow-up cancelled' : 'Follow-up done',
  );
}
