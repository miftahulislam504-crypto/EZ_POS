import 'dart:convert';

import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:uuid/uuid.dart';

import '../../core/data/providers.dart';
import '../../core/utils/format.dart';
import '../../core/utils/json.dart';
import '../customers/customers_data.dart';
import '../products/products_data.dart';
import '../pricing/pricing_data.dart';

class CartLine {
  const CartLine({
    required this.product,
    required this.qty,
    required this.price,
    this.discount = 0,
    this.serials = const [],
    this.manualPrice = false,
    this.componentSerials = const {},
  });

  final Product product;
  final double qty;
  final double price;
  final double discount;

  /// Serial/IMEI numbers chosen for this line (serial and IMEI products only). One per unit.
  final List<String> serials;

  /// True when the cashier typed this price. Only then is a price list price left alone.
  final bool manualPrice;

  /// Bundles only: the numbers chosen for each serial or IMEI item inside the bundle, keyed by the item's product id.
  final Map<String, List<String>> componentSerials;

  CartLine copyWith({
    double? qty,
    double? price,
    double? discount,
    List<String>? serials,
    bool? manualPrice,
    Map<String, List<String>>? componentSerials,
  }) =>
      CartLine(
          product: product,
          qty: qty ?? this.qty,
          price: price ?? this.price,
          discount: discount ?? this.discount,
          serials: serials ?? this.serials,
          manualPrice: manualPrice ?? this.manualPrice,
          componentSerials: componentSerials ?? this.componentSerials);

  // Everything below is integer cents and matches create_sale() in the database exactly.
  int get grossC => ((qty * 1000).round() * Cents.of(price) + 500) ~/ 1000;
  int get discountC => Cents.of(discount).clamp(0, grossC).toInt();
  int get net1C => grossC - discountC;

  Map<String, dynamic> toJson() => {
        'product': product.toCache(),
        'qty': qty,
        'price': price,
        'discount': discount,
        'serials': serials,
        'manual_price': manualPrice,
        'component_serials': componentSerials,
      };

  factory CartLine.fromJson(Map<String, dynamic> j) => CartLine(
        product: Product.fromCache(asMap(j['product'])),
        qty: dbl(j['qty']),
        price: dbl(j['price']),
        discount: dbl(j['discount']),
        serials: [for (final s in (j['serials'] as List? ?? const [])) s.toString()],
        manualPrice: j['manual_price'] == true,
        componentSerials: {
          for (final e in asMap(j['component_serials'] ?? const {}).entries) e.key: [for (final s in (e.value as List? ?? const [])) s.toString()],
        },
      );
}

class CartTotals {
  const CartTotals({
    required this.grossC,
    required this.itemDiscountC,
    required this.invoiceDiscountC,
    required this.netC,
    required this.taxC,
    required this.lineNetC,
    required this.lineTaxC,
  });

  final int grossC;
  final int itemDiscountC;
  final int invoiceDiscountC;
  final int netC;
  final int taxC;
  final List<int> lineNetC;
  final List<int> lineTaxC;

  int get totalC => netC + taxC;
  double get gross => Cents.toDouble(grossC);
  double get itemDiscount => Cents.toDouble(itemDiscountC);
  double get invoiceDiscount => Cents.toDouble(invoiceDiscountC);
  double get tax => Cents.toDouble(taxC);
  double get total => Cents.toDouble(totalC);
}

class CartState {
  const CartState({
    this.lines = const [],
    this.invoiceDiscount = 0,
    this.customer,
    this.note = '',
    this.couponCodes = const [],
    this.redeemPoints = 0,
    this.salespersonId,
    this.salespersonName,
  });

  final List<CartLine> lines;
  final double invoiceDiscount;
  final Customer? customer;
  final String note;

  /// Coupon codes the cashier typed. The database decides which of them apply.
  final List<String> couponCodes;

  /// Loyalty points the customer spends on this bill. Needs a customer.
  final int redeemPoints;

  /// The team member credited with this sale (for commission). Empty means the person ringing it up.
  final String? salespersonId;
  final String? salespersonName;

  bool get isEmpty => lines.isEmpty;
  int get itemCount => lines.length;
  double get quantity => lines.fold(0, (s, l) => s + l.qty);

