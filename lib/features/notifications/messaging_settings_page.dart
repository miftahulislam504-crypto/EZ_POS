import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';

import '../../core/errors.dart';
import '../../core/theme/app_colors.dart';
import '../../core/widgets/buttons.dart';
import '../../core/widgets/feedback.dart';
import '../../core/widgets/inputs.dart';
import '../../core/widgets/layout.dart';
import '../../core/widgets/surfaces.dart';
import 'notifications_data.dart';

/// Channels, sender name, quiet hours and the daily limit per customer.
class MessagingSettingsPage extends ConsumerWidget {
  const MessagingSettingsPage({super.key});

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final value = ref.watch(messagingSettingsProvider);
    return value.when(
      loading: () => const PageScaffold(title: 'Customer messages', body: ListSkeleton()),
      error: (e, _) => PageScaffold(title: 'Customer messages', body: ErrorState(message: friendlyError(e), onRetry: () => ref.invalidate(messagingSettingsProvider))),
      data: (s) => _MessagingForm(initial: s),
    );
  }
}

class _MessagingForm extends ConsumerStatefulWidget {
  const _MessagingForm({required this.initial});

  final MessagingSettings initial;

  @override
  ConsumerState<_MessagingForm> createState() => _MessagingFormState();
}

class _MessagingFormState extends ConsumerState<_MessagingForm> {
  late bool _sms = widget.initial.smsEnabled;
  late bool _wa = widget.initial.whatsappEnabled;
  late bool _email = widget.initial.emailEnabled;
  late final _smsProvider = TextEditingController(text: widget.initial.smsProvider);
  late final _waProvider = TextEditingController(text: widget.initial.whatsappProvider);
  late final _emailProvider = TextEditingController(text: widget.initial.emailProvider);
  late final _sender = TextEditingController(text: widget.initial.senderName);
  late TimeOfDay? _quietStart = _parse(widget.initial.quietStart);
  late TimeOfDay? _quietEnd = _parse(widget.initial.quietEnd);
  late int _maxPerDay = widget.initial.maxPerDay;
  bool _saving = false;
  String? _error;

  static TimeOfDay? _parse(String? s) {
    if (s == null) return null;
    final p = s.split(':');
    if (p.length < 2) return null;
    return TimeOfDay(hour: int.tryParse(p[0]) ?? 0, minute: int.tryParse(p[1]) ?? 0);
  }

  static String _fmt(TimeOfDay t) => '${t.hour.toString().padLeft(2, '0')}:${t.minute.toString().padLeft(2, '0')}';

  @override
  void dispose() {
    _smsProvider.dispose();
    _waProvider.dispose();
    _emailProvider.dispose();
    _sender.dispose();
    super.dispose();
  }

  Future<void> _pick(bool start) async {
    final t = await showTimePicker(context: context, initialTime: (start ? _quietStart : _quietEnd) ?? (start ? const TimeOfDay(hour: 22, minute: 0) : const TimeOfDay(hour: 8, minute: 0)));
    if (t == null) return;
    setState(() => start ? _quietStart = t : _quietEnd = t);
  }

