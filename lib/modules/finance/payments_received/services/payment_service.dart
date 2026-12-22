import 'package:cloud_firestore/cloud_firestore.dart';
import '../models/payment_model.dart';

class PaymentService {
  final FirebaseFirestore _db = FirebaseFirestore.instance;

  // Strict UI Level Precision Rounding Helper
  static double _round(double val) => double.parse(val.toStringAsFixed(2));

  /// Tax invoices are always in INR and carry no currency field.
  static String invoiceCurrency(Map<String, dynamic> data, {required bool isTaxInvoice}) {
    final currency = (data['currency'] ?? '').toString().trim();
    if (currency.isNotEmpty) return currency;
    return isTaxInvoice ? 'INR' : 'USD';
  }

  /// Whether an invoice can still take a payment. Invoices created on the tax
  /// invoice screen have no paymentStatus until their first payment.
  static bool isOpenInvoice(Map<String, dynamic> data, {required bool isTaxInvoice}) {
    if (isTaxInvoice) {
      final docStatus = (data['status'] ?? '').toString().toUpperCase();
      if (docStatus == 'DRAFT' || docStatus == 'CANCELLED') return false;
      if (data['isCancelled'] == true || data['isDeleted'] == true) return false;
    }
    final status = (data['paymentStatus'] ?? '').toString().toUpperCase();
    if (isTaxInvoice && status.isEmpty) return true;
    return status == 'UNPAID' || status == 'PARTIAL' || status == 'PARTIALLY PAID';
  }

  /// Splits TDS over the allocations in proportion to their amounts. The last
  /// one takes the rounding difference so the parts always add up to [tds].
  static List<double> splitTds(double tds, List<double> allocated) {
    final total = allocated.fold(0.0, (acc, a) => acc + a);
    if (tds <= 0 || total <= 0) return List.filled(allocated.length, 0.0);
    final shares = <double>[];
    var remaining = _round(tds);
    for (var i = 0; i < allocated.length; i++) {
      final share = i == allocated.length - 1 ? remaining : _round(tds * allocated[i] / total);
      shares.add(share);
      remaining = _round(remaining - share);
    }
    return shares;
  }

