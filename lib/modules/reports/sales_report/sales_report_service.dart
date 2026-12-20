import 'dart:convert';

import 'package:archive/archive.dart';
import 'package:cloud_firestore/cloud_firestore.dart';
import 'package:crypto/crypto.dart';
import 'package:excel/excel.dart';
import 'package:flutter/foundation.dart';

import 'sales_report_controller.dart';

class HistoricalSalesImportResult {
  final int monthCount;
  final int invoiceCount;
  final double totalSales;
  final double collectedAmount;
  final int untrackedPaymentInvoices;

  const HistoricalSalesImportResult({
    required this.monthCount,
    required this.invoiceCount,
    required this.totalSales,
    required this.collectedAmount,
    required this.untrackedPaymentInvoices,
  });
}

class HistoricalSaleRow {
  final String sourceSheet;
  final Map<String, dynamic> sourceRow;
  final String invoiceNo;
  final DateTime date;
  final String customerName;
  final String productDescription;
  final double totalAmount;
  final double paidAmount;
  final double? recordedBalance;
  final bool paymentDataAvailable;

  const HistoricalSaleRow({
    required this.sourceSheet,
    this.sourceRow = const {},
    required this.invoiceNo,
    required this.date,
    required this.customerName,
    required this.productDescription,
    required this.totalAmount,
    required this.paidAmount,
    required this.recordedBalance,
    required this.paymentDataAvailable,
  });
}

class SalesReportService {
  final FirebaseFirestore _db = FirebaseFirestore.instance;

  static const _historicalCollection = 'sales_report_historical';

  Future<List<InvoiceData>> fetchInvoices({
    required String companyId,
    DateTime? startDate,
    DateTime? endDate,
    int limit = 100,
    DocumentSnapshot? startAfter,
  }) async {
    try {
      Query query = _db
          .collection('companies')
          .doc(companyId)
          .collection('export_invoices');

      if (startDate != null) {
        query = query.where(
          'invoiceDate',
          isGreaterThanOrEqualTo: Timestamp.fromDate(startDate),
        );
      }

      if (endDate != null) {
        query = query.where(
          'invoiceDate',
          isLessThan: Timestamp.fromDate(endDate.add(const Duration(days: 1))),
        );
      }

      query = query.orderBy('invoiceDate', descending: true).limit(limit);

      if (startAfter != null) {
        query = query.startAfterDocument(startAfter);
      }

      Query historicalQuery = _db
          .collection('companies')
          .doc(companyId)
          .collection(_historicalCollection);

      if (startDate != null) {
        historicalQuery = historicalQuery.where(
          'invoiceDate',
          isGreaterThanOrEqualTo: Timestamp.fromDate(startDate),
        );
      }

      if (endDate != null) {
        historicalQuery = historicalQuery.where(
          'invoiceDate',
          isLessThan: Timestamp.fromDate(endDate.add(const Duration(days: 1))),
        );
      }

      historicalQuery = historicalQuery
          .orderBy('invoiceDate', descending: true)
          .limit(10000);

      final snapshots = await Future.wait([query.get(), historicalQuery.get()]);
      final exportSnapshot = snapshots[0];
      final historicalSnapshot = snapshots[1];

      return [
        ...exportSnapshot.docs.map((doc) {
          final data = doc.data() as Map<String, dynamic>?;
          if (data == null) return null;

          final status = data['status']?.toString().toUpperCase();
          if (status == 'CANCELLED' || status == 'DRAFT') return null;

          final buyer = data['buyer'] as Map<String, dynamic>?;
          final totals = data['totals'] as Map<String, dynamic>?;
          return InvoiceData(
            invoiceNo: data['invoiceNumber']?.toString() ?? 'Unknown',
            date: _toDate(data['invoiceDate']) ?? DateTime.now(),
            dueDate: _toDate(data['dueDate']) ?? DateTime.now(),
            customerName: buyer?['name']?.toString() ?? 'Unknown Customer',
            productDescription: _invoiceProducts(data['items']),
            totalAmount: _toDouble(totals?['grandTotal']),
            paidAmount: _toDouble(data['amountReceived']),
            type: InvoiceType.export,
          );
        }),
        ...historicalSnapshot.docs.map((doc) {
          final data = doc.data() as Map<String, dynamic>?;
          if (data == null) return null;

          final date = _toDate(data['invoiceDate']) ?? DateTime.now();
          return InvoiceData(
            invoiceNo: data['invoiceNumber']?.toString() ?? 'Unknown',
            date: date,
            dueDate: date,
            customerName:
                data['customerName']?.toString() ?? 'Unknown Customer',
            productDescription: data['productDescription']?.toString() ?? '',
            totalAmount: _toDouble(data['totalAmount']),
            paidAmount: _toDouble(data['paidAmount']),
            recordedBalance: (data['recordedBalance'] as num?)?.toDouble(),
            paymentDataAvailable: data['paymentDataAvailable'] as bool? ?? true,
            sourceRow: Map<String, dynamic>.from(
              data['sourceRow'] as Map? ?? {},
            ),
            type: InvoiceType.historical,
          );
        }),
      ].whereType<InvoiceData>().toList();
    } on FirebaseException catch (e) {
      debugPrint(
        '[SalesReportService] Firestore Error (Company: $companyId): ${e.code} - ${e.message}',
      );
      throw Exception('Failed to load sales report data from the database.');
    } catch (e, stackTrace) {
      debugPrint(
        '[SalesReportService] Unknown Error (Company: $companyId): $e\n$stackTrace',
      );
      throw Exception(
        'An unexpected error occurred while processing sales data.',
      );
    }
  }

