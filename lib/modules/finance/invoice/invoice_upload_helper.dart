/// Helpers for the Upload Invoice dialog. They hold no Firestore or UI code so
/// the matching and balance rules can be tested on their own.
library;

double _num(dynamic value) => value is num ? value.toDouble() : double.tryParse('${value ?? ''}') ?? 0.0;

double _round(double value) => double.parse(value.toStringAsFixed(2));

/// Serial part of an invoice number, such as 0042 in INV/0042/2025-26. Excel
/// imports often store only this part. Returns null when it is not clear.
String? invoiceSerial(String invoiceNumber) {
  final withoutYear = invoiceNumber.replaceAll(RegExp(r'(?<!\d)(?:20)?\d{2}-\d{2}(?!\d)'), ' ');
  final serials = RegExp(r'(?<!\d)\d{3,6}(?!\d)').allMatches(withoutYear).toList();
  return serials.length == 1 ? serials.single.group(0) : null;
}

/// True when a saved invoice is the same invoice as the one being uploaded.
///
/// A full number match needs the same financial year. A match on the serial
/// alone also needs the customer name to start with the same word.
bool isSameInvoice(
  Map<String, dynamic> saved, {
  required String invoiceNumber,
  required String financialYear,
  required String customerName,
}) {
  if (saved['isDeleted'] == true || saved['isCancelled'] == true) return false;
  if ((saved['financialYear'] ?? '').toString().trim() != financialYear) return false;

  final savedNumber = (saved['invoiceNumber'] ?? '').toString().trim();
  if (savedNumber == invoiceNumber) return true;
  if (savedNumber != invoiceSerial(invoiceNumber)) return false;

  String firstWord(dynamic name) => (name ?? '').toString().trim().toLowerCase().split(RegExp(r'\s+')).first;
  final customer = firstWord(customerName);
  return customer.isNotEmpty && firstWord(saved['customerName']) == customer;
}

/// Only imported or uploaded invoices take their items and amounts from the
/// PDF. Invoices created in the app keep theirs, with any stock movements.
bool canReplaceUploadItems(Map<String, dynamic> saved) =>
    saved['inventoryPosted'] != true && (saved['isHistoricalImport'] == true || saved['uploadSource'] != null);

/// Recalculates an item's amounts after its quantity, rate or GST changes.
void recalculateUploadItem(Map<String, dynamic> item) {
  final taxable = _round(_num(item['quantity']) * _num(item['rate']));
  final gst = _round(taxable * _num(item['gstRate']) / 100);
  item['taxableAmount'] = taxable;
  item['gstAmount'] = gst;
  item['total'] = _round(taxable + gst);
}

double uploadItemsTotal(List<Map<String, dynamic>> items) =>
    _round(items.fold<double>(0, (total, item) => total + _num(item['total'])));

/// Items in the shape the tax invoice screen saves and the invoice PDF reads.
List<Map<String, dynamic>> uploadItemsToInvoiceItems(List<Map<String, dynamic>> items, {required bool trackInventory}) => [
      for (final item in items)
        {
          'productName': (item['description'] ?? '').toString().trim(),
          'hsnCode': (item['hsn'] ?? '').toString().trim(),
          'quantity': _num(item['quantity']),
          'unitPrice': _num(item['rate']),
          'rate': _num(item['rate']),
          'taxableValue': _num(item['taxableAmount']),
          'taxableAmount': _num(item['taxableAmount']),
          'gstPercent': _num(item['gstRate']),
          'gstPercentage': _num(item['gstRate']),
          'gstAmount': _num(item['gstAmount']),
          'totalAmount': _num(item['total']),
          'trackInventory': trackInventory,
        },
    ];

/// Invoice totals. A gap of up to one rupee between the items and the grand
/// total is rounding, and a larger one is freight or other charges.
Map<String, dynamic> uploadInvoiceTotals(List<Map<String, dynamic>> invoiceItems, double grandTotal) {
  double sum(String field) => _round(invoiceItems.fold<double>(0, (total, item) => total + _num(item[field])));
  final taxable = sum('taxableValue');
  final gst = sum('gstAmount');
  // Without item amounts the gap is the whole invoice, not a charge.
  final gap = taxable > 0 ? _round(grandTotal - taxable - gst) : 0.0;
  return {
    'totalTaxable': taxable,
    'totalGst': gst,
    if (gap > 1) 'otherCharges': gap,
    if (gap != 0 && gap <= 1) 'roundOff': gap,
    'grandTotal': grandTotal,
  };
}

/// Balance of a saved invoice after its total changes. Payments stay as they
/// are, and an imported balance that is not total - received is kept too.
({double received, double outstanding, String status}) balanceAfterNewTotal(Map<String, dynamic> saved, double grandTotal) {
  final totals = saved['totals'];
  final oldTotal = _num(totals is Map ? totals['grandTotal'] : null);
  final received = _num(saved['amountReceived']);
  final oldOutstanding = saved.containsKey('amountOutstanding') ? _num(saved['amountOutstanding']) : oldTotal - received;
  final outstanding = _round((oldOutstanding + grandTotal - oldTotal).clamp(0.0, double.infinity));
  final oldStatus = (saved['paymentStatus'] ?? '').toString();
  final status = oldStatus == 'MISSING_PAYMENT_INFO'
      ? oldStatus
      : outstanding < 0.01
          ? 'PAID'
          : received > 0
              ? 'PARTIALLY PAID'
              : 'UNPAID';
  return (received: received, outstanding: outstanding, status: status);
}
