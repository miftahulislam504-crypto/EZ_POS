import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../core/errors.dart';
import '../../core/theme/app_colors.dart';
import '../../core/utils/json.dart';
import '../../core/widgets/buttons.dart';
import '../../core/widgets/feedback.dart';
import '../../core/widgets/inputs.dart';
import '../../core/widgets/layout.dart';
import '../../core/widgets/surfaces.dart';
import '../marketing/p4_ui.dart';
import 'crm_data.dart';

/// Writes a message and queues it for everyone in a segment who agreed to marketing. [rules] pre-fills the audience with the
/// rules the person was just building.
Future<void> showCampaignForm(BuildContext context, {SegmentRules? rules, String? segmentId}) {
  return showAppSheet<void>(context, title: 'New campaign', maxWidth: 600, builder: (_) => _CampaignForm(rules: rules, segmentId: segmentId));
}

const _currentRules = 'rules';

class _CampaignForm extends ConsumerStatefulWidget {
  const _CampaignForm({this.rules, this.segmentId});

  final SegmentRules? rules;
  final String? segmentId;

  @override
  ConsumerState<_CampaignForm> createState() => _CampaignFormState();
}

class _CampaignFormState extends ConsumerState<_CampaignForm> {
  final _name = TextEditingController();
  final _body = TextEditingController();
  late String? _audience = widget.segmentId ?? (widget.rules != null ? _currentRules : null);
  bool _saving = false;
  String? _error;

  @override
  void dispose() {
    _name.dispose();
    _body.dispose();
    super.dispose();
  }

  SegmentRules? _rulesFor(List<SavedSegment> segments) {
    if (_audience == null) return null;
    if (_audience == _currentRules) return widget.rules;
    return segments.where((s) => s.id == _audience).firstOrNull?.rules;
  }

  void _insert(String token) {
    final sel = _body.selection;
    final text = _body.text;
    final at = sel.isValid ? sel.start : text.length;
    _body.value = TextEditingValue(text: text.replaceRange(at, sel.isValid ? sel.end : text.length, token), selection: TextSelection.collapsed(offset: at + token.length));
    setState(() {});
  }

  Future<void> _send(List<SavedSegment> segments, int optedIn) async {
    final rules = _rulesFor(segments);
    if (_name.text.trim().isEmpty) return setState(() => _error = 'Enter a name for the campaign.');
    if (rules == null) return setState(() => _error = 'Choose who receives it.');
    final body = _body.text.trim();
    if (body.length < 5) return setState(() => _error = 'Write the message.');
    if (body.length > 600) return setState(() => _error = 'The message is too long. Keep it within 600 characters.');
    final ok = await showDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: const Text('Send this campaign?'),
        content: Text('The message is queued for $optedIn customer${optedIn == 1 ? '' : 's'} who agreed to marketing. Quiet hours and the daily limit per customer still apply. This cannot be undone.'),
        actions: [
          TextButton(onPressed: () => Navigator.pop(ctx, false), child: const Text('Cancel')),
          FilledButton(onPressed: () => Navigator.pop(ctx, true), child: const Text('Send')),
        ],
      ),
    );
    if (ok != true || !mounted) return;
    setState(() {
      _saving = true;
      _error = null;
    });
    try {
      final r = await ref.read(crmRepoProvider).launchCampaign({
        'name': _name.text.trim(),
        if (_audience != _currentRules) 'segment_id': _audience else 'rules': rules.toJson(),
        'body': body,
      });
      ref.invalidate(crmCampaignsProvider);
      if (!mounted) return;
      Navigator.pop(context);
      await showDialog<void>(
        context: context,
        builder: (ctx) => AlertDialog(
          title: const Text('Campaign queued'),
          content: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              InfoRow('In the audience', '${intOf(r['audience'])}'),
              InfoRow('Queued to send', '${intOf(r['queued'])}', bold: true),
              InfoRow('Did not agree to marketing', '${intOf(r['skipped_not_opted_in'])}'),
              InfoRow('Skipped for other reasons', '${intOf(r['skipped_other'])}'),
              const SizedBox(height: 8),
              const Text('Other reasons are quiet hours, the daily limit, or no phone number or channel. The message log shows each one.'),
            ],
          ),
          actions: [FilledButton(onPressed: () => Navigator.pop(ctx), child: const Text('Done'))],
        ),
      );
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
    final segments = ref.watch(savedSegmentsProvider).valueOrNull ?? const <SavedSegment>[];
    final rules = _rulesFor(segments);
    final all = rules == null ? null : ref.watch(segmentCustomersProvider(SegmentQuery(rules: rules, limit: 1)));
    final opted = rules == null
        ? null
        : ref.watch(segmentCustomersProvider(SegmentQuery(
            rules: SegmentRules.fromJson({...rules.toJson(), 'opt_in_only': true}),
            limit: 1,
          )));
    final optedIn = intOf(opted?.valueOrNull?['total']);
    final sample = _body.text.replaceAll('{name}', 'Rahim').replaceAll('{shop}', 'Your shop').replaceAll('{points}', '120').replaceAll('{plan}', 'Gold');

    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        AppTextField(controller: _name, label: 'Campaign name', textCapitalization: TextCapitalization.sentences),
        const SizedBox(height: 12),
        PickerField<String>(
          label: 'Send to',
          value: _audience,
          options: [
            if (widget.rules != null) const PickerOption(_currentRules, 'The rules I just set'),
            for (final s in segments) PickerOption(s.id, s.name),
          ],
          onChanged: (v) => setState(() => _audience = v),
        ),
        if (rules != null) ...[
          const SizedBox(height: 8),
          AppCard(
            color: c.surfaceMuted,
            child: Row(
              children: [
                Expanded(child: Fact('In the segment', all?.valueOrNull == null ? '...' : '${intOf(all!.valueOrNull!['total'])}')),
                Expanded(child: Fact('Agreed to marketing', opted?.valueOrNull == null ? '...' : '$optedIn', color: c.success)),
              ],
            ),
          ),
          const SizedBox(height: 4),
          Text('Only customers who agreed receive the message.', style: context.text.bodySmall?.copyWith(color: c.textMuted)),
        ],
        const SizedBox(height: 14),
        AppTextField(
          controller: _body,
          label: 'Message',
          maxLines: 5,
          helper: '${_body.text.length} of 600 characters',
          textCapitalization: TextCapitalization.sentences,
          onChanged: (_) => setState(() {}),
        ),
        Wrap(spacing: 8, children: [
          for (final t in const ['{name}', '{shop}', '{points}', '{plan}']) ActionChip(label: Text(t), onPressed: () => _insert(t)),
        ]),
        if (_body.text.trim().isNotEmpty) ...[
          const SizedBox(height: 10),
          AppCard(
            color: c.surfaceMuted,
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text('How it reads', style: context.text.labelMedium?.copyWith(color: c.textMuted, fontWeight: FontWeight.w800)),
                const SizedBox(height: 4),
                Text(sample),
              ],
            ),
          ),
        ],
        const SizedBox(height: 12),
        if (_error != null) ErrorBox(_error!),
        AppButton('Review and send', icon: Icons.send_rounded, loading: _saving, expand: true, onPressed: () => _send(segments, optedIn)),
        const SizedBox(height: 6),
        Text('Messages go out only on the channels switched on in the message settings.', textAlign: TextAlign.center, style: context.text.bodySmall?.copyWith(color: c.textMuted)),
      ],
    );
  }
}
