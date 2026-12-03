import 'package:flutter_test/flutter_test.dart';

import 'package:ez_pos/core/errors.dart';
import 'package:ez_pos/core/export/report_export.dart';

void main() {
  group('approval errors', () {
    test('reads the type and amount from the database message', () {
      final e = Exception('APPROVAL_REQUIRED|sale_void|300.00|Manager approval is needed for this action.');
      expect(isApprovalRequired(e), isTrue);
      final info = approvalInfo(e);
      expect(info?.type, 'sale_void');
      expect(info?.amount, 300.0);
    });

    test('other errors are not approval errors', () {
      expect(isApprovalRequired(Exception('Sale not found.')), isFalse);
      expect(approvalInfo(Exception('Sale not found.')), isNull);
    });
  });

  group('report export', () {
    const table = ExportTable(
      title: 'Sales by day',
      columns: [
        ExportColumn('label', 'Day'),
        ExportColumn('sales', 'Sales', type: ColType.money),
        ExportColumn('note', 'Note'),
      ],
      rows: [
        {'label': '2026-11-01', 'sales': 1500.5, 'note': 'a, "b"'},
        {'label': '2026-11-02', 'sales': '200', 'note': null},
      ],
      totals: {'sales': 1700.5},
    );

    test('CSV keeps numbers plain and quotes text that needs it', () {
      final csv = buildCsv(table).trim().split('\n');
      expect(csv.first, 'Day,Sales,Note');
      expect(csv[1], '2026-11-01,1500.5,"a, ""b"""');
      expect(csv[2], '2026-11-02,200,');
      expect(csv.last, 'Total,1700.5,');
    });

    test('cell text formats money and percent', () {
      expect(cellText(const ExportColumn('x', 'X', type: ColType.money), 1234.5), '1,234.50');
      expect(cellText(const ExportColumn('x', 'X', type: ColType.percent), 12.5), '12.5%');
      expect(cellText(const ExportColumn('x', 'X'), null), '');
    });

    test('file names are safe', () {
      expect(table.fileBase.startsWith('sales_by_day_'), isTrue);
    });
  });
}
