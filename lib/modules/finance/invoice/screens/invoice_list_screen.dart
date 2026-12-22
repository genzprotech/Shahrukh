import 'dart:convert';
import 'package:cloud_functions/cloud_functions.dart';
import 'package:file_picker/file_picker.dart';
import 'package:flutter/material.dart';
import 'package:cloud_firestore/cloud_firestore.dart';
import 'package:firebase_auth/firebase_auth.dart';
import 'package:QUIK/core/theme/app_theme.dart';
import 'package:intl/intl.dart';

import '../export_invoice/models/export_invoice_model.dart';
import '../export_invoice/widgets/export_invoice_document_view.dart';
import '../export_invoice/screens/export_invoice_screen.dart';
import '../../payments_received/screens/record_payment_screen.dart';

String _formatCurrency(double amount) {
  return NumberFormat('#,##0.00', 'en_US').format(amount);
}

class InvoiceListScreen extends StatefulWidget {
  final String companyId;
  final String userUid;
  final VoidCallback onSelectTax;
  final VoidCallback onSelectExport;

  const InvoiceListScreen({
    super.key,
    required this.companyId,
    required this.userUid,
    required this.onSelectTax,
    required this.onSelectExport,
  });

  @override
  State<InvoiceListScreen> createState() => _InvoiceListScreenState();
}

class _InvoiceListScreenState extends State<InvoiceListScreen> {
  final TextEditingController _searchController = TextEditingController();
  String _searchQuery = '';
  String _statusFilter = 'all';
  String _sortOption = 'date_desc';
  String _invoiceTab = 'tax';
  int _currentPage = 0;
  static const int _pageSize = 25;

  @override
  void dispose() {
    _searchController.dispose();
    super.dispose();
  }

