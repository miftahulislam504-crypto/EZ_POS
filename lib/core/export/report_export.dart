import 'dart:convert';
import 'dart:typed_data';

import 'package:excel/excel.dart' as xl;
import 'package:file_picker/file_picker.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:pdf/pdf.dart';
import 'package:pdf/widgets.dart' as pw;
import 'package:printing/printing.dart';

import '../data/providers.dart';
import '../errors.dart';
import '../printing/pdf_builder.dart';
import '../utils/format.dart';
import '../widgets/feedback.dart';

enum ColType { text, money, number, percent, date }

class ExportColumn {
  const ExportColumn(this.key, this.label, {this.type = ColType.text});
  final String key;
  final String label;
  final ColType type;

  bool get numeric => type == ColType.money || type == ColType.number || type == ColType.percent;
}

/// A report in a shape every export understands: titled columns, rows of raw values and an optional totals row.
class ExportTable {
  const ExportTable({
    required this.title,
    required this.columns,
    required this.rows,
    this.subtitle,
    this.totals,
  });

  final String title;
  final String? subtitle;
  final List<ExportColumn> columns;
  final List<Map<String, dynamic>> rows;
  final Map<String, dynamic>? totals;

  String get fileBase {
    final clean = title.toLowerCase().replaceAll(RegExp(r'[^a-z0-9]+'), '_').replaceAll(RegExp(r'^_+|_+$'), '');
    return '${clean.isEmpty ? 'report' : clean}_${Fmt.iso(DateTime.now())}';
  }
}

num? asNum(dynamic v) {
  if (v == null) return null;
  if (v is num) return v;
  return num.tryParse(v.toString());
}

/// Text as shown on screen and in the PDF.
String cellText(ExportColumn c, dynamic v) {
  if (v == null) return '';
  switch (c.type) {
    case ColType.money:
      return Fmt.pdfMoney(asNum(v));
    case ColType.number:
      final n = asNum(v);
      return n == null ? v.toString() : Fmt.qty(n);
    case ColType.percent:
      final n = asNum(v);
      return n == null ? v.toString() : '${Fmt.qty(n)}%';
    case ColType.date:
      final d = DateTime.tryParse(v.toString());
      return d == null ? v.toString() : Fmt.date(d.toLocal());
    case ColType.text:
      return v.toString();
  }
}

String _csvEscape(String s) {
  if (s.contains(',') || s.contains('"') || s.contains('\n') || s.contains('\r')) {
    return '"${s.replaceAll('"', '""')}"';
  }
  return s;
}

/// CSV with a byte order mark so Excel opens Bengali text correctly. Numbers are written plain, without separators.
String buildCsv(ExportTable t) {
  final b = StringBuffer();
  b.writeln(t.columns.map((c) => _csvEscape(c.label)).join(','));
  String cell(ExportColumn c, dynamic v) {
    if (v == null) return '';
    if (c.numeric) {
      final n = asNum(v);
      return n == null ? _csvEscape(v.toString()) : n.toString();
    }
    return _csvEscape(c.type == ColType.date ? cellText(c, v) : v.toString());
  }

  for (final r in t.rows) {
    b.writeln(t.columns.map((c) => cell(c, r[c.key])).join(','));
  }
  if (t.totals != null) {
    var first = true;
    b.writeln(t.columns.map((c) {
      if (first && !c.numeric) {
        first = false;
        return 'Total';
      }
      first = false;
      return cell(c, t.totals![c.key]);
    }).join(','));
  }
  return b.toString();
}

Uint8List buildXlsx(ExportTable t) {
  final excel = xl.Excel.createExcel();
  final name = excel.getDefaultSheet() ?? 'Sheet1';
  final sheet = excel[name];
  xl.CellValue? cell(ExportColumn c, dynamic v) {
    if (v == null) return null;
    if (c.numeric) {
      final n = asNum(v);
      if (n != null) return xl.DoubleCellValue(n.toDouble());
    }
    return xl.TextCellValue(c.type == ColType.date ? cellText(c, v) : v.toString());
  }

  sheet.appendRow(t.columns.map((c) => xl.TextCellValue(c.label)).toList());
  for (final r in t.rows) {
    sheet.appendRow(t.columns.map((c) => cell(c, r[c.key])).toList());
  }
  if (t.totals != null) {
    var first = true;
    sheet.appendRow(t.columns.map((c) {
      if (first && !c.numeric) {
        first = false;
        return xl.TextCellValue('Total');
      }
      first = false;
      return cell(c, t.totals![c.key]);
    }).toList());
  }
  final bytes = excel.encode();
  return Uint8List.fromList(bytes ?? const []);
}

