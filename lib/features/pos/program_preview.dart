import 'dart:convert';
import 'dart:math' as math;

import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:supabase_flutter/supabase_flutter.dart';

import '../../core/data/providers.dart';
import '../../core/errors.dart';
import '../../core/offline/offline_queue.dart';
import '../../core/utils/format.dart';
import '../../core/utils/json.dart';
import 'pos_controller.dart';

// The POS asks the database what a sale will cost before it is saved. The database applies price lists, bundles,
// promotions, coupons, the membership discount and loyalty points; the screen shows exactly what comes back, so the
// cashier never sees one total while the server charges another.

/// One line as the database will record it. A bundle comes back as one line per item.
class PreviewLine {
  const PreviewLine({
    required this.productId,
    required this.quantity,
    required this.unitPrice,
    required this.discount,
    required this.programDiscount,
    required this.bundleSaving,
    this.bundleId,
    this.bundleName,
    this.listName,
  });

  final String productId;
  final double quantity;
  final double unitPrice;

  /// Everything taken off the line: manual discount, bundle saving, offers and membership.
  final double discount;

  /// The part of [discount] that came from offers, membership or a bundle price.
  final double programDiscount;
  final double bundleSaving;
  final String? bundleId;
  final String? bundleName;

  /// Name of the price list that set the price, when one did.
  final String? listName;

  bool get isBundle => bundleId != null;

  /// Money in the line before any discount. For a bundle line this is its share of the bundle price.
  double get gross => round2(quantity * unitPrice - bundleSaving);

  /// What the cashier typed by hand.
  double get manualDiscount => math.max(0, round2(discount - programDiscount));

  /// What the line costs after every discount except the invoice-level ones.
  double get amount => round2(quantity * unitPrice - discount);

  factory PreviewLine.fromJson(Map<String, dynamic> j) => PreviewLine(
        productId: (j['product_id'] ?? '').toString(),
        quantity: dbl(j['quantity']),
        unitPrice: dbl(j['unit_price']),
        discount: dbl(j['discount']),
        programDiscount: dbl(j['_program_discount']),
        bundleSaving: dbl(j['_bundle_saving']),
        bundleId: (j['_bundle'] == true) ? (j['_bundle_id'] ?? '').toString() : null,
        bundleName: j['_bundle_name'] as String?,
        listName: j['_list_name'] as String?,
      );
}

class AppliedOffer {
  const AppliedOffer({required this.label, required this.amount, this.code});

  final String label;
  final double amount;
  final String? code;
}

class CouponNote {
  const CouponNote({required this.code, required this.applied, this.reason});

  final String code;
  final bool applied;
  final String? reason;

  /// A code that is valid but gives no discount on this cart does not stop the sale. Any other refusal does.
  bool get blocks => !applied && (reason ?? '').isNotEmpty && !(reason ?? '').startsWith('Not applied.');
}

class MembershipApplied {
  const MembershipApplied({required this.name, required this.percent, required this.amount});

  final String name;
  final double percent;
  final double amount;
}

class ListPrice {
  const ListPrice({required this.price, this.name});

  final double price;
  final String? name;
}

class ProgramPreview {
  const ProgramPreview({
    required this.lines,
    required this.offers,
    required this.couponNotes,
    required this.membership,
    required this.promoTotal,
    required this.memberTotal,
    required this.loyaltyPoints,
    required this.loyaltyDiscount,
    required this.loyaltyEnabled,
    required this.loyaltyBalance,
    required this.loyaltyPayableBefore,
    required this.estimatedNet,
    required this.estimatedTax,
    required this.estimatedTotal,
    required this.listPrices,
    this.pointsError,
  });

  final List<PreviewLine> lines;
  final List<AppliedOffer> offers;
  final List<CouponNote> couponNotes;
  final MembershipApplied? membership;
  final double promoTotal;
  final double memberTotal;
  final int loyaltyPoints;
  final double loyaltyDiscount;
  final bool loyaltyEnabled;
  final int? loyaltyBalance;

  /// What is left to pay after offers and membership, before points. Points can cover only a share of it.
  final double loyaltyPayableBefore;
  final double estimatedNet;
  final double estimatedTax;
  final double estimatedTotal;

  /// Price list prices the database will use, by product id. They are sent with the sale so the same prices apply.
  final Map<String, ListPrice> listPrices;

  /// Set when the points the cashier asked for cannot be used. The preview was worked out without them.
  final String? pointsError;

  int get totalC => Cents.of(estimatedTotal);

  double get subtotal => round2(lines.fold<double>(0, (s, l) => s + l.gross));
  double get manualDiscount => round2(lines.fold<double>(0, (s, l) => s + l.manualDiscount));

