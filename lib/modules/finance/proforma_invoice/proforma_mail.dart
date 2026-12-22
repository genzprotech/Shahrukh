/// Text and reminder timing for the proforma invoice email.
class ProformaMail {
  static const int reminderIntervalDays = 2;

  final String proformaNumber;
  final Map<String, dynamic> data;
  final String companyName;

  const ProformaMail({
    required this.proformaNumber,
    required this.data,
    required this.companyName,
  });

  static double _toDouble(dynamic value) => value is num
      ? value.toDouble()
      : double.tryParse((value ?? '').toString().replaceAll(',', '')) ?? 0;

  /// Same rounded total the PDF prints.
  double get total => _toDouble(
    data['finalTotal'] ?? data['grandTotal'] ?? data['totalAmount'],
  );

  String get customerName =>
      (data['customerName'] ?? data['clientName'] ?? '').toString().trim();

  bool get needsReminder {
    final status = (data['status'] ?? '').toString().toLowerCase();
    return total > 0 &&
        !const {'rejected', 'cancelled', 'converted'}.contains(status);
  }

  String get subject => 'Proforma Invoice $proformaNumber';

  String get reminderSubject =>
      'Payment Reminder: Proforma Invoice $proformaNumber';

  String get body =>
      '$_greeting\n\nPlease find attached Proforma Invoice $proformaNumber '
      'for ₹${total.toStringAsFixed(2)}.\n\n$_signature';

  String get reminderBody =>
      '$_greeting\n\nThis is a gentle reminder regarding Proforma Invoice '
      '$proformaNumber for ₹${total.toStringAsFixed(2)}.\n\n$_signature';

  String get _greeting =>
      'Dear ${customerName.isEmpty ? 'Customer' : customerName},';

  String get _signature =>
      companyName.isEmpty ? 'Regards,' : 'Regards,\n$companyName';

  /// Two days later, moved to Monday when that is a Sunday.
  static DateTime nextReminderDate(DateTime sentAt) {
    final next = sentAt.add(const Duration(days: reminderIntervalDays));
    return next.weekday == DateTime.sunday
        ? next.add(const Duration(days: 1))
        : next;
  }
}
