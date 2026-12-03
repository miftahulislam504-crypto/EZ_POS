import 'dart:async';

import 'package:flutter_test/flutter_test.dart';
import 'package:supabase_flutter/supabase_flutter.dart';

import 'package:ez_pos/core/offline/offline_queue.dart';
import 'package:ez_pos/core/utils/csv_reader.dart';
import 'package:ez_pos/features/activity/activity_data.dart';
import 'package:ez_pos/features/dashboard/dashboard_data.dart';
import 'package:ez_pos/features/data_tools/bulk_data.dart';
import 'package:ez_pos/features/notifications/notifications_data.dart';
import 'package:ez_pos/features/pricing/pricing_data.dart';
import 'package:ez_pos/features/reports/builder/builder_data.dart';

void main() {
  group('CSV reader', () {
    test('reads plain rows and drops blank lines', () {
      expect(CsvReader.parse('a,b\n\n1,2\n\n'), [
        ['a', 'b'],
        ['1', '2']
      ]);
    });

    test('keeps commas, doubled quotes and line breaks inside quotes', () {
      final rows = CsvReader.parse('name,note\n"Rahim, Uddin","He said ""hi"""\n"line1\nline2",x\n');
      expect(rows[1], ['Rahim, Uddin', 'He said "hi"']);
      expect(rows[2], ['line1\nline2', 'x']);
    });

    test('detects semicolons, handles a byte order mark and Windows line endings', () {
      expect(CsvReader.parse('\uFEFFa;b\r\n1;2\r\n'), [
        ['a', 'b'],
        ['1', '2']
      ]);
    });

    test('turns headers into keys', () {
      expect(CsvReader.headerKey(' Selling Price (BDT) '), 'selling_price_bdt');
      expect(CsvReader.headerKey('SKU'), 'sku');
    });
  });

  group('import specs', () {
    test('headers are matched by name or alias and unknown ones are ignored', () {
      final h = productImport.readHeader(['Name', 'Price', 'Mobile', 'SKU', 'name']);
      expect(h.mapped, {0: 'name', 1: 'selling_price', 3: 'sku'});
      expect(h.ignored, ['Mobile', 'name']);
      expect(h.missing, isEmpty);
    });

    test('a missing required column is reported', () {
      expect(productImport.readHeader(['sku']).missing, ['Name']);
    });

    test('the price update needs a SKU or a barcode column', () {
      expect(priceImport.readHeader(['selling_price']).missing, ['SKU or Barcode']);
      expect(priceImport.readHeader(['barcode', 'price']).missing, isEmpty);
    });

    test('only filled cells are sent, so an empty cell never wipes a value', () {
      final table = [
        ['name', 'sku', 'brand'],
        ['A', '', 'X'],
        ['B', 'S2'],
      ];
      final header = productImport.readHeader(table.first);
      expect(productImport.readRows(table, header.mapped), [
        {'name': 'A', 'brand': 'X'},
        {'name': 'B', 'sku': 'S2'},
      ]);
    });

    test('every template can be read back by its own importer', () {
      for (final spec in importSpecs) {
        final table = CsvReader.parse(spec.templateCsv());
        expect(table.length, 2, reason: spec.title);
        expect(table[0].length, spec.columns.length, reason: spec.title);
        expect(table[1].length, spec.columns.length, reason: spec.title);
        final h = spec.readHeader(table.first);
        expect(h.missing, isEmpty, reason: spec.title);
        expect(h.ignored, isEmpty, reason: spec.title);
      }
    });
  });

  group('dashboard layout', () {
    test('unknown sections are dropped and missing ones are added back', () {
      final l = DashboardLayout.fromJson({
        'order': ['trend', 'bogus', 'summary'],
        'hidden': ['top', 'bogus'],
        'range': 'year',
      });
      expect(l.order, ['trend', 'summary', 'cash', 'top', 'stock_sales', 'collections']);
      expect(l.hidden, {'top'});
      expect(l.range, 'year');
      expect(l.days, 365);
    });

    test('nothing saved gives the standard layout and a bad range falls back to week', () {
      expect(DashboardLayout.fromJson(null).order.length, DashboardSection.all.length);
      expect(DashboardLayout.fromJson({'range': 'day'}).range, 'week');
      expect(DashboardLayout.fromJson({'range': 'month'}).days, 30);
    });

    test('survives a round trip through JSON', () {
      final l = DashboardLayout.standard.copyWith(hidden: {'cash'}, range: 'month');
      final back = DashboardLayout.fromJson(l.toJson());
      expect(back.hidden, {'cash'});
      expect(back.range, 'month');
      expect(back.order, l.order);
    });
  });

  group('report builder', () {
    test('a definition survives a round trip', () {
      const d = ReportDefinition(
        dataset: 'sales',
        dims: ['branch', 'cashier'],
        measures: ['sales', 'profit'],
        filters: [BuilderFilter(dim: 'branch', op: 'contains', value: 'Mir')],
        sortKey: 'sales',
        sortDesc: false,
        limit: 1000,
      );
      final back = ReportDefinition.fromJson(d.toJson());
      expect(back.dataset, 'sales');
      expect(back.dims, ['branch', 'cashier']);
      expect(back.measures, ['sales', 'profit']);
      expect(back.filters.single.op, 'contains');
      expect(back.filters.single.value, 'Mir');
      expect(back.sortKey, 'sales');
      expect(back.sortDesc, isFalse);
      expect(back.limit, 1000);
    });

    test('a definition without a sort or limit gets sensible defaults', () {
      final d = ReportDefinition.fromJson({'dataset': 'expenses', 'dims': [], 'measures': ['amount']});
      expect(d.sortKey, isNull);
      expect(d.sortDesc, isTrue);
      expect(d.limit, 500);
    });

    test('the result table keeps column types for export', () {
      final t = BuilderResult.tableFrom(
        'Sales',
        [
          {'key': 'branch', 'label': 'Branch', 'type': 'text'},
          {'key': 'sales', 'label': 'Sales', 'type': 'money'},
        ],
        [
          {'branch': 'Main', 'sales': 100}
        ],
        {'sales': 100},
      );
      expect(t.columns.length, 2);
      expect(t.rows.single['sales'], 100);
      expect(t.totals, {'sales': 100});
    });
  });

  group('offline queue', () {
    test('tells a lost connection from a refusal by the server', () {
      expect(isNetworkError(Exception('Failed host lookup: example.com')), isTrue);
      expect(isNetworkError(TimeoutException('slow')), isTrue);
      expect(isNetworkError(const PostgrestException(message: 'Not enough stock')), isFalse);
      expect(isNetworkError(Exception('Sale not found.')), isFalse);
    });

    test('a queued item survives being written and read back', () {
      final op = QueuedOp(
        id: 'ref-1',
        kind: QueueKind.customerPayment,
        payload: const {'customer_id': 'c1', 'amount': 500.0, 'client_ref': 'ref-1'},
        summary: 'Rahim',
        amount: 500,
        createdAt: DateTime.utc(2026, 11, 26, 10),
        attempts: 2,
        error: 'No internet connection',
      );
      final back = QueuedOp.fromJson(op.toJson());
      expect(back.id, 'ref-1');
      expect(back.kind, QueueKind.customerPayment);
      expect(back.payload['amount'], 500.0);
      expect(back.attempts, 2);
      expect(back.failed, isFalse);
      expect(back.kindLabel, 'Customer payment');
    });

    test('counts what is waiting and what needs attention', () {
      final a = QueuedOp(id: 'a', kind: QueueKind.sale, payload: const {}, summary: '', amount: 1, createdAt: DateTime(2026));
      final b = a.copyWith(failed: true, error: 'Out of stock');
      final s = OfflineState(ops: [a, b]);
      expect(s.pending, 1);
      expect(s.needAttention, 1);
    });
  });

  group('prices', () {
    ProductPrice price({required String type, DateTime? from, DateTime? to, bool active = true}) =>
        ProductPrice(id: 'p', productId: 'x', type: type, sellingPrice: 90, isActive: active, startsOn: from, endsOn: to);

    test('a promotion runs only inside its dates', () {
      final now = DateTime.now();
      final today = DateTime(now.year, now.month, now.day);
      expect(price(type: 'promo', from: today.subtract(const Duration(days: 1)), to: today.add(const Duration(days: 1))).isRunning, isTrue);
      expect(price(type: 'promo', from: today.add(const Duration(days: 2)), to: today.add(const Duration(days: 5))).isRunning, isFalse);
      expect(price(type: 'promo', from: today.subtract(const Duration(days: 5)), to: today.subtract(const Duration(days: 2))).isRunning, isFalse);
    });

    test('a branch price is current while it is active', () {
      expect(price(type: 'branch').isRunning, isTrue);
      expect(price(type: 'branch', active: false).isRunning, isFalse);
    });
  });

  group('activity and notifications', () {
    test('actions get readable names', () {
      expect(ActivityLabels.of('auth.login'), 'Signed in');
      expect(ActivityLabels.of('sale.void'), 'Sale void');
      expect(ActivityLabels.of('stock_adjustment'), 'Stock adjustment');
    });

    test('a notification leads to the right screen', () {
      AppNotification n(String type, {String? entityType, String? entityId}) =>
          AppNotification(id: '1', eventType: type, severity: 'info', title: 't', createdAt: DateTime(2026), isRead: false, entityType: entityType, entityId: entityId);
      expect(n('low_stock').route, '/inventory');
      expect(n('approval_requested').route, '/approvals');
      expect(n('installment_overdue', entityType: 'installment_plan', entityId: 'abc').route, '/installments/abc');
      expect(n('installment_overdue').route, '/installments');
      expect(n('something_else').route, isNull);
    });

    test('quiet hours lose the seconds', () {
      final s = MessagingSettings.fromJson({'quiet_start': '22:00:00', 'quiet_end': '08:30:00', 'max_per_day': 3});
      expect(s.quietStart, '22:00');
      expect(s.quietEnd, '08:30');
      expect(s.maxPerDay, 3);
    });

    test('installment messages get their own labels', () {
      OutboxMessage m(String type) => OutboxMessage(
            id: '1',
            channel: 'sms',
            eventType: type,
            recipient: '017',
            body: 'b',
            status: 'queued',
            scheduledAt: DateTime(2026),
            attempts: 0,
          );
      expect(m('installment_due_today').eventLabel, 'Installment due today');
      expect(m('installment_overdue').eventLabel, 'Installment overdue');
      expect(m('due_reminder').eventLabel, 'Due reminder');
    });
  });
}