  Future<HistoricalSalesImportResult> importHistoricalSales({
    required String companyId,
    required Uint8List bytes,
    required String fileName,
  }) async {
    final sales = parseHistoricalSales(bytes);
    final companyRef = _db.collection('companies').doc(companyId);
    final importedAt = Timestamp.now();
    var totalSales = 0.0;
    var collectedAmount = 0.0;
    var untrackedPaymentInvoices = 0;

    try {
      for (var start = 0; start < sales.length; start += 400) {
        final batch = _db.batch();
        final end = start + 400 < sales.length ? start + 400 : sales.length;
        for (final sale in sales.sublist(start, end)) {
          final stableKey =
              '${_dateKey(sale.date)}_${sale.invoiceNo.trim().toUpperCase()}';
          final documentId = sha256.convert(utf8.encode(stableKey)).toString();
          batch.set(
            companyRef.collection(_historicalCollection).doc(documentId),
            {
              'invoiceNumber': sale.invoiceNo,
              'invoiceDate': Timestamp.fromDate(sale.date),
              'customerName': sale.customerName,
              'productDescription': sale.productDescription,
              'totalAmount': sale.totalAmount,
              'paidAmount': sale.paidAmount,
              'recordedBalance': sale.recordedBalance,
              'paymentDataAvailable': sale.paymentDataAvailable,
              'sourceSheet': sale.sourceSheet,
              'sourceRow': sale.sourceRow,
              'sourceFileName': fileName,
              'source': 'historical_sales_import',
              'importedAt': importedAt,
            },
          );
          totalSales += sale.totalAmount;
          if (sale.paymentDataAvailable) {
            collectedAmount += sale.paidAmount;
          } else {
            untrackedPaymentInvoices++;
          }
        }
        await batch.commit();
      }
    } on FirebaseException catch (e) {
      debugPrint(
        '[SalesReportService] Historical sales import failed (Company: $companyId): ${e.code} - ${e.message}',
      );
      throw Exception(
        'Failed to save historical sales to the report. You can safely retry the import.',
      );
    }

    return HistoricalSalesImportResult(
      monthCount: sales.map((sale) => sale.sourceSheet).toSet().length,
      invoiceCount: sales.length,
      totalSales: totalSales,
      collectedAmount: collectedAmount,
      untrackedPaymentInvoices: untrackedPaymentInvoices,
    );
  }

