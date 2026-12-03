/// A small CSV reader for imports. It follows RFC 4180: quoted cells, doubled quotes and line breaks inside quotes.
/// Handles a UTF-8 byte order mark and picks the delimiter (comma, semicolon or tab) from the header line.
class CsvReader {
  CsvReader._();

  /// Returns the rows of the file. Rows with no content are dropped.
  static List<List<String>> parse(String input) {
    var text = input;
    if (text.startsWith('\uFEFF')) text = text.substring(1);
    final delimiter = _detectDelimiter(text);
    final rows = <List<String>>[];
    var row = <String>[];
    final cell = StringBuffer();
    var inQuotes = false;
    var wasQuoted = false;

    void endCell() {
      row.add(wasQuoted ? cell.toString() : cell.toString().trim());
      cell.clear();
      wasQuoted = false;
    }

    void endRow() {
      endCell();
      if (row.any((c) => c.trim().isNotEmpty)) rows.add(row);
      row = <String>[];
    }

    for (var i = 0; i < text.length; i++) {
      final ch = text[i];
      if (inQuotes) {
        if (ch == '"') {
          if (i + 1 < text.length && text[i + 1] == '"') {
            cell.write('"');
            i++;
          } else {
            inQuotes = false;
          }
        } else {
          cell.write(ch);
        }
        continue;
      }
      if (ch == '"' && cell.toString().trim().isEmpty) {
        cell.clear();
        inQuotes = true;
        wasQuoted = true;
      } else if (ch == delimiter) {
        endCell();
      } else if (ch == '\n' || ch == '\r') {
        if (ch == '\r' && i + 1 < text.length && text[i + 1] == '\n') i++;
        endRow();
      } else {
        cell.write(ch);
      }
    }
    if (cell.isNotEmpty || row.isNotEmpty || wasQuoted) endRow();
    return rows;
  }

  static String _detectDelimiter(String text) {
    final end = text.indexOf(RegExp(r'[\r\n]'));
    final line = end < 0 ? text : text.substring(0, end);
    var best = ',';
    var bestCount = 0;
    for (final d in const [',', ';', '\t']) {
      var inQ = false;
      var n = 0;
      for (final ch in line.split('')) {
        if (ch == '"') inQ = !inQ;
        if (!inQ && ch == d) n++;
      }
      if (n > bestCount) {
        best = d;
        bestCount = n;
      }
    }
    return best;
  }

  /// Turns a header such as "Selling Price (BDT)" into a key such as "selling_price_bdt".
  static String headerKey(String header) => header.trim().toLowerCase().replaceAll(RegExp(r'[^a-z0-9]+'), '_').replaceAll(RegExp(r'^_+|_+$'), '');
}
