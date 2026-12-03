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
import '../../core/widgets/surfaces.dart';
import '../inventory/serial_widgets.dart';
import '../inventory/tracking_data.dart';
import '../products/product_picker.dart';
import '../products/products_data.dart';
import '../sales/sales_data.dart';
import 'service_data.dart';

/// A customer asks to swap goods from a sale. This records the request; nothing moves until it is approved, the goods are
/// received and inspected, and the exchange is completed.
class ExchangeRequestFormPage extends ConsumerWidget {
  const ExchangeRequestFormPage({super.key, required this.saleId, this.ticketId});

  final String saleId;

  /// A service ticket this exchange comes from (a warranty replacement), when there is one.
  final String? ticketId;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final value = ref.watch(saleDetailProvider(saleId));
    return value.when(
      data: (d) => _Form(detail: d, ticketId: ticketId),
      loading: () => Scaffold(appBar: AppBar(title: const Text('Exchange request')), body: const ListSkeleton(rows: 4)),
      error: (e, _) => Scaffold(appBar: AppBar(title: const Text('Exchange request')), body: ErrorState(message: friendlyError(e))),
    );
  }
}

class _NewLine {
  _NewLine(this.product) : qty = TextEditingController(text: product.usesSerials ? '0' : '1');

  final Product product;
  final TextEditingController qty;
  List<String> serials = [];

  void dispose() => qty.dispose();
}

class _Form extends ConsumerStatefulWidget {
  const _Form({required this.detail, this.ticketId});

  final SaleDetail detail;
  final String? ticketId;

  @override
  ConsumerState<_Form> createState() => _FormState();
}

class _FormState extends ConsumerState<_Form> {
  final Map<String, double> _qty = {};
  final Map<String, Set<String>> _serials = {};
  final List<_NewLine> _new = [];
  final _reason = TextEditingController();
  late String _code = widget.ticketId == null ? 'defective' : 'warranty_replacement';
  bool _saving = false;
  String? _error;

  SaleDetail get d => widget.detail;

  @override
  void dispose() {
    _reason.dispose();
    for (final l in _new) {
      l.dispose();
    }
    super.dispose();
  }

  Future<void> _addNew() async {
    final p = await showProductPicker(context, title: 'Item the customer wants instead');
    if (p == null) return;
    if (p.isBundle) {
      if (mounted) showToast(context, 'A bundle cannot be a replacement item. Choose its items.', error: true);
      return;
    }
    final line = _NewLine(p);
    setState(() => _new.add(line));
    if (p.usesSerials && mounted) await _pickNewSerials(line);
  }

  Future<void> _pickNewSerials(_NewLine l) async {
    final picked = await showSerialPicker(
      context,
      productId: l.product.id,
      productName: l.product.name,
      branchId: ref.read(currentUserProvider).branchId,
      selected: l.serials,
    );
    if (picked != null) {
      setState(() {
        l.serials = picked;
        l.qty.text = '${picked.length}';
      });
    }
  }

