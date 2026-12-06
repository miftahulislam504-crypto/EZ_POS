import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../core/data/providers.dart';
import '../../core/errors.dart';
import '../../core/utils/format.dart';
import '../../core/utils/json.dart';
import '../../core/widgets/buttons.dart';
import '../../core/widgets/feedback.dart';
import '../../core/widgets/inputs.dart';
import '../../core/widgets/layout.dart';
import 'approvals_data.dart';

/// Wraps an action that the business may have put behind manager approval.
///
/// 1. If this person already has an approved request that fits, its id is passed to the action.
/// 2. If the database still says approval is needed, the person is offered to ask a manager.
class ApprovalHelper {
  ApprovalHelper._();

  /// An approved, unused, unexpired request of this person for the action, or null.
  static Future<String?> findApproved(WidgetRef ref, String type, {String? entityId, double amount = 0}) async {
    try {
      final user = ref.read(currentUserProvider);
      final rows = await ref
          .read(supabaseProvider)
          .from('approval_requests')
          .select('id, entity_id, amount')
          .eq('business_id', user.business.id)
          .eq('requested_by', user.userId)
          .eq('action_type', type)
          .eq('status', 'approved')
          .gt('expires_at', DateTime.now().toUtc().toIso8601String())
          .order('requested_at', ascending: false);
      for (final r in rows) {
        final ent = r['entity_id'] as String?;
        if (ent != null && ent != entityId) continue;
        if (dbl(r['amount']) + 0.004 >= amount) return r['id'] as String;
      }
    } catch (_) {}
    return null;
  }

  /// Runs [action] with an approval id when one fits. Returns true when the action went through.
  /// Errors are shown here, and a request for approval is offered when the database asks for one.
  static Future<bool> guard(
    BuildContext context,
    WidgetRef ref, {
    required String type,
    required String summary,
    required Future<void> Function(String? approvalId) action,
    String? entityType,
    String? entityId,
    double amount = 0,
    String? reason,
    void Function(Object error)? onError,
    // Other approval types the database may ask for during the same action (for example a credit limit), keyed by type.
    Map<String, ({String summary, String? entityType, String? entityId})> alternatives = const {},
  }) async {
    final approvalId = await findApproved(ref, type, entityId: entityId, amount: amount);
    try {
      await action(approvalId);
      ref.invalidate(myApprovalsProvider);
      return true;
    } catch (e) {
      if (!context.mounted) return false;
      if (isApprovalRequired(e)) {
        final info = approvalInfo(e);
        final alt = info == null ? null : alternatives[info.type];
        if (info != null && alt != null) {
          await offerRequest(context, ref, type: info.type, summary: alt.summary, amount: info.amount, entityType: alt.entityType, entityId: alt.entityId, reason: reason);
        } else {
          await offerRequest(context, ref, type: type, summary: summary, amount: info?.amount ?? amount, entityType: entityType, entityId: entityId, reason: reason);
        }
      } else if (onError != null) {
        onError(e);
      } else {
        showToast(context, friendlyError(e), error: true);
      }
      return false;
    }
  }

  /// Explains that approval is needed and sends the request when the person agrees.
  static Future<bool> offerRequest(
    BuildContext context,
    WidgetRef ref, {
    required String type,
    required String summary,
    double amount = 0,
    String? entityType,
    String? entityId,
    String? reason,
  }) async {
    final go = await showAppSheet<bool>(
      context,
      title: 'Manager approval needed',
      builder: (ctx) => _RequestSheet(type: type, summary: summary, amount: amount, reason: reason),
    );
    if (go != true) return false;
    try {
      final note = _lastReason;
      final res = await ref.read(approvalsRepoProvider).request(type: type, summary: summary, amount: amount, reason: note ?? reason, entityType: entityType, entityId: entityId);
      ref.invalidate(myApprovalsProvider);
      if (context.mounted) {
        showToast(context, res['duplicate'] == true ? 'You already asked. Waiting for a manager.' : 'Sent to the managers (${res['request_no']}). Repeat this action once it is approved.');
      }
      return true;
    } catch (e) {
      if (context.mounted) showToast(context, friendlyError(e), error: true);
      return false;
    }
  }

  static String? _lastReason;
}

class _RequestSheet extends StatefulWidget {
  const _RequestSheet({required this.type, required this.summary, required this.amount, this.reason});
  final String type;
  final String summary;
  final double amount;
  final String? reason;

  @override
  State<_RequestSheet> createState() => _RequestSheetState();
}

class _RequestSheetState extends State<_RequestSheet> {
  late final _reason = TextEditingController(text: widget.reason ?? '');

  @override
  void dispose() {
    _reason.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final isPercent = widget.type == 'sale_discount';
    return Column(
      mainAxisSize: MainAxisSize.min,
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Text('${approvalTypeLabel(widget.type)} needs a manager\'s approval before it can go ahead.'),
        const SizedBox(height: 10),
        Text(widget.summary, style: const TextStyle(fontWeight: FontWeight.w800)),
        if (widget.amount > 0) Text(isPercent ? '${Fmt.qty(widget.amount)} percent' : Fmt.money(widget.amount)),
        const SizedBox(height: 14),
        AppTextField(controller: _reason, label: 'Why is it needed? (optional)', maxLines: 2),
        const SizedBox(height: 16),
        AppButton(
          'Ask a manager',
          icon: Icons.send_rounded,
          expand: true,
          onPressed: () {
            ApprovalHelper._lastReason = _reason.text.trim().isEmpty ? null : _reason.text.trim();
            Navigator.pop(context, true);
          },
        ),
        const SizedBox(height: 8),
        AppButton('Not now', kind: ButtonKind.text, expand: true, onPressed: () => Navigator.pop(context, false)),
      ],
    );
  }
}