  static List<HistoricalSaleRow> parseHistoricalSales(Uint8List bytes) {
    final workbook = Excel.decodeBytes(_normalizeWorkbookForImport(bytes));
    final sales = <HistoricalSaleRow>[];
    final seen = <String>{};

    for (final entry in workbook.tables.entries) {
      final rows = entry.value.rows;
      final headerRowIndex = rows.indexWhere(
        (row) => row.any(
          (cell) =>
              _normalizeHeader(_cellValue(cell)?.toString() ?? '') == 'INVNO',
        ),
      );
      if (headerRowIndex < 0) continue;

      final headers = <String, int>{};
      for (var index = 0; index < rows[headerRowIndex].length; index++) {
        final header = _normalizeHeader(
          _cellValue(rows[headerRowIndex][index])?.toString() ?? '',
        );
        if (header.isNotEmpty) headers[header] = index;
      }

      final invoiceColumn = headers['INVNO'];
      final dateColumn = headers['DATE'];
      final customerColumn = headers['CUSTOMERNAME'];
      final totalColumn = headers['TOTALVALUE'];
      if (invoiceColumn == null ||
          dateColumn == null ||
          customerColumn == null ||
          totalColumn == null) {
        throw FormatException(
          'The "${entry.key}" sheet is missing required sales columns.',
        );
      }
      final productColumn = headers['PRODUCTDESCRIPTION'];
      final receivedColumn = headers['RECAMOUNT'] ?? headers['REC'];
      final balanceColumn = headers['BALAMOUNT'] ?? headers['BAL'];

      for (
        var rowIndex = headerRowIndex + 1;
        rowIndex < rows.length;
        rowIndex++
      ) {
        final row = rows[rowIndex];
        final invoiceNo = _readText(row, invoiceColumn);
        if (invoiceNo.isEmpty || _normalizeHeader(invoiceNo) == 'INVNO') {
          continue;
        }

        final customerName = _readText(row, customerColumn);
        if (_isCancelled(customerName)) continue;

        final totalAmount = _readNumericCell(rows, rowIndex, totalColumn);
        if (customerName.isEmpty || totalAmount == null || totalAmount <= 0) {
          continue;
        }

        final date = _parseDate(
          _readValue(row, dateColumn),
          sourceSheet: entry.key,
        );
        if (date == null) {
          throw FormatException(
            'Invalid invoice date on "${entry.key}" row ${rowIndex + 1} for "$invoiceNo".',
          );
        }

        final receivedAmount = receivedColumn == null
            ? null
            : _readNumericCell(rows, rowIndex, receivedColumn);
        final recordedBalance = balanceColumn == null
            ? null
            : _readNumericCell(rows, rowIndex, balanceColumn);
        final paymentDataAvailable =
            receivedAmount != null || recordedBalance != null;
        final paidAmount =
            receivedAmount ??
            (recordedBalance == null ? 0 : totalAmount - recordedBalance);

        final uniqueKey = '${_dateKey(date)}_${invoiceNo.trim().toUpperCase()}';
        if (!seen.add(uniqueKey)) {
          throw FormatException(
            'Duplicate invoice "$invoiceNo" on "${entry.key}" row ${rowIndex + 1}.',
          );
        }

        sales.add(
          HistoricalSaleRow(
            sourceSheet: entry.key,
            sourceRow: {
              for (final header in headers.entries)
                header.key: _readValue(row, header.value)?.toString() ?? '',
            },
            invoiceNo: invoiceNo,
            date: date,
            customerName: customerName,
            productDescription: productColumn == null
                ? ''
                : _readText(row, productColumn),
            totalAmount: totalAmount,
            paidAmount: paidAmount,
            recordedBalance: recordedBalance,
            paymentDataAvailable: paymentDataAvailable,
          ),
        );
      }
    }

    if (sales.isEmpty) {
      throw const FormatException('No valid sales were found in the workbook.');
    }
    return sales;
  }