  CartState copyWith({
    List<CartLine>? lines,
    double? invoiceDiscount,
    Customer? customer,
    bool clearCustomer = false,
    String? note,
    List<String>? couponCodes,
    int? redeemPoints,
    String? salespersonId,
    String? salespersonName,
    bool clearSalesperson = false,
  }) =>
      CartState(
        lines: lines ?? this.lines,
        invoiceDiscount: invoiceDiscount ?? this.invoiceDiscount,
        customer: clearCustomer ? null : (customer ?? this.customer),
        note: note ?? this.note,
        couponCodes: couponCodes ?? this.couponCodes,
        // points belong to one customer, so they go when the customer goes
        redeemPoints: clearCustomer ? 0 : (redeemPoints ?? this.redeemPoints),
        salespersonId: clearSalesperson ? null : (salespersonId ?? this.salespersonId),
        salespersonName: clearSalesperson ? null : (salespersonName ?? this.salespersonName),
      );

  CartTotals get totals {
    final sub1 = lines.fold<int>(0, (s, l) => s + l.net1C);
    final int invD = Cents.of(invoiceDiscount).clamp(0, sub1).toInt();
    var gross = 0, itemDisc = 0, net = 0, tax = 0;
    final lineNet = <int>[];
    final lineTax = <int>[];
    for (final l in lines) {
      gross += l.grossC;
      itemDisc += l.discountC;
      final n = sub1 > 0 ? (l.net1C * (sub1 - invD) * 2 + sub1) ~/ (2 * sub1) : 0;
      final rateBp = (l.product.taxRate * 100).round();
      final t = (n * rateBp + 5000) ~/ 10000;
      lineNet.add(n);
      lineTax.add(t);
      net += n;
      tax += t;
    }
    return CartTotals(
      grossC: gross,
      itemDiscountC: itemDisc,
      invoiceDiscountC: invD,
      netC: net,
      taxC: tax,
      lineNetC: lineNet,
      lineTaxC: lineTax,
    );
  }

  /// [listPrices] are the price list prices the database worked out for this cart (product id to price). A line the
  /// cashier priced by hand keeps its own price. Without them (offline) the shown prices are sent and the database
  /// applies its price lists when the sale arrives.
  Map<String, dynamic> toPayload({
    required List<Map<String, dynamic>> payments,
    required String clientRef,
    Map<String, double> listPrices = const {},
  }) =>
      {
        'customer_id': customer?.id,
        'note': note.trim().isEmpty ? null : note.trim(),
        'invoice_discount': invoiceDiscount,
        'client_ref': clientRef,
        if (couponCodes.isNotEmpty) 'coupon_codes': couponCodes,
        if (customer != null && redeemPoints > 0) 'redeem_points': redeemPoints,
        if (salespersonId != null) 'salesperson_id': salespersonId,
        'items': [
          for (final l in lines)
            {
              'product_id': l.product.id,
              'quantity': l.qty,
              'unit_price': (!l.manualPrice && listPrices.containsKey(l.product.id)) ? listPrices[l.product.id] : l.price,
              'discount': l.discount,
              if (l.product.usesSerials) 'serials': l.serials,
              if (l.product.isBundle && l.componentSerials.isNotEmpty) 'component_serials': l.componentSerials,
            }
        ],
        'payments': payments,
      };
}

class CartNotifier extends Notifier<CartState> {
  @override
  CartState build() {
    ref.watch(userIdProvider); // a new user always starts with an empty cart
    return const CartState();
  }

  // A branch price or a running promotion replaces the list price at the working branch.
  PriceOverride? _override(Product p) => ref.read(effectivePricesProvider).valueOrNull?[p.id];

  double _listPrice(Product p) => _override(p)?.sellingPrice ?? p.sellingPrice;

  double? _wholesaleOf(Product p) => _override(p)?.wholesalePrice ?? p.wholesalePrice;

  double _priceFor(Product p) {
    final wholesale = state.customer?.group == 'wholesale' && _wholesaleOf(p) != null;
    return wholesale ? _wholesaleOf(p)! : _listPrice(p);
  }

  /// Adds one unit (or [qty]). Returns a message when the item cannot be added, otherwise null.
  String? add(Product p, {double qty = 1}) {
    final allowNegative = ref.read(appUserProvider).valueOrNull?.business.allowNegativeStock ?? false;
    final idx = state.lines.indexWhere((l) => l.product.id == p.id);
    final current = idx >= 0 ? state.lines[idx].qty : 0.0;
    if (p.trackStock && !allowNegative && current + qty > p.stock + 0.0001) {
      return p.stock <= 0 ? '"${p.name}" is out of stock.' : 'Only ${Fmt.qty(p.stock)} of "${p.name}" in stock.';
    }
    final lines = [...state.lines];
    if (idx >= 0) {
      lines[idx] = lines[idx].copyWith(qty: current + qty);
    } else {
      lines.add(CartLine(product: p, qty: qty, price: _priceFor(p)));
    }
    state = state.copyWith(lines: lines);
    return null;
  }

