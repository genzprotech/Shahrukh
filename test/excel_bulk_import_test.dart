import 'dart:typed_data';

import 'package:excel/excel.dart' as xl;
import 'package:flutter_test/flutter_test.dart';
import 'package:QUIK/modules/reports/sales_report/excel_bulk_import_service.dart';

xl.Excel workbook(List<List<Object?>> rows) {
  final book = xl.Excel.createExcel();
  final sheet = book['Sales'];
  for (final row in rows) {
    sheet.appendRow(
      row.map<xl.CellValue?>((value) {
        if (value == null) return null;
        if (value is num) return xl.DoubleCellValue(value.toDouble());
        return xl.TextCellValue(value.toString());
      }).toList(),
    );
  }
  final bytes = book.encode()!;
  return ExcelBulkImportService.decodeWorkbook(Uint8List.fromList(bytes));
}

void main() {
  const header = [
    'INV.NO',
    'DATE',
    'CUSTOMER NAME',
    'PRODUCT DESCRIPTION',
    'M.O. BY',
    'QTY',
    'TOTAL VALUE',
    'REC AMOUNT',
    'BAL AMOUNT',
  ];

  test('parses rows below the header and derives payment status', () {
    final rows = ExcelBulkImportService.parseSheet(
      workbook([
        ['Sales register'],
        header,
        [
          '001',
          '05.04.2026',
          'Acme Corp',
          'Model A',
          'Online',
          '2',
          1000,
          1000,
          0,
        ],
        [
          '002',
          '10.04.2026',
          'Beta Ltd',
          'Model B',
          'Direct',
          '1',
          500,
          200,
          300,
        ],
        [
          '003',
          '15.03.2026',
          'Gamma Co',
          'Model A',
          'Direct',
          '1',
          400,
          null,
          null,
        ],
      ]),
      'Sales',
    );

    expect(rows.map((r) => r.invoiceNumber), ['001', '002', '003']);
    expect(rows.map((r) => r.paymentStatus), [
      'PAID',
      'PARTIAL',
      'MISSING_PAYMENT_INFO',
    ]);
    expect(rows[0].invoiceDate, '2026-04-05');
    expect(rows[0].financialYear, '2026-27');
    expect(rows[2].financialYear, '2025-26');
    expect(rows[2].hasMissingPaymentInfo, isTrue);
  });

  test('skips total and cancelled rows', () {
    final rows = ExcelBulkImportService.parseSheet(
      workbook([
        header,
        [
          '001',
          '05.04.2026',
          'Acme Corp',
          'Model A',
          'Online',
          '1',
          1000,
          0,
          1000,
        ],
        [
          '002',
          '06.04.2026',
          'CANCELLED',
          'Model A',
          'Online',
          '1',
          0,
          null,
          null,
        ],
        ['x', '06.04.2026', '', '', 'TOTAL', '', 1000, 0, 1000],
      ]),
      'Sales',
    );

    expect(rows.map((r) => r.invoiceNumber), ['001']);
    expect(rows.single.paymentStatus, 'UNPAID');
  });
}