  static Uint8List _normalizeWorkbookForImport(Uint8List bytes) {
    final archive = ZipDecoder().decodeBytes(bytes);
    var changed = false;
    final stylesFile = archive.findFile('xl/styles.xml');
    if (stylesFile != null) {
      final stylesXml = utf8.decode(stylesFile.content as List<int>);
      var removedBuiltInFormat = false;
      final normalizedStyles = stylesXml.replaceFirstMapped(
        RegExp(r'<numFmts\b[^>]*>[\s\S]*?</numFmts>'),
        (sectionMatch) => sectionMatch[0]!.replaceAllMapped(
          RegExp(r'<numFmt\b[^>]*/>'),
          (formatMatch) {
            final formatTag = formatMatch[0]!;
            final idMatch = RegExp(
              r'\bnumFmtId\s*=\s*"(\d+)"',
            ).firstMatch(formatTag);
            if (idMatch != null && int.parse(idMatch.group(1)!) < 164) {
              removedBuiltInFormat = true;
              return '';
            }
            return formatTag;
          },
        ),
      );
      if (removedBuiltInFormat) {
        final normalizedStyleBytes = utf8.encode(normalizedStyles);
        archive.addFile(
          ArchiveFile(
            stylesFile.name,
            normalizedStyleBytes.length,
            normalizedStyleBytes,
          ),
        );
        changed = true;
      }
    }

    final cellPattern = RegExp(r'<c\b[^>]*>[\s\S]*?</c>');
    final formulaPattern = RegExp(r'<f\b[^>]*>[\s\S]*?</f>|<f\b[^>]*/>');
    final cachedNumberPattern = RegExp(r'<v>\s*-?\d+(?:\.\d+)?\s*</v>');
    for (final worksheet in archive.files.where(
      (file) =>
          file.name.startsWith('xl/worksheets/') && file.name.endsWith('.xml'),
    )) {
      final worksheetXml = utf8.decode(worksheet.content as List<int>);
      final normalizedWorksheet = worksheetXml.replaceAllMapped(cellPattern, (
        cellMatch,
      ) {
        final cellXml = cellMatch[0]!;
        if (!formulaPattern.hasMatch(cellXml) ||
            !cachedNumberPattern.hasMatch(cellXml)) {
          return cellXml;
        }
        return cellXml.replaceAll(formulaPattern, '');
      });
      if (normalizedWorksheet != worksheetXml) {
        final normalizedWorksheetBytes = utf8.encode(normalizedWorksheet);
        archive.addFile(
          ArchiveFile(
            worksheet.name,
            normalizedWorksheetBytes.length,
            normalizedWorksheetBytes,
          ),
        );
        changed = true;
      }
    }

    if (!changed) return bytes;
    final normalizedBytes = ZipEncoder().encode(archive);
    if (normalizedBytes == null) {
      throw const FormatException('Could not normalize workbook styles.');
    }
    return Uint8List.fromList(normalizedBytes);
  }

  static bool _isCancelled(String customerName) {
    final normalized = customerName.trim().toUpperCase();
    return normalized == 'CAN' || normalized.contains('CANCEL');
  }

  static dynamic _cellValue(Data? cell) {
    final value = cell?.value;
    if (value is TextCellValue) return value.value.text;
    if (value is IntCellValue) return value.value;
    if (value is DoubleCellValue) return value.value;
    if (value is FormulaCellValue) return value.formula;
    if (value is DateCellValue) {
      return DateTime(value.year, value.month, value.day);
    }
    if (value is DateTimeCellValue) {
      return DateTime(
        value.year,
        value.month,
        value.day,
        value.hour,
        value.minute,
        value.second,
        value.millisecond,
        value.microsecond,
      );
    }
    return value;
  }

  static dynamic _readValue(List<Data?> row, int column) =>
      column < row.length ? _cellValue(row[column]) : null;

  static String _readText(List<Data?> row, int column) =>
      _readValue(row, column)?.toString().trim() ?? '';

  static String _normalizeHeader(String value) =>
      value.toUpperCase().replaceAll(RegExp(r'[^A-Z0-9]'), '');

