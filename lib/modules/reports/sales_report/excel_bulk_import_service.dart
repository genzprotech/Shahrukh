import 'dart:typed_data';

import 'package:cloud_firestore/cloud_firestore.dart';
import 'package:excel/excel.dart' as xl;
import 'package:file_picker/file_picker.dart';

import 'sales_report_service.dart';

class ExcelInvoiceRow {
  final String sheetName;
  final int rowIndex;
  final String invoiceNumber;
  final String financialYear;
  final String invoiceDate;
  final String customerName;
  final String location;
  final String state;
  final String poNumber;
  final String poDate;
  final String productDescription;
  final String machineSerialNo;
  final String moBy;
  final String qtyRaw;
  final double? unitRate;
  final double? basicValue;
  final double? gstValue;
  final double totalValue;
  final double? recAmount;
  final double? balAmount;
  final String recDate;
  final String paymentStatus;
  final bool hasMissingPaymentInfo;
  final String contactPerson;
  final String mobile;
  final String email;
  final String salesperson;

  ExcelInvoiceRow({
    required this.sheetName,
    required this.rowIndex,
    required this.invoiceNumber,
    required this.financialYear,
    required this.invoiceDate,
    required this.customerName,
    required this.location,
    required this.state,
    required this.poNumber,
    required this.poDate,
    required this.productDescription,
    required this.machineSerialNo,
    required this.moBy,
    required this.qtyRaw,
    required this.unitRate,
    required this.basicValue,
    required this.gstValue,
    required this.totalValue,
    required this.recAmount,
    required this.balAmount,
    required this.recDate,
    required this.paymentStatus,
    required this.hasMissingPaymentInfo,
    required this.contactPerson,
    required this.mobile,
    required this.email,
    required this.salesperson,
  });
}

class ExcelBulkImportService {
  static const List<String> templateColumns = [
    'Invoice No.',
    'Invoice Date',
    'Customer Name',
    'Location',
    'State',
    'PO/PI No.',
    'PO Date',
    'Product Description',
    'Machine Serial No.',
    'M.O. By',
    'Quantity',
    'Unit Rate',
    'Basic Value',
    'GST',
    'Total Invoice Value',
    'Received Amount',
    'Balance Amount',
    'Receipt Date',
    'Payment Status',
    'Contact Person',
    'Mobile Number',
    'Email ID',
    'Salesperson',
  ];

  static Future<void> downloadTemplate() async {
    final workbook = xl.Excel.createExcel();
    final sheet = workbook['Sales import'];
    final defaultSheet = workbook.getDefaultSheet();
    if (defaultSheet != null && defaultSheet != 'Sales import') {
      workbook.delete(defaultSheet);
    }
    sheet.appendRow(templateColumns.map(xl.TextCellValue.new).toList());
    final bytes = workbook.encode();
    if (bytes == null) return;
    await FilePicker.platform.saveFile(
      fileName: 'sales-import-template.xlsx',
      type: FileType.custom,
      allowedExtensions: ['xlsx'],
      bytes: Uint8List.fromList(bytes),
    );
  }

  static xl.Excel decodeWorkbook(Uint8List bytes) => xl.Excel.decodeBytes(
    SalesReportService.normalizeWorkbookForImport(bytes),
  );

  static String _normHeader(dynamic v) => (v?.toString() ?? '')
      .trim()
      .toUpperCase()
      .replaceAll(RegExp(r'\s+'), ' ');

  static DateTime? _parseDate(dynamic v) {
    if (v == null) return null;
    if (v is DateTime) return v;
    if (v is xl.DateCellValue) return v.asDateTimeLocal();
    if (v is xl.DateTimeCellValue) return v.asDateTimeLocal();
    var s = v.toString().trim();
    if (s.isEmpty) return null;
    final typo = RegExp(r'^(\d{2})[./](\d{2})[./]0(\d{2})$').firstMatch(s);
    if (typo != null) {
      s = '${typo.group(1)}.${typo.group(2)}.20${typo.group(3)}';
    }
    final dot = RegExp(
      r'^(\d{1,2})[./-](\d{1,2})[./-](\d{2,4})$',
    ).firstMatch(s);
    if (dot != null) {
      final d = int.parse(dot.group(1)!);
      final m = int.parse(dot.group(2)!);
      var y = int.parse(dot.group(3)!);
      if (y < 100) y += 2000;
      return DateTime(y, m, d);
    }
    return DateTime.tryParse(s);
  }

