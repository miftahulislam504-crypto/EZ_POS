import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../core/data/providers.dart';
import '../../core/models/app_user.dart';
import '../../core/utils/format.dart';
import '../../core/utils/json.dart';

// ---------------------------------------------------------------- promotions and coupons

class Promotion {
  const Promotion({
    required this.id,
    required this.name,
    required this.kind,
    required this.trigger,
    required this.scope,
    required this.isActive,
    this.description,
    this.percentOff,
    this.amountOff,
    this.buyQty,
    this.getQty,
    this.getPercent,
    this.minSubtotal = 0,
    this.maxDiscount,
    this.customerGroups = const [],
    this.requiresCustomer = false,
    this.weekdays = const [],
    this.startsOn,
    this.endsOn,
    this.stackable = false,
    this.excludesMembership = false,
    this.usageLimit,
    this.perCustomerLimit,
    this.priority = 0,
    this.uses = 0,
    this.discountGiven = 0,
    this.couponCount = 0,
  });

  final String id;
  final String name;
  final String? description;

  /// percent, amount or buy_get
  final String kind;

  /// auto or coupon
  final String trigger;
  final String scope;
  final double? percentOff;
  final double? amountOff;
  final double? buyQty;
  final double? getQty;
  final double? getPercent;
  final double minSubtotal;
  final double? maxDiscount;
  final List<String> customerGroups;
  final bool requiresCustomer;
  final List<int> weekdays;
  final DateTime? startsOn;
  final DateTime? endsOn;
  final bool stackable;
  final bool excludesMembership;
  final int? usageLimit;
  final int? perCustomerLimit;
  final int priority;
  final bool isActive;
  final int uses;
  final double discountGiven;
  final int couponCount;

  bool get isCoupon => trigger == 'coupon';

  /// True while the dates (when set) cover today and the promotion is switched on.
  bool get isRunning {
    if (!isActive) return false;
    final now = DateTime.now();
    final today = DateTime(now.year, now.month, now.day);
    if (startsOn != null && today.isBefore(startsOn!)) return false;
    if (endsOn != null && today.isAfter(endsOn!)) return false;
    return true;
  }

  String get benefit => switch (kind) {
        'percent' => '${Fmt.qty(percentOff)}% off',
        'amount' => '${Fmt.money(amountOff)} off',
        _ => 'Buy ${Fmt.qty(buyQty)} get ${Fmt.qty(getQty)} at ${Fmt.qty(getPercent)}% off',
      };

  factory Promotion.fromJson(Map<String, dynamic> j) => Promotion(
        id: j['id'] as String,
        name: j['name'] as String,
        description: j['description'] as String?,
        kind: j['kind'] as String,
        trigger: j['trigger'] as String,
        scope: j['scope'] as String,
        percentOff: dblOrNull(j['percent_off']),
        amountOff: dblOrNull(j['amount_off']),
        buyQty: dblOrNull(j['buy_qty']),
        getQty: dblOrNull(j['get_qty']),
        getPercent: dblOrNull(j['get_percent']),
        minSubtotal: dbl(j['min_subtotal']),
        maxDiscount: dblOrNull(j['max_discount']),
        customerGroups: [for (final g in (j['customer_groups'] as List? ?? const [])) g.toString()],
        requiresCustomer: j['requires_customer'] == true,
        weekdays: [for (final d in (j['weekdays'] as List? ?? const [])) intOf(d)],
        startsOn: parseDate(j['starts_on']),
        endsOn: parseDate(j['ends_on']),
        stackable: j['stackable'] == true,
        excludesMembership: j['excludes_membership'] == true,
        usageLimit: j['usage_limit'] == null ? null : intOf(j['usage_limit']),
        perCustomerLimit: j['per_customer_limit'] == null ? null : intOf(j['per_customer_limit']),
        priority: intOf(j['priority']),
        isActive: j['is_active'] != false,
        uses: intOf(j['uses']),
        discountGiven: dbl(j['discount_given']),
        couponCount: intOf(j['coupon_count']),
      );
}

class PromotionTarget {
  const PromotionTarget(this.type, this.id);

  /// product, category or brand
  final String type;
  final String id;

  Map<String, dynamic> toJson() => {'type': type, 'id': id};
}

class Coupon {
  const Coupon({
    required this.id,
    required this.code,
    required this.promotionName,
    required this.isActive,
    this.customerName,
    this.usageLimit,
    this.perCustomerLimit,
    this.startsOn,
    this.endsOn,
    this.uses = 0,
    this.note,
  });