  void _showUploadInvoiceDialog(BuildContext context) {
    final invNoCtrl = TextEditingController();
    final now = DateTime.now();
    final fyStart = now.month >= 4 ? now.year : now.year - 1;
    final fyCtrl = TextEditingController(text: '$fyStart-${(fyStart + 1).toString().substring(2)}');
    final dateCtrl = TextEditingController(text: DateTime.now().toIso8601String().split('T').first);
    final custCtrl = TextEditingController();
    final prodCtrl = TextEditingController();
    final hsnCtrl = TextEditingController();
    final qtyCtrl = TextEditingController(text: '1');
    final rateCtrl = TextEditingController(text: '0');
    final gstCtrl = TextEditingController(text: '0');
    final totalCtrl = TextEditingController(text: '0');
    final gstinCtrl = TextEditingController();
    final posCtrl = TextEditingController();
    final irnCtrl = TextEditingController();
    final ackNoCtrl = TextEditingController();
    final ewayCtrl = TextEditingController();
    final lrCtrl = TextEditingController();
    final transporterCtrl = TextEditingController();
    final poNoCtrl = TextEditingController();
    List<String> pickedFileNames = [];
    List<Map<String, dynamic>> parsedItems = [];
    String billingAddress = '';
    String shippingAddress = '';
    String ackDate = '';
    Map<String, dynamic>? existingInvoiceData;
    String? existingInvoiceId;
    bool updateExisting = true;
    String uploadType = 'PDF';
    bool historicalMode = true;
    bool saving = false;
    String? validationError;

    showDialog(
      context: context,
      builder: (ctx) => StatefulBuilder(
        builder: (ctx, setDialogState) => AlertDialog(
          title: const Text('Upload Invoice (PDF / Bulk Excel)'),
          content: SizedBox(
            width: 520,
            child: SingleChildScrollView(
              child: Column(
                mainAxisSize: MainAxisSize.min,
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Row(
                    children: [
                      ChoiceChip(
                        label: const Text('PDF Invoice'),
                        selected: uploadType == 'PDF',
                        onSelected: (_) => setDialogState(() => uploadType = 'PDF'),
                      ),
                      const SizedBox(width: 8),
                      ChoiceChip(
                        label: const Text('Bulk Excel'),
                        selected: uploadType == 'EXCEL',
                        onSelected: (_) => setDialogState(() => uploadType = 'EXCEL'),
                      ),
                      const Spacer(),
                      OutlinedButton.icon(
                        onPressed: () async {
                          final res = await FilePicker.platform.pickFiles(
                            type: FileType.custom,
                            allowedExtensions: uploadType == 'PDF' ? ['pdf'] : ['xlsx', 'csv'],
                            allowMultiple: uploadType == 'PDF',
                            withData: true,
                          );
                          if (res != null && res.files.isNotEmpty) {
                            setDialogState(() => pickedFileNames = res.files.map((f) => f.name).toList());
                            if (uploadType == 'PDF') {
                              try {
                                final b64Files = res.files
                                    .where((f) => f.bytes != null)
                                    .map((f) => base64Encode(f.bytes!))
                                    .toList();
                                final resp = await FirebaseFunctions.instance
                                    .httpsCallable('parseInvoicePdf')
                                    .call({'files': b64Files});
                                final parsed = Map<String, dynamic>.from(resp.data as Map);
                                setDialogState(() {
                                  validationError = null;
                                  if ((parsed['invoiceNumber'] ?? '').toString().isNotEmpty) invNoCtrl.text = parsed['invoiceNumber'].toString();
                                  if ((parsed['invoiceDate'] ?? '').toString().isNotEmpty) dateCtrl.text = parsed['invoiceDate'].toString();
                                  if ((parsed['customerName'] ?? '').toString().isNotEmpty) custCtrl.text = parsed['customerName'].toString();
                                  if ((parsed['customerGstin'] ?? '').toString().isNotEmpty) gstinCtrl.text = parsed['customerGstin'].toString();
                                  if ((parsed['placeOfSupply'] ?? '').toString().isNotEmpty) posCtrl.text = parsed['placeOfSupply'].toString();
                                  if ((parsed['irn'] ?? '').toString().isNotEmpty) irnCtrl.text = parsed['irn'].toString();
                                  if ((parsed['ackNo'] ?? '').toString().isNotEmpty) ackNoCtrl.text = parsed['ackNo'].toString();
                                  if ((parsed['ewayBillNumber'] ?? '').toString().isNotEmpty) ewayCtrl.text = parsed['ewayBillNumber'].toString();
                                  if ((parsed['lrNumber'] ?? '').toString().isNotEmpty) lrCtrl.text = parsed['lrNumber'].toString();
                                  if ((parsed['transporterName'] ?? '').toString().isNotEmpty) transporterCtrl.text = parsed['transporterName'].toString();
                                  if ((parsed['poNumber'] ?? '').toString().isNotEmpty) poNoCtrl.text = parsed['poNumber'].toString();
                                  if ((parsed['totalValue'] ?? '').toString().isNotEmpty) totalCtrl.text = parsed['totalValue'].toString();
                                  final items = parsed['items'] as List?;
                                  parsedItems = items != null
                                      ? items.map((e) => Map<String, dynamic>.from(e as Map)).toList()
                                      : [];
                                  billingAddress = (parsed['billingAddress'] ?? '').toString();
                                  shippingAddress = (parsed['shippingAddress'] ?? '').toString();
                                  ackDate = (parsed['ackDate'] ?? '').toString();
                                  if (parsedItems.isNotEmpty) {
                                    final first = parsedItems.first;
                                    if ((first['description'] ?? '').toString().isNotEmpty) prodCtrl.text = first['description'].toString();
                                    if ((first['hsn'] ?? '').toString().isNotEmpty) hsnCtrl.text = first['hsn'].toString();
                                    if ((first['quantity'] ?? '').toString().isNotEmpty) qtyCtrl.text = first['quantity'].toString();
                                    if ((first['rate'] ?? '').toString().isNotEmpty) rateCtrl.text = first['rate'].toString();
                                    if ((first['gstRate'] ?? '').toString().isNotEmpty) gstCtrl.text = first['gstRate'].toString();
                                  }
                                });
                                // Check if invoice already exists (exact or historical core number like 0523)
                                final invNoCheck = invNoCtrl.text.trim();
                                if (invNoCheck.isNotEmpty) {
                                  final coreMatch = RegExp(r'(\d{3,6})').firstMatch(invNoCheck);
                                  final coreNo = coreMatch != null ? coreMatch.group(1)! : invNoCheck;
                                  final snap = await FirebaseFirestore.instance
                                      .collection('companies')
                                      .doc(widget.companyId)
                                      .collection('tax_invoices')
                                      .where('invoiceNumber', whereIn: [invNoCheck, coreNo])
                                      .get();
                                  if (snap.docs.isNotEmpty) {
                                    final custFirst = custCtrl.text.trim().split(' ').first.toLowerCase();
                                    final matched = snap.docs.firstWhere(
                                      (d) =>
                                          (d.data()['financialYear'] ?? '').toString() == fyCtrl.text.trim() ||
                                          (custFirst.isNotEmpty &&
                                              (d.data()['customerName'] ?? '').toString().toLowerCase().contains(custFirst)),
                                      orElse: () => snap.docs.first,
                                    );
                                    setDialogState(() {
                                      existingInvoiceId = matched.id;
                                      existingInvoiceData = matched.data();
                                      updateExisting = true;
                                    });
                                  }
                                }
                              } catch (e) {
                                setDialogState(() => validationError = 'PDF parse error: $e');
                              }
                            }
                          }
                        },
                        icon: const Icon(Icons.attach_file, size: 16),
                        label: Text(pickedFileNames.isEmpty ? 'Choose File(s)' : '${pickedFileNames.length} file(s) selected'),
                      ),
                    ],
                  ),
                  SwitchListTile(
                    contentPadding: EdgeInsets.zero,
                    title: const Text('Historical Import Mode (No Inventory Deduction)'),
                    value: historicalMode,
                    onChanged: (v) => setDialogState(() => historicalMode = v),
                  ),
                  if (validationError != null)
                    Padding(
                      padding: const EdgeInsets.only(bottom: 8),
                      child: Text(validationError!, style: const TextStyle(color: Colors.red, fontWeight: FontWeight.w600)),
                    ),
                  if (existingInvoiceData != null)
                    Container(
                      margin: const EdgeInsets.only(bottom: 10),
                      padding: const EdgeInsets.all(10),
                      decoration: BoxDecoration(
                        color: Colors.amber.shade50,
                        border: Border.all(color: Colors.amber.shade300),
                        borderRadius: BorderRadius.circular(8),
                      ),
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          Row(
                            children: [
                              const Icon(Icons.info_outline, size: 16, color: Colors.orange),
                              const SizedBox(width: 6),
                              Expanded(
                                child: Text(
                                  'Existing Invoice Detected: ${existingInvoiceData!['invoiceNumber']} (${existingInvoiceData!['customerName'] ?? ''})',
                                  style: const TextStyle(fontWeight: FontWeight.w600, fontSize: 12),
                                ),
                              ),
                            ],
                          ),
                          const SizedBox(height: 6),
                          Row(
                            children: [
                              Expanded(
                                child: Text(
                                  'Existing: No ${existingInvoiceData!['invoiceNumber']} | Total ₹${existingInvoiceData!['totalAmount'] ?? 0} | Paid ₹${existingInvoiceData!['paidAmount'] ?? 0} | Items ${(existingInvoiceData!['items'] as List?)?.length ?? 0}',
                                  style: const TextStyle(fontSize: 11),
                                ),
                              ),
                              const SizedBox(width: 8),
                              Expanded(
                                child: Text(
                                  'Extracted: No ${invNoCtrl.text} | Total ₹${totalCtrl.text} | Items ${parsedItems.length}',
                                  style: const TextStyle(fontSize: 11, fontWeight: FontWeight.w600),
                                ),
                              ),
                            ],
                          ),
                          SwitchListTile(
                            dense: true,
                            contentPadding: EdgeInsets.zero,
                            title: const Text('Update Existing Invoice (Preserve Payments & Reconcile Balance)', style: TextStyle(fontSize: 12)),
                            value: updateExisting,
                            onChanged: (v) => setDialogState(() => updateExisting = v),
                          ),
                        ],
                      ),
                    ),
                  if (parsedItems.isNotEmpty)
                    Container(
                      margin: const EdgeInsets.only(bottom: 10),
                      padding: const EdgeInsets.all(8),
                      decoration: BoxDecoration(
                        color: Colors.grey.shade50,
                        border: Border.all(color: Colors.grey.shade300),
                        borderRadius: BorderRadius.circular(8),
                      ),
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          Row(
                            children: [
                              Text('Item Details (${parsedItems.length} items)', style: const TextStyle(fontWeight: FontWeight.w600, fontSize: 12)),
                              const Spacer(),
                              TextButton.icon(
                                onPressed: () => setDialogState(() {
                                  parsedItems.add({
                                    'description': '',
                                    'hsn': '',
                                    'quantity': 1,
                                    'rate': 0,
                                    'taxableAmount': 0,
                                    'gstRate': 18,
                                    'gstAmount': 0,
                                    'total': 0,
                                  });
                                }),
                                icon: const Icon(Icons.add, size: 14),
                                label: const Text('Add Line Item', style: TextStyle(fontSize: 11)),
                              ),
                            ],
                          ),
                          const SizedBox(height: 4),
                          ...parsedItems.asMap().entries.map((entry) {
                            final idx = entry.key;
                            final it = entry.value;
                            return Padding(
                              padding: const EdgeInsets.symmetric(vertical: 4),
                              child: Row(
                                children: [
                                  Expanded(
                                    flex: 4,
                                    child: TextFormField(
                                      initialValue: (it['description'] ?? '').toString(),
                                      style: const TextStyle(fontSize: 11),
                                      decoration: const InputDecoration(labelText: 'Product / Description', isDense: true),
                                      onChanged: (v) => it['description'] = v,
                                    ),
                                  ),
                                  const SizedBox(width: 6),
                                  Expanded(
                                    flex: 2,
                                    child: TextFormField(
                                      initialValue: (it['hsn'] ?? '').toString(),
                                      style: const TextStyle(fontSize: 11),
                                      decoration: const InputDecoration(labelText: 'HSN', isDense: true),
                                      onChanged: (v) => it['hsn'] = v,
                                    ),
                                  ),
                                  const SizedBox(width: 6),
                                  Expanded(
                                    child: TextFormField(
                                      initialValue: (it['quantity'] ?? 1).toString(),
                                      style: const TextStyle(fontSize: 11),
                                      keyboardType: TextInputType.number,
                                      decoration: const InputDecoration(labelText: 'Qty', isDense: true),
                                      onChanged: (v) {
                                        final q = double.tryParse(v) ?? 0;
                                        final r = ((it['rate'] ?? 0) as num).toDouble();
                                        final g = ((it['gstRate'] ?? 18) as num).toDouble();
                                        it['quantity'] = q;
                                        it['taxableAmount'] = q * r;
                                        it['gstAmount'] = (q * r * g) / 100;
                                        it['total'] = (q * r) + ((q * r * g) / 100);
                                        final sum = parsedItems.fold<double>(0, (s, e) => s + (((e['total'] ?? 0) as num).toDouble()));
                                        setDialogState(() => totalCtrl.text = sum.toStringAsFixed(2));
                                      },
                                    ),
                                  ),
                                  const SizedBox(width: 6),
                                  Expanded(
                                    flex: 2,
                                    child: TextFormField(
                                      initialValue: (it['rate'] ?? 0).toString(),
                                      style: const TextStyle(fontSize: 11),
                                      keyboardType: TextInputType.number,
                                      decoration: const InputDecoration(labelText: 'Rate', isDense: true),
                                      onChanged: (v) {
                                        final r = double.tryParse(v) ?? 0;
                                        final q = ((it['quantity'] ?? 1) as num).toDouble();
                                        final g = ((it['gstRate'] ?? 18) as num).toDouble();
                                        it['rate'] = r;
                                        it['taxableAmount'] = q * r;
                                        it['gstAmount'] = (q * r * g) / 100;
                                        it['total'] = (q * r) + ((q * r * g) / 100);
                                        final sum = parsedItems.fold<double>(0, (s, e) => s + (((e['total'] ?? 0) as num).toDouble()));
                                        setDialogState(() => totalCtrl.text = sum.toStringAsFixed(2));
                                      },
                                    ),
                                  ),
                                  const SizedBox(width: 6),
                                  Expanded(
                                    child: TextFormField(
                                      initialValue: (it['gstRate'] ?? 18).toString(),
                                      style: const TextStyle(fontSize: 11),
                                      keyboardType: TextInputType.number,
                                      decoration: const InputDecoration(labelText: 'GST%', isDense: true),
                                      onChanged: (v) {
                                        final g = double.tryParse(v) ?? 0;
                                        final q = ((it['quantity'] ?? 1) as num).toDouble();
                                        final r = ((it['rate'] ?? 0) as num).toDouble();
                                        it['gstRate'] = g;
                                        it['gstAmount'] = (q * r * g) / 100;
                                        it['total'] = (q * r) + ((q * r * g) / 100);
                                        final sum = parsedItems.fold<double>(0, (s, e) => s + (((e['total'] ?? 0) as num).toDouble()));
                                        setDialogState(() => totalCtrl.text = sum.toStringAsFixed(2));
                                      },
                                    ),
                                  ),
                                  const SizedBox(width: 6),
                                  SizedBox(
                                    width: 72,
                                    child: Text('₹${((it['total'] ?? 0) as num).toStringAsFixed(2)}', style: const TextStyle(fontSize: 11, fontWeight: FontWeight.w600)),
                                  ),
                                  IconButton(
                                    icon: const Icon(Icons.delete_outline, size: 16, color: Colors.red),
                                    onPressed: () => setDialogState(() {
                                      parsedItems.removeAt(idx);
                                      final sum = parsedItems.fold<double>(0, (s, e) => s + (((e['total'] ?? 0) as num).toDouble()));
                                      totalCtrl.text = sum.toStringAsFixed(2);
                                    }),
                                  ),
                                ],
                              ),
                            );
                          }),
                        ],
                      ),
                    ),
                  Row(
                    children: [
                      Expanded(child: TextField(controller: invNoCtrl, decoration: const InputDecoration(labelText: 'Invoice Number *'))),
                      const SizedBox(width: 8),
                      Expanded(child: TextField(controller: fyCtrl, decoration: const InputDecoration(labelText: 'Financial Year *'))),
                      const SizedBox(width: 8),
                      Expanded(child: TextField(controller: dateCtrl, decoration: const InputDecoration(labelText: 'Date (YYYY-MM-DD)'))),
                    ],
                  ),
                  const SizedBox(height: 8),
                  TextField(controller: custCtrl, decoration: const InputDecoration(labelText: 'Customer Name *')),
                  const SizedBox(height: 8),
                  Row(
                    children: [
                      Expanded(flex: 2, child: TextField(controller: prodCtrl, decoration: const InputDecoration(labelText: 'Product / Description'))),
                      const SizedBox(width: 8),
                      Expanded(child: TextField(controller: hsnCtrl, decoration: const InputDecoration(labelText: 'HSN'))),
                    ],
                  ),
                  const SizedBox(height: 8),
                  Row(
                    children: [
                      Expanded(child: TextField(controller: qtyCtrl, keyboardType: TextInputType.number, decoration: const InputDecoration(labelText: 'Qty'))),
                      const SizedBox(width: 8),
                      Expanded(child: TextField(controller: rateCtrl, keyboardType: TextInputType.number, decoration: const InputDecoration(labelText: 'Rate'))),
                      const SizedBox(width: 8),
                      Expanded(child: TextField(controller: gstCtrl, keyboardType: TextInputType.number, decoration: const InputDecoration(labelText: 'GST'))),
                      const SizedBox(width: 8),
                      Expanded(child: TextField(controller: totalCtrl, keyboardType: TextInputType.number, decoration: const InputDecoration(labelText: 'Total *'))),
                    ],
                  ),
                  const SizedBox(height: 8),
                  Row(
                    children: [
                      Expanded(child: TextField(controller: gstinCtrl, decoration: const InputDecoration(labelText: 'Customer GSTIN'))),
                      const SizedBox(width: 8),
                      Expanded(child: TextField(controller: posCtrl, decoration: const InputDecoration(labelText: 'Place of Supply'))),
                    ],
                  ),
                  const SizedBox(height: 8),
                  Row(
                    children: [
                      Expanded(child: TextField(controller: irnCtrl, decoration: const InputDecoration(labelText: 'IRN'))),
                      const SizedBox(width: 8),
                      Expanded(child: TextField(controller: ackNoCtrl, decoration: const InputDecoration(labelText: 'Ack No'))),
                    ],
                  ),
                  const SizedBox(height: 8),
                  Row(
                    children: [
                      Expanded(child: TextField(controller: ewayCtrl, decoration: const InputDecoration(labelText: 'E-Way Bill No'))),
                      const SizedBox(width: 8),
                      Expanded(child: TextField(controller: lrCtrl, decoration: const InputDecoration(labelText: 'LR / Consignment No'))),
                    ],
                  ),
                  const SizedBox(height: 8),
                  Row(
                    children: [
                      Expanded(child: TextField(controller: transporterCtrl, decoration: const InputDecoration(labelText: 'Transporter'))),
                      const SizedBox(width: 8),
                      Expanded(child: TextField(controller: poNoCtrl, decoration: const InputDecoration(labelText: 'PO Number'))),
                    ],
                  ),
                ],
              ),
            ),
          ),
          actions: [
            TextButton(onPressed: saving ? null : () => Navigator.of(ctx).pop(), child: const Text('Cancel')),
            ElevatedButton(
              onPressed: saving
                  ? null
                  : () async {
                      final invNo = invNoCtrl.text.trim();
                      final fy = fyCtrl.text.trim();
                      final cust = custCtrl.text.trim();
                      if (invNo.isEmpty || fy.isEmpty || cust.isEmpty) {
                        setDialogState(() => validationError = 'Invoice Number, Financial Year, and Customer Name are required.');
                        return;
                      }
                      setDialogState(() {
                        saving = true;
                        validationError = null;
                      });
                      try {
                        final db = FirebaseFirestore.instance;
                        final companyRef = db.collection('companies').doc(widget.companyId);
                        final qty = double.tryParse(qtyCtrl.text.trim()) ?? 1.0;
                        final rate = double.tryParse(rateCtrl.text.trim()) ?? 0.0;
                        final gst = double.tryParse(gstCtrl.text.trim()) ?? 0.0;
                        final taxable = qty * rate;
                        final grandTotal = double.tryParse(totalCtrl.text.trim()) ?? (taxable + gst);

                        final mappedItems = parsedItems.isNotEmpty
                            ? parsedItems.map((it) => {
                                  'productName': (it['description'] ?? '').toString(),
                                  'hsnCode': (it['hsn'] ?? '').toString(),
                                  'quantity': (it['quantity'] as num?)?.toDouble() ?? 1.0,
                                  'unitPrice': (it['rate'] as num?)?.toDouble() ?? 0.0,
                                  'taxableValue': (it['taxableAmount'] as num?)?.toDouble() ?? 0.0,
                                  'gstRate': (it['gstRate'] as num?)?.toDouble() ?? 18.0,
                                  'gstAmount': (it['gstAmount'] as num?)?.toDouble() ?? 0.0,
                                  'totalAmount': (it['total'] as num?)?.toDouble() ?? 0.0,
                                  'trackInventory': !historicalMode,
                                }).toList()
                            : [
                                {
                                  'productName': prodCtrl.text.trim(),
                                  'hsnCode': hsnCtrl.text.trim(),
                                  'quantity': qty,
                                  'unitPrice': rate,
                                  'taxableValue': taxable,
                                  'gstAmount': gst,
                                  'totalAmount': grandTotal,
                                  'trackInventory': !historicalMode,
                                }
                              ];

                        if (existingInvoiceId != null && updateExisting) {
                          final prevPaid = ((existingInvoiceData?['paidAmount'] ?? 0) as num).toDouble();
                          final newBalance = (grandTotal - prevPaid) < 0 ? 0.0 : (grandTotal - prevPaid);
                          final prevFiles = List<String>.from((existingInvoiceData?['uploadedFileNames'] as List?) ?? []);
                          final mergedFiles = {...prevFiles, ...pickedFileNames}.toList();
                          await companyRef.collection('tax_invoices').doc(existingInvoiceId).update({
                            'invoiceNumber': invNo,
                            'financialYear': fy,
                            'invoiceDate': dateCtrl.text.trim(),
                            'customerName': cust,
                            'billToName': cust,
                            'billToGstin': gstinCtrl.text.trim(),
                            if (billingAddress.isNotEmpty) 'billToAddress': billingAddress,
                            if (shippingAddress.isNotEmpty) 'shipToAddress': shippingAddress,
                            'placeOfSupply': posCtrl.text.trim(),
                            'irn': irnCtrl.text.trim(),
                            'ackNo': ackNoCtrl.text.trim(),
                            if (ackDate.isNotEmpty) 'ackDate': ackDate,
                            'ewayBillNumber': ewayCtrl.text.trim(),
                            'poNumber': poNoCtrl.text.trim(),
                            'transportDetails': {
                              'lrNumber': lrCtrl.text.trim(),
                              'transporterName': transporterCtrl.text.trim(),
                            },
                            'uploadedFileNames': mergedFiles,
                            'items': mappedItems,
                            'totalAmount': grandTotal,
                            'balanceAmount': newBalance,
                            'updatedAt': FieldValue.serverTimestamp(),
                          });
                          if (ctx.mounted) Navigator.of(ctx).pop();
                          return;
                        }

                        final lockId = '${fy}_${invNo.replaceAll('/', '_')}';
                        final lockSnap = await companyRef.collection('invoice_number_locks').doc(lockId).get();
                        if (lockSnap.exists) {
                          setDialogState(() {
                            saving = false;
                            validationError = 'Duplicate invoice detected: $invNo ($fy) already exists.';
                          });
                          return;
                        }

                        final invRef = companyRef.collection('tax_invoices').doc();
                        final batch = db.batch();
                        final now = FieldValue.serverTimestamp();

                        batch.set(invRef, {
                          'id': invRef.id,
                          'companyId': widget.companyId,
                          'invoiceType': 'DOMESTIC',
                          'status': 'FINAL',
                          'invoiceNumber': invNo,
                          'financialYear': fy,
                          'invoiceDate': dateCtrl.text.trim(),
                          'customerName': cust,
                          'billToName': cust,
                          'billToGstin': gstinCtrl.text.trim(),
                          if (billingAddress.isNotEmpty) 'billToAddress': billingAddress,
                          if (shippingAddress.isNotEmpty) 'shipToAddress': shippingAddress,
                          'placeOfSupply': posCtrl.text.trim(),
                          'irn': irnCtrl.text.trim(),
                          'ackNo': ackNoCtrl.text.trim(),
                          if (ackDate.isNotEmpty) 'ackDate': ackDate,
                          'ewayBillNumber': ewayCtrl.text.trim(),
                          'poNumber': poNoCtrl.text.trim(),
                          'transportDetails': {
                            'lrNumber': lrCtrl.text.trim(),
                            'transporterName': transporterCtrl.text.trim(),
                          },
                          'uploadedFileNames': pickedFileNames,
                          'items': mappedItems,
                          'totals': {'totalTaxable': taxable, 'totalGst': gst, 'grandTotal': grandTotal},
                          'paymentStatus': 'UNPAID',
                          'amountReceived': 0.0,
                          'amountOutstanding': grandTotal,
                          'inventoryPosted': false,
                          'isHistoricalImport': historicalMode,
                          'uploadSource': uploadType,
                          'isActive': true,
                          'isDeleted': false,
                          'createdAt': now,
                          'createdBy': widget.userUid,
                        });

                        batch.set(companyRef.collection('invoice_number_locks').doc(lockId), {
                          'invoiceNumber': invNo,
                          'financialYear': fy,
                          'invoiceId': invRef.id,
                          'isHistoricalImport': historicalMode,
                          'isActive': true,
                          'isDeleted': false,
                          'createdAt': now,
                          'createdBy': widget.userUid,
                        });

                        batch.set(companyRef.collection('outstanding_ledger').doc(invRef.id), {
                          'invoiceId': invRef.id,
                          'customerName': cust,
                          'invoiceNumber': invNo,
                          'financialYear': fy,
                          'invoiceDate': dateCtrl.text.trim(),
                          'invoiceType': 'DOMESTIC',
                          'currency': 'INR',
                          'exchangeRate': 1.0,
                          'totalAmount': grandTotal,
                          'amountReceived': 0.0,
                          'amountOutstanding': grandTotal,
                          'baseTotalAmount': grandTotal,
                          'baseAmountReceived': 0.0,
                          'baseAmountOutstanding': grandTotal,
                          'status': 'UNPAID',
                          'isHistoricalImport': historicalMode,
                          'createdAt': now,
                          'createdBy': widget.userUid,
                        });

                        batch.set(companyRef.collection('outstanding').doc(invRef.id), {
                          'invoiceId': invRef.id,
                          'invoiceNumber': invNo,
                          'financialYear': fy,
                          'invoiceType': 'DOMESTIC',
                          'customerName': cust,
                          'currency': 'INR',
                          'totalAmount': grandTotal,
                          'paidAmount': 0.0,
                          'outstandingAmount': grandTotal,
                          'status': 'UNPAID',
                          'isHistoricalImport': historicalMode,
                        });

                        await batch.commit();
                        if (ctx.mounted) Navigator.of(ctx).pop();
                        if (mounted) {
                          ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text('Uploaded invoice $invNo ($fy)')));
                        }
                      } catch (e) {
                        setDialogState(() {
                          saving = false;
                          validationError = 'Upload failed: $e';
                        });
                      }
                    },
              child: Text(saving ? 'Saving...' : 'Confirm & Save'),
            ),
          ],
        ),
      ),
    );
  }

  void _showCreateOptions(BuildContext context) {
    showModalBottomSheet(
      context: context,
      backgroundColor: Colors.transparent,
      builder: (context) {
        return Container(
          decoration: const BoxDecoration(
            color: Colors.white,
            borderRadius: BorderRadius.vertical(top: Radius.circular(20)),
          ),
          padding: const EdgeInsets.all(24),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              const Text(
                'Create New Invoice',
                style: TextStyle(fontSize: 20, fontWeight: FontWeight.w900, color: zText),
              ),
              const SizedBox(height: 8),
              const Text(
                'Select the type of invoice you want to generate.',
                style: TextStyle(fontSize: 14, color: zMuted, fontWeight: FontWeight.w500),
              ),
              const SizedBox(height: 24),
              _CreateOptionCard(
                title: 'Tax Invoice',
                subtitle: 'Standard invoice for domestic sales with GST/VAT.',
                icon: Icons.receipt_long_outlined,
                color: zBlue,
                bgColor: zBlueSoft,
                onTap: () {
                  Navigator.pop(context);
                  widget.onSelectTax();
                },
              ),
              const SizedBox(height: 12),
              _CreateOptionCard(
                title: 'Export Invoice',
                subtitle: 'Specialized invoice for international shipping & customs.',
                icon: Icons.public_outlined,
                color: zPurple,
                bgColor: zPurpleSoft,
                onTap: () {
                  Navigator.pop(context);
                  widget.onSelectExport();
                },
              ),
              const SizedBox(height: 12),
            ],
          ),
        );
      },
    );
  }

  void _handleInvoiceAction(String action, ExportInvoiceModel invoice) {
    if (action == 'payment') {
      Navigator.push(
        context,
        MaterialPageRoute(
          builder: (_) => RecordPaymentScreen(
            companyId: widget.companyId,
            userUid: widget.userUid,
            customerName: invoice.buyer.name,
            prefillInvoiceId: invoice.id,
          ),
        ),
      );
    } else if (action == 'view') {
      Navigator.push(
        context,
        MaterialPageRoute(
          builder: (_) => ExportInvoiceDocumentView(invoice: invoice),
        ),
      );
    } else if (action == 'edit') {
      Navigator.push(
        context,
        MaterialPageRoute(
          builder: (_) => ExportInvoiceScreen(
            companyId: widget.companyId,
            userUid: widget.userUid,
            invoiceId: invoice.id,
            onBack: () {
              if (mounted) Navigator.pop(context);
            },
          ),
        ),
      );
    } else if (action == 'cancel') {
      _confirmCancel(invoice.id);
    }
  }

  void _confirmCancel(String docId) {
    showDialog(
      context: context,
      barrierDismissible: false,
      builder: (ctx) {
        bool isLoading = false;
        String errorMsg = '';
        bool obscurePwd = true;
        final pwdController = TextEditingController();

        return StatefulBuilder(
          builder: (context, setState) {
            return Dialog(
              shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(16)),
              elevation: 0,
              backgroundColor: Colors.transparent,
              child: Container(
                padding: const EdgeInsets.all(24),
                decoration: BoxDecoration(
                  color: Colors.white,
                  shape: BoxShape.rectangle,
                  borderRadius: BorderRadius.circular(16),
                  boxShadow: const [BoxShadow(color: Colors.black12, blurRadius: 20, offset: Offset(0, 10))],
                ),
                child: Column(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    Container(
                      padding: const EdgeInsets.all(16),
                      decoration: BoxDecoration(color: Colors.red.shade50, shape: BoxShape.circle),
                      child: Icon(Icons.cancel_outlined, color: Colors.red.shade600, size: 36),
                    ),
                    const SizedBox(height: 20),
                    const Text('Confirm Cancellation', style: TextStyle(fontSize: 20, fontWeight: FontWeight.w800, color: zText)),
                    const SizedBox(height: 12),
                    const Text(
                      'This will cancel the invoice and clear outstanding ledgers. Please enter your password to confirm.',
                      textAlign: TextAlign.center,
                      style: TextStyle(fontSize: 14, color: zMuted, height: 1.4),
                    ),
                    const SizedBox(height: 20),

                    // Secure Password Field
                    TextField(
                      controller: pwdController,
                      obscureText: obscurePwd,
                      enabled: !isLoading,
                      decoration: InputDecoration(
                        hintText: 'Account Password',
                        prefixIcon: const Icon(Icons.lock_outline, size: 18, color: zMuted),
                        suffixIcon: IconButton(
                          icon: Icon(obscurePwd ? Icons.visibility_off : Icons.visibility, size: 18, color: zMuted),
                          onPressed: () => setState(() => obscurePwd = !obscurePwd),
                        ),
                        isDense: true,
                        filled: true,
                        fillColor: const Color(0xFFF9FAFB),
                        contentPadding: const EdgeInsets.symmetric(horizontal: 12, vertical: 14),
                        border: OutlineInputBorder(borderRadius: BorderRadius.circular(8), borderSide: BorderSide(color: Colors.grey.shade300)),
                        enabledBorder: OutlineInputBorder(borderRadius: BorderRadius.circular(8), borderSide: BorderSide(color: Colors.grey.shade300)),
                        focusedBorder: OutlineInputBorder(borderRadius: BorderRadius.circular(8), borderSide: const BorderSide(color: Colors.red, width: 1.5)),
                      ),
                    ),

                    if (errorMsg.isNotEmpty) ...[
                      const SizedBox(height: 12),
                      Container(
                        padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 8),
                        decoration: BoxDecoration(color: Colors.red.shade50, borderRadius: BorderRadius.circular(6)),
                        child: Row(
                          children: [
                            Icon(Icons.error_outline, size: 16, color: Colors.red.shade700),
                            const SizedBox(width: 8),
                            Expanded(child: Text(errorMsg, style: TextStyle(color: Colors.red.shade700, fontSize: 12, fontWeight: FontWeight.w600))),
                          ],
                        ),
                      ),
                    ],

                    const SizedBox(height: 24),
                    Row(
                      children: [
                        Expanded(
                          child: OutlinedButton(
                            style: OutlinedButton.styleFrom(
                              padding: const EdgeInsets.symmetric(vertical: 14),
                              shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(8)),
                              side: BorderSide(color: Colors.grey.shade300),
                            ),
                            onPressed: isLoading ? null : () => Navigator.pop(ctx),
                            child: const Text('Close', style: TextStyle(color: zText, fontWeight: FontWeight.w600)),
                          ),
                        ),
                        const SizedBox(width: 12),
                        Expanded(
                          child: ElevatedButton(
                            style: ElevatedButton.styleFrom(
                              backgroundColor: Colors.red.shade600,
                              foregroundColor: Colors.white,
                              elevation: 0,
                              padding: const EdgeInsets.symmetric(vertical: 14),
                              shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(8)),
                            ),
                            onPressed: isLoading ? null : () async {
                              final pwd = pwdController.text.trim();
                              if (pwd.isEmpty) {
                                setState(() => errorMsg = 'Please enter your password.');
                                return;
                              }

                              setState(() {
                                isLoading = true;
                                errorMsg = '';
                              });

                              try {
                                final user = FirebaseAuth.instance.currentUser;
                                if (user == null || user.email == null) {
                                  throw FirebaseAuthException(code: 'user-not-found', message: 'No active user found.');
                                }

                                // 🔥 RE-AUTHENTICATE USER
                                final credential = EmailAuthProvider.credential(
                                  email: user.email!,
                                  password: pwd,
                                );
                                await user.reauthenticateWithCredential(credential);

                                // If success, close dialog and cancel invoice
                                if (context.mounted) {
                                  Navigator.pop(ctx);
                                  _cancelInvoice(docId);
                                }
                              } on FirebaseAuthException catch (e) {
                                setState(() {
                                  isLoading = false;
                                  if (e.code == 'wrong-password' || e.code == 'invalid-credential') {
                                    errorMsg = 'Incorrect password. Action denied.';
                                  } else {
                                    errorMsg = e.message ?? 'Authentication failed.';
                                  }
                                });
                              } catch (e) {
                                setState(() {
                                  isLoading = false;
                                  errorMsg = 'An unexpected error occurred.';
                                });
                              }
                            },
                            child: isLoading
                                ? const SizedBox(height: 18, width: 18, child: CircularProgressIndicator(color: Colors.white, strokeWidth: 2))
                                : const Text('Confirm', style: TextStyle(fontWeight: FontWeight.w700)),
                          ),
                        ),
                      ],
                    ),
                  ],
                ),
              ),
            );
          },
        );
      },
    );
  }

  Future<void> _cancelInvoice(String docId) async {
    try {
      final db = FirebaseFirestore.instance;
      final batch = db.batch();

      // 1. UPDATE: Change invoice status to CANCELLED (Keeps document for compliance)
      final invoiceRef = db.collection('companies').doc(widget.companyId).collection('export_invoices').doc(docId);
      batch.update(invoiceRef, {
        'status': 'CANCELLED',
        'updatedAt': FieldValue.serverTimestamp(),
      });

      // 2. HARD DELETE: Remove the associated outstanding ledger document to clear accounts
      final outstandingRef = db.collection('companies').doc(widget.companyId).collection('outstanding').doc(docId);
      batch.delete(outstandingRef);

      // 3. ACTIVITY LOG: Create an immutable audit log entry
      final logRef = db.collection('companies').doc(widget.companyId).collection('invoice_activity_logs').doc();
      batch.set(logRef, {
        'invoiceId': docId,
        'action': 'CANCELLED',
        'timestamp': FieldValue.serverTimestamp(),
        'uid': widget.userUid,
      });

      // 4. COMMIT ATOMIC TRANSACTION
      await batch.commit();

      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          const SnackBar(content: Text('Invoice cancelled successfully'), backgroundColor: Colors.green),
        );
      }
    } catch (e) {
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(content: Text('Failed to cancel invoice: $e'), backgroundColor: Colors.red),
        );
      }
    }
  }

  @override
  Widget build(BuildContext context) {
    final exportInvoicesRef = FirebaseFirestore.instance
        .collection('companies')
        .doc(widget.companyId)
        .collection('export_invoices');

    return Scaffold(
      backgroundColor: zCanvasBg,
      appBar: AppBar(
        elevation: 0,
        toolbarHeight: 6,
        backgroundColor: zCanvasBg,
        automaticallyImplyLeading: false,
      ),
      floatingActionButton: Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          FloatingActionButton.extended(
            heroTag: 'upload_invoice_fab',
            backgroundColor: Colors.white,
            foregroundColor: zBlue,
            elevation: 3,
            icon: const Icon(Icons.upload_file),
            label: const Text('Upload Invoice', style: TextStyle(fontWeight: FontWeight.w800)),
            onPressed: () => _showUploadInvoiceDialog(context),
          ),
          const SizedBox(width: 12),
          FloatingActionButton.extended(
            heroTag: 'new_invoice_fab',
            backgroundColor: zBlue,
            foregroundColor: Colors.white,
            elevation: 4,
            icon: const Icon(Icons.add),
            label: const Text('New Invoice', style: TextStyle(fontWeight: FontWeight.w800)),
            onPressed: () => _showCreateOptions(context),
          ),
        ],
      ),
      body: Column(
        children: [
          Padding(
            padding: const EdgeInsets.fromLTRB(16, 8, 16, 4),
            child: Row(
              children: [
                ChoiceChip(
                  label: const Text('Tax Invoices'),
                  selected: _invoiceTab == 'tax',
                  onSelected: (_) => setState(() {
                    _invoiceTab = 'tax';
                    _currentPage = 0;
                  }),
                ),
                const SizedBox(width: 8),
                ChoiceChip(
                  label: const Text('Export Invoices'),
                  selected: _invoiceTab == 'export',
                  onSelected: (_) => setState(() {
                    _invoiceTab = 'export';
                    _currentPage = 0;
                  }),
                ),
              ],
            ),
          ),
          Expanded(
            child: _invoiceTab == 'tax'
                ? _buildTaxInvoicesBody()
                : StreamBuilder<QuerySnapshot<Map<String, dynamic>>>(
        stream: exportInvoicesRef
            .orderBy('createdAt', descending: true)
            .limit(100)
            .snapshots(),
        builder: (context, snapshot) {
          if (snapshot.hasError) {
            return Center(child: Text('Error: ${snapshot.error}', style: const TextStyle(color: Colors.red)));
          }

          if (snapshot.connectionState == ConnectionState.waiting) {
            return const _SkeletonListLoader();
          }

          if (!snapshot.hasData || snapshot.data == null) {
            return const _EmptyInvoiceState(hasSearch: false);
          }

          final allDocs = snapshot.data!.docs;
          final query = _searchQuery.trim().toLowerCase();

          // Parse to Models
          List<ExportInvoiceModel> invoices = [];
          for (var doc in allDocs) {
            try {
              final data = doc.data();
              if (data.isEmpty) continue;

              invoices.add(ExportInvoiceModel.fromMap(data, doc.id));
            } catch (e) {
              debugPrint('Parse error: $e');
            }
          }

          // Apply Search & Filters
          var filteredInvoices = invoices.where((inv) {
            final invNum = inv.invoiceNumber.toLowerCase();
            final buyerName = inv.buyer.name.toLowerCase();
            final docStatus = inv.status.toLowerCase();

            final matchesSearch = query.isEmpty || invNum.contains(query) || buyerName.contains(query);
            final matchesStatus = _statusFilter == 'all' || docStatus == _statusFilter.toLowerCase();

            return matchesSearch && matchesStatus;
          }).toList();

          // Apply Sorting
          if (_sortOption == 'amount_desc') {
            filteredInvoices.sort((a, b) => b.totals.grandTotal.compareTo(a.totals.grandTotal));
          } else if (_sortOption == 'customer_asc') {
            filteredInvoices.sort((a, b) => a.buyer.name.toLowerCase().compareTo(b.buyer.name.toLowerCase()));
          } else {
            filteredInvoices.sort((a, b) => b.createdAt.compareTo(a.createdAt));
          }

          // Quick Stats
          final totalCount = filteredInvoices.length;
          final draftCount = filteredInvoices.where((inv) => inv.status.toLowerCase() == 'draft').length;
          final finalCount = filteredInvoices.where((inv) => inv.status.toLowerCase() == 'submitted').length;

          return Column(
            children: [
              // HEADER & FILTERS
              Padding(
                padding: const EdgeInsets.fromLTRB(16, 6, 16, 8),
                child: Row(
                  children: [
                    Expanded(
                      flex: 4,
                      child: SizedBox(
                        height: 38,
                        child: TextField(
                          controller: _searchController,
                          onChanged: (value) => setState(() => _searchQuery = value),
                          decoration: InputDecoration(
                            hintText: 'Search by Invoice No or Customer',
                            prefixIcon: const Icon(Icons.search, size: 18, color: zMuted),
                            suffixIcon: _searchQuery.isEmpty ? null : IconButton(
                              icon: const Icon(Icons.close, size: 17),
                              onPressed: () {
                                _searchController.clear();
                                setState(() => _searchQuery = '');
                              },
                            ),
                            isDense: true,
                            filled: true,
                            fillColor: Colors.white,
                            contentPadding: const EdgeInsets.symmetric(horizontal: 10, vertical: 8),
                            border: OutlineInputBorder(
                                borderRadius: BorderRadius.circular(8),
                                borderSide: BorderSide(color: Colors.grey.shade300)
                            ),
                            enabledBorder: OutlineInputBorder(
                                borderRadius: BorderRadius.circular(8),
                                borderSide: BorderSide(color: Colors.grey.shade300)
                            ),
                            focusedBorder: OutlineInputBorder(
                                borderRadius: BorderRadius.circular(8),
                                borderSide: const BorderSide(color: zBlue, width: 1.5)
                            ),
                          ),
                        ),
                      ),
                    ),
                    const SizedBox(width: 8),
                    _FilterDropdown(
                      value: _statusFilter,
                      onChanged: (val) => setState(() => _statusFilter = val!),
                    ),
                    const SizedBox(width: 8),
                    Container(
                      height: 38,
                      decoration: BoxDecoration(
                        color: Colors.white,
                        border: Border.all(color: Colors.grey.shade300),
                        borderRadius: BorderRadius.circular(8),
                      ),
                      child: PopupMenuButton<String>(
                        icon: const Icon(Icons.sort, size: 18, color: zText),
                        tooltip: 'Sort Invoices',
                        offset: const Offset(0, 40),
                        shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(8)),
                        onSelected: (val) => setState(() => _sortOption = val),
                        itemBuilder: (_) => [
                          PopupMenuItem(value: 'date_desc', child: Text('Date (Latest First)', style: TextStyle(fontSize: 13, fontWeight: _sortOption == 'date_desc' ? FontWeight.bold : FontWeight.normal))),
                          PopupMenuItem(value: 'amount_desc', child: Text('Amount (High to Low)', style: TextStyle(fontSize: 13, fontWeight: _sortOption == 'amount_desc' ? FontWeight.bold : FontWeight.normal))),
                          PopupMenuItem(value: 'customer_asc', child: Text('Customer (A-Z)', style: TextStyle(fontSize: 13, fontWeight: _sortOption == 'customer_asc' ? FontWeight.bold : FontWeight.normal))),
                        ],
                      ),
                    ),
                  ],
                ),
              ),

              // QUICK STATS
              Padding(
                padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 4),
                child: Row(
                  children: [
                    _MiniStatText(label: 'Total', value: totalCount.toString()),
                    const SizedBox(width: 12),
                    _MiniStatText(label: 'Drafts', value: draftCount.toString(), color: zOrange),
                    const SizedBox(width: 12),
                    _MiniStatText(label: 'Finalized', value: finalCount.toString(), color: Colors.green.shade700),
                  ],
                ),
              ),

              // LIST VIEW
              Expanded(
                child: filteredInvoices.isEmpty
                    ? _EmptyInvoiceState(hasSearch: _searchQuery.isNotEmpty || _statusFilter != 'all')
                    : ListView.builder(
                  padding: const EdgeInsets.fromLTRB(16, 8, 16, 90),
                  itemCount: filteredInvoices.length,
                  itemBuilder: (context, index) {
                    final invoice = filteredInvoices[index];
                    return TweenAnimationBuilder<double>(
                      duration: Duration(milliseconds: 300 + (index * 50).clamp(0, 400)),
                      tween: Tween(begin: 0.0, end: 1.0),
                      curve: Curves.easeOutCubic,
                      builder: (context, value, child) {
                        return Transform.translate(
                          offset: Offset(0, 20 * (1 - value)),
                          child: Opacity(opacity: value, child: child),
                        );
                      },
                      child: _InvoiceCard(
                        invoice: invoice,
                        onView: () {
                          if (!mounted) return;
                          _handleInvoiceAction('view', invoice);
                        },
                        onEdit: () {
                          if (!mounted) return;
                          _handleInvoiceAction('edit', invoice);
                        },
                        onRecordPayment: () {
                          if (!mounted) return;
                          _handleInvoiceAction('payment', invoice);
                        },
                        onCancel: () {
                          if (!mounted) return;
                          _confirmCancel(invoice.id);
                        },
                      ),
                    );
                  },
                ),
              ),
            ],
          );
        },
      ),
          ),
        ],
      ),
    );
  }

  Widget _buildTaxInvoicesBody() {
    final taxInvoicesRef = FirebaseFirestore.instance
        .collection('companies')
        .doc(widget.companyId)
        .collection('tax_invoices');

    return StreamBuilder<QuerySnapshot<Map<String, dynamic>>>(
      stream: taxInvoicesRef.orderBy('invoiceDate', descending: true).snapshots(),
      builder: (context, snapshot) {
        if (snapshot.hasError) {
          return Center(child: Text('Error: ${snapshot.error}', style: const TextStyle(color: Colors.red)));
        }
        if (snapshot.connectionState == ConnectionState.waiting) {
          return const _SkeletonListLoader();
        }
        final docs = snapshot.data?.docs ?? [];
        final q = _searchQuery.trim().toLowerCase();

        final filtered = docs.where((d) {
          final data = d.data();
          if (data['isDeleted'] == true) return false;
          final invNo = (data['invoiceNumber'] ?? '').toString().toLowerCase();
          final cust = (data['customerName'] ?? '').toString().toLowerCase();
          final payStatus = (data['paymentStatus'] ?? data['status'] ?? '').toString().toLowerCase();
          final matchesSearch = q.isEmpty || invNo.contains(q) || cust.contains(q);
          final matchesStatus = _statusFilter == 'all' || payStatus == _statusFilter.toLowerCase();
          return matchesSearch && matchesStatus;
        }).toList();

        if (_sortOption == 'amount_desc') {
          filtered.sort((a, b) {
            final ta = ((a.data()['totals'] as Map?)?['grandTotal'] as num?)?.toDouble() ?? 0.0;
            final tb = ((b.data()['totals'] as Map?)?['grandTotal'] as num?)?.toDouble() ?? 0.0;
            return tb.compareTo(ta);
          });
        } else if (_sortOption == 'customer_asc') {
          filtered.sort((a, b) => (a.data()['customerName'] ?? '').toString().toLowerCase().compareTo((b.data()['customerName'] ?? '').toString().toLowerCase()));
        }

        final totalCount = filtered.length;
        final totalPages = totalCount == 0 ? 1 : (totalCount / _pageSize).ceil();
        final safePage = _currentPage.clamp(0, totalPages - 1);
        final startIdx = safePage * _pageSize;
        final endIdx = (startIdx + _pageSize).clamp(0, totalCount);
        final pageItems = filtered.sublist(startIdx, endIdx);

        return Column(
          children: [
            Padding(
              padding: const EdgeInsets.fromLTRB(16, 6, 16, 8),
              child: Row(
                children: [
                  Expanded(
                    flex: 4,
                    child: SizedBox(
                      height: 38,
                      child: TextField(
                        controller: _searchController,
                        onChanged: (v) => setState(() {
                          _searchQuery = v;
                          _currentPage = 0;
                        }),
                        decoration: InputDecoration(
                          hintText: 'Search by Invoice No or Customer',
                          prefixIcon: const Icon(Icons.search, size: 18, color: zMuted),
                          suffixIcon: _searchQuery.isEmpty
                              ? null
                              : IconButton(
                                  icon: const Icon(Icons.close, size: 17),
                                  onPressed: () {
                                    _searchController.clear();
                                    setState(() {
                                      _searchQuery = '';
                                      _currentPage = 0;
                                    });
                                  },
                                ),
                          isDense: true,
                          filled: true,
                          fillColor: Colors.white,
                          contentPadding: const EdgeInsets.symmetric(horizontal: 10, vertical: 8),
                          border: OutlineInputBorder(borderRadius: BorderRadius.circular(8), borderSide: BorderSide(color: Colors.grey.shade300)),
                          enabledBorder: OutlineInputBorder(borderRadius: BorderRadius.circular(8), borderSide: BorderSide(color: Colors.grey.shade300)),
                        ),
                      ),
                    ),
                  ),
                  const SizedBox(width: 12),
                  Text('$totalCount invoices', style: const TextStyle(fontWeight: FontWeight.w600, color: zMuted)),
                ],
              ),
            ),
            Expanded(
              child: pageItems.isEmpty
                  ? _EmptyInvoiceState(hasSearch: q.isNotEmpty)
                  : ListView.separated(
                      padding: const EdgeInsets.fromLTRB(16, 4, 16, 16),
                      itemCount: pageItems.length,
                      separatorBuilder: (_, __) => const SizedBox(height: 8),
                      itemBuilder: (context, idx) {
                        final data = pageItems[idx].data();
                        final invNo = (data['invoiceNumber'] ?? '').toString();
                        final fy = (data['financialYear'] ?? '').toString();
                        final cust = (data['customerName'] ?? '').toString();
                        final dateStr = (data['invoiceDate'] ?? '').toString().split('T').first;
                        final grandTotal = ((data['totals'] as Map?)?['grandTotal'] as num?)?.toDouble() ?? 0.0;
                        final payStatus = (data['paymentStatus'] ?? 'FINAL').toString();

                        return Card(
                          elevation: 0,
                          shape: RoundedRectangleBorder(
                            borderRadius: BorderRadius.circular(10),
                            side: BorderSide(color: Colors.grey.shade200),
                          ),
                          child: ListTile(
                            onTap: () => _showTaxInvoiceDetailDialog(context, pageItems[idx].id, data),
                            title: Text('$invNo • $cust', style: const TextStyle(fontWeight: FontWeight.w700, fontSize: 14)),
                            subtitle: Text('Date: $dateStr  |  FY: $fy  |  Status: $payStatus', style: const TextStyle(fontSize: 12, color: zMuted)),
                            trailing: Text(
                              '₹${grandTotal.toStringAsFixed(2)}',
                              style: const TextStyle(fontWeight: FontWeight.w800, fontSize: 14, color: zText),
                            ),
                          ),
                        );
                      },
                    ),
            ),
            if (totalPages > 1)
              Padding(
                padding: const EdgeInsets.fromLTRB(16, 4, 16, 12),
                child: Row(
                  mainAxisAlignment: MainAxisAlignment.center,
                  children: [
                    IconButton(
                      icon: const Icon(Icons.chevron_left),
                      onPressed: safePage > 0 ? () => setState(() => _currentPage = safePage - 1) : null,
                    ),
                    Text('Page ${safePage + 1} of $totalPages', style: const TextStyle(fontWeight: FontWeight.w600)),
                    IconButton(
                      icon: const Icon(Icons.chevron_right),
                      onPressed: safePage < totalPages - 1 ? () => setState(() => _currentPage = safePage + 1) : null,
                    ),
                  ],
                ),
              ),
          ],
        );
      },
    );
  }

  void _showTaxInvoiceDetailDialog(BuildContext context, String docId, Map<String, dynamic> data) {
    final invNo = (data['invoiceNumber'] ?? '').toString();
    final fy = (data['financialYear'] ?? '').toString();
    final cust = (data['customerName'] ?? '').toString();
    final dateStr = (data['invoiceDate'] ?? '').toString().split('T').first;
    final totals = (data['totals'] as Map?) ?? {};
    final grandTotal = (totals['grandTotal'] as num?)?.toDouble() ?? 0.0;
    final taxable = (totals['totalTaxable'] as num?)?.toDouble() ?? 0.0;
    final gst = (totals['totalGst'] as num?)?.toDouble() ?? 0.0;
    final rec = (data['amountReceived'] as num?)?.toDouble() ?? 0.0;
    final bal = (data['amountOutstanding'] as num?)?.toDouble() ?? 0.0;
    final payStatus = (data['paymentStatus'] ?? '').toString();
    final items = (data['items'] as List?) ?? [];

    showDialog(
      context: context,
      builder: (ctx) => AlertDialog(
        title: Text('Invoice $invNo ($fy)'),
        content: SizedBox(
          width: 480,
          child: SingleChildScrollView(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              mainAxisSize: MainAxisSize.min,
              children: [
                Text('Customer: $cust', style: const TextStyle(fontWeight: FontWeight.w600)),
                const SizedBox(height: 4),
                Text('Date: $dateStr'),
                Text('Payment Status: $payStatus'),
                const Divider(height: 20),
                const Text('Items:', style: TextStyle(fontWeight: FontWeight.w700)),
                const SizedBox(height: 4),
                ...items.map((it) {
                  final m = it as Map;
                  return Text('• ${m['productName'] ?? ''} — ₹${((m['totalAmount'] as num?)?.toDouble() ?? 0.0).toStringAsFixed(2)}');
                }),
                const Divider(height: 20),
                Text('Taxable: ₹${taxable.toStringAsFixed(2)}'),
                Text('GST: ₹${gst.toStringAsFixed(2)}'),
                Text('Grand Total: ₹${grandTotal.toStringAsFixed(2)}', style: const TextStyle(fontWeight: FontWeight.w800)),
                const SizedBox(height: 6),
                Text('Recorded Receipts: ₹${rec.toStringAsFixed(2)}'),
                Text('Outstanding Balance: ₹${bal.toStringAsFixed(2)}'),
              ],
            ),
          ),
        ),
        actions: [
          // Only historical/uploaded invoices are edited here; regular tax
          // invoices keep their full GST breakup and are not rewritten.
          if (data['isHistoricalImport'] == true)
            TextButton.icon(
              onPressed: () {
                Navigator.of(ctx).pop();
                _showEditTaxInvoiceDialog(context, docId, data);
              },
              icon: const Icon(Icons.edit, size: 18),
              label: const Text('Edit Invoice'),
            ),
          TextButton(onPressed: () => Navigator.of(ctx).pop(), child: const Text('Close')),
        ],
      ),
    );
  }

  void _showEditTaxInvoiceDialog(BuildContext context, String docId, Map<String, dynamic> data) {
    final invNo = (data['invoiceNumber'] ?? '').toString();
    final fy = (data['financialYear'] ?? '').toString();
    final custCtrl = TextEditingController(text: (data['customerName'] ?? '').toString());
    final dateCtrl = TextEditingController(text: (data['invoiceDate'] ?? '').toString().split('T').first);
    final locCtrl = TextEditingController(text: (data['billToAddress'] ?? '').toString());
    final contactCtrl = TextEditingController(text: (data['billToContactPerson'] ?? '').toString());
    final mobileCtrl = TextEditingController(text: (data['billToMobile'] ?? '').toString());
    final emailCtrl = TextEditingController(text: (data['billToEmail'] ?? '').toString());

    final rawItems = (data['items'] as List?) ?? [];
    final itemRows = (rawItems.isNotEmpty ? rawItems : [<String, dynamic>{}]).map((raw) {
      final m = Map<String, dynamic>.from(raw as Map);
      return {
        'raw': m,
        'prod': TextEditingController(text: (m['productName'] ?? '').toString()),
        'qty': TextEditingController(text: ((m['quantity'] as num?) ?? 1).toString()),
        'rate': TextEditingController(text: ((m['unitPrice'] as num?) ?? 0).toString()),
        'gst': TextEditingController(text: ((m['gstAmount'] as num?) ?? 0).toString()),
      };
    }).toList();

    final prevGrandTotal = ((data['totals'] as Map?)?['grandTotal'] as num?)?.toDouble() ?? 0.0;
    final totalCtrl = TextEditingController(text: prevGrandTotal.toString());
    final hasMissingPay = data['hasMissingPaymentInfo'] == true;
    final prevOutstanding = (data['amountOutstanding'] as num?)?.toDouble() ?? prevGrandTotal;

    bool saving = false;

    showDialog(
      context: context,
      builder: (ctx) => StatefulBuilder(
        builder: (ctx, setDialogState) => AlertDialog(
          title: Text('Edit Invoice $invNo ($fy)'),
          content: SizedBox(
            width: 540,
            child: SingleChildScrollView(
              child: Column(
                mainAxisSize: MainAxisSize.min,
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  TextField(
                    enabled: false,
                    decoration: const InputDecoration(labelText: 'Invoice Number (Preserved)'),
                    controller: TextEditingController(text: invNo),
                  ),
                  const SizedBox(height: 8),
                  TextField(controller: custCtrl, decoration: const InputDecoration(labelText: 'Customer Name')),
                  const SizedBox(height: 8),
                  Row(
                    children: [
                      Expanded(child: TextField(controller: dateCtrl, decoration: const InputDecoration(labelText: 'Invoice Date (YYYY-MM-DD)'))),
                      const SizedBox(width: 8),
                      Expanded(child: TextField(controller: locCtrl, decoration: const InputDecoration(labelText: 'Location / Address'))),
                    ],
                  ),
                  const SizedBox(height: 8),
                  Row(
                    children: [
                      Expanded(child: TextField(controller: contactCtrl, decoration: const InputDecoration(labelText: 'Contact Person'))),
                      const SizedBox(width: 8),
                      Expanded(child: TextField(controller: mobileCtrl, decoration: const InputDecoration(labelText: 'Mobile'))),
                      const SizedBox(width: 8),
                      Expanded(child: TextField(controller: emailCtrl, decoration: const InputDecoration(labelText: 'Email'))),
                    ],
                  ),
                  const Divider(height: 20),
                  Row(
                    mainAxisAlignment: MainAxisAlignment.spaceBetween,
                    children: [
                      const Text('Line Items', style: TextStyle(fontWeight: FontWeight.w700)),
                      TextButton.icon(
                        onPressed: () {
                          setDialogState(() {
                            itemRows.add({
                              'raw': <String, dynamic>{},
                              'prod': TextEditingController(),
                              'qty': TextEditingController(text: '1'),
                              'rate': TextEditingController(text: '0'),
                              'gst': TextEditingController(text: '0'),
                            });
                          });
                        },
                        icon: const Icon(Icons.add, size: 16),
                        label: const Text('Add Item'),
                      ),
                    ],
                  ),
                  ...itemRows.asMap().entries.map((entry) {
                    final idx = entry.key;
                    final row = entry.value;
                    return Padding(
                      padding: const EdgeInsets.only(bottom: 8),
                      child: Row(
                        children: [
                          Expanded(flex: 3, child: TextField(controller: row['prod'] as TextEditingController, decoration: InputDecoration(labelText: 'Product ${idx + 1}'))),
                          const SizedBox(width: 6),
                          Expanded(child: TextField(controller: row['qty'] as TextEditingController, keyboardType: TextInputType.number, decoration: const InputDecoration(labelText: 'Qty'))),
                          const SizedBox(width: 6),
                          Expanded(child: TextField(controller: row['rate'] as TextEditingController, keyboardType: TextInputType.number, decoration: const InputDecoration(labelText: 'Rate'))),
                          const SizedBox(width: 6),
                          Expanded(child: TextField(controller: row['gst'] as TextEditingController, keyboardType: TextInputType.number, decoration: const InputDecoration(labelText: 'GST'))),
                          if (itemRows.length > 1)
                            IconButton(
                              icon: const Icon(Icons.delete_outline, size: 18, color: Colors.red),
                              onPressed: () => setDialogState(() => itemRows.removeAt(idx)),
                            ),
                        ],
                      ),
                    );
                  }),
                  const SizedBox(height: 8),
                  TextField(controller: totalCtrl, keyboardType: TextInputType.number, decoration: const InputDecoration(labelText: 'Grand Total')),
                ],
              ),
            ),
          ),
          actions: [
            TextButton(onPressed: saving ? null : () => Navigator.of(ctx).pop(), child: const Text('Cancel')),
            ElevatedButton(
              onPressed: saving
                  ? null
                  : () async {
                      setDialogState(() => saving = true);
                      try {
                        double totalTaxable = 0.0;
                        double totalGst = 0.0;
                        final updatedItems = <Map<String, dynamic>>[];
                        for (final row in itemRows) {
                          final m = Map<String, dynamic>.from(row['raw'] as Map<String, dynamic>);
                          final qty = double.tryParse((row['qty'] as TextEditingController).text.trim()) ?? 1.0;
                          final rate = double.tryParse((row['rate'] as TextEditingController).text.trim()) ?? 0.0;
                          final gst = double.tryParse((row['gst'] as TextEditingController).text.trim()) ?? 0.0;
                          final taxable = qty * rate;
                          totalTaxable += taxable;
                          totalGst += gst;
                          m['productName'] = (row['prod'] as TextEditingController).text.trim();
                          m['quantity'] = qty;
                          m['unitPrice'] = rate;
                          m['taxableValue'] = taxable;
                          m['gstAmount'] = gst;
                          m['totalAmount'] = taxable + gst;
                          updatedItems.add(m);
                        }

                        final grandTotal = double.tryParse(totalCtrl.text.trim()) ?? (totalTaxable + totalGst);
                        final rec = (data['amountReceived'] as num?)?.toDouble() ?? 0.0;
                        final totalChanged = (grandTotal - prevGrandTotal).abs() > 0.01;
                        final newBal = totalChanged ? (grandTotal - rec).clamp(0.0, double.infinity) : prevOutstanding;

                        final db = FirebaseFirestore.instance;
                        final companyRef = db.collection('companies').doc(widget.companyId);
                        final batch = db.batch();

                        batch.update(companyRef.collection('tax_invoices').doc(docId), {
                          'customerName': custCtrl.text.trim(),
                          'billToName': custCtrl.text.trim(),
                          'invoiceDate': dateCtrl.text.trim(),
                          'billToAddress': locCtrl.text.trim(),
                          'billToContactPerson': contactCtrl.text.trim(),
                          'billToMobile': mobileCtrl.text.trim(),
                          'billToEmail': emailCtrl.text.trim(),
                          'items': updatedItems,
                          'totals.totalTaxable': totalTaxable,
                          'totals.totalGst': totalGst,
                          'totals.grandTotal': grandTotal,
                          'amountOutstanding': newBal,
                          'recordedBalance': newBal,
                          'hasMissingPaymentInfo': hasMissingPay,
                          'updatedAt': FieldValue.serverTimestamp(),
                          'updatedBy': widget.userUid,
                        });

                        batch.set(companyRef.collection('outstanding_ledger').doc(docId), {
                          'customerName': custCtrl.text.trim(),
                          'invoiceDate': dateCtrl.text.trim(),
                          'totalAmount': grandTotal,
                          'baseTotalAmount': grandTotal,
                          'amountOutstanding': newBal,
                          'baseAmountOutstanding': newBal,
                          'hasMissingPaymentInfo': hasMissingPay,
                          'updatedAt': FieldValue.serverTimestamp(),
                        }, SetOptions(merge: true));

                        batch.set(companyRef.collection('outstanding').doc(docId), {
                          'invoiceId': docId,
                          'invoiceNumber': invNo,
                          'financialYear': fy,
                          'customerName': custCtrl.text.trim(),
                          'totalAmount': grandTotal,
                          'outstandingAmount': newBal,
                          'hasMissingPaymentInfo': hasMissingPay,
                        }, SetOptions(merge: true));

                        // Sync with sales_report_historical if matching record exists
                        final srcSheet = (data['sourceSheet'] ?? '').toString();
                        if (srcSheet.isNotEmpty) {
                          final histSnap = await companyRef
                              .collection('sales_report_historical')
                              .where('invoiceNumber', isEqualTo: invNo)
                              .where('sourceSheet', isEqualTo: srcSheet)
                              .limit(1)
                              .get();
                          if (histSnap.docs.isNotEmpty) {
                            batch.update(histSnap.docs.first.reference, {
                              'customerName': custCtrl.text.trim(),
                              'totalAmount': grandTotal,
                              'recordedBalance': newBal,
                              'productDescription': updatedItems.map((i) => i['productName']).join(', '),
                              'updatedAt': FieldValue.serverTimestamp(),
                            });
                          }
                        }

                        batch.set(companyRef.collection('audit_logs').doc(), {
                          'action': 'UPDATE_HISTORICAL_INVOICE',
                          'module': 'TAX_INVOICE',
                          'invoiceId': docId,
                          'invoiceNumber': invNo,
                          'previousTotal': prevGrandTotal,
                          'newTotal': grandTotal,
                          'userUid': widget.userUid,
                          'companyId': widget.companyId,
                          'timestamp': FieldValue.serverTimestamp(),
                        });

                        await batch.commit();
                        if (ctx.mounted) Navigator.of(ctx).pop();
                        if (mounted) {
                          ScaffoldMessenger.of(context).showSnackBar(
                            SnackBar(content: Text('Invoice $invNo updated')),
                          );
                        }
                      } catch (e) {
                        setDialogState(() => saving = false);
                        if (mounted) {
                          ScaffoldMessenger.of(context).showSnackBar(
                            SnackBar(content: Text('Update failed: $e'), backgroundColor: Colors.red),
                          );
                        }
                      }
                    },
              child: Text(saving ? 'Saving...' : 'Save Changes'),
            ),
          ],
        ),
      ),
    );
  }
}

