import 'package:flutter_test/flutter_test.dart';

import 'package:ez_pos/features/crm/crm_data.dart';
import 'package:ez_pos/features/customers/customers_data.dart';
import 'package:ez_pos/features/marketing/marketing_data.dart';
import 'package:ez_pos/features/orders/orders_data.dart';
import 'package:ez_pos/features/pos/pos_controller.dart';
import 'package:ez_pos/features/pos/program_preview.dart';
import 'package:ez_pos/features/products/products_data.dart';
import 'package:ez_pos/features/service/service_data.dart';

Map<String, dynamic> _ticket({String decision = 'not_applicable', num labour = 300, num discount = 0, num billable = 200}) => {
      'id': 't1',
      'ticket_no': 'SRV-000001',
      'kind': 'repair',
      'priority': 'normal',
      'status': 'ready',
      'product_name': 'Laptop',
      'issue': 'No power',
      'received_on': '2026-11-01',
      'warranty_decision': decision,
      'labour_charge': labour,
      'discount': discount,
      'estimate_amount': 0,
      'parts_value': billable,
      'billable_parts': billable,
      'is_overdue': false,
      'age_days': 3,
    };

void main() {
  group('Promotion', () {
    final base = {
      'id': 'p1',
      'name': 'Mouse 10 percent',
      'kind': 'percent',
      'trigger': 'auto',
      'scope': 'all',
      'percent_off': 10,
      'min_subtotal': 0,
      'is_active': true,
      'weekdays': [1, 2],
      'customer_groups': ['vip'],
      'uses': 3,
      'discount_given': '120.50',
    };

    test('reads the numbers, lists and counters', () {
      final p = Promotion.fromJson(base);
      expect(p.percentOff, 10);
      expect(p.weekdays, [1, 2]);
      expect(p.customerGroups, ['vip']);
      expect(p.uses, 3);
      expect(p.discountGiven, 120.5);
      expect(p.isCoupon, false);
    });

    test('is running only inside its dates and while switched on', () {
      final now = DateTime.now();
      final today = DateTime(now.year, now.month, now.day);
      final past = today.subtract(const Duration(days: 5)).toIso8601String().substring(0, 10);
      final future = today.add(const Duration(days: 5)).toIso8601String().substring(0, 10);
      expect(Promotion.fromJson({...base, 'ends_on': past}).isRunning, false);
      expect(Promotion.fromJson({...base, 'starts_on': future}).isRunning, false);
      expect(Promotion.fromJson({...base, 'starts_on': past, 'ends_on': future}).isRunning, true);
      expect(Promotion.fromJson({...base, 'is_active': false}).isRunning, false);
    });
  });

  group('Gift card', () {
    test('uses the effective status that already counts the expiry date', () {
      final g = GiftCard.fromJson({'id': 'g1', 'code': 'GC-AAAA-BBBB-CCCC', 'initial_amount': 1000, 'balance': 400, 'status': 'active', 'effective_status': 'expired', 'issued_on': '2026-01-01'});
      expect(g.status, 'expired');
      expect(g.isUsable, false);
    });

    test('an active card with a balance is usable', () {
      final g = GiftCard.fromJson({'id': 'g2', 'code': 'X', 'initial_amount': 500, 'balance': 500, 'status': 'active', 'issued_on': '2026-01-01'});
      expect(g.isUsable, true);
    });
  });

  group('Loyalty settings', () {
    test('a program with no rates is not configured', () {
      expect(const LoyaltySettings().isConfigured, false);
      final s = LoyaltySettings.fromJson({'is_enabled': true, 'earn_amount': 100, 'earn_points': 1, 'redeem_value': 0.5, 'max_redeem_percent': 50});
      expect(s.isConfigured, true);
      expect(s.maxRedeemPercent, 50);
    });
  });

  group('Purchase order', () {
    test('line remaining never goes below zero when more arrives than was ordered', () {
      final l = PoLine.fromJson({'id': 'l1', 'product_id': 'p', 'product_name': 'Router', 'quantity': 10, 'received_quantity': 11, 'unit_cost': 950, 'discount': 0, 'line_total': 9500});
      expect(l.remaining, 0);
      final l2 = PoLine.fromJson({'id': 'l2', 'product_id': 'p', 'product_name': 'Router', 'quantity': 10, 'received_quantity': 6, 'unit_cost': 950, 'discount': 0, 'line_total': 9500, 'products': {'tracking_type': 'imei'}});
      expect(l2.remaining, 4);
      expect(l2.usesSerials, true);
    });

    test('status helpers', () {
      final base = {
        'id': 'o1', 'po_no': 'PO-000001', 'supplier_id': 's', 'supplier_name': 'Acme', 'branch_id': 'b', 'branch_name': 'Main', 'order_date': '2026-11-01',
        'subtotal': 100, 'discount': 0, 'tax_amount': 0, 'other_charges': 0, 'total': 100, 'ordered_qty': 10, 'received_qty': 0, 'line_count': 1,
      };
      expect(PurchaseOrder.fromJson({...base, 'status': 'sent'}).isOpenForReceiving, true);
      expect(PurchaseOrder.fromJson({...base, 'status': 'draft'}).isOpenForReceiving, false);
      expect(PurchaseOrder.fromJson({...base, 'status': 'received'}).isClosedOut, true);
    });
  });

  group('Service ticket', () {
    test('a covered job waives the labour', () {
      final t = ServiceTicket.fromJson(_ticket(decision: 'covered', billable: 0));
      expect(t.isCovered, true);
      expect(t.chargeTotal, 0);
    });

    test('labour and parts add up and the discount comes off', () {
      expect(ServiceTicket.fromJson(_ticket()).chargeTotal, 500);
      expect(ServiceTicket.fromJson(_ticket(discount: 50)).chargeTotal, 450);
      expect(ServiceTicket.fromJson(_ticket(discount: 900)).chargeTotal, 0);
    });

    test('closed statuses', () {
      expect(ServiceTicket.fromJson({..._ticket(), 'status': 'delivered'}).isClosed, true);
      expect(ServiceTicket.fromJson({..._ticket(), 'status': 'in_repair'}).isClosed, false);
    });
  });

  group('Exchange request', () {
    test('open until completed, rejected or cancelled', () {
      ExchangeRequest of(String status) => ExchangeRequest.fromJson({
            'id': 'e', 'request_no': 'EXR-000001', 'sale_id': 's', 'invoice_no': 'INV-1', 'status': status, 'reason_code': 'defective', 'requested_at': '2026-11-01T10:00:00Z',
            'return_units': 1, 'new_units': 1,
          });
      expect(of('requested').isOpen, true);
      expect(of('inspected').isOpen, true);
      expect(of('completed').isOpen, false);
      expect(of('rejected').isOpen, false);
      expect(of('cancelled').isOpen, false);
    });
  });

  group('POS pricing preview', () {
    Product product(String id, {String type = 'standard', double price = 1000}) =>
        Product.fromCache({'id': id, 'name': id, 'price': price, 'type': type, 'track_stock': type != 'combo'});

    final json = {
      'items': [
        {'product_id': 'c1', 'quantity': 2, 'unit_price': 600, 'discount': 100, '_bundle': true, '_bundle_id': 'b1', '_bundle_name': 'Starter kit', '_bundle_saving': 100, '_program_discount': 100},
        {'product_id': 'c2', 'quantity': 2, 'unit_price': 400, 'discount': 0, '_bundle': true, '_bundle_id': 'b1', '_bundle_name': 'Starter kit', '_bundle_saving': 0, '_program_discount': 0},
        {'product_id': 'p1', 'quantity': 1, 'unit_price': 1000, 'discount': 150, '_list_name': 'Wholesale', '_program_discount': 100},
      ],
      'program': {
        'applications': [
          {'label': 'Mouse 10 percent', 'amount': 100, 'code': null},
        ],
        'coupon_notes': [
          {'code': 'BAD', 'applied': false, 'reason': 'Coupon has expired.'},
          {'code': 'SAVE', 'applied': false, 'reason': 'Not applied. Minimum not reached.'},
        ],
        'membership': {'name': 'Gold', 'percent': 5, 'amount': 50},
        'promo_total': 100,
        'member_total': 50,
        'loyalty': {'points': 0, 'discount': 0, 'enabled': true, 'balance': 120, 'payable_before': 2000},
      },
      'estimated_net': 1950,
      'estimated_tax': 97.5,
      'estimated_total': 2047.5,
    };

    test('reads the lines, offers, membership and totals the database returns', () {
      final p = ProgramPreview.fromJson(json);
      expect(p.lines.length, 3);
      expect(p.totalC, 204750);
      expect(p.estimatedTax, 97.5);
      expect(p.offers.single.label, 'Mouse 10 percent');
      expect(p.membership!.name, 'Gold');
      expect(p.loyaltyBalance, 120);
      expect(p.loyaltyPayableBefore, 2000);
      expect(p.lines.last.listName, 'Wholesale');
    });

    test('splits money into subtotal, hand-typed discount and offers without counting anything twice', () {
      final p = ProgramPreview.fromJson(json);
      // bundle share 1100 + 800, plus the plain line 1000
      expect(p.subtotal, 2900);
      // only the 50 typed by the cashier on the plain line: the rest of each discount came from offers or the bundle price
      expect(p.manualDiscount, 50);
    });

    test('a bundle takes all of its item lines and a plain product takes one', () {
      final cart = CartState(lines: [
        CartLine(product: product('combo-1', type: 'combo'), qty: 2, price: 1000),
        CartLine(product: product('p1'), qty: 1, price: 1000),
      ]);
      final groups = ProgramPreview.fromJson(json).groupsFor(cart);
      expect(groups.length, 2);
      expect(groups[0].length, 2);
      expect(groups[0].first.bundleName, 'Starter kit');
      expect(groups[1].length, 1);
      expect(groups[1].single.productId, 'p1');
    });

    test('a refused coupon stops the sale, a coupon that only gives nothing does not', () {
      final p = ProgramPreview.fromJson(json);
      expect(p.couponNotes.firstWhere((n) => n.code == 'BAD').blocks, true);
      expect(p.couponNotes.firstWhere((n) => n.code == 'SAVE').blocks, false);
      expect(p.blockingCoupon!.code, 'BAD');
      expect(p.blocked, true);
    });

    test('points the database cannot use are carried as a message', () {
      final p = ProgramPreview.fromJson(json, pointsError: 'At most 40 points can be used on this bill.');
      expect(p.pointsError, isNotNull);
      expect(p.blocked, true);
    });

    test('two equal requests share one pricing', () {
      ProgramRequest of(int points) => ProgramRequest(
            lines: [(productId: 'p1', qty: 1, price: 1000, discount: 0, manual: false, bundle: false)],
            customerId: 'c',
            branchId: 'b',
            couponCodes: const ['SAVE10'],
            redeemPoints: points,
            invoiceDiscount: 0,
          );
      expect(of(10) == of(10), true);
      expect(of(10) == of(20), false);
      expect(of(10).hashCode, of(10).hashCode);
    });
  });

  group('Cart with offers', () {
    Product product(String id, {String type = 'standard'}) => Product.fromCache({'id': id, 'name': id, 'price': 500, 'type': type, 'track_stock': type != 'combo'});

    test('sends coupons and points, and the price list price unless the cashier typed a price', () {
      final cart = CartState(
        customer: Customer.fromCache({'id': 'cust', 'name': 'Rahim'}),
        couponCodes: const ['SAVE10'],
        redeemPoints: 50,
        lines: [
          CartLine(product: product('a'), qty: 1, price: 500),
          CartLine(product: product('b'), qty: 1, price: 500, manualPrice: true),
        ],
      );
      final payload = cart.toPayload(payments: const [], clientRef: 'r', listPrices: const {'a': 450, 'b': 450});
      expect(payload['coupon_codes'], ['SAVE10']);
      expect(payload['redeem_points'], 50);
      final items = payload['items'] as List;
      expect((items[0] as Map)['unit_price'], 450); // the list price replaces the shown price
      expect((items[1] as Map)['unit_price'], 500); // a price typed by hand is left alone
    });

    test('points need a customer', () {
      final cart = CartState(redeemPoints: 50, lines: [CartLine(product: product('a'), qty: 1, price: 500)]);
      expect(cart.toPayload(payments: const [], clientRef: 'r').containsKey('redeem_points'), false);
    });

    test('sends the serial numbers chosen for the items inside a bundle', () {
      final cart = CartState(lines: [
        CartLine(product: product('kit', type: 'combo'), qty: 1, price: 500, componentSerials: const {'phone': ['111', '222']}),
      ]);
      final item = (cart.toPayload(payments: const [], clientRef: 'r')['items'] as List).single as Map;
      expect(item['component_serials'], {'phone': ['111', '222']});
    });

    test('a held cart keeps its coupons, points, price flag and bundle type', () {
      final line = CartLine(product: product('kit', type: 'combo'), qty: 2, price: 500, manualPrice: true, componentSerials: const {'phone': ['111', '222']});
      final back = CartLine.fromJson(line.toJson());
      expect(back.product.isBundle, true);
      expect(back.manualPrice, true);
      expect(back.componentSerials['phone'], ['111', '222']);
    });

    test('changing the customer clears the points chosen for the old one', () {
      final cart = CartState(customer: Customer.fromCache({'id': 'a', 'name': 'A'}), redeemPoints: 30);
      final cleared = cart.copyWith(clearCustomer: true);
      expect(cleared.redeemPoints, 0);
    });
  });

  group('Segment rules', () {
    test('only the rules that are set are sent', () {
      const rules = SegmentRules(minSpend: 50000, inactiveDays: 60, groups: ['vip'], optInOnly: true);
      expect(rules.toJson(), {'min_spend': 50000, 'inactive_days': 60, 'groups': ['vip'], 'opt_in_only': true});
      expect(const SegmentRules().isEmpty, true);
      expect(rules.isEmpty, false);
    });

    test('rules survive a round trip and describe themselves', () {
      const rules = SegmentRules(minOrders: 3, hasMembership: false, birthdayMonth: 12, segments: ['At risk'], tags: ['eid']);
      final back = SegmentRules.fromJson(rules.toJson());
      expect(back.minOrders, 3);
      expect(back.hasMembership, false);
      expect(back.birthdayMonth, 12);
      expect(back.segments, ['At risk']);
      expect(back.describe(), containsAll(['At least 3 orders', 'No membership', 'Birthday in month 12', 'Segment: At risk', 'Tag: eid']));
    });

    test('equal queries share one result', () {
      const a = SegmentQuery(rules: SegmentRules(minSpend: 100));
      const b = SegmentQuery(rules: SegmentRules(minSpend: 100));
      const c = SegmentQuery(rules: SegmentRules(minSpend: 200));
      expect(a == b, true);
      expect(a == c, false);
    });

    test('the named buying patterns match the ones the database produces', () {
      expect(crmRfmSegments, containsAll(['Champions', 'Loyal', 'New or recent', 'Needs attention', 'At risk', 'Hibernating', 'Lost', 'No purchases']));
      for (final s in crmRfmSegments) {
        expect(crmRfmHints.containsKey(s), true, reason: s);
      }
    });
  });
}
