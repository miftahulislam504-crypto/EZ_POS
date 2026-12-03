import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../core/errors.dart';
import '../../core/theme/app_colors.dart';
import '../../core/utils/format.dart';
import '../../core/widgets/buttons.dart';
import '../../core/widgets/feedback.dart';
import '../../core/widgets/inputs.dart';
import '../../core/widgets/layout.dart';
import '../../core/widgets/surfaces.dart';
import 'notifications_data.dart';

/// Chooses which alerts the business receives and the limits that trigger them.
class AlertSettingsPage extends ConsumerWidget {
  const AlertSettingsPage({super.key});

  String _summary(NotificationSetting s) {
    if (!s.enabled) return 'Off';
    final parts = <String>['On'];
    if (s.hasThreshold && s.threshold != null) {
      parts.add(switch (s.unit) {
        'amount' => 'from ${Fmt.money(s.threshold)}',
        'percent' => 'from ${Fmt.qty(s.threshold)}%',
        'days' => '${Fmt.qty(s.threshold)} days ahead',
        'hour' => 'after ${Fmt.qty(s.threshold)}:00',
        _ => '',
      });
    }
    if (s.push) parts.add('push');
    return parts.join('  |  ');
  }

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final c = context.colors;
    final value = ref.watch(notificationSettingsProvider);
    return PageScaffold(
      title: 'Alerts',
      subtitle: 'Choose what you are told about',
      maxWidth: 760,
      body: AsyncBody<List<NotificationSetting>>(
        value: value,
        onRetry: () => ref.invalidate(notificationSettingsProvider),
        builder: (items) => ListView(
          padding: const EdgeInsets.fromLTRB(16, 8, 16, 40),
          children: [
            for (final s in items)
              Padding(
                padding: const EdgeInsets.only(bottom: 8),
                child: AppCard(
                  onTap: () => showAppSheet<void>(context, title: s.label, builder: (_) => _AlertForm(setting: s)),
                  padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 12),
                  child: Row(
                    children: [
                      IconBadge(s.enabled ? Icons.notifications_active_outlined : Icons.notifications_off_outlined, tone: s.enabled ? Tone.brand : Tone.neutral, size: 40),
                      const SizedBox(width: 12),
                      Expanded(
                        child: Column(
                          crossAxisAlignment: CrossAxisAlignment.start,
                          children: [
                            Text(s.label, style: const TextStyle(fontWeight: FontWeight.w800)),
                            Text(_summary(s), style: context.text.bodySmall?.copyWith(color: c.textMuted)),
                          ],
                        ),
                      ),
                      Icon(Icons.chevron_right_rounded, color: c.textMuted),
                    ],
                  ),
                ),
              ),
          ],
        ),
      ),
    );
  }
}

class _AlertForm extends ConsumerStatefulWidget {
  const _AlertForm({required this.setting});

  final NotificationSetting setting;

  @override
  ConsumerState<_AlertForm> createState() => _AlertFormState();
}

class _AlertFormState extends ConsumerState<_AlertForm> {
  late bool _enabled = widget.setting.enabled;
  late bool _push = widget.setting.push;
  late final _threshold = TextEditingController(text: widget.setting.threshold == null ? '' : Fmt.qty(widget.setting.threshold));
  bool _saving = false;
  String? _error;

  @override
  void dispose() {
    _threshold.dispose();
    super.dispose();
  }

  Future<void> _save() async {
    setState(() {
      _saving = true;
      _error = null;
    });
    try {
      await ref.read(notificationsRepoProvider).saveSetting(
            widget.setting.eventType,
            enabled: _enabled,
            push: _push,
            threshold: widget.setting.hasThreshold && _threshold.text.trim().isNotEmpty ? Fmt.parse(_threshold.text) : null,
          );
      ref.invalidate(notificationSettingsProvider);
      if (mounted) {
        Navigator.pop(context);
        showToast(context, 'Alert saved');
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
    final s = widget.setting;
    return Column(
      mainAxisSize: MainAxisSize.min,
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        if (s.explainer.isNotEmpty) Padding(padding: const EdgeInsets.only(bottom: 8), child: Text(s.explainer, style: context.text.bodySmall?.copyWith(color: context.colors.textMuted))),
        SwitchListTile(contentPadding: EdgeInsets.zero, value: _enabled, onChanged: (v) => setState(() => _enabled = v), title: const Text('Send this alert', style: TextStyle(fontWeight: FontWeight.w700))),
        if (s.hasThreshold && _enabled)
          Padding(
            padding: const EdgeInsets.only(bottom: 6),
            child: AppTextField(
              controller: _threshold,
              label: s.thresholdLabel,
              keyboardType: const TextInputType.numberWithOptions(decimal: true),
              inputFormatters: [FilteringTextInputFormatter.allow(RegExp(r'^\d{0,9}\.?\d{0,2}'))],
            ),
          ),
        if (_enabled)
          SwitchListTile(
            contentPadding: EdgeInsets.zero,
            value: _push,
            onChanged: (v) => setState(() => _push = v),
            title: const Text('Also send a push notification', style: TextStyle(fontWeight: FontWeight.w700)),
            subtitle: const Text('Needs the push service to be connected for your project.'),
          ),
        if (_error != null) Padding(padding: const EdgeInsets.only(bottom: 10), child: Text(_error!, style: TextStyle(color: context.colors.danger, fontWeight: FontWeight.w600))),
        const SizedBox(height: 6),
        AppButton('Save', icon: Icons.check_rounded, loading: _saving, expand: true, onPressed: _save),
      ],
    );
  }
}
