import 'dart:convert';

import 'package:cloud_firestore/cloud_firestore.dart';
import 'package:firebase_auth/firebase_auth.dart';
import 'package:firebase_storage/firebase_storage.dart';
import 'package:flutter/foundation.dart';
import 'package:http/http.dart' as http;

/// Persistence contract shared by the quotation email UI and the backend worker.
class QuotationMailService {
  static const maxAttachments = 10;
  static const maxSingleAttachmentBytes = 20 * 1024 * 1024;
  static const maxAttachmentBytes = 25 * 1024 * 1024;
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

  static Future<List<Map<String, dynamic>>> loadCatalogueAttachments({
    required String companyId,
    required Iterable<Map<String, dynamic>> items,
    required int quotationBytes,
  }) async {
    final storage = FirebaseStorage.instance;
    final products = FirebaseFirestore.instance
        .collection('companies')
        .doc(companyId)
        .collection('products');
    final checkedProducts = <String>{};
    final seenPaths = <String>{};
    final attachments = <Map<String, dynamic>>[];
    var totalBytes = quotationBytes;
    for (final item in items) {
      if (item['isIncluded'] == false) continue;
      var catalogues = _catalogues(item);
      final productId = (item['productId'] ?? '').toString().trim();
      if (catalogues.isEmpty &&
          productId.isNotEmpty &&
          !productId.contains('/') &&
          checkedProducts.add(productId)) {
        catalogues = _catalogues(
          (await products.doc(productId).get()).data() ?? {},
        );
      }
      for (final catalogue in catalogues) {
        final url = Uri.tryParse((catalogue['url'] ?? '').toString());
        final segments = url?.pathSegments ?? const <String>[];
        final path = switch (url?.scheme) {
          'gs' when url!.host == storage.bucket => segments.join('/'),
          'https' || 'http'
              when segments.length == 5 &&
                  segments[0] == 'v0' &&
                  segments[1] == 'b' &&
                  segments[2] == storage.bucket &&
                  segments[3] == 'o' =>
            segments[4],
          _ => '',
        };
        final filename = (catalogue['name'] ?? '').toString().trim();
        if (!path.startsWith('companies/$companyId/products/catalogs/')) {
          throw StateError(
            'Catalogue ${filename.isEmpty ? 'file' : filename} has an invalid storage location.',
          );
        }
        if (!seenPaths.add(path)) continue;
        final remaining = maxAttachmentBytes - totalBytes;
        if (attachments.length >= maxAttachments - 1 || remaining <= 0) {
          throw StateError(
            'The quotation and catalogues must fit within 10 files and 25 MB total.',
          );
        }
        final ref = storage.ref(path);
        final bytes = await ref
            .getData(remaining)
            .timeout(const Duration(seconds: 30));
        if (bytes == null || bytes.isEmpty) {
          throw StateError(
            'Catalogue ${filename.isEmpty ? ref.name : filename} could not be read.',
          );
        }
        final name = filename.isEmpty ? ref.name : filename;
        if (bytes.length > maxSingleAttachmentBytes) {
          throw StateError('Catalogue $name must be 20 MB or smaller.');
        }
        // The backend validates decoded bytes, so count the raw file size.
        totalBytes += bytes.length;
        if (totalBytes > maxAttachmentBytes) {
          throw StateError(
            'The quotation and catalogues must fit within 25 MB total.',
          );
        }
        attachments.add({
          'filename': name,
          'contentType': contentTypeFor(name),
          'contentBase64': encodeAttachment(bytes),
          'size': bytes.length,
          'isQuotation': false,
        });
      }
    }
    return attachments;
  }

  static List<Map> _catalogues(Map<String, dynamic> data) {
    final list = data['catalogs'];
    if (list is List && list.whereType<Map>().isNotEmpty) {
      return list.whereType<Map>().toList();
    }
    final url = (data['catalogUrl'] ?? '').toString().trim();
    return url.isEmpty
        ? []
        : [
            {'url': url, 'name': data['catalogName']},
          ];
  }

  static String contentTypeFor(String filename) {
    switch (filename.toLowerCase().split('.').last) {
      case 'pdf':
        return 'application/pdf';
      case 'xlsx':
        return 'application/vnd.openxmlformats-officedocument.spreadsheetml.sheet';
      case 'xls':
        return 'application/vnd.ms-excel';
      case 'docx':
        return 'application/vnd.openxmlformats-officedocument.wordprocessingml.document';
      case 'doc':
        return 'application/msword';
      default:
        return 'application/octet-stream';
    }
  }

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

  static String get _baseUrl {
    const configured = String.fromEnvironment('ERP_API_BASE_URL');
    if (configured.trim().isNotEmpty) return configured.trim();
    if (kIsWeb &&
        (Uri.base.host == 'localhost' || Uri.base.host == '127.0.0.1')) {
      return 'http://localhost:5000';
    }
    return 'https://erp.memcoin.com';
  }

  // Set only for the MEMCO production web build. Other workspace builds
  // keep the existing Firebase reminder scheduling path.
  static bool isOutlookFollowupWorkspace(String companyId) {
    const memcoCompanyId = String.fromEnvironment('MEMCO_COMPANY_ID');
    return memcoCompanyId.isNotEmpty && companyId == memcoCompanyId;
  }

