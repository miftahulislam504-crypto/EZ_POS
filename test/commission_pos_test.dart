import 'package:ez_pos/features/commission/commission_data.dart';
import 'package:ez_pos/features/pos/pos_controller.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  group('salesperson on the cart', () {
    test('is left out of the sale when nobody is chosen', () {
      final payload = const CartState().toPayload(payments: const [], clientRef: 'r1');
      expect(payload.containsKey('salesperson_id'), false);
    });

    test('is sent with the sale when a team member is chosen', () {
      final payload = const CartState(salespersonId: 'u1', salespersonName: 'Lina').toPayload(payments: const [], clientRef: 'r1');
      expect(payload['salesperson_id'], 'u1');
    });

    test('can be cleared back to the person ringing up the sale', () {
      final cart = const CartState(salespersonId: 'u1', salespersonName: 'Lina').copyWith(clearSalesperson: true);
      expect(cart.salespersonId, isNull);
      expect(cart.salespersonName, isNull);
    });

    test('changing the customer keeps the salesperson', () {
      final cart = const CartState(salespersonId: 'u1', salespersonName: 'Lina').copyWith(clearCustomer: true);
      expect(cart.salespersonId, 'u1');
    });

    test('survives a held cart', () {
      final held = HeldCart(
        id: 'h1',
        name: 'Cart 1',
        createdAt: DateTime(2026, 12, 6),
        cart: const CartState(salespersonId: 'u1', salespersonName: 'Lina'),
      );
      final back = HeldCart.fromJson(held.toJson());
      expect(back.cart.salespersonId, 'u1');
      expect(back.cart.salespersonName, 'Lina');
    });

    test('a held cart saved before the salesperson existed still opens', () {
      final held = HeldCart(id: 'h2', name: 'Cart 2', createdAt: DateTime(2026, 12, 6), cart: const CartState());
      final json = held.toJson()
        ..remove('salesperson_id')
        ..remove('salesperson_name');
      expect(HeldCart.fromJson(json).cart.salespersonId, isNull);
    });
  });

  group('commission follows payment', () {
    CommissionEntry entry(String type) => CommissionEntry.fromJson({
          'id': 'e1',
          'entry_type': type,
          'amount': 10,
          'basis_amount': 100,
          'created_at': '2026-12-06T10:00:00Z',
          'payout_id': null,
        });

    test('entry labels', () {
      expect(entry('collection').typeLabel, 'Customer payment');
      expect(entry('correction').typeLabel, 'Payment reversed');
      expect(entry('return').typeLabel, 'Return');
      expect(entry('void').typeLabel, 'Voided sale');
      expect(entry('sale').typeLabel, 'Sale');
    });

    test('waiting for payment is read from the database row', () {
      final p = CommissionPending.fromJson({'user_id': 'u1', 'full_name': 'Lina', 'pending_commission': 60, 'sale_count': 2});
      expect(p.amount, 60);
      expect(p.saleCount, 2);
      expect(p.name, 'Lina');
    });
  });
}
