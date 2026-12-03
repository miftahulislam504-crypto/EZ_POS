import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';

import '../../core/data/providers.dart';
import '../../core/errors.dart';
import '../../core/theme/app_colors.dart';
import '../../core/utils/format.dart';
import '../../core/utils/json.dart';
import '../../core/widgets/feedback.dart';
import '../../core/widgets/inputs.dart';
import '../../core/widgets/layout.dart';
import '../../core/widgets/surfaces.dart';
import '../approvals/approvals_data.dart';
import '../marketing/p4_ui.dart';
import '../pos/customer_picker.dart';
import 'service_data.dart';

/// Open a service ticket. Pass [warrantyId] to start from a warranty found in the look-up.
class ServiceTicketFormPage extends ConsumerStatefulWidget {
  const ServiceTicketFormPage({super.key, this.warrantyId});

  final String? warrantyId;

  @override
  ConsumerState<ServiceTicketFormPage> createState() => _ServiceTicketFormPageState();
}

class _ServiceTicketFormPageState extends ConsumerState<ServiceTicketFormPage> {
  String _kind = 'repair';
  String _priority = 'normal';
  String? _customerId;
  String? _customerName;
  final _walkName = TextEditingController();
  final _walkPhone = TextEditingController();
  final _product = TextEditingController();
  final _serial = TextEditingController();
  final _accessories = TextEditingController();
  final _issue = TextEditingController();
  final _estimate = TextEditingController();
  DateTime? _promised;
  String? _technicianId;
  Map<String, dynamic>? _warranty;
  bool _loadingWarranty = false;
  bool _saving = false;
  String? _error;

  @override
  void initState() {
    super.initState();
    if (widget.warrantyId != null) _loadWarranty(widget.warrantyId!);
  }

  @override
  void dispose() {
    for (final c in [_walkName, _walkPhone, _product, _serial, _accessories, _issue, _estimate]) {
      c.dispose();
    }
    super.dispose();
  }

  Future<void> _loadWarranty(String id) async {
    setState(() => _loadingWarranty = true);
    try {
      final row = await ref.read(supabaseProvider).from('warranties_view').select().eq('id', id).maybeSingle();
      if (!mounted) return;
      if (row != null) {
        setState(() {
          _warranty = row;
          _kind = 'warranty_claim';
          _product.text = (row['product_name'] as String?) ?? '';
          _serial.text = (row['serial_no'] as String?) ?? '';
          _customerId = row['customer_id'] as String?;
          _customerName = row['customer_name'] as String?;
        });
      }
    } catch (e) {
      if (mounted) setState(() => _error = friendlyError(e));
    } finally {
      if (mounted) setState(() => _loadingWarranty = false);
    }
  }

  Future<void> _save() async {
    if (_product.text.trim().isEmpty) return setState(() => _error = 'Enter the product.');
    if (_issue.text.trim().isEmpty) return setState(() => _error = 'Describe the problem.');
    if (_customerId == null && (_walkName.text.trim().isEmpty || _walkPhone.text.trim().isEmpty)) {
      return setState(() => _error = 'Select a customer or enter a name and phone number.');
    }
    setState(() {
      _saving = true;
      _error = null;
    });
    try {
      final r = await ref.read(serviceRepoProvider).createTicket({
        'kind': _kind,
        'priority': _priority,
        'customer_id': _customerId,
        if (_customerId == null) ...{'customer_name': _walkName.text.trim(), 'customer_phone': _walkPhone.text.trim()},
        'warranty_id': _warranty?['id'],
        'product_id': _warranty?['product_id'],
        'product_name': _product.text.trim(),
        'serial_no': _serial.text.trim(),
        'accessories': _accessories.text.trim(),
        'issue': _issue.text.trim(),
        'promised_on': _promised == null ? null : Fmt.iso(_promised!),
        'technician_id': _technicianId,
        'estimate_amount': _estimate.text.trim().isEmpty ? 0 : Fmt.parse(_estimate.text),
        'branch_id': ref.read(currentUserProvider).branchId,
      });
      ref.invalidate(serviceTicketsProvider);
      if (mounted) {
        showToast(context, 'Ticket ${r['ticket_no']} opened');
        context.pushReplacement('/service/${r['id']}');
      }
    } catch (e) {
      if (mounted) setState(() {
        _saving = false;
        _error = friendlyError(e);
      });
    }
  }