// ---------------------------------------------------------
// INVOICE CARD (SAAS GRADE)
// ---------------------------------------------------------

class _InvoiceCard extends StatefulWidget {
  final ExportInvoiceModel invoice;
  final VoidCallback onView;
  final VoidCallback onEdit;
  final VoidCallback onRecordPayment;
  final VoidCallback onCancel;

  const _InvoiceCard({
    required this.invoice,
    required this.onView,
    required this.onEdit,
    required this.onRecordPayment,
    required this.onCancel,
  });

  @override
  State<_InvoiceCard> createState() => _InvoiceCardState();
}

class _InvoiceCardState extends State<_InvoiceCard> {
  bool _isHovered = false;

  @override
  Widget build(BuildContext context) {
    final invoice = widget.invoice;
    final isDraft = invoice.status.toLowerCase() == 'draft';
    final isCancelled = invoice.status.toLowerCase() == 'cancelled';

    final displayStatus = isCancelled
        ? 'CANCELLED'
        : isDraft
        ? 'DRAFT'
        : (invoice.paymentStatus.isEmpty
        ? 'UNPAID'
        : invoice.paymentStatus.toUpperCase());

    double safeOutstanding = invoice.amountOutstanding;
    if (safeOutstanding < 0) safeOutstanding = 0;

    double paidPct = 0.0;
    if (invoice.totals.grandTotal > 0) {
      paidPct = (invoice.amountReceived / invoice.totals.grandTotal).clamp(0.0, 1.0);
    }

    Color chipBg;
    Color chipText;
    Color chipBorder;
    if (displayStatus == 'PAID') {
      chipBg = Colors.green.shade50;
      chipText = Colors.green.shade800;
      chipBorder = Colors.green.shade200;
    } else if (displayStatus == 'PARTIALLY PAID') {
      chipBg = Colors.orange.shade50;
      chipText = Colors.orange.shade900;
      chipBorder = Colors.orange.shade200;
    } else if (displayStatus == 'DRAFT') {
      chipBg = Colors.grey.shade100;
      chipText = Colors.grey.shade800;
      chipBorder = Colors.grey.shade300;
    } else if (displayStatus == 'CANCELLED') {
      chipBg = Colors.red.shade50;
      chipText = Colors.red.shade800;
      chipBorder = Colors.red.shade200;
    } else { // UNPAID
      chipBg = Colors.amber.shade50;
      chipText = Colors.amber.shade900;
      chipBorder = Colors.amber.shade300;
    }

    final dateStr = '${DateFormat('dd MMM yyyy').format(invoice.invoiceDate)} • Due ${DateFormat('dd MMM yyyy').format(invoice.dueDate)}';

    return MouseRegion(
      cursor: SystemMouseCursors.click,
      onEnter: (_) => setState(() => _isHovered = true),
      onExit: (_) => setState(() => _isHovered = false),
      child: AnimatedScale(
        scale: _isHovered ? 1.01 : 1.0,
        duration: const Duration(milliseconds: 200),
        curve: Curves.easeOutCubic,
        child: AnimatedContainer(
          duration: const Duration(milliseconds: 200),
          margin: const EdgeInsets.only(bottom: 16),
          decoration: BoxDecoration(
            color: isCancelled ? const Color(0xFFF9FAFB) : Colors.white,
            borderRadius: BorderRadius.circular(12),
            border: Border.all(color: _isHovered ? zBlue.withValues(alpha: 0.4) : Colors.grey.shade200, width: 1),
            boxShadow: [
              BoxShadow(
                  color: Colors.black.withValues(alpha: _isHovered ? 0.06 : 0.02),
                  blurRadius: _isHovered ? 16 : 8,
                  offset: const Offset(0, 4)
              ),
            ],
          ),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              // Top Section: Info & Amounts
              Padding(
                padding: const EdgeInsets.fromLTRB(20, 20, 20, 16),
                child: Row(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Expanded(
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          Row(
                            children: [
                              Text(
                                invoice.invoiceNumber.isEmpty ? 'Pending Number' : invoice.invoiceNumber,
                                style: TextStyle(
                                    fontSize: 14,
                                    fontWeight: FontWeight.w700,
                                    color: zMuted,
                                    decoration: isCancelled ? TextDecoration.lineThrough : null
                                ),
                              ),
                              const SizedBox(width: 12),
                              _InfoChip(label: displayStatus, bgColor: chipBg, textColor: chipText, borderColor: chipBorder),
                            ],
                          ),
                          const SizedBox(height: 8),
                          Text(
                            invoice.buyer.name.isEmpty ? 'Unknown Customer' : invoice.buyer.name,
                            maxLines: 1,
                            overflow: TextOverflow.ellipsis,
                            style: TextStyle(
                                fontSize: 17,
                                color: isCancelled ? zMuted : zText,
                                fontWeight: FontWeight.w800,
                                letterSpacing: 0.2
                            ),
                          ),
                          const SizedBox(height: 6),
                          Row(
                            children: [
                              Icon(Icons.calendar_today_rounded, size: 13, color: zMuted.withValues(alpha: 0.7)),
                              const SizedBox(width: 6),
                              Text(dateStr, style: const TextStyle(fontSize: 13, color: zMuted, fontWeight: FontWeight.w500)),
                            ],
                          ),
                        ],
                      ),
                    ),
                    const SizedBox(width: 24),
                    // Fixed width container for strict vertical alignment
                    SizedBox(
                      width: 160,
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.end,
                        children: [
                          Text(
                            '${invoice.currency} ${_formatCurrency(invoice.totals.grandTotal)}',
                            style: TextStyle(
                                fontSize: 20,
                                fontWeight: FontWeight.w900,
                                color: isCancelled ? zMuted : zText,
                                letterSpacing: -0.5,
                                decoration: isCancelled ? TextDecoration.lineThrough : null
                            ),
                          ),
                          const SizedBox(height: 8),
                          if (!isDraft && !isCancelled) ...[
                            Row(
                              mainAxisAlignment: MainAxisAlignment.spaceBetween,
                              children: [
                                Text(
                                  'Balance:',
                                  style: TextStyle(fontSize: 12, fontWeight: FontWeight.w600, color: zMuted.withValues(alpha: 0.8)),
                                ),
                                Text(
                                  _formatCurrency(safeOutstanding),
                                  style: TextStyle(
                                      fontSize: 13,
                                      fontWeight: FontWeight.w800,
                                      color: safeOutstanding > 0 ? Colors.red.shade600 : zMuted
                                  ),
                                ),
                              ],
                            ),
                            const SizedBox(height: 6),
                            TweenAnimationBuilder<double>(
                                duration: const Duration(milliseconds: 800),
                                curve: Curves.easeOutCubic,
                                tween: Tween(begin: 0.0, end: paidPct),
                                builder: (context, value, child) {
                                  return Column(
                                    crossAxisAlignment: CrossAxisAlignment.end,
                                    children: [
                                      SizedBox(
                                        width: double.infinity,
                                        child: ClipRRect(
                                          borderRadius: BorderRadius.circular(8),
                                          child: LinearProgressIndicator(
                                            value: value,
                                            minHeight: 5,
                                            backgroundColor: Colors.grey.shade100,
                                            valueColor: AlwaysStoppedAnimation<Color>(
                                                value == 1.0 ? Colors.green.shade500 : zBlue.withValues(alpha: 0.8)
                                            ),
                                          ),
                                        ),
                                      ),
                                      const SizedBox(height: 4),
                                      Text(
                                        '${(value * 100).toInt()}% Paid',
                                        style: TextStyle(fontSize: 11, fontWeight: FontWeight.w700, color: zMuted.withValues(alpha: 0.8)),
                                      ),
                                    ],
                                  );
                                }
                            ),
                          ]
                        ],
                      ),
                    ),
                  ],
                ),
              ),

