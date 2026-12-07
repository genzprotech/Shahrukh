import 'dart:convert';
import 'dart:typed_data';

import 'package:cloud_firestore/cloud_firestore.dart';
import 'package:firebase_auth/firebase_auth.dart';
import 'package:http/http.dart' as http;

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

class MicrosoftEmailApi {
  MicrosoftEmailApi({http.Client? client}) : _client = client ?? http.Client();

  static const String _baseUrl = String.fromEnvironment(
    'ERP_API_BASE_URL',
    defaultValue: 'https://erp.memcoin.com',
  );

  final http.Client _client;

  Future<Map<String, String>> _headers() async {
    final user = FirebaseAuth.instance.currentUser;
    if (user == null) throw StateError('Sign in before using Microsoft email.');
    final token = await user.getIdToken();
    return {
      'Authorization': 'Bearer $token',
      'Content-Type': 'application/json',
    };
  }

  Uri _uri(String path, [Map<String, String>? query]) =>
      Uri.parse('$_baseUrl$path').replace(queryParameters: query);

  Map<String, dynamic> _decode(http.Response response) {
    final data = response.body.isEmpty
        ? <String, dynamic>{}
        : Map<String, dynamic>.from(jsonDecode(response.body) as Map);
    if (response.statusCode < 200 || response.statusCode >= 300) {
      throw StateError(
        (data['error'] ?? 'Email service request failed').toString(),
      );
    }
    return data;
  }

  Future<Map<String, dynamic>> status(String companyId) async {
    final response = await _client.get(
      _uri('/api/auth/microsoft/status', {'companyId': companyId}),
      headers: await _headers(),
    );
    return _decode(response);
  }

  Future<Uri> beginConnection(String companyId) async {
    final response = await _client.post(
      _uri('/api/auth/microsoft/start'),
      headers: await _headers(),
      body: jsonEncode({'companyId': companyId}),
    );
    final data = _decode(response);
    return Uri.parse(data['authorizationUrl'].toString());
  }

  Future<Map<String, dynamic>> sendInternalTest(String companyId) async {
    final response = await _client.post(
      _uri('/api/email/microsoft/test'),
      headers: await _headers(),
      body: jsonEncode({'companyId': companyId}),
    );
    return _decode(response);
  }

  Future<Map<String, dynamic>> sendQuotation({
    required String companyId,
    required String quotationId,
    required String to,
    required String cc,
    required String bcc,
    required String subject,
    required String body,
    required List<Map<String, dynamic>> attachments,
  }) async {
    final response = await _client.post(
      _uri('/api/email/quotation'),
      headers: await _headers(),
      body: jsonEncode({
        'companyId': companyId,
        'quotationId': quotationId,
        'to': to,
        'cc': cc,
        'bcc': bcc,
        'subject': subject,
        'body': body,
        'attachments': attachments,
      }),
    );
    return _decode(response);
  }
}
