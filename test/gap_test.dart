import 'package:ez_pos/features/customers/credit_data.dart';
import 'package:ez_pos/features/installments/late_fee_data.dart';
import 'package:ez_pos/features/inventory/stock_gap_data.dart';
import 'package:ez_pos/features/products/variants_data.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  group('late fee rule', () {
    test('off by default', () {
      expect(const LateFeeConfig().enabled, false);
      expect(const LateFeeConfig().describe(), 'Late fees are off.');
    });

    test('reads the saved settings', () {
      final c = LateFeeConfig.fromSettings({
        'late_fee_enabled': true,
        'late_fee_type': 'percent',
        'late_fee_rate': 5,
        'late_fee_grace_days': 3,
        'late_fee_period': 'weekly',
        'late_fee_cap_percent': 20,
      });
      expect(c.enabled, true);
      expect(c.type, 'percent');
      expect(c.graceDays, 3);
      expect(c.cap, isNull);
      expect(c.capPercent, 20);
      expect(c.describe(), contains('every week'));
      expect(c.describe(), contains('3 day'));
    });
  });

  group('credit status', () {
    test('over the limit', () {
      final s = CreditStatus.fromJson({'limit': 3000, 'own_limit': 3000, 'balance': 5500, 'available': 0, 'on_hold': false, 'can_override': true});
      expect(s.hasLimit, true);
      expect(s.isOver, true);
    });

    test('no limit', () {
      final s = CreditStatus.fromJson({'balance': 100, 'on_hold': false, 'can_override': false});
      expect(s.hasLimit, false);
      expect(s.isOver, false);
    });
  });

  group('variants and stock', () {
    test('variant label joins the option values', () {
      final v = VariantRow.fromJson({
        'id': '1',
        'name': 'Polo - M / Red',
        'attributes': {'Size': 'M', 'Color': 'Red'},
        'selling_price': 500,
        'purchase_price': 300,
        'is_active': true,
        'on_hand': 8,
        'reserved': 3,
        'available': 5,
      });
      expect(v.label, 'M / Red');
      expect(v.available, 5);
    });

    test('availability row reads status and limits', () {
      final r = AvailabilityRow.fromJson({
        'product_id': 'p',
        'name': 'Pen',
        'on_hand': 80,
        'damaged': 0,
        'reserved': 0,
        'available': 80,
        'low_limit': 10,
        'max_limit': 50,
        'status': 'over',
        'over_by': 30,
      });
      expect(r.status, 'over');
      expect(r.overBy, 30);
      expect(r.maxLimit, 50);
    });

    test('reorder reason labels', () {
      final r = ReorderRow.fromJson({
        'product_id': 'p',
        'name': 'Tape',
        'on_hand': 4,
        'reserved': 0,
        'available': 4,
        'on_order': 0,
        'low_limit': 10,
        'daily_sales': 0,
        'target': 10,
        'suggested_qty': 6,
        'unit_cost': 20,
        'est_cost': 120,
        'reason': 'below_minimum',
      });
      expect(r.reasonLabel, 'Below minimum');
      expect(r.suggestedQty, 6);
    });
  });
}