  Future<void> _submit() async {
    final items = [
      for (final i in d.items)
        if ((_qty[i.id] ?? 0) > 0)
          {
            'sale_item_id': i.id,
            'quantity': _qty[i.id],
            if ((_serials[i.id] ?? const <String>{}).isNotEmpty) 'serials': (_serials[i.id]!).toList(),
          }
    ];
    if (items.isEmpty) return setState(() => _error = 'Choose the items coming back.');
    final news = [for (final l in _new) if (Fmt.parse(l.qty.text) > 0) l];
    if (news.isEmpty) return setState(() => _error = 'Add the items the customer wants instead.');
    for (final l in news) {
      if (l.product.usesSerials && l.serials.length != Fmt.parse(l.qty.text).round()) {
        return setState(() => _error = 'Select the serial or IMEI numbers of ${l.product.name}.');
      }
    }
    if (_code == 'other' && _reason.text.trim().isEmpty) return setState(() => _error = 'Describe the reason.');
    setState(() {
      _saving = true;
      _error = null;
    });
    try {
      final res = await ref.read(serviceRepoProvider).requestExchange({
        'sale_id': d.row.id,
        'reason_code': _code,
        'reason': _reason.text.trim().isEmpty ? null : _reason.text.trim(),
        if (widget.ticketId != null) 'service_ticket_id': widget.ticketId,
        'items': items,
        'new_items': [
          for (final l in news)
            {
              'product_id': l.product.id,
              'quantity': Fmt.parse(l.qty.text),
              if (l.product.usesSerials) 'serials': l.serials,
            }
        ],
      });
      ref.invalidate(exchangeRequestsProvider);
      if (!mounted) return;
      final late = res['outside_return_window'] == true;
      if (late) {
        await showDialog<void>(
          context: context,
          builder: (ctx) => AlertDialog(
            title: const Text('Outside the return period'),
            content: Text('This sale is older than the ${res['return_window_days']}-day return period. The request is saved. Completing it can need a manager who may approve late returns.'),
            actions: [TextButton(onPressed: () => Navigator.pop(ctx), child: const Text('OK'))],
          ),
        );
      }
      if (!mounted) return;
      showToast(context, 'Request ${res['request_no']} saved');
      context.pushReplacement('/exchanges/${res['id']}');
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
    final sold = ref.watch(soldUnitsProvider(d.row.id)).valueOrNull ?? const <String, List<String>>{};
    return FormScaffold(
      title: 'Exchange request for ${d.row.invoiceNo}',
      saveLabel: 'Save request',
      saving: _saving,
      onSave: _submit,
      children: [
        FormSection('Why is the customer exchanging', children: [
          Wrap(spacing: 8, runSpacing: 8, children: [
            for (final e in exchangeReasonLabels.entries)
              ChoiceChip(label: Text(e.value), selected: _code == e.key, onSelected: (_) => setState(() => _code = e.key)),
          ]),
          AppTextField(controller: _reason, label: _code == 'other' ? 'Describe the reason' : 'Note (optional)', maxLines: 2),
        ]),
        FormSection('Items coming back', children: [
          for (final i in d.items)
            AppCard(
              margin: const EdgeInsets.only(bottom: 10),
              padding: const EdgeInsets.all(14),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Row(
                    children: [
                      Expanded(child: Text(i.name, style: context.text.titleSmall?.copyWith(fontWeight: FontWeight.w800))),
                      Text('Sold ${Fmt.qty(i.qty)}', style: TextStyle(color: c.textMuted, fontSize: 12)),
                    ],
                  ),
                  if (i.returnable <= 0.0001)
                    Padding(padding: const EdgeInsets.only(top: 6), child: Text('Already fully returned', style: TextStyle(color: c.textMuted)))
                  else if ((sold[i.id] ?? const []).isNotEmpty)
                    for (final s in sold[i.id]!)
                      CheckboxListTile(
                        dense: true,
                        contentPadding: EdgeInsets.zero,
                        controlAffinity: ListTileControlAffinity.leading,
                        title: Text(s),
                        value: (_serials[i.id] ?? <String>{}).contains(s),
                        onChanged: (v) => setState(() {
                          final set = _serials.putIfAbsent(i.id, () => <String>{});
                          v == true ? set.add(s) : set.remove(s);
                          _qty[i.id] = set.length.toDouble();
                        }),
                      )
                  else
                    Row(
                      children: [
                        IconButton.filledTonal(
                          icon: const Icon(Icons.remove_rounded),
                          onPressed: (_qty[i.id] ?? 0) > 0 ? () => setState(() => _qty[i.id] = ((_qty[i.id] ?? 0) - 1).clamp(0, i.returnable).toDouble()) : null,
                        ),
                        SizedBox(width: 64, child: Center(child: Text(Fmt.qty(_qty[i.id] ?? 0), style: context.text.titleMedium?.copyWith(fontWeight: FontWeight.w800)))),
                        IconButton.filledTonal(
                          icon: const Icon(Icons.add_rounded),
                          onPressed: (_qty[i.id] ?? 0) < i.returnable ? () => setState(() => _qty[i.id] = ((_qty[i.id] ?? 0) + 1).clamp(0, i.returnable).toDouble()) : null,
                        ),
                        const SizedBox(width: 8),
                        Text('of ${Fmt.qty(i.returnable)}', style: TextStyle(color: c.textMuted, fontSize: 12)),
                      ],
                    ),
                ],
              ),
            ),
        ]),
        FormSection('Items the customer wants instead', children: [
          for (var i = 0; i < _new.length; i++)
            AppCard(
              margin: const EdgeInsets.only(bottom: 10),
              padding: const EdgeInsets.all(14),
              child: Column(
                children: [
                  Row(
                    children: [
                      Expanded(child: Text('${_new[i].product.name}  |  ${Fmt.money(_new[i].product.sellingPrice)}', style: const TextStyle(fontWeight: FontWeight.w800))),
                      IconButton(
                        icon: Icon(Icons.close_rounded, color: c.danger),
                        onPressed: () {
                          final l = _new[i];
                          setState(() => _new.removeAt(i));
                          WidgetsBinding.instance.addPostFrameCallback((_) => l.dispose());
                        },
                      ),
                    ],
                  ),
                  if (_new[i].product.usesSerials)
                    AppButton(
                      _new[i].serials.isEmpty ? 'Select units' : '${_new[i].serials.length} unit(s) selected',
                      icon: Icons.qr_code_2_rounded,
                      kind: ButtonKind.secondary,
                      dense: true,
                      onPressed: () => _pickNewSerials(_new[i]),
                    )
                  else
                    AppTextField(
                      controller: _new[i].qty,
                      label: 'Quantity',
                      keyboardType: const TextInputType.numberWithOptions(decimal: true),
                      inputFormatters: [FilteringTextInputFormatter.allow(RegExp(r'^\d*\.?\d{0,3}'))],
                    ),
                ],
              ),
            ),
          AppButton('Add item', icon: Icons.add_rounded, kind: ButtonKind.secondary, expand: true, onPressed: _addNew),
          if (_error != null) Padding(padding: const EdgeInsets.only(top: 8), child: Text(_error!, style: TextStyle(color: c.danger, fontWeight: FontWeight.w700))),
        ]),
      ],
    );
  }
}