  static double? _parseNum(dynamic v) {
    if (v == null) return null;
    if (v is num) return v.toDouble();
    if (v is xl.IntCellValue) return v.value.toDouble();
    if (v is xl.DoubleCellValue) return v.value;
    final s = v.toString().trim().replaceAll(',', '');
    if (s.isEmpty || s == '-') return null;
    return double.tryParse(s);
  }

  static String _cellStr(xl.Data? cell) {
    final v = cell?.value;
    if (v == null) return '';
    return v.toString().trim();
  }

  static String _getFy(DateTime d) => d.month >= 4
      ? '${d.year}-${(d.year + 1).toString().substring(2)}'
      : '${d.year - 1}-${d.year.toString().substring(2)}';

  static List<ExcelInvoiceRow> parseSheet(xl.Excel workbook, String sheetName) {
    final sheet = workbook.tables[sheetName];
    if (sheet == null) return [];

    Map<String, int>? colMap;
    final results = <ExcelInvoiceRow>[];

    const aliases = {
      'inv_no': ['INV.NO', 'INV.NO.', 'INV NO', 'INVOICE NO', 'INVOICE NO.'],
      'date': ['DATE', 'INV DATE', 'INVOICE DATE'],
      'customer': ['CUSTOMER NAME', 'CUSTOMER'],
      'location': ['LOCATION'],
      'state': ['STATE'],
      'po_no': ['PO / PI NO', 'PO/PI NO', 'PO/PI NO.', 'PO NO'],
      'po_date': ['PO DATE'],
      'product': ['PRODUCT DESCRIPTION', 'DESCRIPTION'],
      'serial_no': ['M/C SERIAL NO', 'MACHINE SERIAL NO.', 'SERIAL NO'],
      'mo_by': ['M.O. BY', 'M. O. BY', 'MO BY'],
      'qty': ['QTY', 'QUANTITY'],
      'rate': ['EACH VALUE', 'UNIT RATE', 'RATE'],
      'basic': ['BASIC VALUE', 'TAXABLE VALUE'],
      'gst': ['18% GST', 'GST', 'GST AMOUNT'],
      'total': ['TOTAL VALUE', 'TOTAL INVOICE VALUE', 'TOTAL'],
      'rec': ['REC AMOUNT', 'RECEIVED AMOUNT', 'REC'],
      'bal': ['BAL AMOUNT', 'BALANCE AMOUNT', 'BAL'],
      'rec_date': ['REC DATE', 'RECEIPT DATE'],
      'rec_bal': ['REC/BAL', 'PAYMENT STATUS'],
      'contact': ['CONTACT PERSON NAME', 'CONTACT PERSON'],
      'mobile': ['MOB NO', 'MOBILE NUMBER', 'MOBILE'],
      'email': ['E MAIL ID', 'EMAIL ID', 'EMAIL'],
      'salesperson': ['SALESPERSON', 'SALES PERSON'],
    };

    for (var rIdx = 0; rIdx < sheet.rows.length; rIdx++) {
      final row = sheet.rows[rIdx];
      if (colMap == null) {
        final cand = <String, int>{};
        for (var c = 0; c < row.length; c++) {
          final nh = _normHeader(row[c]?.value);
          if (nh.isEmpty) continue;
          for (final e in aliases.entries) {
            if (e.value.contains(nh)) {
              if (e.key == 'basic' || !cand.containsKey(e.key)) {
                cand[e.key] = c;
              }
            }
          }
        }
        if (cand.containsKey('inv_no') && cand.containsKey('date')) {
          colMap = cand;
        }
        continue;
      }

      xl.Data? getCell(String k) {
        final i = colMap![k];
        return (i != null && i < row.length) ? row[i] : null;
      }

      final invNo = _cellStr(getCell('inv_no'));
      final moBy = _cellStr(getCell('mo_by'));
      if (invNo.isEmpty || moBy.toUpperCase() == 'TOTAL') continue;
      final customerName = _cellStr(getCell('customer'));
      if (SalesReportService.isCancelled(customerName)) continue;

      final dt = _parseDate(getCell('date')?.value);
      if (dt == null) continue;

      final total = _parseNum(getCell('total')?.value) ?? 0.0;
      final rec = _parseNum(getCell('rec')?.value);
      final bal = _parseNum(getCell('bal')?.value);
      final hasMissingPay = rec == null && bal == null;
      final recVal = rec ?? 0.0;
      final balVal = bal ?? (total - recVal).clamp(0.0, double.infinity);

      String payStatus;
      if (hasMissingPay) {
        payStatus = 'MISSING_PAYMENT_INFO';
      } else if (balVal <= 0.01 && total > 0) {
        payStatus = 'PAID';
      } else if (recVal > 0 && balVal > 0.01) {
        payStatus = 'PARTIAL';
      } else {
        payStatus = 'UNPAID';
      }

      final poDt = _parseDate(getCell('po_date')?.value);
      final recDt = _parseDate(getCell('rec_date')?.value);

      results.add(
        ExcelInvoiceRow(
          sheetName: sheetName,
          rowIndex: rIdx + 1,
          invoiceNumber: invNo,
          financialYear: _getFy(dt),
          invoiceDate: dt.toIso8601String().split('T').first,
          customerName: customerName,
          location: _cellStr(getCell('location')),
          state: _cellStr(getCell('state')),
          poNumber: _cellStr(getCell('po_no')),
          poDate: poDt != null ? poDt.toIso8601String().split('T').first : '',
          productDescription: _cellStr(getCell('product')),
          machineSerialNo: _cellStr(getCell('serial_no')),
          moBy: moBy,
          qtyRaw: _cellStr(getCell('qty')),
          unitRate: _parseNum(getCell('rate')?.value),
          basicValue: _parseNum(getCell('basic')?.value),
          gstValue: _parseNum(getCell('gst')?.value),
          totalValue: total,
          recAmount: rec,
          balAmount: bal,
          recDate: recDt != null
              ? recDt.toIso8601String().split('T').first
              : '',
          paymentStatus: payStatus,
          hasMissingPaymentInfo: hasMissingPay,
          contactPerson: _cellStr(getCell('contact')),
          mobile: _cellStr(getCell('mobile')),
          email: _cellStr(getCell('email')),
          salesperson: _cellStr(getCell('salesperson')),
        ),
      );
    }
    return results;
  }