              const Divider(height: 1, color: Color(0xFFF3F4F6)),

              // Bottom Section: Actions
              Container(
                decoration: const BoxDecoration(
                  color: Color(0xFFFAFAFA),
                  borderRadius: BorderRadius.vertical(bottom: Radius.circular(12)),
                ),
                padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 12),
                child: Row(
                  children: [
                    TextButton.icon(
                      onPressed: widget.onView,
                      icon: const Icon(Icons.remove_red_eye_outlined, size: 16),
                      label: const Text('View', style: TextStyle(fontWeight: FontWeight.w600, fontSize: 13)),
                      style: TextButton.styleFrom(
                        foregroundColor: zText,
                        padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 0),
                        minimumSize: const Size(0, 36),
                      ),
                    ),
                    const Spacer(),
                    if (!isDraft && !isCancelled && invoice.paymentStatus.toUpperCase() != 'PAID')
                      FilledButton.icon(
                        onPressed: widget.onRecordPayment,
                        icon: const Icon(Icons.payment, size: 16),
                        label: const Text('Record Payment', style: TextStyle(fontWeight: FontWeight.w700, fontSize: 13)),
                        style: FilledButton.styleFrom(
                          backgroundColor: zBlue,
                          foregroundColor: Colors.white,
                          elevation: 0,
                          minimumSize: const Size(0, 36),
                          padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 0),
                          shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(6)),
                        ),
                      ),

                    // Only show dropdown if it's not cancelled
                    if (!isCancelled) ...[
                      const SizedBox(width: 8),
                      Theme(
                        data: Theme.of(context).copyWith(
                          splashColor: Colors.transparent,
                          highlightColor: Colors.transparent,
                        ),
                        child: PopupMenuButton<String>(
                          icon: const Icon(Icons.more_horiz, color: zMuted, size: 20),
                          tooltip: 'Options',
                          offset: const Offset(0, 40),
                          shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(12)),
                          elevation: 4,
                          onSelected: (val) {
                            if (val == 'edit') widget.onEdit();
                            if (val == 'cancel') widget.onCancel();
                          },
                          itemBuilder: (ctx) => [
                            if (invoice.paymentStatus.toUpperCase() != 'PAID')
                              PopupMenuItem(
                                  value: 'edit',
                                  height: 40,
                                  child: Row(
                                    children: [
                                      Icon(Icons.edit_outlined, size: 18, color: zText.withValues(alpha: 0.8)),
                                      const SizedBox(width: 10),
                                      const Text('Edit Invoice', style: TextStyle(fontWeight: FontWeight.w600, fontSize: 13)),
                                    ],
                                  )
                              ),
                            PopupMenuItem(
                                value: 'cancel',
                                height: 40,
                                child: Row(
                                  children: [
                                    Icon(Icons.cancel_outlined, size: 18, color: Colors.red.shade600),
                                    const SizedBox(width: 10),
                                    Text('Cancel Invoice', style: TextStyle(color: Colors.red.shade700, fontWeight: FontWeight.w600, fontSize: 13)),
                                  ],
                                )
                            ),
                          ],
                        ),
                      ),
                    ]
                  ],
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }
}

