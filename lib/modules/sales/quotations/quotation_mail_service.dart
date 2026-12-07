import 'dart:convert';
import 'dart:typed_data';

import 'package:cloud_firestore/cloud_firestore.dart';

/// Persistence contract shared by the quotation email UI and the backend worker.
class QuotationMailService {
  static const int reminderIntervalDays = 3;
  static const int reminderPeriodDays = 30;

  static DateTime nextReminderDate(DateTime sentAt) {
    var date = DateTime(
      sentAt.year,
      sentAt.month,
      sentAt.day,
    ).add(const Duration(days: reminderIntervalDays));
    if (date.weekday == DateTime.sunday) {
      date = date.add(const Duration(days: 1));
    }
    return date;
  }

  static bool isWithinReminderPeriod(DateTime sentAt, DateTime now) =>
      !now.isAfter(sentAt.add(const Duration(days: reminderPeriodDays)));

  static String encodeAttachment(Uint8List bytes) => base64Encode(bytes);

  static CollectionReference<Map<String, dynamic>> queueRef(
    FirebaseFirestore db,
    String companyId,
  ) => db.collection('companies').doc(companyId).collection('email_queue');

  static CollectionReference<Map<String, dynamic>> historyRef(
    FirebaseFirestore db,
    String companyId,
    String quotationId,
  ) => db
      .collection('companies')
      .doc(companyId)
      .collection('quotations')
      .doc(quotationId)
      .collection('email_history');
}
