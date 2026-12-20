import 'package:flutter_test/flutter_test.dart';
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
}