  static DateTime? _parseDate(dynamic value, {required String sourceSheet}) {
    if (value is DateTime) {
      return DateTime(value.year, value.month, value.day);
    }
    if (value is num && value > 20000) {
      return DateTime(1899, 12, 30).add(Duration(days: value.floor()));
    }
    if (value is! String) return null;

    final match = RegExp(
      r'^(\d{1,2})[./-](\d{1,2})[./-](\d{2,5})$',
    ).firstMatch(value.trim());
    if (match == null) return null;
    final day = int.parse(match.group(1)!);
    final month = int.parse(match.group(2)!);
    var yearText = match.group(3)!;
    if (yearText.length == 3) {
      final expectedYear = _yearFromSheetName(sourceSheet);
      if (expectedYear == null ||
          expectedYear < 2000 ||
          expectedYear > 2099 ||
          !List.generate(
            4,
            (index) =>
                expectedYear.toString().replaceRange(index, index + 1, ''),
          ).contains(yearText)) {
        return null;
      }
      yearText = expectedYear.toString();
    }
    if (yearText.length == 5) {
      final expectedYear = _yearFromSheetName(sourceSheet);
      if (expectedYear == null ||
          !yearText.startsWith(expectedYear.toString())) {
        return null;
      }
      yearText = yearText.substring(0, 4);
    }
    if (yearText.length != 2 && yearText.length != 4) return null;
    final yearValue = int.parse(yearText);
    final year = yearText.length == 2
        ? (yearValue >= 70 ? 1900 + yearValue : 2000 + yearValue)
        : yearValue;
    final date = DateTime(year, month, day);
    if (date.year != year || date.month != month || date.day != day) {
      return null;
    }
    return date;
  }

  static int? _yearFromSheetName(String sheetName) {
    final match = RegExp(r'((?:19|20)?\d{2})\s*$').firstMatch(sheetName);
    if (match == null) return null;
    final yearText = match.group(1)!;
    final year = int.parse(yearText);
    if (yearText.length == 2) {
      return year >= 70 ? 1900 + year : 2000 + year;
    }
    return year;
  }

  static DateTime? _toDate(dynamic value) {
    if (value is Timestamp) return value.toDate();
    if (value is DateTime) return value;
    return DateTime.tryParse(value?.toString() ?? '');
  }

  static double _toDouble(dynamic value) {
    if (value == null) return 0.0;
    if (value is num) return value.toDouble();
    return double.tryParse(value.toString()) ?? 0.0;
  }

  static String _invoiceProducts(dynamic rawItems) {
    if (rawItems is! List) return '';
    return rawItems
        .whereType<Map>()
        .map(
          (item) => item['productName']?.toString().trim().isNotEmpty == true
              ? item['productName'].toString().trim()
              : item['description']?.toString().trim() ?? '',
        )
        .where((name) => name.isNotEmpty)
        .toSet()
        .join(', ');
  }

  static double? _readNumericCell(
    List<List<Data?>> rows,
    int rowIndex,
    int columnIndex, [
    Set<String>? activeCells,
  ]) {
    if (rowIndex < 0 ||
        rowIndex >= rows.length ||
        columnIndex < 0 ||
        columnIndex >= rows[rowIndex].length) {
      return null;
    }

    final cellKey = '$rowIndex:$columnIndex';
    final active = activeCells ?? <String>{};
    if (!active.add(cellKey)) return null;
    try {
      final value = rows[rowIndex][columnIndex]?.value;
      if (value is IntCellValue) return value.value.toDouble();
      if (value is DoubleCellValue) return value.value;
      if (value is TextCellValue) {
        final text = value.value.text;
        return text == null ? null : _parsePlainNumber(text);
      }
      if (value is FormulaCellValue) {
        return _FormulaExpression(value.formula, (reference) {
          final match = RegExp(r'^([A-Z]+)(\d+)$').firstMatch(reference);
          if (match == null) return null;
          final columnLetters = match.group(1);
          final rowDigits = match.group(2);
          if (columnLetters == null || rowDigits == null) return null;
          final referencedColumn = _columnIndex(columnLetters);
          final referencedRow = int.parse(rowDigits) - 1;
          return _readNumericCell(
            rows,
            referencedRow,
            referencedColumn,
            active,
          );
        }).parse();
      }
      return null;
    } finally {
      active.remove(cellKey);
    }
  }