  final String id;
  final String code;
  final String promotionName;
  final String? customerName;
  final int? usageLimit;
  final int? perCustomerLimit;
  final DateTime? startsOn;
  final DateTime? endsOn;
  final bool isActive;
  final int uses;
  final String? note;

  bool get isUsedUp => usageLimit != null && uses >= usageLimit!;

  factory Coupon.fromJson(Map<String, dynamic> j) => Coupon(
        id: j['id'] as String,
        code: j['code'] as String,
        promotionName: (j['promotion_name'] as String?) ?? '',
        customerName: j['customer_name'] as String?,
        usageLimit: j['usage_limit'] == null ? null : intOf(j['usage_limit']),
        perCustomerLimit: j['per_customer_limit'] == null ? null : intOf(j['per_customer_limit']),
        startsOn: parseDate(j['starts_on']),
        endsOn: parseDate(j['ends_on']),
        isActive: j['is_active'] != false,
        uses: intOf(j['uses']),
        note: j['note'] as String?,
      );
}

final promotionsProvider = FutureProvider.autoDispose<List<Promotion>>((ref) async {
  final rows = await ref.watch(supabaseProvider).from('promotions_view').select().order('is_active', ascending: false).order('created_at', ascending: false);
  return [for (final r in rows) Promotion.fromJson(r)];
});

final promotionTargetsProvider = FutureProvider.autoDispose.family<List<PromotionTarget>, String>((ref, promotionId) async {
  final rows = await ref.watch(supabaseProvider).from('promotion_targets').select().eq('promotion_id', promotionId);
  return [for (final r in rows) PromotionTarget(r['target_type'] as String, r['target_id'] as String)];
});

final couponsProvider = FutureProvider.autoDispose.family<List<Coupon>, String>((ref, promotionId) async {
  final rows = await ref.watch(supabaseProvider).from('coupons_view').select().eq('promotion_id', promotionId).order('created_at', ascending: false).limit(300);
  return [for (final r in rows) Coupon.fromJson(r)];
});

// ---------------------------------------------------------------- loyalty and membership

class LoyaltySettings {
  const LoyaltySettings({
    this.isEnabled = false,
    this.earnAmount,
    this.earnPoints,
    this.earnBasis = 'net',
    this.redeemValue,
    this.minRedeemPoints = 0,
    this.maxRedeemPercent = 100,
    this.expiryMonths,
    this.welcomeBonus = 0,
    this.birthdayBonus = 0,
  });

  final bool isEnabled;
  final double? earnAmount;
  final double? earnPoints;
  final String earnBasis;
  final double? redeemValue;
  final int minRedeemPoints;
  final double maxRedeemPercent;
  final int? expiryMonths;
  final int welcomeBonus;
  final int birthdayBonus;

  bool get isConfigured => earnAmount != null && earnPoints != null && redeemValue != null;

  factory LoyaltySettings.fromJson(Map<String, dynamic> j) => LoyaltySettings(
        isEnabled: j['is_enabled'] == true,
        earnAmount: dblOrNull(j['earn_amount']),
        earnPoints: dblOrNull(j['earn_points']),
        earnBasis: (j['earn_basis'] as String?) ?? 'net',
        redeemValue: dblOrNull(j['redeem_value']),
        minRedeemPoints: intOf(j['min_redeem_points']),
        maxRedeemPercent: j['max_redeem_percent'] == null ? 100 : dbl(j['max_redeem_percent']),
        expiryMonths: j['expiry_months'] == null ? null : intOf(j['expiry_months']),
        welcomeBonus: intOf(j['welcome_bonus_points']),
        birthdayBonus: intOf(j['birthday_bonus_points']),
      );
}

final loyaltySettingsProvider = FutureProvider.autoDispose<LoyaltySettings>((ref) async {
  final user = ref.watch(currentUserProvider);
  final row = await ref.watch(supabaseProvider).from('loyalty_settings').select().eq('business_id', user.businessId).maybeSingle();
  return row == null ? const LoyaltySettings() : LoyaltySettings.fromJson(row);
});

/// Points balance, value, expiring points and the membership of one customer.
final loyaltySummaryProvider = FutureProvider.autoDispose.family<Map<String, dynamic>, String>((ref, customerId) async {
  final res = await ref.watch(supabaseProvider).rpc('loyalty_summary', params: {'p_customer': customerId});
  return asMap(res);
});

final loyaltyLedgerProvider = FutureProvider.autoDispose.family<List<Map<String, dynamic>>, String>((ref, customerId) async {
  final rows = await ref.watch(supabaseProvider).from('loyalty_ledger').select().eq('customer_id', customerId).order('created_at', ascending: false).limit(60);
  return asRows(rows);
});