  Future<void> _save() async {
    if ((_quietStart == null) != (_quietEnd == null)) {
      return setState(() => _error = 'Set both the start and the end of the quiet hours, or neither.');
    }
    setState(() {
      _saving = true;
      _error = null;
    });
    try {
      await ref.read(notificationsRepoProvider).saveMessaging({
        'sms_enabled': _sms,
        'whatsapp_enabled': _wa,
        'email_enabled': _email,
        'sms_provider': _smsProvider.text.trim(),
        'whatsapp_provider': _waProvider.text.trim(),
        'email_provider': _emailProvider.text.trim(),
        'sender_name': _sender.text.trim(),
        'quiet_start': _quietStart == null ? null : _fmt(_quietStart!),
        'quiet_end': _quietEnd == null ? null : _fmt(_quietEnd!),
        'max_per_day': _maxPerDay,
      });
      ref.invalidate(messagingSettingsProvider);
      if (mounted) {
        showToast(context, 'Messaging settings saved');
        context.pop();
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

  Widget _channel(String title, IconData icon, bool on, ValueChanged<bool> onChanged, TextEditingController provider, String hint) {
    return Column(
      children: [
        SwitchListTile(
          contentPadding: EdgeInsets.zero,
          secondary: IconBadge(icon, tone: on ? Tone.brand : Tone.neutral, size: 38),
          value: on,
          onChanged: onChanged,
          title: Text(title, style: const TextStyle(fontWeight: FontWeight.w700)),
        ),
        if (on) Padding(padding: const EdgeInsets.only(bottom: 10), child: AppTextField(controller: provider, label: 'Provider', hint: hint)),
      ],
    );
  }

  @override
  Widget build(BuildContext context) {
    final c = context.colors;
    return FormScaffold(
      title: 'Customer messages',
      saving: _saving,
      onSave: _save,
      saveLabel: 'Save settings',
      children: [
        Text(
          'Messages to customers are queued here and sent by the delivery service connected to your project. Until a provider is connected they wait in the message log.',
          style: context.text.bodySmall?.copyWith(color: c.textMuted),
        ),
        FormSection('Channels', children: [
          _channel('SMS', Icons.sms_outlined, _sms, (v) => setState(() => _sms = v), _smsProvider, 'Name of your SMS provider'),
          _channel('WhatsApp', Icons.chat_outlined, _wa, (v) => setState(() => _wa = v), _waProvider, 'Name of your WhatsApp provider'),
          _channel('Email', Icons.mail_outline_rounded, _email, (v) => setState(() => _email = v), _emailProvider, 'Name of your email provider'),
          AppTextField(controller: _sender, label: 'Sender name', hint: 'Shown to the customer when the channel allows it'),
        ]),
        FormSection('Timing', children: [
          Text('Messages inside the quiet hours wait until they end.', style: context.text.bodySmall?.copyWith(color: c.textMuted)),
          FieldRow([
            _TimeTile(label: 'Quiet from', value: _quietStart, onTap: () => _pick(true)),
            _TimeTile(label: 'Quiet until', value: _quietEnd, onTap: () => _pick(false)),
          ]),
          if (_quietStart != null || _quietEnd != null)
            Align(alignment: Alignment.centerLeft, child: TextButton(onPressed: () => setState(() => _quietStart = _quietEnd = null), child: const Text('Remove quiet hours'))),
          Row(
            children: [
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    const Text('Messages per customer per day', style: TextStyle(fontWeight: FontWeight.w700)),
                    Text('Stops the same customer being messaged too often.', style: context.text.bodySmall?.copyWith(color: c.textMuted)),
                  ],
                ),
              ),
              IconButton(onPressed: _maxPerDay > 1 ? () => setState(() => _maxPerDay--) : null, icon: const Icon(Icons.remove_circle_outline_rounded)),
              Text('$_maxPerDay', style: context.text.titleMedium?.copyWith(fontWeight: FontWeight.w800)),
              IconButton(onPressed: _maxPerDay < 20 ? () => setState(() => _maxPerDay++) : null, icon: const Icon(Icons.add_circle_outline_rounded)),
            ],
          ),
        ]),
        if (_error != null) Text(_error!, style: TextStyle(color: c.danger, fontWeight: FontWeight.w600)),
        AppButton('Edit message templates', icon: Icons.edit_note_rounded, kind: ButtonKind.secondary, expand: true, onPressed: () => context.push('/settings/message-templates')),
      ],
    );
  }
}

class _TimeTile extends StatelessWidget {
  const _TimeTile({required this.label, required this.value, required this.onTap});

  final String label;
  final TimeOfDay? value;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    final c = context.colors;
    return InkWell(
      borderRadius: BorderRadius.circular(12),
      onTap: onTap,
      child: InputDecorator(
        decoration: InputDecoration(labelText: label, suffixIcon: const Icon(Icons.schedule_rounded)),
        child: Text(value == null ? 'Not set' : value!.format(context), style: TextStyle(color: value == null ? c.textMuted : c.text)),
      ),
    );
  }
}