// ---------------------------------------------------------
// SUPPORTING WIDGETS
// ---------------------------------------------------------

class _CreateOptionCard extends StatelessWidget {
  final String title;
  final String subtitle;
  final IconData icon;
  final Color color;
  final Color bgColor;
  final VoidCallback onTap;

  const _CreateOptionCard({
    required this.title,
    required this.subtitle,
    required this.icon,
    required this.color,
    required this.bgColor,
    required this.onTap,
  });

  @override
  Widget build(BuildContext context) {
    return InkWell(
      onTap: onTap,
      borderRadius: BorderRadius.circular(12),
      child: Container(
        padding: const EdgeInsets.all(16),
        decoration: BoxDecoration(
          border: Border.all(color: Colors.grey.shade300),
          borderRadius: BorderRadius.circular(12),
          color: Colors.white,
        ),
        child: Row(
          children: [
            Container(
              padding: const EdgeInsets.all(12),
              decoration: BoxDecoration(color: bgColor, borderRadius: BorderRadius.circular(10)),
              child: Icon(icon, color: color, size: 24),
            ),
            const SizedBox(width: 16),
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(title, style: const TextStyle(fontSize: 16, fontWeight: FontWeight.w800, color: zText)),
                  const SizedBox(height: 4),
                  Text(subtitle, style: const TextStyle(fontSize: 12.5, color: zMuted, fontWeight: FontWeight.w500)),
                ],
              ),
            ),
            const Icon(Icons.arrow_forward_ios, size: 16, color: zMuted),
          ],
        ),
      ),
    );
  }
}

