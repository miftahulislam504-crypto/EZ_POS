import 'dart:convert';

import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../core/data/providers.dart';
import '../../core/export/report_export.dart';
import '../../core/utils/csv_reader.dart';
import '../../core/utils/json.dart';

enum ImportKind { products, customers, suppliers, prices }

class ImportColumn {
  const ImportColumn(this.key, this.label, {this.required = false, this.example = '', this.aliases = const []});

  final String key;
  final String label;
  final bool required;
  final String example;
  final List<String> aliases;
}

/// What a file for each kind of import must look like.
class ImportSpec {
  const ImportSpec({required this.kind, required this.title, required this.description, required this.rpc, required this.columns, this.supportsUpdate = true, this.oneOf = const []});

  final ImportKind kind;
  final String title;
  final String description;
  final String rpc;
  final List<ImportColumn> columns;
  final bool supportsUpdate;

  /// At least one of these columns must be in the file (used by the price update).
  final List<String> oneOf;

  String get fileBase => 'ez_pos_${kind.name}_template';

  /// Maps the header of the file to column keys. Unknown headers are returned so the screen can say they were ignored.
  ({Map<int, String> mapped, List<String> ignored, List<String> missing}) readHeader(List<String> header) {
    final lookup = <String, String>{};
    for (final c in columns) {
      lookup[c.key] = c.key;
      for (final a in c.aliases) {
        lookup[a] = c.key;
      }
    }
    final mapped = <int, String>{};
    final ignored = <String>[];
    final seen = <String>{};
    for (var i = 0; i < header.length; i++) {
      final k = lookup[CsvReader.headerKey(header[i])];
      if (k == null || seen.contains(k)) {
        if (header[i].trim().isNotEmpty) ignored.add(header[i].trim());
      } else {
        mapped[i] = k;
        seen.add(k);
      }
    }
    final missing = <String>[
      for (final c in columns)
        if (c.required && !seen.contains(c.key)) c.label,
    ];
    if (oneOf.isNotEmpty && !oneOf.any(seen.contains)) {
      missing.add(oneOf.map((k) => columns.firstWhere((c) => c.key == k).label).join(' or '));
    }
    return (mapped: mapped, ignored: ignored, missing: missing);
  }

  /// Rows as maps of filled cells only, so an empty cell never overwrites an existing value.
  List<Map<String, String>> readRows(List<List<String>> table, Map<int, String> mapped) {
    return [
      for (final r in table.skip(1))
        {
          for (final e in mapped.entries)
            if (e.key < r.length && r[e.key].trim().isNotEmpty) e.value: r[e.key].trim(),
        }
    ];
  }

  String templateCsv() {
    String esc(String s) => s.contains(',') || s.contains('"') ? '"${s.replaceAll('"', '""')}"' : s;
    return '\uFEFF${columns.map((c) => c.key).join(',')}\r\n${columns.map((c) => esc(c.example)).join(',')}\r\n';
  }
}

const productImport = ImportSpec(
  kind: ImportKind.products,
  title: 'Products',
  description: 'Add many products at once, or update existing ones. A product is matched by SKU, then barcode, then exact name.',
  rpc: 'bulk_import_products',
  columns: [
    ImportColumn('name', 'Name', required: true, example: 'Walton Refrigerator 240L', aliases: ['product', 'product_name', 'item', 'item_name']),
    ImportColumn('sku', 'SKU', example: 'FRG-0001', aliases: ['code', 'product_code']),
    ImportColumn('barcode', 'Barcode', example: '8901234567890'),
    ImportColumn('category', 'Category', example: 'Home appliances'),
    ImportColumn('brand', 'Brand', example: 'Walton'),
    ImportColumn('unit', 'Unit', example: 'pcs'),
    ImportColumn('model', 'Model', example: 'WFC-3A2'),
    ImportColumn('purchase_price', 'Purchase price', example: '31000', aliases: ['cost', 'cost_price', 'buying_price']),
    ImportColumn('selling_price', 'Selling price', example: '36500', aliases: ['price', 'sale_price', 'retail_price']),
    ImportColumn('wholesale_price', 'Wholesale price', example: '35000'),
    ImportColumn('min_selling_price', 'Minimum selling price', example: '34500'),
    ImportColumn('tax_rate', 'Tax rate (%)', example: '5', aliases: ['vat', 'vat_rate']),
    ImportColumn('warranty_months', 'Warranty (months)', example: '12', aliases: ['warranty']),
    ImportColumn('low_stock_limit', 'Low stock limit', example: '2', aliases: ['reorder_level']),
    ImportColumn('description', 'Description', example: 'Frost free'),
    ImportColumn('opening_stock', 'Opening stock', example: '5', aliases: ['stock', 'qty', 'quantity']),
    ImportColumn('active', 'Active (yes or no)', example: 'yes', aliases: ['is_active', 'status']),
  ],
);