final loyaltyReportProvider = FutureProvider.autoDispose.family<Map<String, dynamic>, ({DateTime from, DateTime to})>((ref, r) async {
  final res = await ref.watch(supabaseProvider).rpc('loyalty_report', params: {'p_from': Fmt.iso(r.from), 'p_to': Fmt.iso(r.to)});
  return asMap(res);
});

class MembershipPlan {
  const MembershipPlan({
    required this.id,
    required this.name,
    required this.fee,
    required this.discountPercent,
    required this.pointsMultiplier,
    required this.rank,
    required this.isActive,
    this.description,
    this.durationMonths,
    this.autoSpendThreshold,
    this.benefits,
    this.members = 0,
  });

  final String id;
  final String name;
  final String? description;
  final double fee;
  final int? durationMonths;
  final double discountPercent;
  final double pointsMultiplier;
  final double? autoSpendThreshold;
  final String? benefits;
  final int rank;
  final bool isActive;
  final int members;

  factory MembershipPlan.fromJson(Map<String, dynamic> j) => MembershipPlan(
        id: (j['id'] ?? j['plan_id']) as String,
        name: j['name'] as String,
        description: j['description'] as String?,
        fee: dbl(j['fee']),
        durationMonths: j['duration_months'] == null ? null : intOf(j['duration_months']),
        discountPercent: dbl(j['discount_percent']),
        pointsMultiplier: j['points_multiplier'] == null ? 1 : dbl(j['points_multiplier']),
        autoSpendThreshold: dblOrNull(j['auto_spend_threshold']),
        benefits: j['benefits'] as String?,
        rank: intOf(j['rank']),
        isActive: j['is_active'] != false,
        members: intOf(j['members']),
      );
}

final membershipPlansProvider = FutureProvider.autoDispose<List<MembershipPlan>>((ref) async {
  final rows = await ref.watch(supabaseProvider).from('membership_plans').select().order('rank', ascending: false).order('name');
  return [for (final r in rows) MembershipPlan.fromJson(r)];
});

final membershipReportProvider = FutureProvider.autoDispose<Map<String, dynamic>>((ref) async {
  final res = await ref.watch(supabaseProvider).rpc('membership_report');
  return asMap(res);
});

/// Memberships of one customer, newest first.
final customerMembershipsProvider = FutureProvider.autoDispose.family<List<Map<String, dynamic>>, String>((ref, customerId) async {
  final rows = await ref.watch(supabaseProvider).from('customer_memberships').select('*, membership_plans(name)').eq('customer_id', customerId).order('created_at', ascending: false);
  return asRows(rows);
});

// ---------------------------------------------------------------- gift cards

class GiftCard {
  const GiftCard({
    required this.id,
    required this.code,
    required this.initialAmount,
    required this.balance,
    required this.status,
    required this.issuedOn,
    this.expiresOn,
    this.recipientName,
    this.recipientPhone,
    this.buyerName,
    this.message,
    this.receiptNo,
  });

  final String id;
  final String code;
  final double initialAmount;
  final double balance;

  /// active, used, expired or void (already accounts for the expiry date)
  final String status;
  final DateTime? issuedOn;
  final DateTime? expiresOn;
  final String? recipientName;
  final String? recipientPhone;
  final String? buyerName;
  final String? message;
  final String? receiptNo;

  bool get isUsable => status == 'active' && balance > 0;

  factory GiftCard.fromJson(Map<String, dynamic> j) => GiftCard(
        id: j['id'] as String,
        code: j['code'] as String,
        initialAmount: dbl(j['initial_amount']),
        balance: dbl(j['balance']),
        status: (j['effective_status'] ?? j['status']) as String,
        issuedOn: parseDate(j['issued_on']),
        expiresOn: parseDate(j['expires_on']),
        recipientName: j['recipient_name'] as String?,
        recipientPhone: j['recipient_phone'] as String?,
        buyerName: j['buyer_name'] as String?,
        message: j['message'] as String?,
        receiptNo: j['receipt_no'] as String?,
      );
}

final giftCardsProvider = FutureProvider.autoDispose.family<List<GiftCard>, String>((ref, search) async {
  var q = ref.watch(supabaseProvider).from('gift_cards_view').select();
  final s = safeSearch(search);
  if (s.isNotEmpty) q = q.or('code.ilike.%$s%,recipient_name.ilike.%$s%,recipient_phone.ilike.%$s%,buyer_name.ilike.%$s%');
  final rows = await q.order('created_at', ascending: false).limit(150);
  return [for (final r in rows) GiftCard.fromJson(r)];
});