  static int _columnIndex(String letters) {
    var value = 0;
    for (final letter in letters.codeUnits) {
      value = value * 26 + letter - 64;
    }
    return value - 1;
  }

  static double? _parsePlainNumber(String value) => double.tryParse(
    value.replaceAll(',', '').replaceAll(RegExp(r'[₹\s]'), ''),
  );

  static String _dateKey(DateTime date) =>
      '${date.year.toString().padLeft(4, '0')}-'
      '${date.month.toString().padLeft(2, '0')}-'
      '${date.day.toString().padLeft(2, '0')}';
}

class _FormulaExpression {
  _FormulaExpression(this.expression, this.resolve);

  final String expression;
  final double? Function(String reference) resolve;
  late final List<String> _tokens = _tokenize(expression) ?? const [];
  int _position = 0;

  double? parse() {
    if (_tokens.isEmpty) return null;
    final value = _readExpression();
    return _position == _tokens.length ? value : null;
  }

  List<String>? _tokenize(String formula) {
    var source = formula.trim().replaceAll('=', '').replaceAll(r'$', '');
    if (source.isEmpty) return null;

    final tokens = <String>[];
    var cursor = 0;
    final tokenPattern = RegExp(
      r'SUM|[A-Z]{1,3}\d+|\d+(?:\.\d*)?%?|[()+*/-]',
      caseSensitive: false,
    );
    while (cursor < source.length) {
      if (source[cursor].trim().isEmpty) {
        cursor++;
        continue;
      }
      final match = tokenPattern.matchAsPrefix(source, cursor);
      if (match == null) return null;
      tokens.add(match.group(0)!.toUpperCase());
      cursor = match.end;
    }
    return tokens;
  }

  double? _readExpression() {
    var value = _readTerm();
    if (value == null) return null;

    while (_position < _tokens.length) {
      final operator = _tokens[_position];
      if (operator != '+' && operator != '-') break;
      _position++;
      final right = _readTerm();
      if (right == null) return null;
      final left = value;
      if (left == null) return null;
      value = operator == '+' ? left + right : left - right;
    }
    return value;
  }

  double? _readTerm() {
    var value = _readFactor();
    if (value == null) return null;

    while (_position < _tokens.length) {
      final operator = _tokens[_position];
      if (operator != '*' && operator != '/') break;
      _position++;
      final right = _readFactor();
      if (right == null || (operator == '/' && right == 0)) return null;
      final left = value;
      if (left == null) return null;
      value = operator == '*' ? left * right : left / right;
    }
    return value;
  }

  double? _readFactor() {
    if (_position >= _tokens.length) return null;
    final token = _tokens[_position++];
    if (token == '+') return _readFactor();
    if (token == '-') {
      final value = _readFactor();
      return value == null ? null : -value;
    }
    if (token == '(' || token == 'SUM') {
      final hasSum = token == 'SUM';
      if (hasSum &&
          (_position >= _tokens.length || _tokens[_position] != '(')) {
        return null;
      }
      if (hasSum) _position++;
      final value = _readExpression();
      if (value == null ||
          _position >= _tokens.length ||
          _tokens[_position] != ')') {
        return null;
      }
      _position++;
      return value;
    }
    if (RegExp(r'^[A-Z]{1,3}\d+$').hasMatch(token)) {
      return resolve(token);
    }

    final isPercentage = token.endsWith('%');
    final number = double.tryParse(
      isPercentage ? token.substring(0, token.length - 1) : token,
    );
    if (number == null) return null;
    return isPercentage ? number / 100 : number;
  }
}