  /// A coupon the cashier typed that the database will refuse. The sale cannot be completed until it is removed.
  CouponNote? get blockingCoupon {
    for (final n in couponNotes) {
      if (n.blocks) return n;
    }
    return null;
  }

  /// True when the sale cannot be saved as it stands: a coupon the database refuses, or points that cannot be used.
  bool get blocked => blockingCoupon != null || pointsError != null;

  bool get hasAnyProgram => promoTotal > 0 || memberTotal > 0 || loyaltyDiscount > 0 || lines.any((l) => l.isBundle || l.listName != null);

  /// The preview lines that belong to each cart line, in cart order. A bundle takes all of its item lines.
  List<List<PreviewLine>> groupsFor(CartState cart) {
    final out = <List<PreviewLine>>[];
    var i = 0;
    for (final l in cart.lines) {
      if (i >= lines.length) {
        out.add(const []);
        continue;
      }
      if (l.product.isBundle) {
        final first = lines[i];
        final group = <PreviewLine>[];
        while (i < lines.length && lines[i].isBundle && lines[i].bundleId == first.bundleId) {
          group.add(lines[i]);
          i++;
        }
        out.add(group);
      } else {
        out.add([lines[i]]);
        i++;
      }
    }
    return out;
  }

  factory ProgramPreview.fromJson(Map<String, dynamic> j, {Map<String, ListPrice> listPrices = const {}, String? pointsError}) {
    final prog = asMap(j['program'] ?? const {});
    final loyalty = asMap(prog['loyalty'] ?? const {});
    final member = prog['membership'];
    return ProgramPreview(
      lines: [for (final r in asRows(j['items'])) PreviewLine.fromJson(r)],
      offers: [
        for (final a in asRows(prog['applications']))
          AppliedOffer(label: (a['label'] ?? '').toString(), amount: dbl(a['amount']), code: a['code'] as String?),
      ],
      couponNotes: [
        for (final n in asRows(prog['coupon_notes']))
          CouponNote(code: (n['code'] ?? '').toString(), applied: n['applied'] == true, reason: n['reason'] as String?),
      ],
      membership: member is Map
          ? MembershipApplied(name: (member['name'] ?? '').toString(), percent: dbl(member['percent']), amount: dbl(member['amount']))
          : null,
      promoTotal: dbl(prog['promo_total']),
      memberTotal: dbl(prog['member_total']),
      loyaltyPoints: intOf(loyalty['points']),
      loyaltyDiscount: dbl(loyalty['discount']),
      loyaltyEnabled: loyalty['enabled'] == true,
      loyaltyBalance: loyalty['balance'] == null ? null : intOf(loyalty['balance']),
      loyaltyPayableBefore: dbl(loyalty['payable_before']),
      estimatedNet: dbl(j['estimated_net']),
      estimatedTax: dbl(j['estimated_tax']),
      estimatedTotal: dbl(j['estimated_total']),
      listPrices: listPrices,
      pointsError: pointsError,
    );
  }
}

/// What the cart sends to be priced. Two equal requests are not worked out twice.
class ProgramRequest {
  const ProgramRequest({
    required this.lines,
    required this.customerId,
    required this.branchId,
    required this.couponCodes,
    required this.redeemPoints,
    required this.invoiceDiscount,
  });

  final List<({String productId, double qty, double price, double discount, bool manual, bool bundle})> lines;
  final String? customerId;
  final String? branchId;
  final List<String> couponCodes;
  final int redeemPoints;
  final double invoiceDiscount;

  String get key => jsonEncode({
        'l': [for (final l in lines) [l.productId, l.qty, l.price, l.discount, l.manual, l.bundle]],
        'c': customerId,
        'b': branchId,
        'k': couponCodes,
        'p': redeemPoints,
        'd': invoiceDiscount,
      });

  @override
  bool operator ==(Object other) => other is ProgramRequest && other.key == key;

  @override
  int get hashCode => key.hashCode;

  static ProgramRequest fromCart(CartState cart, {String? branchId}) => ProgramRequest(
        lines: [
          for (final l in cart.lines)
            (productId: l.product.id, qty: l.qty, price: l.price, discount: l.discount, manual: l.manualPrice, bundle: l.product.isBundle),
        ],
        customerId: cart.customer?.id,
        branchId: branchId,
        couponCodes: cart.couponCodes,
        redeemPoints: cart.customer == null ? 0 : cart.redeemPoints,
        invoiceDiscount: cart.invoiceDiscount,
      );
}

class ProgramService {
  ProgramService(this._client);

  final SupabaseClient _client;

