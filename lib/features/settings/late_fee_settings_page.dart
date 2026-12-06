import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';

import '../../core/data/providers.dart';
import '../../core/errors.dart';
import '../../core/theme/app_colors.dart';
import '../../core/utils/format.dart';
import '../../core/widgets/buttons.dart';
import '../../core/widgets/feedback.dart';
import '../../core/widgets/inputs.dart';
import '../../core/widgets/layout.dart';
import '../installments/late_fee_data.dart';

/// The automatic late fee: type, rate, grace days, how often it repeats and the most one installment can be charged.
/// Nothing is charged until this is switched on and saved.
class LateFeeSettingsPage extends ConsumerStatefulWidget {
  const LateFeeSettingsPage({super.key});

  @override
  ConsumerState<LateFeeSettingsPage> createState() => _LateFeeSettingsPageState();
}

class _LateFeeSettingsPageState extends ConsumerState<LateFeeSettingsPage> {
  late final LateFeeConfig _cfg = LateFeeConfig.fromSettings(ref.read(currentUserProvider).business.settings);
  late bool _enabled = _cfg.enabled;
  late String _type = _cfg.type;
  late String _period = _cfg.period;
  late final _rate = TextEditingController(text: _cfg.rate == 0 ? '' : Fmt.qty(_cfg.rate));
  late final _grace = TextEditingController(text: '${_cfg.graceDays}');
  late final _cap = TextEditingController(text: _cfg.cap == null ? '' : Fmt.qty(_cfg.cap));
  late final _capPercent = TextEditingController(text: _cfg.capPercent == null ? '' : Fmt.qty(_cfg.capPercent));
  bool _saving = false;
  bool _running = false;

  @override
  void dispose() {
    for (final c in [_rate, _grace, _cap, _capPercent]) {
      c.dispose();
    }
    super.dispose();
  }

  LateFeeConfig get _draft => LateFeeConfig(
        enabled: _enabled,
        type: _type,
        rate: Fmt.parse(_rate.text),
        graceDays: int.tryParse(_grace.text.trim()) ?? 0,
        period: _period,
        cap: _cap.text.trim().isEmpty ? null : Fmt.parse(_cap.text),
        capPercent: _capPercent.text.trim().isEmpty ? null : Fmt.parse(_capPercent.text),
      );

  Future<void> _save() async {
    final d = _draft;
    if (d.enabled && d.rate <= 0) {
      showToast(context, 'Enter the late fee rate.', error: true);
      return;
    }
    setState(() => _saving = true);
    try {
      await ref.read(lateFeeRepoProvider).saveSettings({
        'late_fee_enabled': d.enabled,
        'late_fee_type': d.type,
        'late_fee_rate': d.rate == 0 ? null : d.rate,
        'late_fee_grace_days': d.graceDays,
        'late_fee_period': d.period,
        'late_fee_cap': d.cap,
        'late_fee_cap_percent': d.capPercent,
      });
      ref.invalidate(appUserProvider);
      if (mounted) {
        context.pop();
        showToast(context, 'Late fee settings saved');
      }
    } catch (e) {
      if (mounted) {
        setState(() => _saving = false);
        showToast(context, friendlyError(e), error: true);
      }
    }
  }

  Future<void> _runNow() async {
    setState(() => _running = true);
    try {
      final n = await ref.read(lateFeeRepoProvider).runNow();
      if (mounted) showToast(context, n == 0 ? 'No new late fees are due.' : '$n late fee(s) charged.');
    } catch (e) {
      if (mounted) showToast(context, friendlyError(e), error: true);
    } finally {
      if (mounted) setState(() => _running = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    final c = context.colors;
    return FormScaffold(
      title: 'Late fee settings',
      saving: _saving,
      onSave: _save,
      children: [
        FormSection('Automatic late fee', subtitle: 'A fee is added to the customer\'s account when an installment stays unpaid past its due date. Fees are checked every morning.', children: [
          SwitchListTile(
            contentPadding: EdgeInsets.zero,
            value: _enabled,
            onChanged: (v) => setState(() => _enabled = v),
            title: const Text('Charge late fees', style: TextStyle(fontWeight: FontWeight.w700)),
          ),
          if (_enabled) ...[
            PickerField<String>(
              label: 'Fee type',
              value: _type,
              options: const [PickerOption('flat', 'Fixed amount'), PickerOption('percent', 'Percent of the unpaid installment')],
              onChanged: (v) => setState(() => _type = v ?? 'flat'),
            ),
            const SizedBox(height: 14),
            FieldRow([
              MoneyField(controller: _rate, label: _type == 'flat' ? 'Fee amount' : 'Fee percent', showSymbol: _type == 'flat', onChanged: (_) => setState(() {})),
              AppTextField(
                controller: _grace,
                label: 'Grace days',
                helper: 'Days after the due date before the first fee',
                keyboardType: TextInputType.number,
                inputFormatters: [FilteringTextInputFormatter.digitsOnly],
                onChanged: (_) => setState(() {}),
              ),
            ]),
            const SizedBox(height: 14),
            PickerField<String>(
              label: 'How often',
              value: _period,
              options: const [
                PickerOption('once', 'Once per installment'),
                PickerOption('weekly', 'Again every week while unpaid'),
                PickerOption('monthly', 'Again every month while unpaid'),
              ],
              onChanged: (v) => setState(() => _period = v ?? 'once'),
            ),
          ],
        ]),
        if (_enabled)
          FormSection('Cap', subtitle: 'The most one installment can be charged in total. Leave both empty for no cap. When both are set, the lower one applies.', children: [
            FieldRow([
              MoneyField(controller: _cap, label: 'Cap in money', onChanged: (_) => setState(() {})),
              MoneyField(controller: _capPercent, label: 'Cap as percent of the installment', showSymbol: false, onChanged: (_) => setState(() {})),
            ]),
          ]),
        Container(
          padding: const EdgeInsets.all(14),
          decoration: BoxDecoration(color: c.primarySoft, borderRadius: BorderRadius.circular(14)),
          child: Row(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Icon(Icons.info_outline_rounded, color: c.primary, size: 20),
              const SizedBox(width: 10),
              Expanded(child: Text(_draft.describe(), style: context.text.bodyMedium)),
            ],
          ),
        ),
        const SizedBox(height: 14),
        Text(
          'A plan can be exempted from its own screen. A waived fee is taken off the customer\'s account and recorded with the reason. '
          'Late fee money is reported in the late fee report; it is not part of the profit and loss statement.',
          style: context.text.bodySmall?.copyWith(color: c.textMuted),
        ),
        const SizedBox(height: 14),
        if (_cfg.enabled)
          AppButton('Check for late fees now', icon: Icons.play_arrow_rounded, kind: ButtonKind.secondary, loading: _running, onPressed: _runNow),
      ],
    );
  }
}
