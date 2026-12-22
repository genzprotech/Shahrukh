import 'package:QUIK/modules/finance/invoice/invoice_upload_helper.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  test('reads the serial and ignores the financial year', () {
    expect(invoiceSerial('INV/0042/2025-26'), '0042');
    expect(invoiceSerial('INV/2025-26/0042'), '0042');
    expect(invoiceSerial('INV-0042-25-26'), '0042');
    expect(invoiceSerial('INV/7'), isNull);
  });

  test('matches only the same invoice', () {
    bool matches(Map<String, dynamic> saved) => isSameInvoice(
      saved,
      invoiceNumber: 'INV/0042/2025-26',
      financialYear: '2025-26',
      customerName: 'Acme Industries Pvt Ltd',
    );
    final saved = {'invoiceNumber': '0042', 'financialYear': '2025-26', 'customerName': 'ACME Industries'};
    expect(matches(saved), isTrue);
    expect(matches({...saved, 'invoiceNumber': 'INV/0042/2025-26', 'customerName': 'Other'}), isTrue);
    expect(matches({...saved, 'customerName': 'Other'}), isFalse);
    expect(matches({...saved, 'financialYear': '2024-25'}), isFalse);
    expect(matches({...saved, 'isDeleted': true}), isFalse);
  });

  test('keeps payments when the total changes', () {
    final saved = {
      'totals': {'grandTotal': 1000.0},
      'amountReceived': 400.0,
      'amountOutstanding': 600.0,
      'paymentStatus': 'PARTIAL',
    };
    expect(balanceAfterNewTotal(saved, 1100), (received: 400.0, outstanding: 700.0, status: 'PARTIALLY PAID'));
    expect(balanceAfterNewTotal(saved, 400), (received: 400.0, outstanding: 0.0, status: 'PAID'));
    // A recorded balance that is not total - received is kept.
    expect(balanceAfterNewTotal({...saved, 'amountOutstanding': 550.0}, 1000).outstanding, 550.0);
  });

  test('totals add up all items and other charges', () {
    final items = [
      {'description': 'Model A', 'quantity': 2, 'rate': 100, 'gstRate': 18},
      {'description': 'Model B', 'quantity': 1, 'rate': 50, 'gstRate': 18},
    ];
    items.forEach(recalculateUploadItem);
    expect(uploadItemsTotal(items), 295.0);
    expect(uploadInvoiceTotals(uploadItemsToInvoiceItems(items, trackInventory: false), 345), {
      'totalTaxable': 250.0,
      'totalGst': 45.0,
      'otherCharges': 50.0,
      'grandTotal': 345.0,
    });
  });

  test('a total without item amounts is not other charges', () {
    expect(uploadInvoiceTotals([{'taxableValue': 0.0, 'gstAmount': 0.0}], 500), {
      'totalTaxable': 0.0,
      'totalGst': 0.0,
      'grandTotal': 500.0,
    });
  });

  test('only imported invoices take items from the PDF', () {
    expect(canReplaceUploadItems({'isHistoricalImport': true}), isTrue);
    expect(canReplaceUploadItems({'uploadSource': 'PDF'}), isTrue);
    expect(canReplaceUploadItems({'invoiceNumber': 'INV/0042/2025-26'}), isFalse);
    expect(canReplaceUploadItems({'isHistoricalImport': true, 'inventoryPosted': true}), isFalse);
  });
}
