import 'package:flutter_test/flutter_test.dart';
import 'package:QUIK/modules/finance/proforma_invoice/proforma_mail.dart';

ProformaMail mail(Map<String, dynamic> data, {String companyName = 'Acme'}) =>
    ProformaMail(
      proformaNumber: 'PI/1/26-27',
      data: data,
      companyName: companyName,
    );

void main() {
  test('uses the rounded total that the PDF prints', () {
    final m = mail({'grandTotal': 1180.4, 'finalTotal': 1180.0});
    expect(m.body, contains('₹1180.00'));
    expect(m.reminderBody, contains('₹1180.00'));
    expect(mail({'grandTotal': '1,180.40'}).total, 1180.4);
  });

  test('signs with the workspace company name, or no name at all', () {
    expect(mail({}).body, endsWith('Regards,\nAcme'));
    expect(mail({}, companyName: '').body, endsWith('Regards,'));
  });

  test('schedules reminders only for proformas that are still open', () {
    expect(mail({'status': 'draft', 'finalTotal': 10}).needsReminder, isTrue);
    expect(mail({'status': 'Approved', 'finalTotal': 10}).needsReminder, isTrue);
    for (final status in ['Rejected', 'Cancelled', 'Converted']) {
      expect(mail({'status': status, 'finalTotal': 10}).needsReminder, isFalse);
    }
    expect(mail({'finalTotal': 0}).needsReminder, isFalse);
  });

  test('alternate-day reminder skips Sunday', () {
    final friday = DateTime(2026, 12, 18, 10);
    expect(
      ProformaMail.nextReminderDate(friday),
      DateTime(2026, 12, 21, 10),
    );
    expect(
      ProformaMail.nextReminderDate(DateTime(2026, 12, 21, 10)),
      DateTime(2026, 12, 23, 10),
    );
  });
}
