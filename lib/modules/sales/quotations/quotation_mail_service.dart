import 'dart:convert';
import 'dart:typed_data';

import 'package:cloud_firestore/cloud_firestore.dart';
import 'package:firebase_auth/firebase_auth.dart';
import 'package:firebase_storage/firebase_storage.dart';
import 'package:http/http.dart' as http;

/// Persistence contract shared by the quotation email UI and the backend worker.
class QuotationMailService {
  static const maxAttachments = 10;
  static const maxAttachmentBytes = 8 * 1024 * 1024;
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
            'The quotation and catalogues must fit within 10 files and 8 MB total.',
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
        // Match the backend's base64 size estimate, including padding.
        final encoded = encodeAttachment(bytes);
        totalBytes += encoded.length * 3 ~/ 4;
        if (totalBytes > maxAttachmentBytes) {
          throw StateError(
            'The quotation and catalogues must fit within 8 MB total.',
          );
        }
        attachments.add({
          'filename': filename.isEmpty ? ref.name : filename,
          'contentBase64': encoded,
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
