import 'package:cloud_firestore/cloud_firestore.dart';
import 'package:flutter/material.dart';
import 'package:url_launcher/url_launcher.dart';
import '../../sales/quotations/quotation_mail_service.dart';

/// Finds the CRM customer behind a quotation, proforma or invoice, by id first
/// and then by name.
Map<String, String>? findReminderCustomer(
  List<Map<String, String>> customers, {
  required String id,
  required String name,
}) {
  if (id.isNotEmpty) {
    for (final c in customers) {
      if (c['id'] == id) return c;
    }
  }
  final wanted = name.trim().toLowerCase();
  if (wanted.isEmpty) return null;
  for (final c in customers) {
    if ((c['name'] ?? '').trim().toLowerCase() == wanted) return c;
  }
  return null;
}

class ReminderManagementScreen extends StatefulWidget {
  final String companyId;

  const ReminderManagementScreen({super.key, required this.companyId});

  @override
  State<ReminderManagementScreen> createState() => _ReminderManagementScreenState();
}

class _ReminderManagementScreenState extends State<ReminderManagementScreen> {
  String _filter = 'all'; // all, pending, sent, failed, paused, completed
  String _companyName = '';

  @override
  void initState() {
    super.initState();
    _loadCompanyName();
  }

  Future<void> _loadCompanyName() async {
    try {
      final doc = await FirebaseFirestore.instance
          .collection('companies')
          .doc(widget.companyId)
          .get();
      final data = doc.data() ?? {};
      final name =
          (data['companyName'] ?? data['name'] ?? data['entityName'] ?? '')
              .toString()
              .trim();
      if (mounted) setState(() => _companyName = name);
    } catch (_) {
      // The signature falls back to a plain "Regards," line.
    }
  }

  String get _signature =>
      _companyName.isEmpty ? 'Regards,' : 'Regards,\n$_companyName';

