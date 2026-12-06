import 'package:flutter/material.dart';

import 'buttons.dart';
import 'inputs.dart';
import 'layout.dart';

/// Asks for a short written reason (a waiver, a cancellation). Returns the trimmed text, or null when dismissed.
Future<String?> showReasonSheet(
  BuildContext context, {
  required String title,
  String label = 'Reason',
  String confirmLabel = 'Confirm',
  String? message,
  bool required = true,
}) {
  return showAppSheet<String>(
    context,
    title: title,
    builder: (ctx) => _ReasonBody(label: label, confirmLabel: confirmLabel, message: message, required: required),
  );
}

class _ReasonBody extends StatefulWidget {
  const _ReasonBody({required this.label, required this.confirmLabel, required this.required, this.message});

  final String label;
  final String confirmLabel;
  final String? message;
  final bool required;

  @override
  State<_ReasonBody> createState() => _ReasonBodyState();
}

class _ReasonBodyState extends State<_ReasonBody> {
  final _text = TextEditingController();
  String? _error;

  @override
  void dispose() {
    _text.dispose();
    super.dispose();
  }

  void _go() {
    final v = _text.text.trim();
    if (widget.required && v.isEmpty) {
      setState(() => _error = 'Please write a reason.');
      return;
    }
    Navigator.pop(context, v);
  }

  @override
  Widget build(BuildContext context) {
    return Padding(
      padding: const EdgeInsets.fromLTRB(20, 0, 20, 20),
      child: Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          if (widget.message != null) Padding(padding: const EdgeInsets.only(bottom: 12), child: Text(widget.message!)),
          AppTextField(controller: _text, label: widget.label, maxLines: 3, autofocus: true),
          if (_error != null) Padding(padding: const EdgeInsets.only(top: 8), child: Text(_error!, style: TextStyle(color: Theme.of(context).colorScheme.error))),
          const SizedBox(height: 16),
          AppButton(widget.confirmLabel, expand: true, onPressed: _go),
        ],
      ),
    );
  }
}