class _FilterDropdown extends StatelessWidget {
  final String value;
  final ValueChanged<String?> onChanged;

  const _FilterDropdown({required this.value, required this.onChanged});

  @override
  Widget build(BuildContext context) {
    return Container(
      height: 38,
      padding: const EdgeInsets.symmetric(horizontal: 12),
      decoration: BoxDecoration(
        color: Colors.white,
        border: Border.all(color: Colors.grey.shade300),
        borderRadius: BorderRadius.circular(8),
      ),
      child: Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          const Text('Status: ', style: TextStyle(fontSize: 13, color: zMuted, fontWeight: FontWeight.w600)),
          DropdownButtonHideUnderline(
            child: DropdownButton<String>(
              value: value,
              icon: const Padding(
                padding: EdgeInsets.only(left: 4.0),
                child: Icon(Icons.keyboard_arrow_down, size: 16, color: zText),
              ),
              style: const TextStyle(fontSize: 13, fontWeight: FontWeight.w700, color: zText),
              onChanged: onChanged,
              items: const [
                DropdownMenuItem(value: 'all', child: Text('All')),
                DropdownMenuItem(value: 'draft', child: Text('Drafts')),
                DropdownMenuItem(value: 'submitted', child: Text('Submitted')),
                DropdownMenuItem(value: 'cancelled', child: Text('Cancelled')),
              ],
            ),
          ),
        ],
      ),
    );
  }
}