const customerImport = ImportSpec(
  kind: ImportKind.customers,
  title: 'Customers',
  description: 'Add many customers at once, or update existing ones. A customer is matched by phone number.',
  rpc: 'bulk_import_customers',
  columns: [
    ImportColumn('name', 'Name', required: true, example: 'Rahim Uddin', aliases: ['customer', 'customer_name']),
    ImportColumn('phone', 'Phone', example: '01711000000', aliases: ['mobile', 'mobile_number', 'phone_number']),
    ImportColumn('alt_phone', 'Alternative phone', example: '01811000000', aliases: ['alternative_phone', 'phone_2']),
    ImportColumn('email', 'Email', example: 'rahim@example.com'),
    ImportColumn('present_address', 'Present address', example: 'House 4, Road 2, Mirpur, Dhaka', aliases: ['address', 'current_address']),
    ImportColumn('permanent_address', 'Permanent address', example: 'Village Rampur, Bogura'),
    ImportColumn('customer_group', 'Customer group', example: 'regular', aliases: ['group']),
    ImportColumn('occupation', 'Occupation', example: 'Teacher', aliases: ['profession']),
    ImportColumn('workplace', 'Workplace', example: 'Mirpur High School'),
    ImportColumn('birth_date', 'Birth date (YYYY-MM-DD)', example: '1988-04-12', aliases: ['date_of_birth', 'dob']),
    ImportColumn('nid_number', 'NID number', example: '1234567890123', aliases: ['nid']),
    ImportColumn('notes', 'Notes', example: 'Prefers calls after 5 pm', aliases: ['note']),
    ImportColumn('opening_balance', 'Opening balance', example: '0', aliases: ['balance', 'due']),
  ],
);

const supplierImport = ImportSpec(
  kind: ImportKind.suppliers,
  title: 'Suppliers',
  description: 'Add many suppliers at once, or update existing ones. A supplier is matched by exact name.',
  rpc: 'bulk_import_suppliers',
  columns: [
    ImportColumn('name', 'Name', required: true, example: 'Dhaka Electronics Ltd', aliases: ['supplier', 'supplier_name', 'company']),
    ImportColumn('contact_person', 'Contact person', example: 'Karim Ahmed', aliases: ['contact']),
    ImportColumn('phone', 'Phone', example: '01911000000', aliases: ['mobile', 'mobile_number', 'phone_number']),
    ImportColumn('alt_phone', 'Alternative phone', example: ''),
    ImportColumn('email', 'Email', example: 'sales@dhakaelectronics.example'),
    ImportColumn('address', 'Address', example: 'Nawabpur Road, Dhaka'),
    ImportColumn('business_type', 'Business type', example: 'Wholesaler'),
    ImportColumn('credit_days', 'Credit days', example: '30'),
    ImportColumn('notes', 'Notes', example: ''),
    ImportColumn('opening_balance', 'Opening balance', example: '0', aliases: ['balance', 'payable']),
  ],
);

const priceImport = ImportSpec(
  kind: ImportKind.prices,
  title: 'Price update',
  description: 'Change prices for many products from a sheet. Each product is found by SKU or barcode. Only filled cells change, and every change is kept in the price history.',
  rpc: 'bulk_update_prices',
  supportsUpdate: false,
  oneOf: ['sku', 'barcode'],
  columns: [
    ImportColumn('sku', 'SKU', example: 'FRG-0001', aliases: ['code', 'product_code']),
    ImportColumn('barcode', 'Barcode', example: ''),
    ImportColumn('selling_price', 'Selling price', example: '37000', aliases: ['price', 'sale_price']),
    ImportColumn('wholesale_price', 'Wholesale price', example: '35500'),
    ImportColumn('purchase_price', 'Purchase price', example: '31500', aliases: ['cost', 'cost_price']),
    ImportColumn('min_selling_price', 'Minimum selling price', example: '35000'),
    ImportColumn('max_discount_percent', 'Discount limit (%)', example: '5', aliases: ['max_discount', 'discount_limit']),
  ],
);

const importSpecs = <ImportSpec>[productImport, customerImport, supplierImport, priceImport];

class ImportError {
  const ImportError(this.row, this.message);

  /// Row number in the data, starting at 1 (the header line is not counted).
  final int row;
  final String message;
}

class ImportResult {
  const ImportResult({required this.total, required this.ok, required this.created, required this.updated, required this.errors, required this.dryRun});

  final int total;
  final int ok;
  final int created;
  final int updated;
  final List<ImportError> errors;
  final bool dryRun;

  factory ImportResult.fromJson(Map<String, dynamic> j) => ImportResult(
        total: intOf(j['total']),
        ok: intOf(j['ok']),
        created: intOf(j['created']),
        updated: intOf(j['updated']),
        dryRun: j['dry_run'] == true,
        errors: [for (final e in asRows(j['errors'])) ImportError(intOf(e['row']), (e['message'] as String?) ?? 'Invalid row')],
      );
}

