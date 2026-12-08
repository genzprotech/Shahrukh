import 'package:flutter_test/flutter_test.dart';
import 'package:QUIK/modules/sales/quotations/quotation_mail_service.dart';

void main() {
  test('moves Sunday reminders to Monday', () {
    final friday = DateTime(2026, 12, 4);
    expect(
      QuotationMailService.nextReminderDate(friday).weekday,
      DateTime.monday,
    );
  });

  test('reminder period is exactly thirty calendar days', () {
    final sent = DateTime(2026, 1, 1);
    expect(
      QuotationMailService.isWithinReminderPeriod(sent, DateTime(2026, 1, 31)),
      isTrue,
    );
    expect(
      QuotationMailService.isWithinReminderPeriod(sent, DateTime(2026, 2, 1)),
      isFalse,
    );
  });
}
