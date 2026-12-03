import 'package:flutter/material.dart';

import '../../core/errors.dart';
import '../../core/theme/app_colors.dart';
import '../../core/widgets/feedback.dart';

/// Runs [action] and shows [done] on success or the reason on failure. Returns true when it worked.
/// Used by the Phase 4 screens so every button reports its result the same way.
Future<bool> runAction(BuildContext context, Future<void> Function() action, {String? done}) async {
  try {
    await action();
    if (context.mounted && done != null) showToast(context, done);
    return true;
  } catch (e) {
    if (context.mounted) showToast(context, friendlyError(e), error: true);
    return false;
  }
}

/// A small label above a bold value, used in summary rows.
class Fact extends StatelessWidget {
  const Fact(this.label, this.value, {super.key, this.color});

  final String label;
  final String value;
  final Color? color;

  @override
  Widget build(BuildContext context) {
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Text(label, style: context.text.labelSmall?.copyWith(color: context.colors.textMuted, fontWeight: FontWeight.w700)),
        const SizedBox(height: 2),
        Text(value, style: context.text.titleSmall?.copyWith(fontWeight: FontWeight.w800, color: color)),
      ],
    );
  }
}

/// Inline error box used inside sheets.
class ErrorBox extends StatelessWidget {
  const ErrorBox(this.message, {super.key});

  final String message;

  @override
  Widget build(BuildContext context) {
    final c = context.colors;
    return Container(
      margin: const EdgeInsets.only(bottom: 12),
      padding: const EdgeInsets.all(12),
      decoration: BoxDecoration(color: c.dangerSoft, borderRadius: BorderRadius.circular(12)),
      child: Text(message, style: TextStyle(color: c.danger, fontWeight: FontWeight.w700)),
    );
  }
}

/// A row of selectable chips for filters. [options] maps a value to its label.
class ChipFilter<T> extends StatelessWidget {
  const ChipFilter({super.key, required this.options, required this.value, required this.onChanged});

  final Map<T, String> options;
  final T value;
  final ValueChanged<T> onChanged;

  @override
  Widget build(BuildContext context) {
    return SingleChildScrollView(
      scrollDirection: Axis.horizontal,
      padding: const EdgeInsets.symmetric(horizontal: 16),
      child: Row(
        children: [
          for (final e in options.entries)
            Padding(
              padding: const EdgeInsets.only(right: 8),
              child: ChoiceChip(label: Text(e.value), selected: e.key == value, onSelected: (_) => onChanged(e.key)),
            ),
        ],
      ),
    );
  }
}

String titleCase(String s) => s.isEmpty ? s : s.replaceAll('_', ' ').replaceRange(0, 1, s[0].toUpperCase());