  /// Price list prices for the customer, by product id. Empty for a walk-in customer.
  Future<Map<String, ListPrice>> listPrices(ProgramRequest r) async {
    if (r.customerId == null) return const {};
    final items = [for (final l in r.lines) if (!l.bundle) {'product_id': l.productId, 'quantity': l.qty}];
    if (items.isEmpty) return const {};
    final res = await _client.rpc('price_list_prices', params: {'p_customer': r.customerId, 'p_items': items, 'p_branch': r.branchId});
    final out = <String, ListPrice>{};
    for (final row in asRows(res)) {
      final id = (row['product_id'] ?? '').toString();
      final line = r.lines.where((l) => l.productId == id).firstOrNull;
      final price = dbl(row['price']);
      // A price list only ever lowers what the line already shows (for example a wholesale price). Never charge more than the
      // screen showed, and never touch a price the cashier typed.
      if (line == null || line.manual || price > line.price + 0.004) continue;
      out[id] = ListPrice(price: price, name: row['list_name'] as String?);
    }
    return out;
  }

  Future<ProgramPreview> evaluate(ProgramRequest r) async {
    final lp = await listPrices(r);
    Future<Map<String, dynamic>> call(int points) async {
      final res = await _client.rpc('evaluate_program', params: {
        'p': {
          'customer_id': r.customerId,
          'branch_id': r.branchId,
          'coupon_codes': r.couponCodes,
          'redeem_points': points,
          'invoice_discount': r.invoiceDiscount,
          'items': [
            for (final l in r.lines)
              {
                'product_id': l.productId,
                'quantity': l.qty,
                // a price list price replaces the shown price unless the cashier typed a price by hand
                'unit_price': (!l.manual && lp.containsKey(l.productId)) ? lp[l.productId]!.price : l.price,
                'discount': l.discount,
              }
          ],
        }
      });
      return asMap(res);
    }

    try {
      return ProgramPreview.fromJson(await call(r.redeemPoints), listPrices: lp);
    } on PostgrestException catch (e) {
      final m = e.message;
      final aboutPoints = r.redeemPoints > 0 && (m.contains('points') || m.contains('loyalty') || m.contains('redeem'));
      if (!aboutPoints) rethrow;
      return ProgramPreview.fromJson(await call(0), listPrices: lp, pointsError: m);
    }
  }
}

final programServiceProvider = Provider<ProgramService>((ref) => ProgramService(ref.watch(supabaseProvider)));

final programRequestProvider = Provider.autoDispose<ProgramRequest?>((ref) {
  final cart = ref.watch(cartProvider);
  if (cart.isEmpty) return null;
  return ProgramRequest.fromCart(cart, branchId: ref.watch(currentUserProvider).branchId);
});

/// The result of pricing the current cart. Never throws: a lost connection or a refusal is carried as a message
/// and the screen falls back to the plain cart totals.
class ProgramOutcome {
  const ProgramOutcome({this.preview, this.message, this.offline = false});

  final ProgramPreview? preview;
  final String? message;
  final bool offline;
}

final programOutcomeProvider = FutureProvider.autoDispose<ProgramOutcome?>((ref) async {
  final request = ref.watch(programRequestProvider);
  if (request == null) return null;
  var cancelled = false;
  ref.onDispose(() => cancelled = true);
  await Future<void>.delayed(const Duration(milliseconds: 300)); // wait for the cashier to stop tapping
  if (cancelled) return null;
  try {
    return ProgramOutcome(preview: await ref.read(programServiceProvider).evaluate(request));
  } catch (e) {
    if (isNetworkError(e)) return const ProgramOutcome(offline: true);
    return ProgramOutcome(message: friendlyError(e));
  }
});

/// The cart as the cashier should see it: the database's figures when they are available, the plain totals otherwise.
class CartPricing {
  const CartPricing({required this.cart, required this.outcome, required this.loading});

  final CartState cart;
  final ProgramOutcome? outcome;

  /// True while a newer pricing is being worked out. The figures shown are from the previous cart.
  final bool loading;

  ProgramPreview? get preview => outcome?.preview;
  bool get exact => preview != null;
  bool get offline => outcome?.offline ?? false;
  String? get message => outcome?.message;

  int get totalC => preview?.totalC ?? cart.totals.totalC;
  double get total => Cents.toDouble(totalC);
  double get tax => preview?.estimatedTax ?? cart.totals.tax;
}

final cartPricingProvider = Provider.autoDispose<CartPricing>((ref) {
  final cart = ref.watch(cartProvider);
  final async = ref.watch(programOutcomeProvider);
  return CartPricing(cart: cart, outcome: cart.isEmpty ? null : async.valueOrNull, loading: !cart.isEmpty && async.isLoading);
});