  final http.Client _client;

  Future<Map<String, String>> _headers() async {
    final user = FirebaseAuth.instance.currentUser;
    if (user == null) throw StateError('Sign in before using Microsoft email.');
    // Force Firebase to rotate an expired/revoked ID token before calling the
    // backend. The backend still verifies the token and workspace membership.
    final token = await user.getIdToken(true);
    return {
      'Authorization': 'Bearer $token',
      'Content-Type': 'application/json',
    };
  }

  Uri _uri(String path, [Map<String, String>? query]) =>
      Uri.parse('$_baseUrl$path').replace(queryParameters: query);

  Map<String, dynamic> _decode(http.Response response) {
    Map<String, dynamic> data;
    if (response.body.isEmpty) {
      data = <String, dynamic>{};
    } else {
      try {
        final decoded = jsonDecode(response.body);
        if (decoded is Map) {
          data = Map<String, dynamic>.from(decoded);
        } else {
          data = <String, dynamic>{};
        }
      } on FormatException {
        if (response.statusCode == 413) {
          throw StateError(
            'Attachment payload is too large (HTTP 413). Keep each file at 20 MB or less and total attachments at 25 MB or less.',
          );
        }
        throw StateError(
          'Email service returned an unexpected response (HTTP ${response.statusCode}).',
        );
      }
    }
    if (response.statusCode == 413) {
      throw StateError(
        (data['error'] ??
                'Attachment payload is too large (HTTP 413). Keep each file at 20 MB or less and total attachments at 25 MB or less.')
            .toString(),
      );
    }
    if (response.statusCode < 200 || response.statusCode >= 300) {
      throw StateError(
        (data['error'] ??
                'Email service request failed (HTTP ${response.statusCode}).')
            .toString(),
      );
    }
    return data;
  }

  static void validateAttachments(List<Map<String, dynamic>> attachments) {
    if (attachments.length > QuotationMailService.maxAttachments) {
      throw StateError(
        'Attachments must be ${QuotationMailService.maxAttachments} files or less.',
      );
    }
    var totalBytes = 0;
    for (final item in attachments) {
      final encoded = (item['contentBase64'] ?? '').toString();
      final itemBytes = encoded.isEmpty
          ? ((item['size'] as int?) ?? 0)
          : base64Decode(encoded).length;
      if (itemBytes > QuotationMailService.maxSingleAttachmentBytes) {
        final name = (item['filename'] ?? 'Attachment').toString();
        throw StateError('$name must be 20 MB or smaller.');
      }
      totalBytes += itemBytes;
    }
    if (totalBytes > QuotationMailService.maxAttachmentBytes) {
      throw StateError('Total attachments must be 25 MB or less.');
    }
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
  }) => _sendDocument('/api/email/quotation', {
    'companyId': companyId,
    'quotationId': quotationId,
    'to': to,
    'cc': cc,
    'bcc': bcc,
    'subject': subject,
    'body': body,
    'attachments': attachments,
  });

  Future<Map<String, dynamic>> sendProforma({
    required String companyId,
    required String proformaId,
    required String to,
    required String cc,
    required String bcc,
    required String subject,
    required String body,
    required List<Map<String, dynamic>> attachments,
  }) => _sendDocument('/api/email/proforma', {
    'companyId': companyId,
    'proformaId': proformaId,
    'to': to,
    'cc': cc,
    'bcc': bcc,
    'subject': subject,
    'body': body,
    'attachments': attachments,
  });

  Future<Map<String, dynamic>> scheduleProformaReminder({
    required String companyId,
    required String proformaNumber,
    required String to,
    required String cc,
    required String bcc,
    required String subject,
    required String body,
    required int intervalDays,
    required DateTime scheduledAt,
  }) async {
    final response = await _client.post(
      _uri('/api/email/outlook-reminders/proforma'),
      headers: await _headers(),
      body: jsonEncode({
        'companyId': companyId,
        'proformaNumber': proformaNumber,
        'to': to,
        'cc': cc,
        'bcc': bcc,
        'subject': subject,
        'body': body,
        'intervalDays': intervalDays,
        'scheduledAt': scheduledAt.millisecondsSinceEpoch,
      }),
    );
    return _decode(response);
  }

  Future<Map<String, dynamic>> controlOutlookReminder({
    required String companyId,
    required String id,
    required String action,
    DateTime? scheduledAt,
  }) async {
    final response = await _client.post(
      _uri('/api/email/outlook-reminders/control'),
      headers: await _headers(),
      body: jsonEncode({
        'companyId': companyId,
        'id': id,
        'action': action,
        if (scheduledAt != null)
          'scheduledAt': scheduledAt.millisecondsSinceEpoch,
      }),
    );
    return _decode(response);
  }

  Future<Map<String, dynamic>> _sendDocument(
    String path,
    Map<String, dynamic> payload,
  ) async {
    validateAttachments(
      payload['attachments'] as List<Map<String, dynamic>>,
    );
    final response = await _client.post(
      _uri(path),
      headers: await _headers(),
      body: jsonEncode(payload),
    );
    return _decode(response);
  }
}
