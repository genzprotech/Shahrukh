import 'package:flutter_test/flutter_test.dart';
import 'package:QUIK/modules/finance/payments_received/models/payment_model.dart';
import 'package:QUIK/modules/finance/payments_received/services/payment_service.dart';

void main() {
  group('splitTds', () {
    test('splits in proportion and always adds up to the TDS', () {
      expect(PaymentService.splitTds(10, [60, 40]), [6.0, 4.0]);
      final shares = PaymentService.splitTds(10, [1, 1, 1]);
      expect(shares.fold(0.0, (a, b) => a + b), closeTo(10, 0.001));
    });

    test('gives nothing when there is no TDS or no allocation', () {
      expect(PaymentService.splitTds(0, [60, 40]), [0.0, 0.0]);
      expect(PaymentService.splitTds(10, []), isEmpty);
    });
  });

  test('missing currency means INR for tax and USD for export invoices', () {
    expect(PaymentService.invoiceCurrency({}, isTaxInvoice: true), 'INR');
    expect(PaymentService.invoiceCurrency({}, isTaxInvoice: false), 'USD');
    expect(PaymentService.invoiceCurrency({'currency': 'EUR'}, isTaxInvoice: false), 'EUR');
  });

  test('new tax invoices are open; drafts, cancelled and paid ones are not', () {
    bool open(Map<String, dynamic> d) => PaymentService.isOpenInvoice(d, isTaxInvoice: true);
    expect(open({'status': 'FINAL'}), isTrue);
    expect(open({'status': 'FINAL', 'paymentStatus': 'PARTIAL'}), isTrue);
    expect(open({'status': 'DRAFT'}), isFalse);
    expect(open({'status': 'FINAL', 'isCancelled': true}), isFalse);
    expect(open({'status': 'FINAL', 'paymentStatus': 'PAID'}), isFalse);
    expect(PaymentService.isOpenInvoice({}, isTaxInvoice: false), isFalse);
  });

  test('TDS is stored on the payment and read back', () {
    final payment = PaymentModel(
      id: 'p1', companyId: 'c1', customerId: 'cust1', customerName: 'Acme',
      receiptNumber: 'REC-1', paymentDate: DateTime(2026, 4, 1),
      totalAmount: 90, allocatedAmount: 100, advanceAmount: 0, tdsDeducted: 10,
      currency: 'INR', exchangeRate: 1, amountInr: 90,
      paymentMode: 'Bank Transfer', referenceNo: '', notes: '',
      createdBy: 'u1', createdAt: DateTime(2026, 4, 1),
    );
    expect(PaymentModel.fromMap(payment.toMap(), 'p1').tdsDeducted, 10);
  });
}