Future<Uint8List> buildReportPdf(ExportTable t, String businessName) async {
  final theme = await PdfBuilder.theme();
  final doc = pw.Document(title: t.title, author: businessName, theme: theme);
  final headerStyle = pw.TextStyle(fontWeight: pw.FontWeight.bold, fontSize: 9, color: PdfColors.white);
  const cellStyle = pw.TextStyle(fontSize: 9);
  final data = <List<String>>[
    for (final r in t.rows) [for (final c in t.columns) cellText(c, r[c.key])],
  ];
  if (t.totals != null) {
    var first = true;
    data.add([
      for (final c in t.columns)
        () {
          if (first && !c.numeric) {
            first = false;
            return 'Total';
          }
          first = false;
          return cellText(c, t.totals![c.key]);
        }(),
    ]);
  }
  doc.addPage(pw.MultiPage(
    pageFormat: PdfPageFormat.a4.landscape,
    margin: const pw.EdgeInsets.all(28),
    header: (_) => pw.Column(crossAxisAlignment: pw.CrossAxisAlignment.start, children: [
      pw.Text(businessName, style: pw.TextStyle(fontSize: 10, color: PdfColors.grey700)),
      pw.Text(t.title, style: pw.TextStyle(fontSize: 18, fontWeight: pw.FontWeight.bold)),
      if (t.subtitle != null) pw.Text(t.subtitle!, style: const pw.TextStyle(fontSize: 10, color: PdfColors.grey700)),
      pw.SizedBox(height: 10),
    ]),
    footer: (ctx) => pw.Align(
      alignment: pw.Alignment.centerRight,
      child: pw.Text('Page ${ctx.pageNumber} of ${ctx.pagesCount}   |   Generated ${Fmt.dateTime(DateTime.now())}', style: const pw.TextStyle(fontSize: 8, color: PdfColors.grey600)),
    ),
    build: (_) => [
      pw.TableHelper.fromTextArray(
        headers: [for (final c in t.columns) c.label],
        data: data,
        headerStyle: headerStyle,
        cellStyle: cellStyle,
        headerDecoration: const pw.BoxDecoration(color: PdfColors.blueGrey800),
        rowDecoration: const pw.BoxDecoration(border: pw.Border(bottom: pw.BorderSide(color: PdfColors.grey300, width: 0.5))),
        cellAlignments: {
          for (var i = 0; i < t.columns.length; i++) i: t.columns[i].numeric ? pw.Alignment.centerRight : pw.Alignment.centerLeft,
        },
        headerAlignments: {
          for (var i = 0; i < t.columns.length; i++) i: t.columns[i].numeric ? pw.Alignment.centerRight : pw.Alignment.centerLeft,
        },
        cellPadding: const pw.EdgeInsets.symmetric(horizontal: 4, vertical: 3),
      ),
    ],
  ));
  return doc.save();
}

enum ExportFormat { csv, excel, pdf, print }

/// Runs one export and records it in the activity log. Shows its own confirmation or error.
Future<void> runExport(BuildContext context, WidgetRef ref, ExportTable t, ExportFormat format) async {
  try {
    final businessName = ref.read(currentUserProvider).business.name;
    switch (format) {
      case ExportFormat.csv:
        final bytes = Uint8List.fromList(utf8.encode('\uFEFF${buildCsv(t)}'));
        await FilePicker.platform.saveFile(dialogTitle: 'Save CSV', fileName: '${t.fileBase}.csv', bytes: bytes, type: FileType.custom, allowedExtensions: const ['csv']);
      case ExportFormat.excel:
        await FilePicker.platform.saveFile(dialogTitle: 'Save Excel file', fileName: '${t.fileBase}.xlsx', bytes: buildXlsx(t), type: FileType.custom, allowedExtensions: const ['xlsx']);
      case ExportFormat.pdf:
        final bytes = await buildReportPdf(t, businessName);
        await Printing.sharePdf(bytes: bytes, filename: '${t.fileBase}.pdf');
      case ExportFormat.print:
        await Printing.layoutPdf(name: t.title, onLayout: (_) => buildReportPdf(t, businessName), format: PdfPageFormat.a4.landscape);
    }
    try {
      await ref.read(supabaseProvider).rpc('log_export', params: {'p_report': t.title, 'p_format': format.name, 'p_rows': t.rows.length});
    } catch (_) {}
    if (context.mounted && format != ExportFormat.print) showToast(context, 'Report exported');
  } catch (e) {
    if (context.mounted) showToast(context, friendlyError(e), error: true);
  }
}