  Future<void> _openWhatsApp(Map<String, dynamic> d) async {
    final msg = Uri.encodeComponent('${d['subject'] ?? ''}\n\n${d['body'] ?? ''}');
    final phone = (d['mobile'] ?? '').toString().replaceAll(RegExp(r'[^0-9]'), '');
    final url = phone.isNotEmpty ? 'https://wa.me/$phone?text=$msg' : 'https://wa.me/?text=$msg';
    final opened = await launchUrl(Uri.parse(url), mode: LaunchMode.externalApplication);
    if (!opened && mounted) {
      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(content: Text('Could not open WhatsApp.')),
      );
    }
  }

  bool _isOutlook(String docId) => docId.startsWith('outlook_');

  String _displayStatus(Map<String, dynamic> data) {
    final status = (data['status'] ?? 'pending').toString();
    return status.startsWith('outlook_') ? status.substring(8) : status;
  }

  Future<void> _controlOutlook(String docId, String action, {DateTime? date}) async {
    try {
      await MicrosoftEmailApi().controlOutlookReminder(
        companyId: widget.companyId,
        id: docId,
        action: action,
        scheduledAt: date,
      );
    } catch (e) {
      if (mounted) ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(content: Text('Reminder could not be updated: $e')),
      );
    }
  }

  Future<void> _updateStatus(String docId, String status) async {
    if (_isOutlook(docId)) {
      await _controlOutlook(docId, status == 'pending' ? 'resume' :
          status == 'paused' ? 'pause' : 'cancel');
      return;
    }
    await FirebaseFirestore.instance
        .collection('companies')
        .doc(widget.companyId)
        .collection('email_queue')
        .doc(docId)
        .set({
      'status': status,
      'updatedAt': FieldValue.serverTimestamp(),
    }, SetOptions(merge: true));
  }

  Future<void> _reschedule(BuildContext context, String docId) async {
    final picked = await showDatePicker(
      context: context,
      initialDate: DateTime.now().add(const Duration(days: 1)),
      firstDate: DateTime.now(),
      lastDate: DateTime.now().add(const Duration(days: 365)),
    );
    if (picked == null) return;
    if (_isOutlook(docId)) {
      await _controlOutlook(docId, 'reschedule', date: picked);
      return;
    }
    await FirebaseFirestore.instance
        .collection('companies')
        .doc(widget.companyId)
        .collection('email_queue')
        .doc(docId)
        .set({
      'scheduledAt': Timestamp.fromDate(picked),
      'status': 'pending',
      'updatedAt': FieldValue.serverTimestamp(),
    }, SetOptions(merge: true));
  }

  static String _customerName(Map<String, dynamic> data, String fallback) =>
      (data['companyName'] ?? data['customerName'] ?? data['name'] ?? fallback).toString();

  static String _customerEmail(Map<String, dynamic> data) =>
      (data['email'] ?? data['businessEmail'] ?? data['contactEmail'] ?? '').toString().trim();

  void _openScheduleDialog({required String kind}) {
    final toCtrl = TextEditingController();
    final ccCtrl = TextEditingController();
    final bccCtrl = TextEditingController();
    final refCtrl = TextEditingController();
    final subjectCtrl = TextEditingController(
      text: kind == 'outstanding_reminder'
          ? 'Payment Reminder: Outstanding Invoice'
          : kind == 'proforma_reminder'
              ? 'Payment Reminder: Proforma Invoice'
              : 'Follow-up Reminder: Quotation',
    );
    int intervalDays = kind == 'proforma_reminder' ? 2 : 7;
    int intervalHours = 0;
    // Follows the interval until the user picks a date.
    DateTime startDateTime = DateTime.now().add(Duration(days: intervalDays));
    bool startPicked = false;
    String customerId = '';
    String customerName = '';
    String mobile = '';
    TextEditingController? custFieldCtrl;
    List<Map<String, String>> customerOptions = [];

    showDialog(
      context: context,
      builder: (ctx) => StatefulBuilder(
        builder: (ctx, setDialogState) => AlertDialog(
          title: Text(kind == 'outstanding_reminder'
              ? 'Schedule Outstanding Reminder'
              : kind == 'proforma_reminder'
                  ? 'Schedule Proforma Reminder'
                  : 'Schedule Quotation Reminder'),
          content: SizedBox(
            width: 440,
            child: SingleChildScrollView(
              child: Column(
                mainAxisSize: MainAxisSize.min,
                children: [
                  StreamBuilder<QuerySnapshot<Map<String, dynamic>>>(
                    stream: FirebaseFirestore.instance
                        .collection('companies')
                        .doc(widget.companyId)
                        .collection('customers')
                        .limit(500)
                        .snapshots(),
                    builder: (context, custSnap) {
                      final custDocs = custSnap.data?.docs ?? [];
                      final options = custDocs.map((d) {
                        final data = d.data();
                        return {
                          'id': d.id,
                          'name': _customerName(data, d.id),
                          'email': _customerEmail(data),
                          'mobile': (data['phone'] ?? data['companyPhone'] ?? data['mobile'] ?? '').toString(),
                        };
                      }).toList();
                      customerOptions = options;
                      return Autocomplete<Map<String, String>>(
                        displayStringForOption: (o) => o['name'] ?? '',
                        optionsBuilder: (textEditingValue) {
                          final q = textEditingValue.text.trim().toLowerCase();
                          if (q.isEmpty) return options.take(25);
                          return options.where((o) =>
                              (o['name'] ?? '').toLowerCase().contains(q) ||
                              (o['email'] ?? '').toLowerCase().contains(q));
                        },
                        fieldViewBuilder: (ctx, ctrl, focus, onSubmit) {
                          custFieldCtrl = ctrl;
                          return TextField(
                            controller: ctrl,
                            focusNode: focus,
                            onChanged: (v) {
                              // Typing over a picked customer must not keep its id or mobile.
                              customerId = '';
                              customerName = v.trim();
                              mobile = '';
                            },
                            decoration: const InputDecoration(
                              labelText: 'Search Customer Name (CRM)',
                              prefixIcon: Icon(Icons.search, size: 18),
                            ),
                          );
                        },
                        onSelected: (opt) {
                          customerId = opt['id'] ?? '';
                          customerName = opt['name'] ?? '';
                          mobile = opt['mobile'] ?? '';
                          toCtrl.text = opt['email'] ?? '';
                        },
                      );
                    },
                  ),
                  const SizedBox(height: 8),
                  TextField(controller: toCtrl, decoration: const InputDecoration(labelText: 'Recipient Email *')),
                  const SizedBox(height: 8),
                  Row(
                    children: [
                      Expanded(child: TextField(controller: ccCtrl, decoration: const InputDecoration(labelText: 'CC'))),
                      const SizedBox(width: 8),
                      Expanded(child: TextField(controller: bccCtrl, decoration: const InputDecoration(labelText: 'BCC'))),
                    ],
                  ),
                  const SizedBox(height: 8),
                  StreamBuilder<QuerySnapshot<Map<String, dynamic>>>(
                    stream: FirebaseFirestore.instance
                        .collection('companies')
                        .doc(widget.companyId)
                        .collection(kind == 'quotation_reminder'
                            ? 'quotations'
                            : kind == 'proforma_reminder'
                                ? 'proforma_invoices'
                                : 'outstanding')
                        .limit(300)
                        .snapshots(),
                    builder: (context, qSnap) {
                      final docs = (qSnap.data?.docs ?? []).where((d) {
                        if (kind == 'outstanding_reminder') {
                          final bal = (d.data()['outstandingAmount'] as num?)?.toDouble() ?? 0.0;
                          return bal > 0;
                        }
                        return true;
                      }).toList();
                      final refOptions = docs.map((d) {
                        final data = d.data();
                        final numStr = (data['quoteNumber'] ??
                                data['quotationNumber'] ??
                                data['proformaNumber'] ??
                                data['invoiceNumber'] ??
                                '')
                            .toString()
                            .trim();
                        final cName = (data['clientName'] ?? data['customerName'] ?? '').toString().trim();
                        final cEmail = (data['contactEmail'] ?? data['clientEmail'] ?? data['email'] ?? '').toString().trim();
                        return {
                          'num': numStr,
                          'customerName': cName,
                          'email': cEmail,
                          'customerId': (data['customerId'] ?? '').toString(),
                        };
                      }).where((m) => m['num']!.isNotEmpty).toList();

                      return Autocomplete<Map<String, String>>(
                        displayStringForOption: (o) => o['num'] ?? '',
                        optionsBuilder: (val) {
                          final q = val.text.trim().toLowerCase();
                          if (q.isEmpty) return refOptions.take(25);
                          return refOptions.where((o) =>
                              (o['num'] ?? '').toLowerCase().contains(q) ||
                              (o['customerName'] ?? '').toLowerCase().contains(q));
                        },
                        fieldViewBuilder: (ctx, ctrl, focus, onSubmit) => TextField(
                          controller: ctrl,
                          focusNode: focus,
                          onChanged: (v) => refCtrl.text = v,
                          decoration: InputDecoration(
                            labelText: kind == 'quotation_reminder'
                                ? 'Quotation No.'
                                : kind == 'proforma_reminder'
                                    ? 'Proforma Invoice No.'
                                    : 'Invoice No. (Outstanding)',
                            prefixIcon: const Icon(Icons.search, size: 18),
                          ),
                        ),
                        onSelected: (sel) {
                          refCtrl.text = sel['num'] ?? '';
                          // Replace every customer field, so nothing is left over from
                          // an earlier choice and sent to the wrong customer.
                          final match = findReminderCustomer(
                            customerOptions,
                            id: sel['customerId'] ?? '',
                            name: sel['customerName'] ?? '',
                          );
                          customerName = (sel['customerName'] ?? '').isNotEmpty
                              ? sel['customerName']!
                              : (match?['name'] ?? '');
                          custFieldCtrl?.text = customerName;
                          customerId = (sel['customerId'] ?? '').isNotEmpty
                              ? sel['customerId']!
                              : (match?['id'] ?? '');
                          mobile = match?['mobile'] ?? '';
                          toCtrl.text = (sel['email'] ?? '').isNotEmpty
                              ? sel['email']!
                              : (match?['email'] ?? '');
                        },
                      );
                    },
                  ),
                  const SizedBox(height: 8),
                  TextField(controller: subjectCtrl, decoration: const InputDecoration(labelText: 'Subject')),
                  const SizedBox(height: 8),
                  DropdownButtonFormField<int>(
                    initialValue: intervalHours > 0 ? -1 : intervalDays,
                    decoration: const InputDecoration(labelText: 'Reminder Interval'),
                    items: const [
                      DropdownMenuItem(value: -1, child: Text('Hourly (1 hour)')),
                      DropdownMenuItem(value: 1, child: Text('Daily (1 day)')),
                      DropdownMenuItem(value: 2, child: Text('Alternate-day (2 days)')),
                      DropdownMenuItem(value: 3, child: Text('Every 3 days')),
                      DropdownMenuItem(value: 7, child: Text('Weekly (7 days)')),
                      DropdownMenuItem(value: 30, child: Text('Monthly (30 days)')),
                    ],
                    onChanged: (v) => setDialogState(() {
                      if (v == -1) {
                        intervalHours = 1;
                        intervalDays = 0;
                      } else {
                        intervalHours = 0;
                        intervalDays = v ?? 2;
                      }
                      if (!startPicked) {
                        startDateTime = DateTime.now().add(
                          intervalHours > 0 ? Duration(hours: intervalHours) : Duration(days: intervalDays),
                        );
                      }
                    }),
                  ),
                  const SizedBox(height: 8),
                  ListTile(
                    contentPadding: EdgeInsets.zero,
                    title: const Text('Start Date & Time', style: TextStyle(fontSize: 13)),
                    subtitle: Text('$startDateTime'.split('.').first),
                    trailing: const Icon(Icons.schedule),
                    onTap: () async {
                      final d = await showDatePicker(
                        context: ctx,
                        initialDate: startDateTime,
                        firstDate: DateTime.now().subtract(const Duration(days: 1)),
                        lastDate: DateTime.now().add(const Duration(days: 365)),
                      );
                      if (d == null || !ctx.mounted) return;
                      final t = await showTimePicker(
                        context: ctx,
                        initialTime: TimeOfDay.fromDateTime(startDateTime),
                      );
                      if (!ctx.mounted) return;
                      setDialogState(() {
                        startPicked = true;
                        startDateTime = DateTime(d.year, d.month, d.day, t?.hour ?? 9, t?.minute ?? 0);
                      });
                    },
                  ),
                ],
              ),
            ),
          ),
          actions: [
            TextButton(onPressed: () => Navigator.of(ctx).pop(), child: const Text('Cancel')),
            ElevatedButton(
              onPressed: () async {
                if (toCtrl.text.trim().isEmpty) return;
                final next = startDateTime;
                final refNo = refCtrl.text.trim();
                if (kind == 'proforma_reminder' &&
                    MicrosoftEmailApi.isOutlookFollowupWorkspace(widget.companyId)) {
                  try {
                    if (intervalHours > 0) {
                      throw StateError('Choose an interval of at least one day for Outlook.');
                    }
                    final result = await MicrosoftEmailApi().scheduleProformaReminder(
                      companyId: widget.companyId,
                      proformaNumber: refNo,
                      to: toCtrl.text.trim(),
                      cc: ccCtrl.text.trim(),
                      bcc: bccCtrl.text.trim(),
                      subject: subjectCtrl.text.trim(),
                      body: 'Dear Customer,\n\nThis is a gentle reminder regarding $refNo.\n\n$_signature',
                      intervalDays: intervalDays,
                      scheduledAt: next,
                    );
                    if (result['managed'] != true || result['scheduled'] != true) {
                      throw StateError('Outlook proforma reminders are not enabled.');
                    }
                    if (ctx.mounted) Navigator.of(ctx).pop();
                  } catch (e) {
                    if (ctx.mounted) ScaffoldMessenger.of(ctx).showSnackBar(
                      SnackBar(content: Text('Reminder could not be scheduled: $e')),
                    );
                  }
                  return;
                }
                final quotationFollowUps = kind == 'quotation_reminder'
                    ? [
                        {
                          'subject': 'Follow-up 1: Quotation $refNo Review & Confirmation',
                          'body': 'Dear Customer,\n\nWe hope you had a chance to review our quotation $refNo. Please let us know if you need any additional details.\n\n$_signature',
                        },
                        {
                          'subject': 'Follow-up 2: Technical or Commercial Clarifications ($refNo)',
                          'body': 'Dear Customer,\n\nChecking in regarding quotation $refNo. We would be glad to clarify any technical specifications or commercial terms.\n\n$_signature',
                        },
                        {
                          'subject': 'Follow-up 3: Production Slot & Delivery Schedule ($refNo)',
                          'body': 'Dear Customer,\n\nWe are planning our upcoming production schedule and wanted to check if you are ready to proceed with quotation $refNo.\n\n$_signature',
                        },
                        {
                          'subject': 'Final Follow-up: Quotation $refNo Validity & Next Steps',
                          'body': 'Dear Customer,\n\nThis is our final follow-up regarding quotation $refNo before its validity window closes. Please reach out if you would like us to extend or revise it.\n\n$_signature',
                        },
                      ]
                    : null;
                await FirebaseFirestore.instance
                    .collection('companies')
                    .doc(widget.companyId)
                    .collection('email_queue')
                    .add({
                  'companyId': widget.companyId,
                  'kind': kind,
                  'toEmail': toCtrl.text.trim(),
                  'ccEmail': ccCtrl.text.trim(),
                  'bccEmail': bccCtrl.text.trim(),
                  'invoiceNumber': refNo,
                  if (customerId.isNotEmpty) 'customerId': customerId,
                  if (customerName.isNotEmpty) 'customerName': customerName,
                  if (mobile.trim().isNotEmpty) 'mobile': mobile.trim(),
                  'subject': quotationFollowUps != null ? quotationFollowUps[0]['subject'] : subjectCtrl.text.trim(),
                  'body': quotationFollowUps != null ? quotationFollowUps[0]['body'] : 'Dear Customer,\n\nThis is a gentle reminder regarding $refNo.\n\n$_signature',
                  'intervalDays': intervalDays,
                  'intervalHours': intervalHours,
                  if (kind == 'quotation_reminder') 'maxReminders': 4,
                  if (quotationFollowUps != null) 'quotationFollowUps': quotationFollowUps,
                  'scheduledAt': Timestamp.fromDate(next),
                  'status': 'pending',
                  'reminderCount': 0,
                  'createdAt': FieldValue.serverTimestamp(),
                });
                if (ctx.mounted) Navigator.of(ctx).pop();
              },
              child: const Text('Schedule'),
            ),
          ],
        ),
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      appBar: AppBar(
        title: const Text('Reminder Management'),
        actions: [
          TextButton.icon(
            onPressed: () => _openScheduleDialog(kind: 'outstanding_reminder'),
            icon: const Icon(Icons.add_alarm),
            label: const Text('Outstanding'),
          ),
          TextButton.icon(
            onPressed: () => _openScheduleDialog(kind: 'proforma_reminder'),
            icon: const Icon(Icons.receipt_long),
            label: const Text('Proforma'),
          ),
          TextButton.icon(
            onPressed: () => _openScheduleDialog(kind: 'quotation_reminder'),
            icon: const Icon(Icons.request_quote_outlined),
            label: const Text('Quotation'),
          ),
        ],
      ),
      body: Column(
        children: [
          Padding(
            padding: const EdgeInsets.all(12),
            child: Wrap(
              spacing: 8,
              children: ['all', 'pending', 'sent', 'failed', 'paused', 'completed', 'needs_review', 'cancelled']
                  .map((s) => ChoiceChip(
                        label: Text(s.toUpperCase()),
                        selected: _filter == s,
                        onSelected: (_) => setState(() => _filter = s),
                      ))
                  .toList(),
            ),
          ),
          Expanded(
            child: StreamBuilder<QuerySnapshot<Map<String, dynamic>>>(
              stream: FirebaseFirestore.instance
                  .collection('companies')
                  .doc(widget.companyId)
                  .collection('email_queue')
                  .orderBy('createdAt', descending: true)
                  .limit(200)
                  .snapshots(),
              builder: (context, snap) {
                if (!snap.hasData) return const Center(child: CircularProgressIndicator());
                final docs = snap.data!.docs.where((d) {
                  if (_filter == 'all') return true;
                  return _displayStatus(d.data()) == _filter;
                }).toList();
                if (docs.isEmpty) return const Center(child: Text('No reminders found.'));
                return ListView.separated(
                  padding: const EdgeInsets.all(12),
                  itemCount: docs.length,
                  separatorBuilder: (_, __) => const SizedBox(height: 8),
                  itemBuilder: (context, idx) {
                    final doc = docs[idx];
                    final d = doc.data();
                    final status = _displayStatus(d);
                    final outlook = _isOutlook(doc.id);
                    final canControl = !outlook || status == 'pending' || status == 'paused';
                    final kind = (d['kind'] ?? '').toString();
                    final to = (d['toEmail'] ?? '').toString();
                    final count = d['reminderCount'] ?? 0;
                    return Card(
                      child: ListTile(
                        title: Text('${outlook ? 'Outlook • ' : ''}$kind • $to'),
                        subtitle: Text('Status: $status | Sent: $count | Subject: ${d['subject'] ?? ''}'),
                        trailing: Wrap(
                          spacing: 4,
                          children: [
                            if (status == 'pending')
                              IconButton(
                                tooltip: 'Pause',
                                icon: const Icon(Icons.pause_circle_outline),
                                onPressed: () => _updateStatus(doc.id, 'paused'),
                              ),
                            if (status == 'paused')
                              IconButton(
                                tooltip: 'Resume',
                                icon: const Icon(Icons.play_circle_outline),
                                onPressed: () => _updateStatus(doc.id, 'pending'),
                              ),
                            IconButton(
                              tooltip: 'Send WhatsApp',
                              icon: const Icon(Icons.chat_outlined, color: Colors.green, size: 18),
                              onPressed: () => _openWhatsApp(d),
                            ),
                            if (canControl) IconButton(
                              tooltip: 'Reschedule',
                              icon: const Icon(Icons.calendar_today, size: 18),
                              onPressed: () => _reschedule(context, doc.id),
                            ),
                            if (canControl && status != 'completed' && status != 'cancelled')
                              IconButton(
                                tooltip: 'Cancel',
                                icon: const Icon(Icons.cancel_outlined, color: Colors.red),
                                onPressed: () => _updateStatus(doc.id, 'cancelled'),
                              ),
                          ],
                        ),
                      ),
                    );
                  },
                );
              },
            ),
          ),
        ],
      ),
    );
  }
}
