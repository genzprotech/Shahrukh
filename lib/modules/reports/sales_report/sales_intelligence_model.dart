import 'dart:math' as math;

import 'sales_report_controller.dart';

String normalizedSalesKey(String value) =>
    value.trim().replaceAll(RegExp(r'\s+'), ' ').toLowerCase();

String _headerKey(String value) =>
    value.toUpperCase().replaceAll(RegExp(r'[^A-Z0-9]'), '');

Object? salesSourceField(InvoiceData invoice, String header) {
  final key = _headerKey(header);
  for (final entry in invoice.sourceRow.entries) {
    if (_headerKey(entry.key) == key) return entry.value;
  }
  return null;
}

double? salesNumber(Object? value) {
  if (value is num) return value.isFinite ? value.toDouble() : null;
  final number = double.tryParse(
    value?.toString().replaceAll(',', '').trim() ?? '',
  );
  return number != null && number.isFinite ? number : null;
}

class RecordedQuantity {
  final double value;
  final String unit;

  const RecordedQuantity(this.value, this.unit);

  static RecordedQuantity? fromInvoice(InvoiceData invoice) {
    final raw = salesSourceField(invoice, 'Qty')?.toString().trim() ?? '';
    final match = RegExp(
      r'^(\d+(?:\.\d+)?)\s*(no[s]?|set[s]?|pcs?|pieces?)?$',
      caseSensitive: false,
    ).firstMatch(raw);
    if (match == null) return null;
    final amount = double.tryParse(match.group(1)!);
    if (amount == null || !amount.isFinite || amount < 0) return null;
    final unit = (match.group(2) ?? 'nos').toLowerCase().startsWith('set')
        ? 'Sets'
        : 'Nos';
    return RecordedQuantity(amount, unit);
  }
}

DateTime salesMonth(DateTime date) => DateTime(date.year, date.month);

enum SalesDimension { customer, product, state, city }

class SalesPerformance {
  final String name;
  final List<InvoiceData> invoices = [];
  final Set<String> customers = {};
  final Set<String> products = {};
  double sales = 0;
  double received = 0;
  double balance = 0;
  double basic = 0;
  double gst = 0;
  int basicRecorded = 0;
  int gstRecorded = 0;
  int missingPayment = 0;
  int missingQuantity = 0;
  final Map<String, double> quantities = {};

  SalesPerformance(this.name);

  void add(InvoiceData invoice) {
    invoices.add(invoice);
    customers.add(normalizedSalesKey(invoice.customerName));
    if (invoice.productDescription.trim().isNotEmpty) {
      products.add(normalizedSalesKey(invoice.productDescription));
    }
    sales += invoice.totalAmount;
    if (invoice.paymentDataAvailable) {
      received += invoice.paidAmount;
      balance += invoice.balanceAmount;
    } else {
      missingPayment++;
    }
    final basicValue = salesNumber(salesSourceField(invoice, 'BASIC VALUE'));
    final gstValue = salesNumber(salesSourceField(invoice, '18% GST'));
    if (basicValue != null) {
      basic += basicValue;
      basicRecorded++;
    }
    if (gstValue != null) {
      gst += gstValue;
      gstRecorded++;
    }
    final quantity = RecordedQuantity.fromInvoice(invoice);
    if (quantity == null) {
      missingQuantity++;
    } else {
      quantities.update(
        quantity.unit,
        (value) => value + quantity.value,
        ifAbsent: () => quantity.value,
      );
    }
  }
}

List<SalesPerformance> salesPerformance(
  List<InvoiceData> invoices,
  SalesDimension dimension,
) {
  final groups = <String, SalesPerformance>{};
  for (final invoice in invoices) {
    final raw = switch (dimension) {
      SalesDimension.customer => invoice.customerName,
      SalesDimension.product => invoice.productDescription,
      SalesDimension.state =>
        salesSourceField(invoice, 'State')?.toString() ?? '',
      SalesDimension.city =>
        salesSourceField(invoice, 'Location')?.toString() ?? '',
    };
    final name = raw.trim().isEmpty ? 'Unspecified' : raw.trim();
    final cityState =
        salesSourceField(invoice, 'State')?.toString().trim() ?? '';
    final label =
        dimension == SalesDimension.city &&
            cityState.isNotEmpty &&
            name != 'Unspecified'
        ? '$name, $cityState'
        : name;
    groups
        .putIfAbsent(normalizedSalesKey(label), () => SalesPerformance(label))
        .add(invoice);
  }
  return groups.values.toList()..sort((a, b) => b.sales.compareTo(a.sales));
}

class MonthlyCustomerActivity {
  final DateTime month;
  final Set<String> newCustomers;
  final Set<String> repeatCustomers;
  final Set<String> inactiveCustomers;

