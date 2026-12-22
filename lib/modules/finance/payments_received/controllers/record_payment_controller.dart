import 'package:flutter/material.dart';
import 'package:cloud_firestore/cloud_firestore.dart';
import '../services/payment_service.dart';
import '../models/payment_model.dart';

class RecordPaymentController extends ChangeNotifier {
  final String companyId;
  final String userUid;
  final PaymentService _service = PaymentService();

  final formKey = GlobalKey<FormState>();

  bool isLoadingInvoices = false;
  bool isSaving = false;
  bool isLoadingCustomers = false;

  String selectedCustomerId = '';
  String selectedCustomerName = '';

  List<Map<String, dynamic>> customersList = [];

  List<DocumentSnapshot> allUnpaidInvoices = [];
  List<DocumentSnapshot> filteredInvoices = [];
  Set<String> availableCurrencies = {};

  String selectedCurrency = 'INR';
  final exchangeRateCtrl = TextEditingController(text: '1.0');
  double baseAmountInr = 0.0;

  final amountCtrl = TextEditingController();
  final tdsCtrl = TextEditingController();
  final referenceCtrl = TextEditingController();
  final notesCtrl = TextEditingController();

  DateTime paymentDate = DateTime.now();
  String paymentMode = 'Wire Transfer (TT)';

  final Map<String, TextEditingController> allocationCtrls = {};

  double totalReceived = 0.0;
  double totalAllocated = 0.0;
  double advanceAmount = 0.0;

  /// Editing a payment never changes its invoices, so TDS stays as recorded.
  bool isEdit = false;

  double get tdsDeducted => double.tryParse(tdsCtrl.text.trim()) ?? 0.0;

  /// Cash plus TDS: both settle the customer's invoices.
  double get settledAmount => totalReceived + (isEdit ? 0.0 : tdsDeducted);

  bool get isTdsUnallocated => !isEdit && tdsDeducted > totalAllocated + 0.01;

  // 🔥 SAFETY NET: Prevents crashes if Firestore returns an int or string instead of double
  double _parseDouble(dynamic value) {
    if (value == null) return 0.0;
    if (value is num) return value.toDouble();
    if (value is String) return double.tryParse(value) ?? 0.0;
    return 0.0;
  }

  RecordPaymentController({required this.companyId, required this.userUid}) {
    amountCtrl.addListener(_calculateTotals);
    tdsCtrl.addListener(_calculateTotals);
    exchangeRateCtrl.addListener(_calculateTotals);
    _loadCustomers();
  }

  void notifyUi() => notifyListeners();

  bool _isTaxInvoice(DocumentSnapshot doc) => doc.reference.parent.id == 'tax_invoices';

  String _invoiceCurrency(DocumentSnapshot doc) => PaymentService.invoiceCurrency(
      doc.data() as Map<String, dynamic>, isTaxInvoice: _isTaxInvoice(doc));

  @override
  void dispose() {
    amountCtrl.dispose();
    tdsCtrl.dispose();
    exchangeRateCtrl.dispose();
    referenceCtrl.dispose();
    notesCtrl.dispose();
    for (var ctrl in allocationCtrls.values) {
      if (ctrl.hasListeners) ctrl.dispose();
    }
    super.dispose();
  }

  void clearCustomer() {
    selectedCustomerId = '';
    selectedCustomerName = '';
    allUnpaidInvoices.clear();
    filteredInvoices.clear();
    availableCurrencies.clear();
    for (var ctrl in allocationCtrls.values) {
      if (ctrl.hasListeners) ctrl.dispose();
    }
    allocationCtrls.clear();
    amountCtrl.clear();
    tdsCtrl.clear();
    exchangeRateCtrl.text = '1.0';
    selectedCurrency = 'INR';
    _calculateTotals();
  }

  Future<void> _loadCustomers() async {
    isLoadingCustomers = true;
    notifyListeners();

    try {
      final snap = await FirebaseFirestore.instance.collection('companies').doc(companyId).collection('customers').get();
      customersList = snap.docs.map((doc) {
        final data = doc.data();
        return {'id': doc.id, 'name': data.containsKey('name') ? data['name'] : (data['companyName'] ?? 'Unknown')};
      }).toList();
    } catch (e) {
      debugPrint("❌ Error fetching customers: $e");
    } finally {
      isLoadingCustomers = false;
      notifyListeners();
    }
  }