  static Future<Map<String, int>> commitImport({
    required String companyId,
    required String userUid,
    required List<ExcelInvoiceRow> rows,
    required String fileName,
  }) async {
    final db = FirebaseFirestore.instance;
    final companyRef = db.collection('companies').doc(companyId);

    final custSnap = await companyRef.collection('customers').get();
    final custMap = <String, String>{};
    for (final d in custSnap.docs) {
      final name = (d.data()['name'] ?? d.data()['customerName'] ?? '')
          .toString()
          .trim()
          .toLowerCase();
      if (name.isNotEmpty) custMap[name] = d.id;
    }

    final lockSnap = await companyRef.collection('invoice_number_locks').get();
    final existingLocks = lockSnap.docs.map((d) => d.id).toSet();

    int imported = 0;
    int skippedDuplicates = 0;
    int paymentsCreated = 0;

    // Up to 6 writes per row; keep each batch under Firestore's 500-write limit.
    const batchSize = 80;
    for (var i = 0; i < rows.length; i += batchSize) {
      final chunk = rows.sublist(i, (i + batchSize).clamp(0, rows.length));
      final batch = db.batch();
      final now = FieldValue.serverTimestamp();

      for (final r in chunk) {
        final lockId =
            '${r.financialYear}_${r.invoiceNumber.replaceAll('/', '_')}';
        if (existingLocks.contains(lockId)) {
          skippedDuplicates++;
          continue;
        }
        existingLocks.add(lockId);

        final custKey = r.customerName.trim().toLowerCase();
        String? custId = custMap[custKey];
        if (custId == null && r.customerName.isNotEmpty) {
          final newCustRef = companyRef.collection('customers').doc();
          custId = newCustRef.id;
          custMap[custKey] = custId;
          batch.set(newCustRef, {
            'customerId': custId,
            'name': r.customerName,
            'state': r.state,
            'address': r.location,
            'isActive': true,
            'createdAt': now,
            'createdBy': userUid,
          });
        }

        final invRef = companyRef.collection('tax_invoices').doc();
        final basic = r.basicValue ?? r.totalValue;
        final gst = r.gstValue ?? 0.0;
        final rec = r.recAmount ?? 0.0;
        final bal =
            r.balAmount ?? (r.totalValue - rec).clamp(0.0, double.infinity);

        batch.set(invRef, {
          'id': invRef.id,
          'companyId': companyId,
          'invoiceType': 'DOMESTIC',
          'status': 'FINAL',
          'invoiceNumber': r.invoiceNumber,
          'financialYear': r.financialYear,
          'invoiceDate': r.invoiceDate,
          'customerId': custId,
          'customerName': r.customerName,
          'billToName': r.customerName,
          'billToAddress': r.location,
          'billToState': r.state,
          'billToContactPerson': r.contactPerson,
          'billToMobile': r.mobile,
          'billToEmail': r.email,
          'poNumber': r.poNumber,
          'poDate': r.poDate,
          'salesperson': r.salesperson,
          'moBy': r.moBy,
          'items': [
            {
              'productName': r.productDescription,
              'machineSerialNo': r.machineSerialNo,
              'quantity': _parseNum(r.qtyRaw) ?? 1,
              'qtyRaw': r.qtyRaw,
              'unitPrice': r.unitRate ?? basic,
              'taxableValue': basic,
              'gstAmount': gst,
              'totalAmount': r.totalValue,
              'trackInventory': false,
            },
          ],
          'totals': {
            'totalTaxable': basic,
            'totalGst': gst,
            'grandTotal': r.totalValue,
          },
          'paymentStatus': r.paymentStatus,
          'hasMissingPaymentInfo': r.hasMissingPaymentInfo,
          'amountReceived': rec,
          'amountOutstanding': bal,
          'recordedBalance': bal,
          'inventoryPosted': false,
          'isHistoricalImport': true,
          'sourceSheet': r.sheetName,
          'sourceRow': r.rowIndex,
          'isActive': true,
          'isDeleted': false,
          'createdAt': now,
          'createdBy': userUid,
        });

        batch.set(companyRef.collection('invoice_number_locks').doc(lockId), {
          'invoiceNumber': r.invoiceNumber,
          'financialYear': r.financialYear,
          'invoiceId': invRef.id,
          'isHistoricalImport': true,
          'isActive': true,
          'isDeleted': false,
          'createdAt': now,
          'createdBy': userUid,
        });

        batch.set(companyRef.collection('outstanding_ledger').doc(invRef.id), {
          'invoiceId': invRef.id,
          'customerId': custId ?? '',
          'customerName': r.customerName,
          'invoiceNumber': r.invoiceNumber,
          'financialYear': r.financialYear,
          'invoiceDate': r.invoiceDate,
          'invoiceType': 'DOMESTIC',
          'currency': 'INR',
          'exchangeRate': 1.0,
          'totalAmount': r.totalValue,
          'amountReceived': rec,
          'amountOutstanding': bal,
          'baseTotalAmount': r.totalValue,
          'baseAmountReceived': rec,
          'baseAmountOutstanding': bal,
          'status': r.paymentStatus,
          'isHistoricalImport': true,
          'createdAt': now,
          'createdBy': userUid,
        });

        batch.set(companyRef.collection('outstanding').doc(invRef.id), {
          'invoiceId': invRef.id,
          'invoiceNumber': r.invoiceNumber,
          'financialYear': r.financialYear,
          'invoiceType': 'DOMESTIC',
          'customerId': custId ?? '',
          'customerName': r.customerName,
          'currency': 'INR',
          'totalAmount': r.totalValue,
          'paidAmount': rec,
          'outstandingAmount': bal,
          'status': r.paymentStatus,
          'hasMissingPaymentInfo': r.hasMissingPaymentInfo,
          'isHistoricalImport': true,
        });

        if (rec > 0) {
          batch.set(
            companyRef.collection('payments').doc('hist_pay_${invRef.id}'),
            {
              'companyId': companyId,
              'customerId': custId ?? '',
              'customerName': r.customerName,
              'receiptNumber': 'HIST-${r.financialYear}-${r.invoiceNumber}',
              'totalAmount': rec,
              'allocatedAmount': rec,
              'currency': 'INR',
              'exchangeRate': 1.0,
              'amountInr': rec,
              'paymentMode': 'Excel Import',
              'invoiceId': invRef.id,
              'invoiceNumber': r.invoiceNumber,
              'isHistoricalImport': true,
              'createdAt': now,
            },
          );
          paymentsCreated++;
        }
        imported++;
      }
      await batch.commit();
    }

    await companyRef.collection('import_history').add({
      'fileName': fileName,
      'importedCount': imported,
      'skippedDuplicates': skippedDuplicates,
      'paymentsCreated': paymentsCreated,
      'importedBy': userUid,
      'importedAt': FieldValue.serverTimestamp(),
    });

    return {
      'imported': imported,
      'skippedDuplicates': skippedDuplicates,
      'paymentsCreated': paymentsCreated,
    };
  }
}