class _MiniStatText extends StatelessWidget {
  final String label;
  final String value;
  final Color? color;

  const _MiniStatText({required this.label, required this.value, this.color});

  @override
  Widget build(BuildContext context) {
    return Text.rich(
      TextSpan(
        children: [
          TextSpan(text: '$label: ', style: const TextStyle(fontSize: 12, color: zMuted, fontWeight: FontWeight.w600)),
          TextSpan(text: value, style: TextStyle(fontSize: 13, color: color ?? zText, fontWeight: FontWeight.w800)),
        ],
      ),
    );
  }
}

class _InfoChip extends StatelessWidget {
  final String label;
  final Color bgColor;
  final Color textColor;
  final Color borderColor;

  const _InfoChip({required this.label, required this.bgColor, required this.textColor, required this.borderColor});

  @override
  Widget build(BuildContext context) {
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 3),
      decoration: BoxDecoration(
          color: bgColor,
          border: Border.all(color: borderColor, width: 0.5),
          borderRadius: BorderRadius.circular(6)
      ),
      child: Text(label, style: TextStyle(fontSize: 10, fontWeight: FontWeight.w800, color: textColor, letterSpacing: 0.5)),
    );
  }
}

class _EmptyInvoiceState extends StatelessWidget {
  final bool hasSearch;