  const MonthlyCustomerActivity(
    this.month,
    this.newCustomers,
    this.repeatCustomers,
    this.inactiveCustomers,
  );
}

List<MonthlyCustomerActivity> customerActivity(
  List<InvoiceData> history,
  List<InvoiceData> selected,
) {
  final firstSeen = <String, DateTime>{};
  final names = <String, String>{};
  for (final invoice in history.where((invoice) => invoice.totalAmount > 0)) {
    final name = invoice.customerName.trim();
    if (name.isEmpty) continue;
    final key = normalizedSalesKey(name);
    final month = salesMonth(invoice.date);
    names[key] = name;
    if (firstSeen[key] == null || month.isBefore(firstSeen[key]!)) {
      firstSeen[key] = month;
    }
  }
  final active = <DateTime, Set<String>>{
    for (final invoice in selected) salesMonth(invoice.date): <String>{},
  };
  for (final invoice in history) {
    final keys = active[salesMonth(invoice.date)];
    if (keys != null &&
        invoice.totalAmount > 0 &&
        invoice.customerName.trim().isNotEmpty) {
      keys.add(normalizedSalesKey(invoice.customerName));
    }
  }
  final months = active.keys.toList()..sort();
  return [
    for (final month in months)
      MonthlyCustomerActivity(
        month,
        {
          for (final key in active[month]!)
            if (firstSeen[key] == month) names[key] ?? key,
        },
        {
          for (final key in active[month]!)
            if (firstSeen[key]?.isBefore(month) == true) names[key] ?? key,
        },
        {
          for (final key in firstSeen.keys)
            if (firstSeen[key]!.isBefore(month) &&
                !active[month]!.contains(key))
              names[key] ?? key,
        },
      ),
  ];
}

double average(List<double> values) =>
    values.isEmpty ? 0 : values.reduce((a, b) => a + b) / values.length;

double sampleDeviation(List<double> values) {
  if (values.length < 2) return 0;
  final mean = average(values);
  return math.sqrt(
    values.fold<double>(0, (sum, value) => sum + math.pow(value - mean, 2)) /
        (values.length - 1),
  );
}

class MonthlySalesStatistics {
  final List<DateTime> months;
  final List<double> sales;
  final double mean;
  final double deviation;
  final double? lowerControl;
  final double? upperControl;

  MonthlySalesStatistics._(
    this.months,
    this.sales,
    this.mean,
    this.deviation,
    this.lowerControl,
    this.upperControl,
  );

  factory MonthlySalesStatistics.fromInvoices(List<InvoiceData> invoices) {
    final byMonth = <DateTime, double>{};
    for (final invoice in invoices) {
      byMonth.update(
        salesMonth(invoice.date),
        (value) => value + invoice.totalAmount,
        ifAbsent: () => invoice.totalAmount,
      );
    }
    final months = byMonth.keys.toList()..sort();
    final values = months.map((month) => byMonth[month]!).toList();
    final mean = average(values);
    final movingRanges = [
      for (var i = 1; i < months.length; i++)
        if (DateTime(months[i - 1].year, months[i - 1].month + 1) == months[i])
          (values[i] - values[i - 1]).abs(),
    ];
    final sigma = average(movingRanges) / 1.128;
    return MonthlySalesStatistics._(
      months,
      values,
      mean,
      sampleDeviation(values),
      movingRanges.isEmpty ? null : mean - 3 * sigma,
      movingRanges.isEmpty ? null : mean + 3 * sigma,
    );
  }
}

class DemandForecast {
  final String product;
  final String unit;
  final DateTime lastMonth;
  final List<DateTime> months;
  final List<double> actuals;
  final int missingMonths;
  final int missingInvoices;
  final double monthlyAverage;
  final double deviation;
  final double? backtestError;

  const DemandForecast({
    required this.product,
    required this.unit,
    required this.lastMonth,
    required this.months,
    required this.actuals,
    required this.missingMonths,
    required this.missingInvoices,
    required this.monthlyAverage,
    required this.deviation,
    required this.backtestError,
  });

  bool get sufficient => actuals.length >= 3 && monthlyAverage > 0;
  double demand(int horizon) => monthlyAverage * horizon;
  double safety(double lead) => 1.645 * deviation * math.sqrt(lead);
  double reorder(double lead) => monthlyAverage * lead + safety(lead);
  double target(int horizon, double lead) =>
      monthlyAverage * math.max(horizon.toDouble(), lead) + safety(lead);

  // Approximate demand variability band, rather than a calibrated prediction interval.
  double variability(int horizon) => 1.96 * deviation * math.sqrt(horizon);
  bool get stockCandidate {
    final name = normalizedSalesKey(product);
    return !RegExp(
      r'(^|\b)(rental|rent|hire|service|spares?|accessories|unspecified)(\b|$)',
    ).hasMatch(name);
  }
}

