import 'package:flutter_test/flutter_test.dart';
import 'package:QUIK/modules/finance/reminders/reminder_management_screen.dart';
import 'package:QUIK/modules/sales/quotations/quotation_mail_service.dart';

void main() {
  group('Reminder scheduling', () {
    test('nextReminderDate skips Sunday and moves to Monday', () {
      // 2026-12-17 (Thu) + 3 days = 2026-12-20 (Sun) -> moves to 2026-12-21 (Mon)
      final sent = DateTime(2026, 12, 17, 10, 0);
      final next = QuotationMailService.nextReminderDate(sent);
      expect(next.weekday, isNot(DateTime.sunday));
      expect(next.weekday, DateTime.monday);
    });
  });

  group('findReminderCustomer', () {
    const customers = [
      {'id': 'a', 'name': 'Acme', 'email': 'acme@example.com'},
      {'id': 'b', 'name': 'Beta', 'email': 'beta@example.com'},
    ];

    test('prefers the id and falls back to the name', () {
      expect(findReminderCustomer(customers, id: 'b', name: 'Acme')?['id'], 'b');
      expect(findReminderCustomer(customers, id: '', name: ' acme ')?['id'], 'a');
    });

    test('returns null when nothing matches', () {
      expect(findReminderCustomer(customers, id: '', name: ''), isNull);
      expect(findReminderCustomer(customers, id: 'x', name: 'Gamma'), isNull);
    });
  });
}