  /// Sets the units chosen for a serial/IMEI product. The quantity always equals the number of serials.
  void setSerials(Product p, List<String> serials) {
    final idx = state.lines.indexWhere((l) => l.product.id == p.id);
    if (serials.isEmpty) {
      if (idx >= 0) remove(p.id);
      return;
    }
    final lines = [...state.lines];
    if (idx >= 0) {
      lines[idx] = lines[idx].copyWith(qty: serials.length.toDouble(), serials: serials);
    } else {
      lines.add(CartLine(product: p, qty: serials.length.toDouble(), price: _priceFor(p), serials: serials));
    }
    state = state.copyWith(lines: lines);
  }

  String? setQty(String productId, double qty) {
    final idx = state.lines.indexWhere((l) => l.product.id == productId);
    if (idx < 0) return null;
    if (state.lines[idx].product.usesSerials) return 'Choose the units from the serial list.';
    if (qty <= 0) {
      remove(productId);
      return null;
    }
    final line = state.lines[idx];
    if (line.product.isBundle) {
      if (qty != qty.truncateToDouble()) return 'Bundles are sold in whole numbers.';
      if (line.componentSerials.isNotEmpty) return 'Choose the serial numbers again for the new quantity.';
    }
    final allowNegative = ref.read(appUserProvider).valueOrNull?.business.allowNegativeStock ?? false;
    if (line.product.trackStock && !allowNegative && qty > line.product.stock + 0.0001) {
      return 'Only ${Fmt.qty(line.product.stock)} of "${line.product.name}" in stock.';
    }
    final lines = [...state.lines];
    lines[idx] = line.copyWith(qty: qty);
    state = state.copyWith(lines: lines);
    return null;
  }

  /// [price] is what the cashier saw in the price box. When it differs from [shownPrice] (what the line showed before
  /// the edit) it counts as a price typed by hand.
  void updateLine(String productId, {double? price, double? discount, double? shownPrice}) {
    final lines = [
      for (final l in state.lines)
        if (l.product.id != productId)
          l
        else
          l.copyWith(
            price: price != null && (shownPrice == null || (price - shownPrice).abs() > 0.004) ? price : null,
            discount: discount,
            manualPrice: price != null && shownPrice != null && (price - shownPrice).abs() > 0.004 ? true : null,
          ),
    ];
    state = state.copyWith(lines: lines);
  }

  /// Sets the serial or IMEI numbers chosen for the items inside a bundle.
  void setComponentSerials(String bundleId, Map<String, List<String>> serials) {
    final lines = [
      for (final l in state.lines) l.product.id == bundleId ? l.copyWith(componentSerials: serials) : l,
    ];
    state = state.copyWith(lines: lines);
  }

  /// Adds a bundle (or more of it) to the cart. Availability is checked by the caller against the items' stock.
  void addBundle(Product p, {double qty = 1, Map<String, List<String>>? componentSerials}) {
    final idx = state.lines.indexWhere((l) => l.product.id == p.id);
    final lines = [...state.lines];
    if (idx >= 0) {
      lines[idx] = lines[idx].copyWith(qty: lines[idx].qty + qty, componentSerials: componentSerials ?? lines[idx].componentSerials);
    } else {
      lines.add(CartLine(product: p, qty: qty, price: p.sellingPrice, componentSerials: componentSerials ?? const {}));
    }
    state = state.copyWith(lines: lines);
  }

  /// Sets the number of a bundle together with the serial or IMEI numbers chosen for its items.
  void setBundle(Product p, double qty, Map<String, List<String>> serials) {
    final idx = state.lines.indexWhere((l) => l.product.id == p.id);
    if (idx < 0) return;
    final lines = [...state.lines];
    lines[idx] = lines[idx].copyWith(qty: qty, componentSerials: serials);
    state = state.copyWith(lines: lines);
  }

  /// Adds a coupon code. Returns a message when it cannot be added.
  String? addCoupon(String raw) {
    final code = raw.trim().toUpperCase();
    if (code.isEmpty) return 'Enter a coupon code.';
    if (state.couponCodes.contains(code)) return 'This coupon is already on the sale.';
    state = state.copyWith(couponCodes: [...state.couponCodes, code]);
    return null;
  }

