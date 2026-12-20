import 'package:flutter_test/flutter_test.dart';
import 'package:QUIK/modules/reports/sales_report/sales_report_controller.dart';
import 'package:QUIK/modules/reports/sales_report/sales_intelligence_model.dart';

InvoiceData invoice(
  int month,
  String customer,
  String product,
  String? qty, {
  double amount = 100,
  String state = 'Maharashtra',
  String city = 'Mumbai',
}) {
  return InvoiceData(
    invoiceNo: '$month-$customer-$product-$qty',
    date: DateTime(2026, month, 1),
    dueDate: DateTime(2026, month, 1),
    customerName: customer,
    productDescription: product,
    totalAmount: amount,
    paidAmount: amount / 2,
    type: InvoiceType.historical,
    sourceRow: {
      'Qty': qty,
      'State': state,
      'Location': city,
      'BASIC VALUE': 80,
      '18% GST': 20,
    },
  );
}

void main() {
  test(
    'monthly collections include zero months and identify undated receipts',
    () {
      final rows = [
        invoice(1, 'Acme', 'Invertech 400', '10 Nos', amount: 100),
        invoice(3, 'Acme', 'Invertech 240', '10 Nos', amount: 300),
      ];
      final months = monthlyCollections(
        rows,
        months: [DateTime(2026, 1), DateTime(2026, 2), DateTime(2026, 3)],
      );
      expect(months.map((row) => row.received), [50, 0, 150]);
      expect(
        average(months.map((row) => row.received).toList()),
        closeTo(200 / 3, 0.001),
      );
      expect(months.first.receiptsWithoutDate, 1);
      expect(months[1].receiptsWithoutDate, 0);
    },
  );

  test(
    'combined interchangeable model forecast sums monthly units without changing individual forecasts',
    () {
      final rows = [
        for (var month = 1; month <= 6; month++)
          invoice(month, 'Acme', 'Invertech 400', '10 Nos'),
        invoice(3, 'Acme', 'Invertech 240', '12 Nos'),
      ];
      final result = forecastDemand(rows, DateTime(2026, 7));
      final combined = result.singleWhere(
        (item) => item.product == invertechCombinedName,
      );
      expect(combined.actuals, [10, 10, 22, 10, 10, 10]);
      expect(combined.monthlyAverage, 12);
      expect(
        result
            .singleWhere((item) => item.product == 'Invertech 400')
            .monthlyAverage,
        10,
      );
      expect(
        result
            .singleWhere((item) => item.product == 'Invertech 240')
            .monthlyAverage,
        2,
      );
      expect(combined.deviation, greaterThan(0));
    },
  );

  test('performance groups preserve geography, units and monetary amounts', () {
    final rows = [
      invoice(1, 'Acme', 'Model A', '2 Nos'),
      invoice(1, ' ACME ', 'model a', '1 Set'),
      invoice(1, 'Beta', 'Model B', null, city: 'Pune'),
    ];
    final groups = salesPerformance(rows, SalesDimension.customer);
    expect(groups, hasLength(2));
    expect(groups.first.sales, 200);
    expect(groups.first.quantities, {'Nos': 2, 'Sets': 1});
    expect(groups.first.basic, 160);
    expect(groups.first.gst, 40);
    expect(salesPerformance(rows, SalesDimension.state), hasLength(1));
    expect(salesPerformance(rows, SalesDimension.city), hasLength(2));
    expect(groups.last.missingQuantity, 1);
  });

  test(
    'retention uses full observed month and excludes zero-value records',
    () {
      final rows = [
        invoice(1, 'Acme', 'Model A', '2 Nos'),
        invoice(1, 'Inactive', 'Model A', '1 No'),
        invoice(2, 'ACME', 'Model A', '1 No'),
        invoice(2, 'New', 'Model A', '1 No'),
        invoice(2, 'Zero', 'Model A', '1 No', amount: 0),
      ];
      final result = customerActivity(rows, [rows[2]]).single;
      expect(result.newCustomers, {'New'});
      expect(result.repeatCustomers, {'ACME'});
      expect(result.inactiveCustomers, {'Inactive'});
    },
  );

  test(
    'forecast excludes incomplete and unknown months and keeps unit series separate',
    () {
      final rows = [
        for (var m = 1; m <= 7; m++) invoice(m, 'Acme', 'Other', '1 No'),
        invoice(1, 'Acme', 'Model A', '6 Nos'),
        invoice(2, 'Acme', 'Model A', '6 Nos'),
        invoice(3, 'Acme', 'Model A', null),
        invoice(5, 'Acme', 'Model A', '6 Nos'),
        invoice(6, 'Acme', 'Model A', '2 Sets'),
        invoice(7, 'Acme', 'Model A', '100 Nos'),
      ];
      final forecast = forecastDemand(rows, DateTime(2026, 7, 20));
      final nos = forecast.singleWhere(
        (value) => value.product == 'Model A' && value.unit == 'Nos',
      );
      final sets = forecast.singleWhere(
        (value) => value.product == 'Model A' && value.unit == 'Sets',
      );
      expect(nos.lastMonth, DateTime(2026, 6));
      expect(nos.actuals, [6, 6, 0, 6, 0]);
      expect(nos.missingMonths, 1);
      expect(nos.missingInvoices, 1);
      expect(nos.monthlyAverage, closeTo(3.6, 0.0001));
      expect(nos.demand(3), closeTo(10.8, 0.0001));
      expect(sets.actuals, [0, 0, 0, 0, 2]);
      expect(nos.target(3, 1), greaterThan(nos.demand(3)));
    },
  );

  test(
    'control chart uses adjacent moving ranges and does not invent limits for gaps',
    () {
      final stats = MonthlySalesStatistics.fromInvoices([
        invoice(1, 'A', 'P', '1 No', amount: 100),
        invoice(2, 'A', 'P', '1 No', amount: 200),
        invoice(3, 'A', 'P', '1 No', amount: 300),
      ]);
      expect(stats.mean, 200);
      expect(stats.deviation, 100);
      expect(stats.upperControl, closeTo(200 + 300 / 1.128, 0.0001));
      final gap = MonthlySalesStatistics.fromInvoices([
        invoice(1, 'A', 'P', '1 No'),
        invoice(3, 'A', 'P', '1 No'),
      ]);
      expect(gap.upperControl, isNull);
    },
  );
}
