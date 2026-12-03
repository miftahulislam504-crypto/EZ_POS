import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../core/data/providers.dart';
import '../../core/utils/format.dart';
import '../inventory/serial_widgets.dart';
import '../marketing/marketing_data.dart';
import '../products/products_data.dart';

/// A bundle holds no stock of its own: selling one takes its items out of stock. This returns how many whole bundles can
/// be made from the stock at the working location, or null when it is not known.
Future<double?> bundleAvailable(WidgetRef ref, Product bundle) async {
  try {
    final all = await ref.read(comboAvailabilityProvider.future);
    return all[bundle.id];
  } catch (_) {
    return null;
  }
}

/// Asks for the serial or IMEI numbers of every tracked item in a bundle, one number per unit sold.
/// Returns the numbers by item product id (empty when the bundle has no tracked items), or null when cancelled.
Future<Map<String, List<String>>?> pickBundleSerials(
  BuildContext context,
  WidgetRef ref,
  Product bundle,
  double qty, {
  Map<String, List<String>> existing = const {},
}) async {
  final items = await ref.read(comboLinesProvider(bundle.id).future);
  final branchId = ref.read(currentUserProvider).branchId;
  final out = <String, List<String>>{};
  for (final item in items) {
    if (!item.usesSerials) continue;
    final count = (item.quantity * qty).round();
    if (!context.mounted) return null;
    final picked = await showSerialPicker(
      context,
      productId: item.productId,
      productName: '${item.name} (for ${Fmt.qty(qty)} x ${bundle.name})',
      branchId: branchId,
      selected: (existing[item.productId] ?? const <String>[]).take(count).toList(),
      exactCount: count,
    );
    if (picked == null) return null;
    out[item.productId] = picked;
  }
  return out;
}

/// True when any item in the bundle needs serial or IMEI numbers.
Future<bool> bundleNeedsSerials(WidgetRef ref, Product bundle) async {
  final items = await ref.read(comboLinesProvider(bundle.id).future);
  return items.any((i) => i.usesSerials);
}