  @override
  Widget build(BuildContext context) {
    final c = context.colors;
    final names = ref.watch(memberNamesProvider).valueOrNull ?? const <String, String>{};
    final warrantyOk = _warranty != null;
    return FormScaffold(
      title: 'New service ticket',
      saveLabel: 'Open ticket',
      saving: _saving,
      onSave: _loadingWarranty ? null : _save,
      children: [
        FormSection('Type', children: [
          SegmentedButton<String>(
            showSelectedIcon: false,
            segments: const [
              ButtonSegment(value: 'repair', label: Text('Repair')),
              ButtonSegment(value: 'warranty_claim', label: Text('Warranty claim')),
              ButtonSegment(value: 'inspection', label: Text('Inspection')),
            ],
            selected: {_kind == 'installation' || _kind == 'replacement' ? 'repair' : _kind},
            onSelectionChanged: (v) => setState(() => _kind = v.first),
          ),
          if (_kind == 'warranty_claim' && !warrantyOk)
            Padding(
              padding: const EdgeInsets.only(top: 10),
              child: Text('A claim needs a warranty. Enter the serial or IMEI number below and it is matched automatically, or start from the warranty look-up.', style: context.text.bodySmall?.copyWith(color: c.textMuted)),
            ),
          if (warrantyOk)
            Padding(
              padding: const EdgeInsets.only(top: 10),
              child: AppCard(
                color: c.successSoft,
                borderColor: Colors.transparent,
                child: Text('Warranty on ${_warranty!['invoice_no'] ?? 'the invoice'} runs until ${Fmt.date(parseDate(_warranty!['ends_on']))}.', style: TextStyle(color: c.success, fontWeight: FontWeight.w700)),
              ),
            ),
        ]),
        FormSection('Customer', children: [
          InkWell(
            borderRadius: BorderRadius.circular(12),
            onTap: () async {
              final pick = await showCustomerPicker(context);
              if (pick?.customer != null) {
                setState(() {
                  _customerId = pick!.customer!.id;
                  _customerName = pick.customer!.name;
                });
              }
            },
            child: InputDecorator(
              decoration: InputDecoration(labelText: 'Customer', suffixIcon: _customerId == null ? null : IconButton(icon: const Icon(Icons.close_rounded), onPressed: () => setState(() {
                _customerId = null;
                _customerName = null;
              }))),
              child: Text(_customerName ?? 'Choose a customer, or enter a walk-in below'),
            ),
          ),
          if (_customerId == null) ...[
            const SizedBox(height: 12),
            FieldRow([
              AppTextField(controller: _walkName, label: 'Walk-in name', textCapitalization: TextCapitalization.words),
              AppTextField(controller: _walkPhone, label: 'Phone', keyboardType: TextInputType.phone),
            ]),
          ],
        ]),
        FormSection('Item', children: [
          AppTextField(controller: _product, label: 'Product', textCapitalization: TextCapitalization.sentences),
          AppTextField(controller: _serial, label: 'Serial or IMEI (optional)'),
          AppTextField(controller: _accessories, label: 'Accessories left with us (optional)'),
        ]),
        FormSection('Problem', children: [
          AppTextField(controller: _issue, label: 'What is wrong', maxLines: 3, textCapitalization: TextCapitalization.sentences),
          FieldRow([
            DateField(label: 'Promised for', value: _promised, allowClear: true, onChanged: (d) => setState(() => _promised = d), firstDate: DateTime.now().subtract(const Duration(days: 1)), lastDate: DateTime(2100)),
            PickerField<String>(
              label: 'Priority',
              value: _priority,
              options: const [PickerOption('low', 'Low'), PickerOption('normal', 'Normal'), PickerOption('high', 'High'), PickerOption('urgent', 'Urgent')],
              onChanged: (v) => setState(() => _priority = v ?? 'normal'),
            ),
          ]),
          FieldRow([
            PickerField<String>(label: 'Technician (optional)', value: _technicianId, options: [for (final e in names.entries) PickerOption(e.key, e.value)], onChanged: (v) => setState(() => _technicianId = v)),
            MoneyField(controller: _estimate, label: 'Estimate (optional)'),
          ]),
          if (_error != null) ...[const SizedBox(height: 12), ErrorBox(_error!)],
        ]),
      ],
    );
  }
}