  void fetchInvoices(String customerId, {String? prefillInvoiceId}) async {
    selectedCustomerId = customerId;
    final customer = customersList.firstWhere((c) => c['id'] == customerId, orElse: () => {'name': selectedCustomerName.isEmpty ? 'Unknown' : selectedCustomerName});
    selectedCustomerName = customer['name'];

    isLoadingInvoices = true;
    allUnpaidInvoices = [];
    filteredInvoices = [];
    availableCurrencies.clear();

    for (var ctrl in allocationCtrls.values) {
      if (ctrl.hasListeners) ctrl.dispose();
    }
    allocationCtrls.clear();
    notifyListeners();

    try {
      final snap = await FirebaseFirestore.instance
          .collection('companies').doc(companyId).collection('export_invoices')
          .get();
      final taxInvoices = FirebaseFirestore.instance
          .collection('companies').doc(companyId).collection('tax_invoices');
      // Uploaded invoices may only have the customer name, so look up both.
      final taxSnaps = await Future.wait([
        taxInvoices.where('customerName', isEqualTo: selectedCustomerName).get(),
        if (customerId.isNotEmpty) taxInvoices.where('customerId', isEqualTo: customerId).get(),
      ]);
      final taxDocs = {
        for (final taxSnap in taxSnaps)
          for (final doc in taxSnap.docs) doc.id: doc,
      };

      final rawDocs = [...snap.docs, ...taxDocs.values];

      allUnpaidInvoices = rawDocs.where((doc) {
        final data = doc.data();
        final isTaxInvoice = _isTaxInvoice(doc);

        final customerDataName = (data['buyer']?['name'] ?? data['customerName'] ?? '')
            .toString()
            .trim()
            .toLowerCase();

        final selected = selectedCustomerName.trim().toLowerCase();
        final sameCustomerId = isTaxInvoice && customerId.isNotEmpty && data['customerId'] == customerId;
        if (customerDataName != selected && !sameCustomerId) return false;

        if (!PaymentService.isOpenInvoice(data, isTaxInvoice: isTaxInvoice)) return false;

        double out = data.containsKey('amountOutstanding')
            ? _parseDouble(data['amountOutstanding'])
            : (_parseDouble(data['totals']?['grandTotal']) - _parseDouble(data['amountReceived']));

        return out > 0;
      }).toList();

      // Safe client-side sorting to prevent index crashes
      allUnpaidInvoices.sort((a, b) {
        final aData = a.data() as Map<String, dynamic>;
        final bData = b.data() as Map<String, dynamic>;

        final aDate = (aData['dueDate'] is Timestamp)
            ? (aData['dueDate'] as Timestamp).toDate()
            : DateTime(2100);

        final bDate = (bData['dueDate'] is Timestamp)
            ? (bData['dueDate'] as Timestamp).toDate()
            : DateTime(2100);

        return aDate.compareTo(bDate);
      });

      for (var doc in allUnpaidInvoices) {
        availableCurrencies.add(_invoiceCurrency(doc));
      }

      if (availableCurrencies.isNotEmpty) {
        selectedCurrency = availableCurrencies.length == 1 ? availableCurrencies.first : (availableCurrencies.contains('INR') ? 'INR' : availableCurrencies.first);
      }

      _filterInvoicesByCurrency(prefillInvoiceId: prefillInvoiceId);

    } catch (e) {
      debugPrint("❌ Error fetching invoices: $e");
    } finally {
      isLoadingInvoices = false;
      _calculateTotals();
      notifyListeners();
    }
  }

  void changeCurrency(String newCurrency) {
    if (selectedCurrency == newCurrency) return;
    selectedCurrency = newCurrency;

    if (newCurrency == 'INR') {
      exchangeRateCtrl.text = '1.0';
    } else if (exchangeRateCtrl.text == '1.0') {
      exchangeRateCtrl.text = '';
    }

    _filterInvoicesByCurrency();
  }

  void _filterInvoicesByCurrency({String? prefillInvoiceId}) {
    for (var ctrl in allocationCtrls.values) {
      if (ctrl.hasListeners) ctrl.dispose();
    }
    allocationCtrls.clear();

    filteredInvoices = allUnpaidInvoices.where((doc) {
      return _invoiceCurrency(doc) == selectedCurrency;
    }).toList();

    if (filteredInvoices.isEmpty) {
      totalAllocated = 0.0;
      advanceAmount = settledAmount;
    }

    for (var doc in filteredInvoices) {
      final ctrl = TextEditingController();
      ctrl.addListener(_calculateTotals);

      final data = doc.data() as Map<String, dynamic>;
      double out = data.containsKey('amountOutstanding')
          ? _parseDouble(data['amountOutstanding'])
          : (_parseDouble(data['totals']?['grandTotal']) - _parseDouble(data['amountReceived']));

      if (prefillInvoiceId == doc.id) {
        ctrl.text = out.toStringAsFixed(2);
        amountCtrl.text = out.toStringAsFixed(2);
      }

      allocationCtrls[doc.id] = ctrl;
    }
    _calculateTotals();
    notifyListeners();
  }