final giftCardTxnsProvider = FutureProvider.autoDispose.family<List<Map<String, dynamic>>, String>((ref, cardId) async {
  final rows = await ref.watch(supabaseProvider).from('gift_card_txns').select().eq('card_id', cardId).order('created_at', ascending: false);
  return asRows(rows);
});

final giftCardReportProvider = FutureProvider.autoDispose.family<Map<String, dynamic>, ({DateTime from, DateTime to})>((ref, r) async {
  final res = await ref.watch(supabaseProvider).rpc('gift_card_report', params: {'p_from': Fmt.iso(r.from), 'p_to': Fmt.iso(r.to)});
  return asMap(res);
});

// ---------------------------------------------------------------- price lists

class PriceList {
  const PriceList({
    required this.id,
    required this.name,
    required this.kind,
    required this.isActive,
    this.description,
    this.customerGroups = const [],
    this.discountPercent = 0,
    this.priority = 0,
    this.startsOn,
    this.endsOn,
  });

  final String id;
  final String name;
  final String? description;

  /// wholesale, group or custom
  final String kind;
  final List<String> customerGroups;
  final double discountPercent;
  final int priority;
  final DateTime? startsOn;
  final DateTime? endsOn;
  final bool isActive;

  factory PriceList.fromJson(Map<String, dynamic> j) => PriceList(
        id: j['id'] as String,
        name: j['name'] as String,
        description: j['description'] as String?,
        kind: j['kind'] as String,
        customerGroups: [for (final g in (j['customer_groups'] as List? ?? const [])) g.toString()],
        discountPercent: dbl(j['discount_percent']),
        priority: intOf(j['priority']),
        startsOn: parseDate(j['starts_on']),
        endsOn: parseDate(j['ends_on']),
        isActive: j['is_active'] != false,
      );
}

class PriceListItem {
  const PriceListItem({required this.id, required this.productId, required this.productName, required this.minQty, required this.price, this.sku});

  final String id;
  final String productId;
  final String productName;
  final String? sku;
  final double minQty;
  final double price;

  factory PriceListItem.fromJson(Map<String, dynamic> j) => PriceListItem(
        id: j['id'] as String,
        productId: j['product_id'] as String,
        productName: ((j['products'] as Map?)?['name'] as String?) ?? '',
        sku: (j['products'] as Map?)?['sku'] as String?,
        minQty: dbl(j['min_qty']),
        price: dbl(j['price']),
      );
}

final priceListsProvider = FutureProvider.autoDispose<List<PriceList>>((ref) async {
  final rows = await ref.watch(supabaseProvider).from('price_lists').select().order('is_active', ascending: false).order('name');
  return [for (final r in rows) PriceList.fromJson(r)];
});

final priceListItemsProvider = FutureProvider.autoDispose.family<List<PriceListItem>, String>((ref, listId) async {
  final rows = await ref.watch(supabaseProvider).from('price_list_items').select('*, products(name, sku)').eq('price_list_id', listId).order('min_qty');
  final items = [for (final r in rows) PriceListItem.fromJson(r)];
  items.sort((a, b) {
    final n = a.productName.toLowerCase().compareTo(b.productName.toLowerCase());
    return n != 0 ? n : a.minQty.compareTo(b.minQty);
  });
  return items;
});

final priceListCustomersProvider = FutureProvider.autoDispose.family<List<({String id, String name})>, String>((ref, listId) async {
  final rows = await ref.watch(supabaseProvider).from('price_list_customers').select('customer_id, customers(name)').eq('price_list_id', listId);
  return [for (final r in rows) (id: r['customer_id'] as String, name: ((r['customers'] as Map?)?['name'] as String?) ?? '')];
});

// ---------------------------------------------------------------- bundles (combo products)

class ComboLine {
  const ComboLine({required this.productId, required this.name, required this.quantity, required this.price, this.sku, this.trackingType = 'none'});

  final String productId;
  final String name;
  final String? sku;
  final double quantity;
  final double price;

  /// none, serial, imei, batch or expiry. Serial and IMEI items need a number chosen for every unit sold.
  final String trackingType;

  bool get usesSerials => trackingType == 'serial' || trackingType == 'imei';
}

final comboLinesProvider = FutureProvider.autoDispose.family<List<ComboLine>, String>((ref, comboId) async {
  final rows = await ref.watch(supabaseProvider).from('product_combo_items').select('quantity, component_id, products!product_combo_items_component_id_fkey(name, sku, selling_price, tracking_type)').eq('combo_id', comboId);
  return [
    for (final r in rows)
      ComboLine(
        productId: r['component_id'] as String,
        name: ((r['products'] as Map?)?['name'] as String?) ?? '',
        sku: (r['products'] as Map?)?['sku'] as String?,
        quantity: dbl(r['quantity']),
        price: dbl((r['products'] as Map?)?['selling_price']),
        trackingType: ((r['products'] as Map?)?['tracking_type'] as String?) ?? 'none',
      ),
  ];
});