/// The tables of the full data export, in the order people expect to see them.
const exportableTables = <(String, String)>[
  ('customers', 'Customers'),
  ('suppliers', 'Suppliers'),
  ('products', 'Products'),
  ('categories', 'Categories'),
  ('brands', 'Brands'),
  ('units', 'Units'),
  ('sales', 'Sales'),
  ('sale_items', 'Sale items'),
  ('sale_payments', 'Sale payments'),
  ('sales_returns', 'Sales returns'),
  ('sales_return_items', 'Sales return items'),
  ('purchases', 'Purchases'),
  ('purchase_items', 'Purchase items'),
  ('purchase_payments', 'Purchase payments'),
  ('purchase_returns', 'Purchase returns'),
  ('expenses', 'Expenses'),
  ('customer_ledger', 'Customer ledger'),
  ('supplier_ledger', 'Supplier ledger'),
  ('customer_payments', 'Customer payments'),
  ('supplier_payments', 'Supplier payments'),
  ('installment_plans', 'Installment plans'),
  ('installment_items', 'Installment items'),
  ('installment_payments', 'Installment payments'),
  ('payment_accounts', 'Payment accounts'),
  ('account_transactions', 'Account transactions'),
  ('stock_levels', 'Stock levels'),
  ('stock_movements', 'Stock movements'),
  ('branches', 'Branches'),
  ('price_history', 'Price history'),
  ('approval_requests', 'Approval requests'),
  ('activity_log', 'Activity log'),
];

class BulkRepository {
  BulkRepository(this._ref);

  final Ref _ref;

  dynamic get _db => _ref.read(supabaseProvider);

  Future<ImportResult> import(ImportSpec spec, List<Map<String, String>> rows, {required bool dryRun, required bool updateExisting, String? fileName}) async {
    final res = await _db.rpc(spec.rpc, params: {
      'p': {'rows': rows, 'dry_run': dryRun, 'update_existing': updateExisting, if (fileName != null) 'file_name': fileName}
    });
    return ImportResult.fromJson(asMap(res));
  }

  /// Products, customers or suppliers as a table, ready to export.
  Future<ExportTable> exportList(ImportKind kind) async {
    final fn = switch (kind) {
      ImportKind.products => 'export_products',
      ImportKind.customers => 'export_customers',
      ImportKind.suppliers => 'export_suppliers',
      ImportKind.prices => 'export_products',
    };
    final rows = asRows(await _db.rpc(fn));
    final spec = importSpecs.firstWhere((s) => s.kind == kind);
    final columns = <ExportColumn>[];
    final first = rows.isEmpty ? const <String, dynamic>{} : rows.first;
    final keys = <String>[
      for (final c in spec.columns)
        if (first.containsKey(c.key)) c.key,
      for (final k in first.keys)
        if (!spec.columns.any((c) => c.key == k)) k,
    ];
    for (final k in keys) {
      final label = spec.columns.where((c) => c.key == k).map((c) => c.label).firstOrNull ?? _humanize(k);
      final isMoney = k.endsWith('_price') || k == 'balance' || k == 'opening_balance';
      columns.add(ExportColumn(k, label, type: isMoney ? ColType.money : ColType.text));
    }
    return ExportTable(title: spec.title, columns: columns, rows: rows);
  }

  /// One table of the full export. Pages of 2000 rows until everything is read.
  Future<ExportTable> exportWholeTable(String table, {void Function(int done, int total)? onProgress}) async {
    final all = <Map<String, dynamic>>[];
    var offset = 0;
    var total = 0;
    while (true) {
      final j = asMap(await _db.rpc('export_table', params: {'p_table': table, 'p_offset': offset, 'p_limit': 2000}));
      total = intOf(j['total']);
      final rows = asRows(j['rows']);
      all.addAll(rows);
      offset += rows.length;
      onProgress?.call(all.length, total);
      if (j['has_more'] != true || rows.isEmpty) break;
    }
    final keys = <String>[];
    for (final r in all.take(200)) {
      for (final k in r.keys) {
        if (!keys.contains(k)) keys.add(k);
      }
    }
    final label = exportableTables.where((t) => t.$1 == table).map((t) => t.$2).firstOrNull ?? table;
    return ExportTable(
      title: label,
      columns: [for (final k in keys) ExportColumn(k, _humanize(k))],
      rows: [
        for (final r in all) {for (final e in r.entries) e.key: e.value is Map || e.value is List ? jsonEncode(e.value) : e.value}
      ],
    );
  }

  static String _humanize(String k) {
    final s = k.replaceAll('_', ' ').trim();
    return s.isEmpty ? k : s[0].toUpperCase() + s.substring(1);
  }
}

final bulkRepoProvider = Provider<BulkRepository>(BulkRepository.new);
