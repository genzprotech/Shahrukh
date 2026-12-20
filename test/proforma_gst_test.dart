import 'package:flutter_test/flutter_test.dart';
import 'package:QUIK/modules/finance/proforma_invoice/proforma_gst.dart';

void main() {
  test('Maharashtra state name, code and GSTIN resolve consistently', () {
    expect(gstStateKey('Maharashtra'), '27');
    expect(gstStateKey('MH'), '27');
    expect(gstStateKey('', '27AAAAA0000A1Z0'), '27');
    expect(gstStateKey('Gujarat'), isNot('27'));
  });
  test(
    'GSTIN state takes priority and missing or invalid GSTIN uses customer state',
    () {
      expect(registeredGstState('27AAAAA0000A1Z0', 'Gujarat'), 'Maharashtra');
      expect(registeredGstState('24AAAAA0000A1Z0', 'Maharashtra'), 'Gujarat');
      expect(registeredGstState('04AAAAA0000A1Z0', ''), 'Chandigarh');
      expect(registeredGstState('', 'Maharashtra'), 'Maharashtra');
      expect(registeredGstState('invalid GSTIN', 'Gujarat'), 'Gujarat');
      expect(registeredGstState('', ''), '');
    },
  );
  test('Union Territory jurisdiction and interstate Maharashtra rules', () {
    for (final name in [
      'Chandigarh',
      'Daman and Diu',
      'Dadra and Nagar Haveli and Daman and Diu',
      'Lakshadweep',
      'Andaman and Nicobar Islands',
      'Ladakh',
    ]) {
      expect(isUtgstState(name), isTrue);
      expect(
        proformaGstRates(
          treatment: 'Domestic',
          interState: gstStateKey(name) != gstStateKey('Maharashtra'),
          nominalRate: 18,
        ).igst,
        18,
      );
    }
    for (final name in [
      'Delhi',
      'Puducherry',
      'Jammu and Kashmir',
      'Maharashtra',
    ]) {
      expect(isUtgstState(name), isFalse);
    }
    expect(gstStateKey('Daman and Diu'), gstStateKey('26'));
    expect(gstStateKey('Gujarat'), gstStateKey('24'));
  });
  test('domestic, merchant exporter and zero-rated classifications', () {
    for (final entry in [
      (
        treatment: 'Domestic',
        interState: false,
        expected: (cgst: 9.0, sgst: 9.0, igst: 0.0),
      ),
      (
        treatment: 'Domestic',
        interState: true,
        expected: (cgst: 0.0, sgst: 0.0, igst: 18.0),
      ),
      (
        treatment: merchantExporterTreatment,
        interState: false,
        expected: (cgst: 0.05, sgst: 0.05, igst: 0.0),
      ),
      (
        treatment: merchantExporterTreatment,
        interState: true,
        expected: (cgst: 0.0, sgst: 0.0, igst: 0.1),
      ),
      (
        treatment: 'SEZ - with IGST',
        interState: false,
        expected: (cgst: 0.0, sgst: 0.0, igst: 18.0),
      ),
      (
        treatment: 'Export - without IGST',
        interState: true,
        expected: (cgst: 0.0, sgst: 0.0, igst: 0.0),
      ),
    ]) {
      expect(
        proformaGstRates(
          treatment: entry.treatment,
          interState: entry.interState,
          nominalRate: 18,
        ),
        entry.expected,
      );
    }
  });
}
