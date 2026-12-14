import 'dart:convert';
import 'dart:typed_data';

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

  test(
    'validates base64 attachment sizes and the combined attachment limit',
    () {
      expect(
        () => MicrosoftEmailApi.validateAttachments([
          {
            'filename': 'a.pdf',
            'contentBase64': base64Encode(
              Uint8List(QuotationMailService.maxSingleAttachmentBytes),
            ),
          },
          {'filename': 'b.pdf', 'size': 2 * 1024 * 1024},
        ]),
        returnsNormally,
      );

      expect(
        () => MicrosoftEmailApi.validateAttachments([
          {
            'filename': 'too_big.pdf',
            'contentBase64': base64Encode(
              Uint8List(QuotationMailService.maxSingleAttachmentBytes + 1),
            ),
          },
        ]),
        throwsStateError,
      );

      expect(
        () => MicrosoftEmailApi.validateAttachments([
          {'filename': 'a.pdf', 'size': 13 * 1024 * 1024},
          {'filename': 'b.pdf', 'size': 13 * 1024 * 1024},
        ]),
        throwsStateError,
      );
    },
  );
}