/// One editable text per message type and channel, with the placeholders that can be used.
class MessageTemplatesPage extends ConsumerWidget {
  const MessageTemplatesPage({super.key});

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final c = context.colors;
    final value = ref.watch(messageTemplatesProvider);
    return PageScaffold(
      title: 'Message templates',
      subtitle: 'What customers receive',
      maxWidth: 760,
      body: AsyncBody<List<MessageTemplate>>(
        value: value,
        onRetry: () => ref.invalidate(messageTemplatesProvider),
        builder: (items) {
          final events = <String>[];
          for (final t in items) {
            if (!events.contains(t.eventType)) events.add(t.eventType);
          }
          return ListView(
            padding: const EdgeInsets.fromLTRB(16, 8, 16, 40),
            children: [
              for (final e in events) ...[
                SectionHeader(MessageTemplate.eventLabel(e)),
                for (final t in items.where((x) => x.eventType == e))
                  Padding(
                    padding: const EdgeInsets.only(bottom: 8),
                    child: AppCard(
                      onTap: () => showAppSheet<void>(context, title: '${MessageTemplate.eventLabel(e)} by ${MessageTemplate.channelLabel(t.channel)}', builder: (_) => _TemplateForm(template: t)),
                      padding: const EdgeInsets.all(14),
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          Row(
                            children: [
                              Text(MessageTemplate.channelLabel(t.channel), style: const TextStyle(fontWeight: FontWeight.w800)),
                              const SizedBox(width: 8),
                              if (!t.isActive) const StatusPill('Off', dense: true) else if (t.isDefault) const StatusPill('Standard text', tone: Tone.info, dense: true),
                            ],
                          ),
                          const SizedBox(height: 6),
                          Text(t.body, maxLines: 3, overflow: TextOverflow.ellipsis, style: context.text.bodySmall?.copyWith(color: c.textMuted)),
                        ],
                      ),
                    ),
                  ),
              ],
            ],
          );
        },
      ),
    );
  }
}

class _TemplateForm extends ConsumerStatefulWidget {
  const _TemplateForm({required this.template});

  final MessageTemplate template;

  @override
  ConsumerState<_TemplateForm> createState() => _TemplateFormState();
}

class _TemplateFormState extends ConsumerState<_TemplateForm> {
  late final _subject = TextEditingController(text: widget.template.subject);
  late final _body = TextEditingController(text: widget.template.body);
  late bool _active = widget.template.isActive;
  bool _saving = false;
  String? _error;

  @override
  void dispose() {
    _subject.dispose();
    _body.dispose();
    super.dispose();
  }

  void _insert(String token) {
    final sel = _body.selection;
    final text = _body.text;
    final at = sel.isValid ? sel.start : text.length;
    _body.value = TextEditingValue(text: text.replaceRange(at, sel.isValid ? sel.end : text.length, token), selection: TextSelection.collapsed(offset: at + token.length));
    setState(() {});
  }

  Future<void> _save() async {
    if (_body.text.trim().isEmpty) return setState(() => _error = 'Write the message text.');
    setState(() {
      _saving = true;
      _error = null;
    });
    try {
      await ref.read(notificationsRepoProvider).saveTemplate({
        'event_type': widget.template.eventType,
        'channel': widget.template.channel,
        'subject': widget.template.channel == 'email' ? _subject.text.trim() : null,
        'body': _body.text.trim(),
        'is_active': _active,
      });
      ref.invalidate(messageTemplatesProvider);
      if (mounted) {
        Navigator.pop(context);
        showToast(context, 'Template saved');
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
    final c = context.colors;
    final t = widget.template;
    return Column(
      mainAxisSize: MainAxisSize.min,
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        if (t.channel == 'email') ...[AppTextField(controller: _subject, label: 'Subject'), const SizedBox(height: 14)],
        AppTextField(controller: _body, label: 'Message', maxLines: 5, onChanged: (_) => setState(() {})),
        Align(alignment: Alignment.centerRight, child: Text('${_body.text.length} / 1000', style: context.text.labelSmall?.copyWith(color: _body.text.length > 1000 ? c.danger : c.textMuted))),
        const SizedBox(height: 4),
        Text('Tap to add', style: context.text.labelMedium?.copyWith(color: c.textMuted, fontWeight: FontWeight.w700)),
        const SizedBox(height: 6),
        Wrap(spacing: 8, runSpacing: 8, children: [for (final p in MessageTemplate.placeholders(t.eventType)) ActionChip(label: Text(p), onPressed: () => _insert(p))]),
        SwitchListTile(contentPadding: EdgeInsets.zero, value: _active, onChanged: (v) => setState(() => _active = v), title: const Text('Send this message', style: TextStyle(fontWeight: FontWeight.w700))),
        if (_error != null) Padding(padding: const EdgeInsets.only(bottom: 10), child: Text(_error!, style: TextStyle(color: c.danger, fontWeight: FontWeight.w600))),
        AppButton('Save template', icon: Icons.check_rounded, loading: _saving, expand: true, onPressed: _save),
      ],
    );
  }
}