  void fetchInvoicesByName(String customerName, {String? prefillInvoiceId}) async {
    selectedCustomerName = customerName;
    final match = customersList.firstWhere((c) => c['name'] == customerName, orElse: () => {'id': ''});
    if (match['id'].toString().isNotEmpty) {
      fetchInvoices(match['id'], prefillInvoiceId: prefillInvoiceId);
    } else {
      fetchInvoices('', prefillInvoiceId: prefillInvoiceId);
    }
  }

  // ✅ PUBLIC METHOD ADDED TO RESOLVE THE ERROR
  void calculateTotals() {
    _calculateTotals();
  }

  void _calculateTotals() {
    totalReceived = double.tryParse(amountCtrl.text) ?? 0.0;
    double exRate = double.tryParse(exchangeRateCtrl.text) ?? 1.0;

    baseAmountInr = totalReceived * exRate;

    totalAllocated = 0.0;
    for (var ctrl in allocationCtrls.values) {
      totalAllocated += double.tryParse(ctrl.text) ?? 0.0;
    }

    advanceAmount = settledAmount - totalAllocated;
    if (advanceAmount < 0) advanceAmount = 0.0;

    notifyListeners();
  }

  String? validateAllocation(String invoiceId, double pendingAmount) {
    double alloc = double.tryParse(allocationCtrls[invoiceId]!.text) ?? 0.0;
    if (alloc < 0) return 'Cannot be negative';
    if (alloc > pendingAmount + 0.01) return 'Exceeds pending amount';
    return null;
  }

  bool get isValidToSave {
    if (selectedCustomerId.isEmpty && selectedCustomerName.isEmpty) return false;
    if (totalReceived <= 0 && tdsDeducted <= 0) return false;
    if (totalAllocated > settledAmount + 0.01) return false;
    if (isTdsUnallocated) return false;

    double exRate = double.tryParse(exchangeRateCtrl.text) ?? 0.0;

    if (selectedCurrency != 'INR') {
      if (exRate <= 0.0001) return false;
    }

    for (var doc in filteredInvoices) {
      final data = doc.data() as Map<String, dynamic>;
      double pending = data.containsKey('amountOutstanding')
          ? _parseDouble(data['amountOutstanding'])
          : (_parseDouble(data['totals']?['grandTotal']) - _parseDouble(data['amountReceived']));
      if (validateAllocation(doc.id, pending) != null) return false;
    }

    return true;
  }

  Future<bool> savePayment() async {
    if (!(formKey.currentState?.validate() ?? false)) return false;
    if (!isValidToSave) return false;

    isSaving = true;
    notifyListeners();

    try {
      double exRate = double.tryParse(exchangeRateCtrl.text) ?? 1.0;

      final payment = PaymentModel(
        id: '', companyId: companyId, customerId: selectedCustomerId, customerName: selectedCustomerName,
        receiptNumber: 'REC-${DateTime.now().millisecondsSinceEpoch.toString().substring(5)}',
        paymentDate: paymentDate, totalAmount: totalReceived, allocatedAmount: totalAllocated, advanceAmount: advanceAmount,
        tdsDeducted: tdsDeducted,
        currency: selectedCurrency, exchangeRate: exRate, amountInr: baseAmountInr,
        paymentMode: paymentMode, referenceNo: referenceCtrl.text.trim(), notes: notesCtrl.text.trim(),
        createdBy: userUid, createdAt: DateTime.now(),
      );

      List<PaymentAllocationModel> allocations = [];
      for (var doc in filteredInvoices) {
        double allocAmt = double.tryParse(allocationCtrls[doc.id]!.text) ?? 0.0;
        if (allocAmt > 0) {
          allocations.add(PaymentAllocationModel(
            id: '', paymentId: '', invoiceId: doc.id, invoiceNumber: doc['invoiceNumber'] ?? 'Unknown',
            allocatedAmount: allocAmt, allocatedAt: DateTime.now(),
          ));
        }
      }

      await _service.recordPaymentAndAllocate(companyId: companyId, payment: payment, allocations: allocations);
      return true;
    } catch (e) {
      debugPrint("❌ Save error: $e");
      return false;
    } finally {
      isSaving = false;
      notifyListeners();
    }
  }
}