  const _EmptyInvoiceState({required this.hasSearch});

  @override
  Widget build(BuildContext context) {
    return TweenAnimationBuilder<double>(
      duration: const Duration(milliseconds: 500),
      tween: Tween(begin: 0.0, end: 1.0),
      curve: Curves.easeOut,
      builder: (context, value, child) {
        return Opacity(
          opacity: value,
          child: Transform.translate(
            offset: Offset(0, 10 * (1 - value)),
            child: child,
          ),
        );
      },
      child: Center(
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            Container(
              padding: const EdgeInsets.all(24),
              decoration: BoxDecoration(
                  color: Colors.white,
                  shape: BoxShape.circle,
                  boxShadow: [
                    BoxShadow(color: Colors.black.withValues(alpha: 0.03), blurRadius: 20, offset: const Offset(0, 10))
                  ]
              ),
              child: Icon(
                  hasSearch ? Icons.search_off_rounded : Icons.receipt_long_rounded,
                  size: 48,
                  color: zMuted.withValues(alpha: 0.5)
              ),
            ),
            const SizedBox(height: 24),
            Text(
                hasSearch ? 'No invoices match your search' : 'No invoices yet',
                textAlign: TextAlign.center,
                style: const TextStyle(fontSize: 18, fontWeight: FontWeight.w800, color: zText)
            ),
            const SizedBox(height: 8),
            Text(
              hasSearch ? 'Try adjusting your filters.' : 'Click "New Invoice" to get started',
              style: const TextStyle(color: zMuted, fontSize: 14, fontWeight: FontWeight.w500),
            ),
          ],
        ),
      ),
    );
  }
}

class _SkeletonListLoader extends StatelessWidget {
  const _SkeletonListLoader();

  @override
  Widget build(BuildContext context) {
    return ListView.builder(
      padding: const EdgeInsets.fromLTRB(16, 8, 16, 90),
      itemCount: 4,
      physics: const NeverScrollableScrollPhysics(),
      itemBuilder: (ctx, i) => const _SkeletonCard(),
    );
  }
}

class _SkeletonCard extends StatelessWidget {
  const _SkeletonCard();

  @override
  Widget build(BuildContext context) {
    return TweenAnimationBuilder<double>(
      duration: const Duration(milliseconds: 1000),
      curve: Curves.easeInOutSine,
      tween: Tween(begin: 0.3, end: 0.7),
      builder: (context, opacity, child) {
        return Opacity(
          opacity: opacity,
          child: Container(
            height: 140,
            margin: const EdgeInsets.only(bottom: 12),
            decoration: BoxDecoration(
              color: Colors.white,
              borderRadius: BorderRadius.circular(12),
              border: Border.all(color: Colors.grey.shade200),
            ),
            child: Padding(
              padding: const EdgeInsets.all(20),
              child: Row(
                children: [
                  Expanded(
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Container(height: 14, width: 100, color: Colors.grey.shade200),
                        const SizedBox(height: 12),
                        Container(height: 18, width: 180, color: Colors.grey.shade200),
                        const SizedBox(height: 12),
                        Container(height: 12, width: 140, color: Colors.grey.shade200),
                      ],
                    ),
                  ),
                  Column(
                    crossAxisAlignment: CrossAxisAlignment.end,
                    children: [
                      Container(height: 20, width: 90, color: Colors.grey.shade200),
                      const SizedBox(height: 16),
                      Container(height: 8, width: 120, color: Colors.grey.shade200),
                      const SizedBox(height: 8),
                      Container(height: 12, width: 80, color: Colors.grey.shade200),
                    ],
                  )
                ],
              ),
            ),
          ),
        );
      },
    );
  }
}
