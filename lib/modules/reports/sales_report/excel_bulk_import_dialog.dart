import 'package:flutter/material.dart';
import 'package:file_picker/file_picker.dart';
import 'package:excel/excel.dart' as xl;
import 'package:firebase_auth/firebase_auth.dart';

import 'excel_bulk_import_service.dart';

/// Picks a workbook, previews its invoices and imports them.
Future<void> showExcelBulkImportDialog(BuildContext context, {required String companyId}) async {
  final picked = await FilePicker.platform.pickFiles(
    type: FileType.custom,
    allowedExtensions: ['xlsx'],
    withData: true,
  );
  if (picked == null || picked.files.isEmpty || picked.files.first.bytes == null) return;

  final file = picked.files.first;
  final xl.Excel wb;
  try {
    wb = ExcelBulkImportService.decodeWorkbook(file.bytes!);
  } catch (error) {
    _showImportError(context, 'Unable to read the workbook: $error');
    return;
  }
  final sheets = wb.tables.keys.toList();
  if (sheets.isEmpty || !context.mounted) return;

  String selectedSheet = sheets.last;
  List<ExcelInvoiceRow> previewRows = ExcelBulkImportService.parseSheet(wb, selectedSheet);
  bool importing = false;

  showDialog(
    context: context,
    builder: (ctx) => StatefulBuilder(
      builder: (ctx, setDialogState) {
        final totalVal = previewRows.fold<double>(0, (s, r) => s + r.totalValue);
        final totalRec = previewRows.fold<double>(0, (s, r) => s + (r.recAmount ?? 0));
        return AlertDialog(
          title: Text('Upload Excel: ${file.name}'),
          content: SizedBox(
            width: 600,
            child: Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                DropdownButton<String>(
                  value: selectedSheet,
                  isExpanded: true,
                  items: sheets.map((s) => DropdownMenuItem(value: s, child: Text('Worksheet: $s'))).toList(),
                  onChanged: (v) {
                    if (v != null) {
                      setDialogState(() {
                        selectedSheet = v;
                        previewRows = ExcelBulkImportService.parseSheet(wb, v);
                      });
                    }
                  },
                ),
                const SizedBox(height: 8),
                Text('Rows: ${previewRows.length} | Sales: ₹${totalVal.toStringAsFixed(2)} | Received: ₹${totalRec.toStringAsFixed(2)}',
                    style: const TextStyle(fontWeight: FontWeight.w700)),
                const SizedBox(height: 8),
                SizedBox(
                  height: 220,
                  child: ListView.builder(
                    itemCount: previewRows.take(25).length,
                    itemBuilder: (_, i) {
                      final r = previewRows[i];
                      return ListTile(
                        dense: true,
                        title: Text('${r.invoiceNumber} • ${r.customerName}'),
                        subtitle: Text('${r.invoiceDate} | ${r.productDescription} | ${r.paymentStatus}'),
                        trailing: Text('₹${r.totalValue.toStringAsFixed(2)}'),
                      );
                    },
                  ),
                ),
              ],
            ),
          ),
          actions: [
            TextButton(onPressed: importing ? null : () => Navigator.of(ctx).pop(), child: const Text('Cancel')),
            ElevatedButton(
              onPressed: importing || previewRows.isEmpty
                  ? null
                  : () async {
                      setDialogState(() => importing = true);
                      final uid = FirebaseAuth.instance.currentUser?.uid ?? 'excel_import';
                      try {
                        final res = await ExcelBulkImportService.commitImport(
                          companyId: companyId,
                          userUid: uid,
                          rows: previewRows,
                          fileName: file.name,
                        );
                        if (ctx.mounted) Navigator.of(ctx).pop();
                        if (context.mounted) {
                          ScaffoldMessenger.of(context).showSnackBar(
                            SnackBar(content: Text('Imported ${res['imported']} invoices (${res['skippedDuplicates']} duplicates skipped)')),
                          );
                        }
                      } catch (error) {
                        if (ctx.mounted) setDialogState(() => importing = false);
                        _showImportError(context, 'Unable to import invoices: $error');
                      }
                    },
              child: Text(importing ? 'Importing...' : 'Confirm Import'),
            ),
          ],
        );
      },
    ),
  );
}

void _showImportError(BuildContext context, String message) {
  if (!context.mounted) return;
  ScaffoldMessenger.of(context).showSnackBar(
    SnackBar(content: Text(message), backgroundColor: Colors.red.shade700),
  );
}