  Future<void> recordPaymentAndAllocate({
    required String companyId,
    required PaymentModel payment,
    required List<PaymentAllocationModel> allocations,
  }) async {
    final companyRef = _db.collection('companies').doc(companyId);
    final paymentRef = companyRef.collection('payments').doc();

    await _db.runTransaction((transaction) async {
      // 1. Lock & Read affected invoices (Done in a single initial pass)
      Map<String, DocumentSnapshot> invoiceSnapshots = {};
      for (var alloc in allocations) {
        var invRef = companyRef.collection('export_invoices').doc(alloc.invoiceId);
        var snapshot = await transaction.get(invRef);
        if (!snapshot.exists) {
          invRef = companyRef.collection('tax_invoices').doc(alloc.invoiceId);
          snapshot = await transaction.get(invRef);
        }
        if (!snapshot.exists) throw Exception("Invoice ${alloc.invoiceNumber} not found.");
        invoiceSnapshots[alloc.invoiceId] = snapshot;
      }

      final tdsShares = splitTds(payment.tdsDeducted, allocations.map((a) => a.allocatedAmount).toList());

      // 2. Validate & Calculate Invoice Balances
      for (var i = 0; i < allocations.length; i++) {
        final alloc = allocations[i];
        final tdsShare = tdsShares[i];
        final snap = invoiceSnapshots[alloc.invoiceId]!;
        final data = snap.data() as Map<String, dynamic>;
        final isTaxInvoice = snap.reference.parent.id == 'tax_invoices';

        double currentOutstanding = data.containsKey('amountOutstanding')
            ? (data['amountOutstanding']).toDouble()
            : ((data['totals']?['grandTotal'] ?? 0.0) - (data['amountReceived'] ?? 0.0)).toDouble();

        double currentReceived = (data['amountReceived'] ?? 0.0).toDouble();
        double totalAmount = (data['totals']?['grandTotal'] ?? 0.0).toDouble();
        double exchangeRate = (data['exchangeRate'] ?? 1.0).toDouble();

        // Tolerance added for floating point errors
        if (alloc.allocatedAmount > currentOutstanding + 0.01) {
          throw Exception("Cannot allocate ${alloc.allocatedAmount} to ${alloc.invoiceNumber}. Only $currentOutstanding is pending.");
        }

        double newReceived = _round(currentReceived + alloc.allocatedAmount);
        // Imported invoices can carry a recorded balance that is not total - received.
        double newOutstanding = _round(currentOutstanding - alloc.allocatedAmount);
        if (newOutstanding < 0.01) newOutstanding = 0.0;

        // Strict Rounding for Ledger Precision
        double newBaseOutstanding = _round(newOutstanding * exchangeRate);

        // Strict ERP Status Logic
        String newStatus = newOutstanding <= 0 ? 'PAID' : (newReceived > 0 ? 'PARTIALLY PAID' : 'UNPAID');

        // Update Invoice Document
        transaction.update(snap.reference, {
          'amountReceived': newReceived,
          'amountOutstanding': newOutstanding,
          'baseAmountOutstanding': newBaseOutstanding,
          'paymentStatus': newStatus,
          if (tdsShare > 0) 'gstTdsReconciliation.tdsDeducted': FieldValue.increment(tdsShare),
          'updatedAt': FieldValue.serverTimestamp(),
        });

        // Tax invoices also keep a row in outstanding_ledger, which the tax
        // invoice screen reads for the customer's balance.
        if (isTaxInvoice) {
          transaction.set(companyRef.collection('outstanding_ledger').doc(alloc.invoiceId), {
            'amountReceived': newReceived,
            'amountOutstanding': newOutstanding,
            'baseAmountReceived': _round(newReceived * exchangeRate),
            'baseAmountOutstanding': newBaseOutstanding,
            'status': newStatus,
            'updatedAt': FieldValue.serverTimestamp(),
          }, SetOptions(merge: true));
        }

        // Atomic Sync to Outstanding Ledger
        final outstandingRef = companyRef.collection('outstanding').doc(alloc.invoiceId);

        // ⚡ OPTIMIZATION: Safely merge core fields to prevent broken ledger links
        // without requiring a costly extra read operation inside the transaction loop.
        Map<String, dynamic> outData = {
          'outstandingAmount': newOutstanding,
          'baseOutstandingAmount': newBaseOutstanding,
          'status': newStatus,
          'updatedAt': FieldValue.serverTimestamp(),
          // Core fields continuously injected (safe via merge: true)
          'invoiceId': alloc.invoiceId,
          'invoiceNumber': alloc.invoiceNumber,
          'invoiceType': isTaxInvoice ? 'DOMESTIC' : 'EXPORT',
          'customerId': data['customerId'] ?? '',
          'customerName': data['buyer']?['name'] ?? data['customerName'] ?? 'Unknown',
          'totalAmount': totalAmount,
          'baseTotalAmount': _round(totalAmount * exchangeRate),
          'currency': invoiceCurrency(data, isTaxInvoice: isTaxInvoice),
          'exchangeRate': exchangeRate,
          'isFinalized': true,
          if (isTaxInvoice) 'paidAmount': newReceived,
          if (!isTaxInvoice || data['dueDate'] != null) 'dueDate': data['dueDate'],
          'invoiceDate': data['invoiceDate'],
          // Inherit exact creation time from the invoice to avoid overwriting or needing a read check
          'createdAt': data['createdAt'] ?? FieldValue.serverTimestamp(),
        };

        transaction.set(outstandingRef, outData, SetOptions(merge: true));

        // Record Allocation
        final allocRef = companyRef.collection('payment_allocations').doc();
        final allocData = alloc.toMap();
        allocData['paymentId'] = paymentRef.id;
        if (tdsShare > 0) allocData['tdsDeducted'] = tdsShare;
        transaction.set(allocRef, allocData);
      }

      // 3. STRICT BASE VALUE (INR) ENFORCEMENT
      double calculatedBaseAmount = 0.0;
      if (payment.currency == 'INR') {
        calculatedBaseAmount = _round(payment.totalAmount);
      } else {
        calculatedBaseAmount = _round(payment.totalAmount * payment.exchangeRate);
      }

      // 4. Queue Final Payment Record
      final paymentData = payment.toMap();
      paymentData['id'] = paymentRef.id;
      paymentData['amountInr'] = calculatedBaseAmount;

      // Strict Advance Handling Tracker
      paymentData['paymentType'] = payment.advanceAmount > 0 && payment.advanceAmount == payment.totalAmount
          ? 'ADVANCE'
          : (payment.advanceAmount > 0 ? 'PARTIAL_ADVANCE' : 'AGAINST_INVOICE');

      transaction.set(paymentRef, paymentData);
    });
  }
}