  void removeCoupon(String code) => state = state.copyWith(couponCodes: [for (final c in state.couponCodes) if (c != code) c]);

  void setRedeemPoints(int points) => state = state.copyWith(redeemPoints: points < 0 ? 0 : points);

  void remove(String productId) => state = state.copyWith(lines: [for (final l in state.lines) if (l.product.id != productId) l]);

  void setInvoiceDiscount(double v) => state = state.copyWith(invoiceDiscount: v < 0 ? 0 : v);

  void setCustomer(Customer? c) {
    if (c == null) {
      state = state.copyWith(clearCustomer: true);
      return;
    }
    // Re-price lines for wholesale customers when a wholesale price exists.
    final lines = [
      for (final l in state.lines)
        c.group == 'wholesale' && _wholesaleOf(l.product) != null && l.price == _listPrice(l.product)
            ? l.copyWith(price: _wholesaleOf(l.product))
            : l,
    ];
    // points belong to one customer: a different customer starts with none selected
    state = state.copyWith(customer: c, lines: lines, redeemPoints: c.id == state.customer?.id ? null : 0);
  }

  void setNote(String v) => state = state.copyWith(note: v);

  /// Credits the sale to another team member. Null goes back to the person ringing it up.
  void setSalesperson(String? id, String? name) =>
      state = id == null ? state.copyWith(clearSalesperson: true) : state.copyWith(salespersonId: id, salespersonName: name);

  void clear() => state = const CartState();

  void restore(CartState s) => state = s;
}

final cartProvider = NotifierProvider<CartNotifier, CartState>(CartNotifier.new);

// ---------------------------------------------------------------- held carts
class HeldCart {
  const HeldCart({required this.id, required this.name, required this.createdAt, required this.cart});

  final String id;
  final String name;
  final DateTime createdAt;
  final CartState cart;

  Map<String, dynamic> toJson() => {
        'id': id,
        'name': name,
        'created_at': createdAt.toIso8601String(),
        'lines': [for (final l in cart.lines) l.toJson()],
        'invoice_discount': cart.invoiceDiscount,
        'customer': cart.customer?.toCache(),
        'note': cart.note,
        'coupon_codes': cart.couponCodes,
        'redeem_points': cart.redeemPoints,
        'salesperson_id': cart.salespersonId,
        'salesperson_name': cart.salespersonName,
      };

  factory HeldCart.fromJson(Map<String, dynamic> j) => HeldCart(
        id: j['id'] as String,
        name: j['name'] as String,
        createdAt: DateTime.tryParse(j['created_at'] as String? ?? '') ?? DateTime.now(),
        cart: CartState(
          lines: [for (final l in asRows(j['lines'])) CartLine.fromJson(l)],
          invoiceDiscount: dbl(j['invoice_discount']),
          customer: j['customer'] == null ? null : Customer.fromCache(asMap(j['customer'])),
          note: (j['note'] as String?) ?? '',
          couponCodes: [for (final c in (j['coupon_codes'] as List? ?? const [])) c.toString()],
          redeemPoints: intOf(j['redeem_points']),
          salespersonId: j['salesperson_id'] as String?,
          salespersonName: j['salesperson_name'] as String?,
        ),
      );
}

class HeldCartsNotifier extends Notifier<List<HeldCart>> {
  static const _key = 'held_carts';

  @override
  List<HeldCart> build() {
    final raw = ref.read(sharedPrefsProvider).getString(_key);
    if (raw == null || raw.isEmpty) return const [];
    try {
      return [for (final j in (jsonDecode(raw) as List)) HeldCart.fromJson(asMap(j))];
    } catch (_) {
      return const [];
    }
  }

  Future<void> _save() => ref.read(sharedPrefsProvider).setString(_key, jsonEncode([for (final h in state) h.toJson()]));

  Future<void> hold(CartState cart, {String? name}) async {
    final label = (name == null || name.trim().isEmpty) ? 'Cart ${state.length + 1}' : name.trim();
    state = [...state, HeldCart(id: const Uuid().v4(), name: label, createdAt: DateTime.now(), cart: cart)];
    await _save();
  }

  Future<void> discard(String id) async {
    state = [for (final h in state) if (h.id != id) h];
    await _save();
  }
}

final heldCartsProvider = NotifierProvider<HeldCartsNotifier, List<HeldCart>>(HeldCartsNotifier.new);