const invertechCombinedName = 'Invertech 400 + Invertech 240 (combined)';
const invertechModels = ['invertech 400', 'invertech 240'];

List<DemandForecast> forecastDemand(List<InvoiceData> history, DateTime now) {
  final current = salesMonth(now);
  final completed = history
      .where((invoice) => salesMonth(invoice.date).isBefore(current))
      .toList();
  final months =
      completed.map((invoice) => salesMonth(invoice.date)).toSet().toList()
        ..sort();
  if (months.isEmpty) return [];
  final latest = months.last;
  final trainingStart = DateTime(latest.year, latest.month - 5);
  final trainingMonths = months
      .where((month) => !month.isBefore(trainingStart))
      .toList();
  final byProduct = <String, List<InvoiceData>>{};
  for (final invoice in completed.where(
    (invoice) =>
        invoice.totalAmount > 0 && invoice.productDescription.trim().isNotEmpty,
  )) {
    byProduct
        .putIfAbsent(normalizedSalesKey(invoice.productDescription), () => [])
        .add(invoice);
  }
  final combinedKey = normalizedSalesKey(invertechCombinedName);
  if (invertechModels.every(byProduct.containsKey)) {
    byProduct[combinedKey] = [
      for (final model in invertechModels) ...byProduct[model]!,
    ];
  }
  final result = <DemandForecast>[];
  for (final product in byProduct.entries) {
    final invoices = product.value;
    final name = product.key == combinedKey
        ? invertechCombinedName
        : invoices.first.productDescription.trim();
    final quantities = <String, Map<DateTime, double>>{};
    final unknownMonths = <DateTime>{};
    int missingInvoices = 0;
    for (final invoice in invoices) {
      final month = salesMonth(invoice.date);
      final quantity = RecordedQuantity.fromInvoice(invoice);
      if (quantity == null) {
        unknownMonths.add(month);
        if (!month.isBefore(trainingStart)) missingInvoices++;
      } else {
        final values = quantities.putIfAbsent(quantity.unit, () => {});
        values.update(
          month,
          (value) => value + quantity.value,
          ifAbsent: () => quantity.value,
        );
      }
    }
    if (quantities.isEmpty) {
      result.add(
        DemandForecast(
          product: name,
          unit: 'Unknown',
          lastMonth: latest,
          months: [],
          actuals: [],
          missingMonths: 6,
          missingInvoices: missingInvoices,
          monthlyAverage: 0,
          deviation: 0,
          backtestError: null,
        ),
      );
    }
    for (final entry in quantities.entries) {
      final validMonths = trainingMonths
          .where((month) => !unknownMonths.contains(month))
          .toList();
      final actuals = validMonths
          .map((month) => entry.value[month] ?? 0)
          .toList();
      final errors = <double>[];
      final knownHistory = months
          .where((month) => !unknownMonths.contains(month))
          .toList();
      for (var i = 3; i < knownHistory.length; i++) {
        final month = knownHistory[i];
        final prior = knownHistory.sublist(math.max(0, i - 6), i);
        final prediction = average(
          prior.map((date) => entry.value[date] ?? 0).toList(),
        );
        errors.add(((entry.value[month] ?? 0) - prediction).abs());
      }
      result.add(
        DemandForecast(
          product: name,
          unit: entry.key,
          lastMonth: latest,
          months: validMonths,
          actuals: actuals,
          missingMonths: 6 - validMonths.length,
          missingInvoices: missingInvoices,
          monthlyAverage: average(actuals),
          deviation: sampleDeviation(actuals),
          backtestError: errors.isEmpty ? null : average(errors),
        ),
      );
    }
  }
  return result..sort((a, b) => b.monthlyAverage.compareTo(a.monthlyAverage));
}

class MonthlyCollections {
  final DateTime month;
  double received = 0;
  int missingPayments = 0;
  int receiptsWithoutDate = 0;

  MonthlyCollections(this.month);

  void add(InvoiceData invoice) {
    if (!invoice.paymentDataAvailable) {
      missingPayments++;
      return;
    }
    received += invoice.paidAmount;
    if (invoice.paidAmount > 0 &&
        (salesSourceField(invoice, 'REC Date')?.toString().trim().isEmpty ??
            true)) {
      receiptsWithoutDate++;
    }
  }
}

List<MonthlyCollections> monthlyCollections(
  List<InvoiceData> invoices, {
  Iterable<DateTime> months = const [],
}) {
  final byMonth = <DateTime, MonthlyCollections>{
    for (final month in months)
      salesMonth(month): MonthlyCollections(salesMonth(month)),
  };
  for (final invoice in invoices) {
    final month = salesMonth(invoice.date);
    byMonth.putIfAbsent(month, () => MonthlyCollections(month)).add(invoice);
  }
  return byMonth.values.toList()..sort((a, b) => a.month.compareTo(b.month));
}