/// How many of each bundle can be sold from the working location. Keyed by bundle id.
final comboAvailabilityProvider = FutureProvider.autoDispose<Map<String, double>>((ref) async {
  final user = ref.watch(currentUserProvider);
  if (!user.can(Perm.salesCreate)) return const {};
  final res = await ref.watch(supabaseProvider).rpc('combo_availability', params: {'p_branch': user.branchId});
  return {for (final r in asRows(res)) r['combo_id'] as String: dbl(r['available'])};
});

// ---------------------------------------------------------------- repository

class MarketingRepository {
  MarketingRepository(this._ref);

  final Ref _ref;

  dynamic _rpc(String fn, Map<String, dynamic> params) => _ref.read(supabaseProvider).rpc(fn, params: params);

  // promotions
  Future<String> savePromotion(Map<String, dynamic> p) async => (await _rpc('save_promotion', {'p': p})).toString();
  Future<void> deletePromotion(String id) async => await _rpc('delete_promotion', {'p_id': id});
  Future<List<String>> generateCoupons(Map<String, dynamic> p) async {
    final res = await _rpc('generate_coupons', {'p': p});
    return [for (final c in (res as List)) c.toString()];
  }

  Future<void> setCouponActive(String id, bool active) async => await _rpc('set_coupon_active', {'p_id': id, 'p_active': active});
  Future<Map<String, dynamic>> promotionReport(DateTime from, DateTime to) async => asMap(await _rpc('promotion_report', {'p_from': Fmt.iso(from), 'p_to': Fmt.iso(to)}));

  // loyalty and membership
  Future<void> saveLoyalty(Map<String, dynamic> p) async => await _rpc('save_loyalty_settings', {'p': p});
  Future<int> adjustPoints(String customerId, int points, String reason) async =>
      intOf(await _rpc('adjust_loyalty_points', {'p_customer': customerId, 'p_points': points, 'p_reason': reason}));
  Future<Map<String, dynamic>> runDaily() async => asMap(await _rpc('run_daily_programs', {}));
  Future<String> savePlan(Map<String, dynamic> p) async => (await _rpc('save_membership_plan', {'p': p})).toString();
  Future<Map<String, dynamic>> enroll(Map<String, dynamic> p) async => asMap(await _rpc('enroll_membership', {'p': p}));
  Future<void> cancelMembership(String id, String reason) async => await _rpc('cancel_membership', {'p_membership': id, 'p_reason': reason});

  // gift cards
  Future<Map<String, dynamic>> issueCard(Map<String, dynamic> p) async => asMap(await _rpc('issue_gift_card', {'p': p}));
  Future<Map<String, dynamic>> topUp(String code, double amount, String accountId) async =>
      asMap(await _rpc('topup_gift_card', {'p_code': code, 'p_amount': amount, 'p_account': accountId}));
  Future<Map<String, dynamic>> lookupCard(String code) async => asMap(await _rpc('gift_card_lookup', {'p_code': code}));
  Future<void> voidCard(String id, String reason, String? refundAccount) async =>
      await _rpc('void_gift_card', {'p_card': id, 'p_reason': reason, 'p_refund_account': refundAccount});
  Future<double> writeOffCard(String id, String reason) async => dbl(await _rpc('write_off_gift_card', {'p_card': id, 'p_reason': reason}));

  // price lists
  Future<String> savePriceList(Map<String, dynamic> p) async => (await _rpc('save_price_list', {'p': p})).toString();
  Future<void> setPriceListItems(String listId, List<Map<String, dynamic>> items, {bool replace = false}) async =>
      await _rpc('set_price_list_items', {'p_list': listId, 'p_items': items, 'p_replace': replace});
  Future<void> removePriceListItem(String itemId) async => await _rpc('remove_price_list_item', {'p_item': itemId});
  Future<void> setPriceListCustomers(String listId, List<String> customerIds) async =>
      await _rpc('set_price_list_customers', {'p_list': listId, 'p_customers': customerIds});
  Future<void> deletePriceList(String id) async => await _rpc('delete_price_list', {'p_list': id});

  // bundles
  Future<String> saveCombo(Map<String, dynamic> p) async => (await _rpc('save_combo', {'p': p})).toString();
}

final marketingRepoProvider = Provider<MarketingRepository>(MarketingRepository.new);
