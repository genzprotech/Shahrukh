import 'dart:math' as math;

import 'package:cloud_firestore/cloud_firestore.dart' hide average;
import 'package:fl_chart/fl_chart.dart';
import 'package:flutter/material.dart';
import 'package:intl/intl.dart';

import 'sales_intelligence_model.dart';
import 'sales_report_controller.dart';

final _currency = NumberFormat.currency(
  locale: 'en_IN',
  symbol: '₹',
  decimalDigits: 2,
);
final _quantity = NumberFormat('0.##');
final _monthFormat = DateFormat('MMM yyyy');
const _horizons = [1, 2, 3, 6, 9, 12];

class SalesIntelligenceScreen extends StatefulWidget {
  final SalesReportController controller;
  final String companyId;

  const SalesIntelligenceScreen({
    super.key,
    required this.controller,
    required this.companyId,
  });

  @override
  State<SalesIntelligenceScreen> createState() =>
      _SalesIntelligenceScreenState();
}

class _SalesIntelligenceScreenState extends State<SalesIntelligenceScreen> {
  String _section = 'Performance';
  int _page = 0;
  static const _pageSize = 20;
  SalesDimension _dimension = SalesDimension.customer;
  String _search = '';
  String _ranking = 'Sales value';
  String? _chosenForecast;
  int _horizon = 3;
  double _leadMonths = 1;
  String _manualStock = '';
  String _incoming = '';
  late Future<List<Map<String, dynamic>>> _stock;
  List<InvoiceData>? _forecastHistory;
  List<DemandForecast> _forecasts = [];

  @override
  void initState() {
    super.initState();
    _stock = _loadStock();
  }

  Future<List<Map<String, dynamic>>> _loadStock() async {
    final snapshot = await FirebaseFirestore.instance
        .collection('companies')
        .doc(widget.companyId)
        .collection('products')
        .get();
    return snapshot.docs
        .map((doc) => doc.data())
        .where(
          (data) =>
              data['isDeleted'] != true &&
              data['isActive'] != false &&
              data['trackInventory'] != false,
        )
        .toList();
  }

  @override
  Widget build(BuildContext context) {
    final history = widget.controller.allInvoices;
    final selected = widget.controller.filteredInvoices;
    // The controller replaces its invoice objects only after a data load.
    if (_forecastHistory == null ||
        _forecastHistory!.length != history.length ||
        !identical(_forecastHistory!.firstOrNull, history.firstOrNull)) {
      _forecastHistory = history;
      _forecasts = forecastDemand(history, DateTime.now());
    }
    return SingleChildScrollView(
      padding: const EdgeInsets.all(16),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Text(
            'Sales Intelligence',
            style: Theme.of(context).textTheme.headlineSmall,
          ),
          const SizedBox(height: 12),
          Wrap(
            spacing: 8,
            runSpacing: 6,
            children: [
              for (final section in [
                'Performance',
                'Customer retention',
                'Statistics',
                'Collections',
                'Demand & stock',
              ])
                ChoiceChip(
                  label: Text(section),
                  selected: _section == section,
                  onSelected: (_) => setState(() {
                    _section = section;
                    _page = 0;
                    _search = '';
                  }),
                ),
            ],
          ),
          const SizedBox(height: 16),
          switch (_section) {
            'Performance' => _performance(selected),
            'Customer retention' => _retention(history, selected),
            'Statistics' => _statistics(selected),
            'Collections' => _collections(selected),
            _ => _forecast(),
          },
        ],
      ),
    );
  }

  Widget _metric(String label, String value) => SizedBox(
    width: 210,
    child: Card(
      color: Colors.white,
      child: Padding(
        padding: const EdgeInsets.all(14),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Text(label, style: const TextStyle(fontSize: 12)),
            const SizedBox(height: 8),
            Text(value, style: Theme.of(context).textTheme.titleLarge),
          ],
        ),
      ),
    ),
  );

  Widget _searchField(String hint) => SizedBox(
    width: 280,
    child: TextField(
      key: ValueKey(_section),
      onChanged: (value) => setState(() {
        _search = value.trim().toLowerCase();
        _page = 0;
      }),
      decoration: InputDecoration(
        hintText: hint,
        prefixIcon: const Icon(Icons.search),
        border: const OutlineInputBorder(),
      ),
    ),
  );

  Widget _pager(int count) {
    final pages = math.max(1, (count / _pageSize).ceil());
    final page = _page.clamp(0, pages - 1);
    return Wrap(
      crossAxisAlignment: WrapCrossAlignment.center,
      children: [
        IconButton(
          tooltip: 'Previous page',
          onPressed: page > 0 ? () => setState(() => _page = page - 1) : null,
          icon: const Icon(Icons.chevron_left),
        ),
        Text('Page ${page + 1} of $pages · $count records'),
        IconButton(
          tooltip: 'Next page',
          onPressed: page + 1 < pages
              ? () => setState(() => _page = page + 1)
              : null,
          icon: const Icon(Icons.chevron_right),
        ),
      ],
    );
  }

  List<T> _visible<T>(List<T> rows) {
    final page = _page.clamp(0, math.max(0, (rows.length - 1) ~/ _pageSize));
    return rows.skip(page.toInt() * _pageSize).take(_pageSize).toList();
  }

  Widget _table(
    List<String> headers,
    List<List<String>> rows, {
    void Function(int)? onTap,
  }) => Card(
    color: Colors.white,
    child: SingleChildScrollView(
      scrollDirection: Axis.horizontal,
      child: DataTable(
        headingRowHeight: 48,
        dataRowMinHeight: 48,
        dataRowMaxHeight: 64,
        columnSpacing: 22,
        columns: [
          for (final header in headers)
            DataColumn(
              label: Text(
                header,
                style: const TextStyle(fontWeight: FontWeight.w600),
              ),
            ),
        ],
        rows: [
          for (var i = 0; i < rows.length; i++)
            DataRow(
              cells: [
                for (var j = 0; j < rows[i].length; j++)
                  DataCell(
                    ConstrainedBox(
                      constraints: BoxConstraints(maxWidth: j == 0 ? 250 : 160),
                      child: Tooltip(
                        message: rows[i][j],
                        child: Text(
                          rows[i][j],
                          maxLines: 3,
                          overflow: TextOverflow.ellipsis,
                        ),
                      ),
                    ),
                    onTap: onTap == null ? null : () => onTap(i),
                  ),
              ],
            ),
        ],
      ),
    ),
  );

  String _q(double? value) => value == null ? '—' : _quantity.format(value);

  Widget _performance(List<InvoiceData> invoices) {
    final all = salesPerformance(invoices, _dimension);
    final rows = all
        .where((row) => row.name.toLowerCase().contains(_search))
        .toList();
    if (_ranking == 'Quantity (Nos)') {
      rows.sort(
        (a, b) =>
            (b.quantities['Nos'] ?? 0).compareTo(a.quantities['Nos'] ?? 0),
      );
    } else if (_ranking == 'Quantity (Sets)') {
      rows.sort(
        (a, b) =>
            (b.quantities['Sets'] ?? 0).compareTo(a.quantities['Sets'] ?? 0),
      );
    } else if (_ranking == 'Invoice count') {
      rows.sort((a, b) => b.invoices.length.compareTo(a.invoices.length));
    }
    final page = _visible(rows);
    final total = all.fold<double>(0, (total, row) => total + row.sales);
    final positive = all.where((row) => row.sales > 0).toList();
    final paretoTotal = positive.fold<double>(
      0,
      (total, row) => total + row.sales,
    );
    final top = positive.take(10).toList();
    final largest = top.isEmpty ? 1.0 : top.first.sales;
    final cumulative = <SalesPerformance, double>{};
    double running = 0;
    for (final row in top) {
      running += row.sales;
      cumulative[row] = running;
    }
    final selectedMonths =
        invoices.map((invoice) => salesMonth(invoice.date)).toSet().toList()
          ..sort();
    final latest = selectedMonths.lastOrNull;
    final prior = latest == null
        ? null
        : DateTime(latest.year, latest.month - 1);
    String growth(SalesPerformance row) {
      if (latest == null || !selectedMonths.contains(prior)) return '—';
      double monthly(DateTime month) => row.invoices
          .where((invoice) => salesMonth(invoice.date) == month)
          .fold<double>(0, (total, invoice) => total + invoice.totalAmount);
      final previous = monthly(prior!);
      return previous <= 0
          ? '—'
          : '${(100 * (monthly(latest) - previous) / previous).toStringAsFixed(1)}%';
    }

    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Wrap(
          spacing: 12,
          runSpacing: 8,
          crossAxisAlignment: WrapCrossAlignment.center,
          children: [
            DropdownButton<SalesDimension>(
              value: _dimension,
              items: [
                for (final dimension in SalesDimension.values)
                  DropdownMenuItem(
                    value: dimension,
                    child: Text(
                      dimension.name[0].toUpperCase() +
                          dimension.name.substring(1),
                    ),
                  ),
              ],
              onChanged: (value) => setState(() {
                _dimension = value!;
                _page = 0;
              }),
            ),
            _searchField('Search name or location'),
            DropdownButton<String>(
              value: _ranking,
              items:
                  [
                        'Sales value',
                        'Quantity (Nos)',
                        'Quantity (Sets)',
                        'Invoice count',
                      ]
                      .map(
                        (value) =>
                            DropdownMenuItem(value: value, child: Text(value)),
                      )
                      .toList(),
              onChanged: (value) => setState(() {
                _ranking = value!;
                _page = 0;
              }),
            ),
          ],
        ),
        Wrap(
          children: [
            _metric('Total sales', _currency.format(total)),
            _metric('Invoices', '${invoices.length}'),
            _metric(
              '${_dimension.name[0].toUpperCase() + _dimension.name.substring(1)} groups',
              '${all.length}',
            ),
          ],
        ),
        const SizedBox(height: 12),
        Text(
          'Pareto · top 10 by sales',
          style: Theme.of(context).textTheme.titleMedium,
        ),
        const SizedBox(height: 8),
        for (final row in top)
          Builder(
            builder: (context) {
              return Padding(
                padding: const EdgeInsets.symmetric(vertical: 5),
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(
                      '${row.name} · ${_currency.format(row.sales)} · cumulative ${(100 * cumulative[row]! / paretoTotal).toStringAsFixed(1)}%',
                    ),
                    const SizedBox(height: 4),
                    LinearProgressIndicator(
                      value: row.sales / largest,
                      minHeight: 9,
                    ),
                  ],
                ),
              );
            },
          ),
        const SizedBox(height: 16),
        _pager(rows.length),
        _table(
          [
            _dimension.name,
            'Invoices',
            'Customers',
            'Products',
            'Nos',
            'Sets',
            'Qty missing',
            'Basic sales',
            'GST',
            'Sales',
            'MoM growth',
            'Received',
            'Outstanding',
            'Payment missing',
          ],
          [
            for (final row in page)
              [
                row.name,
                '${row.invoices.length}',
                '${row.customers.length}',
                '${row.products.length}',
                _q(row.quantities['Nos']),
                _q(row.quantities['Sets']),
                '${row.missingQuantity}',
                row.basicRecorded == 0 ? '—' : _currency.format(row.basic),
                row.gstRecorded == 0 ? '—' : _currency.format(row.gst),
                _currency.format(row.sales),
                growth(row),
                _currency.format(row.received),
                _currency.format(row.balance),
                '${row.missingPayment}',
              ],
          ],
          onTap: (index) => _showGroup(page[index]),
        ),
      ],
    );
  }

  void _showGroup(SalesPerformance group) {
    final stats = MonthlySalesStatistics.fromInvoices(group.invoices);
    showDialog<void>(
      context: context,
      builder: (context) => AlertDialog(
        title: Text(group.name),
        content: SizedBox(
          width: 650,
          height: 420,
          child: ListView(
            children: [
              Text(
                'Monthly sales',
                style: Theme.of(context).textTheme.titleMedium,
              ),
              for (var i = 0; i < stats.months.length; i++)
                ListTile(
                  title: Text(_monthFormat.format(stats.months[i])),
                  trailing: Text(_currency.format(stats.sales[i])),
                ),
              const Divider(),
              Text('Invoices', style: Theme.of(context).textTheme.titleMedium),
              for (final invoice in group.invoices)
                ListTile(
                  title: Text('${invoice.invoiceNo} · ${invoice.customerName}'),
                  subtitle: Text(
                    '${invoice.productDescription} · ${DateFormat('dd MMM yyyy').format(invoice.date)}',
                  ),
                  trailing: Text(_currency.format(invoice.totalAmount)),
                ),
            ],
          ),
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(context),
            child: const Text('Close'),
          ),
        ],
      ),
    );
  }

  Widget _retention(List<InvoiceData> history, List<InvoiceData> selected) {
    final activity = customerActivity(history, selected);
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Text(
          'Monthly customer retention',
          style: Theme.of(context).textTheme.titleLarge,
        ),
        const SizedBox(height: 8),
        const Text(
          'New means first observed billed purchase in the available history. Repeat means a purchase in an earlier month. Inactive means previously observed customers with no purchase in that month. Counts use the full observed month, including when another report filter is active.',
        ),
        const SizedBox(height: 16),
        _table(
          [
            'Month',
            'New customers',
            'Repeat customers',
            'Active customers',
            'Inactive customers',
            'Repeat share',
          ],
          [
            for (final row in activity)
              [
                _monthFormat.format(row.month),
                '${row.newCustomers.length}',
                '${row.repeatCustomers.length}',
                '${row.newCustomers.length + row.repeatCustomers.length}',
                '${row.inactiveCustomers.length}',
                row.newCustomers.length + row.repeatCustomers.length == 0
                    ? '—'
                    : '${(100 * row.repeatCustomers.length / (row.newCustomers.length + row.repeatCustomers.length)).toStringAsFixed(1)}%',
              ],
          ],
          onTap: (index) => _showCustomerActivity(activity[index]),
        ),
      ],
    );
  }

  void _showCustomerActivity(MonthlyCustomerActivity row) {
    showDialog<void>(
      context: context,
      builder: (context) => AlertDialog(
        title: Text(_monthFormat.format(row.month)),
        content: SizedBox(
          width: 480,
          height: 420,
          child: ListView(
            children: [
              for (final entry in {
                'New': row.newCustomers,
                'Repeat': row.repeatCustomers,
                'Inactive': row.inactiveCustomers,
              }.entries)
                ExpansionTile(
                  title: Text('${entry.key} (${entry.value.length})'),
                  children: [
                    for (final name in entry.value.toList()..sort())
                      ListTile(dense: true, title: Text(name)),
                  ],
                ),
            ],
          ),
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(context),
            child: const Text('Close'),
          ),
        ],
      ),
    );
  }

  Widget _collections(List<InvoiceData> invoices) {
    final rows = monthlyCollections(invoices);
    final total = rows.fold<double>(0, (amount, row) => amount + row.received);
    final missing = rows.fold<int>(
      0,
      (total, row) => total + row.missingPayments,
    );
    final undated = rows.fold<int>(
      0,
      (total, row) => total + row.receiptsWithoutDate,
    );
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Text(
          'Monthly funds received',
          style: Theme.of(context).textTheme.titleLarge,
        ),
        const Text(
          'Recorded receipts are grouped by invoice month. Actual cash receipt dates are incomplete, so these figures measure amounts received against bills issued that month.',
        ),
        Wrap(
          children: [
            _metric('Total recorded receipts', _currency.format(total)),
            _metric(
              'Average per observed month',
              rows.isEmpty ? '—' : _currency.format(total / rows.length),
            ),
            _metric('Months', '${rows.length}'),
            _metric('Invoices with missing payments', '$missing'),
            _metric('Paid invoices without receipt date', '$undated'),
          ],
        ),
        const SizedBox(height: 12),
        _table(
          [
            'Invoice month',
            'Recorded receipts',
            'Missing payment records',
            'Paid invoices without receipt date',
          ],
          [
            for (final row in rows)
              [
                _monthFormat.format(row.month),
                _currency.format(row.received),
                '${row.missingPayments}',
                '${row.receiptsWithoutDate}',
              ],
          ],
        ),
      ],
    );
  }

  Widget _statistics(List<InvoiceData> invoices) {
    final stats = MonthlySalesStatistics.fromInvoices(invoices);
    if (stats.months.isEmpty) {
      return const Text('Select a period containing invoices.');
    }
    final cv = stats.mean == 0
        ? null
        : 100 * stats.deviation / stats.mean.abs();
    final bounds = [
      ...stats.sales,
      if (stats.lowerControl != null) stats.lowerControl!,
      if (stats.upperControl != null) stats.upperControl!,
    ];
    final lowest = bounds.reduce(math.min);
    final highest = bounds.reduce(math.max);
    final padding = math.max(1.0, (highest - lowest) / 10);
    final sorted = stats.sales.toList()..sort();
    final histogramMin = sorted.first;
    final histogramMax = sorted.last;
    final interval = math.max(1.0, (histogramMax - histogramMin) / 6);
    final histogram = List<int>.filled(6, 0);
    for (final value in sorted) {
      histogram[((value - histogramMin) / interval).floor().clamp(0, 5)]++;
    }
    final movingRanges = <double>[
      for (var i = 1; i < stats.months.length; i++)
        if (DateTime(stats.months[i - 1].year, stats.months[i - 1].month + 1) ==
            stats.months[i])
          (stats.sales[i] - stats.sales[i - 1]).abs(),
    ];
    final mrMean = average(movingRanges);
    final mrUcl = 3.267 * mrMean;
    final flagged = stats.lowerControl == null
        ? 0
        : stats.sales
              .where(
                (value) =>
                    value < stats.lowerControl! || value > stats.upperControl!,
              )
              .length;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Text(
          'Statistical process analysis',
          style: Theme.of(context).textTheme.titleLarge,
        ),
        const Text(
          'Monthly sales distribution and individuals control chart (I-MR estimated control limits). Sales variation is not a defect rate.',
        ),
        Wrap(
          children: [
            _metric('Average monthly sales', _currency.format(stats.mean)),
            _metric(
              'Sample standard deviation',
              _currency.format(stats.deviation),
            ),
            _metric(
              'Coefficient of variation',
              cv == null ? '—' : '${cv.toStringAsFixed(1)}%',
            ),
            _metric('Observed months', '${stats.months.length}'),
            _metric(
              'Outside control limits',
              stats.lowerControl == null ? '—' : '$flagged',
            ),
          ],
        ),
        const SizedBox(height: 14),
        Text(
          'Individuals control chart',
          style: Theme.of(context).textTheme.titleMedium,
        ),
        Text(
          'Center ${_currency.format(stats.mean)}  •  LCL ${stats.lowerControl == null ? '—' : _currency.format(stats.lowerControl)}  •  UCL ${stats.upperControl == null ? '—' : _currency.format(stats.upperControl)}',
        ),
        const SizedBox(height: 12),
        SizedBox(
          height: 280,
          child: LineChart(
            LineChartData(
              minX: 0,
              minY: (lowest - padding) / 100000,
              maxY: (highest + padding) / 100000,
              maxX: math.max(1, stats.sales.length - 1).toDouble(),
              lineBarsData: [
                LineChartBarData(
                  spots: [
                    for (var i = 0; i < stats.sales.length; i++)
                      FlSpot(i.toDouble(), stats.sales[i] / 100000),
                  ],
                  color: Colors.blue,
                  barWidth: 2,
                  dotData: const FlDotData(show: true),
                ),
              ],
              extraLinesData: ExtraLinesData(
                horizontalLines: [
                  HorizontalLine(
                    y: stats.mean / 100000,
                    color: Colors.green,
                    dashArray: [5, 4],
                  ),
                  if (stats.lowerControl != null)
                    HorizontalLine(
                      y: stats.lowerControl! / 100000,
                      color: Colors.red,
                      dashArray: [5, 4],
                    ),
                  if (stats.upperControl != null)
                    HorizontalLine(
                      y: stats.upperControl! / 100000,
                      color: Colors.red,
                      dashArray: [5, 4],
                    ),
                ],
              ),
              titlesData: FlTitlesData(
                topTitles: const AxisTitles(
                  sideTitles: SideTitles(showTitles: false),
                ),
                rightTitles: const AxisTitles(
                  sideTitles: SideTitles(showTitles: false),
                ),
                leftTitles: const AxisTitles(
                  axisNameWidget: Text('₹ lakh'),
                  sideTitles: SideTitles(showTitles: true, reservedSize: 55),
                ),
                bottomTitles: AxisTitles(
                  sideTitles: SideTitles(
                    showTitles: true,
                    interval: math
                        .max(1, (stats.months.length / 6).ceil())
                        .toDouble(),
                    getTitlesWidget: (value, meta) {
                      final index = value.round();
                      if (index < 0 || index >= stats.months.length) {
                        return const SizedBox.shrink();
                      }
                      return Text(
                        DateFormat('MMM yy').format(stats.months[index]),
                        style: const TextStyle(fontSize: 10),
                      );
                    },
                  ),
                ),
              ),
              borderData: FlBorderData(show: true),
            ),
          ),
        ),
        const SizedBox(height: 14),
        Text(
          'Monthly sales histogram',
          style: Theme.of(context).textTheme.titleMedium,
        ),
        _table(
          ['Range (₹ lakh)', 'Months'],
          [
            for (var i = 0; i < histogram.length; i++)
              [
                '${((histogramMin + i * interval) / 100000).toStringAsFixed(2)} – ${((histogramMin + (i + 1) * interval) / 100000).toStringAsFixed(2)}',
                '${histogram[i]}',
              ],
          ],
        ),
        if (movingRanges.isNotEmpty) ...[
          const SizedBox(height: 12),
          Text(
            'Moving range control (MR)',
            style: Theme.of(context).textTheme.titleMedium,
          ),
          Text(
            'Average change ${_currency.format(mrMean)} · UCL ${_currency.format(mrUcl)} · ${movingRanges.where((value) => value > mrUcl).length} outside limit',
          ),
          SizedBox(
            height: 160,
            child: LineChart(
              LineChartData(
                minX: 0,
                maxX: math.max(1, movingRanges.length - 1).toDouble(),
                minY: 0,
                maxY: math
                    .max(
                      1,
                      math.max(mrUcl, movingRanges.reduce(math.max)) /
                          100000 *
                          1.1,
                    )
                    .toDouble(),
                lineBarsData: [
                  LineChartBarData(
                    spots: [
                      for (var i = 0; i < movingRanges.length; i++)
                        FlSpot(i.toDouble(), movingRanges[i] / 100000),
                    ],
                    color: Colors.indigo,
                    barWidth: 2,
                  ),
                ],
                extraLinesData: ExtraLinesData(
                  horizontalLines: [
                    HorizontalLine(y: mrMean / 100000, color: Colors.green),
                    HorizontalLine(
                      y: mrUcl / 100000,
                      color: Colors.red,
                      dashArray: [5, 4],
                    ),
                  ],
                ),
                titlesData: const FlTitlesData(
                  topTitles: AxisTitles(
                    sideTitles: SideTitles(showTitles: false),
                  ),
                  rightTitles: AxisTitles(
                    sideTitles: SideTitles(showTitles: false),
                  ),
                  leftTitles: AxisTitles(
                    axisNameWidget: Text('₹ lakh'),
                    sideTitles: SideTitles(showTitles: true, reservedSize: 55),
                  ),
                  bottomTitles: AxisTitles(
                    sideTitles: SideTitles(showTitles: false),
                  ),
                ),
              ),
            ),
          ),
        ],
        const SizedBox(height: 14),
        _table(
          ['Month', 'Sales', 'Deviation from mean', 'Control limit signal'],
          [
            for (var i = 0; i < stats.months.length; i++)
              [
                _monthFormat.format(stats.months[i]),
                _currency.format(stats.sales[i]),
                _currency.format(stats.sales[i] - stats.mean),
                stats.lowerControl == null
                    ? 'Insufficient history'
                    : stats.sales[i] < stats.lowerControl! ||
                          stats.sales[i] > stats.upperControl!
                    ? 'Outside limits'
                    : 'Within limits',
              ],
          ],
        ),
        const SizedBox(height: 8),
        const Text(
          'Six Sigma capability (Cp/Cpk, DPMO and sigma level) requires actual quality measurements, defect opportunities and specification limits. Those inputs are unavailable in the sales invoice history.',
        ),
      ],
    );
  }

  String _forecastKey(DemandForecast item) =>
      '${normalizedSalesKey(item.product)}|${item.unit}';

  Widget _invertechComparison() {
    final models = [
      for (final key in [
        ...invertechModels,
        normalizedSalesKey(invertechCombinedName),
      ])
        ..._forecasts.where(
          (item) =>
              normalizedSalesKey(item.product) == key && item.unit == 'Nos',
        ),
    ];
    if (models.length < 3) return const SizedBox.shrink();
    final months = models.expand((item) => item.months).toSet().toList()
      ..sort();
    final values = [
      for (final model in models)
        Map<DateTime, double>.fromIterables(model.months, model.actuals),
    ];
    final last = models.last.lastMonth;
    final first = DateTime(last.year, last.month - 5);
    final history = widget.controller.allInvoices.where((invoice) {
      final month = salesMonth(invoice.date);
      return !month.isBefore(first) && !month.isAfter(last);
    }).toList();
    final receiptMonths =
        history.map((invoice) => salesMonth(invoice.date)).toSet().toList()
          ..sort();
    final receiptSeries = [
      for (final key in [
        ...invertechModels,
        normalizedSalesKey(invertechCombinedName),
      ])
        monthlyCollections(
          history.where((invoice) {
            final model = normalizedSalesKey(invoice.productDescription);
            return key == normalizedSalesKey(invertechCombinedName)
                ? invertechModels.contains(model)
                : model == key;
          }).toList(),
          months: receiptMonths,
        ),
    ];

    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Text(
          'Invertech 400 / 240 demand comparison',
          style: Theme.of(context).textTheme.titleMedium,
        ),
        const Text(
          'The two models are interchangeable. Combined demand adds their recorded monthly quantities; individual model forecasts remain available.',
        ),
        Wrap(
          children: [
            for (final model in models)
              _metric(model.product, '${_q(model.monthlyAverage)} Nos / month'),
          ],
        ),
        _table(
          ['Month', 'Invertech 400', 'Invertech 240', 'Combined'],
          [
            for (final month in months)
              [
                _monthFormat.format(month),
                for (final model in values) _q(model[month]),
              ],
            [
              'Monthly average',
              for (final model in models) _q(model.monthlyAverage),
            ],
          ],
        ),
        const SizedBox(height: 16),
        Text(
          'Monthly funds received against model invoices',
          style: Theme.of(context).textTheme.titleMedium,
        ),
        _table(
          ['Invoice month', 'Invertech 400', 'Invertech 240', 'Combined'],
          [
            for (var i = 0; i < receiptMonths.length; i++)
              [
                _monthFormat.format(receiptMonths[i]),
                for (final series in receiptSeries)
                  _currency.format(series[i].received),
              ],
            [
              'Monthly average',
              for (final series in receiptSeries)
                _currency.format(
                  average(series.map((row) => row.received).toList()),
                ),
            ],
            [
              'Missing payment records',
              for (final series in receiptSeries)
                '${series.fold<int>(0, (total, row) => total + row.missingPayments)}',
            ],
          ],
        ),
        const Text(
          'Receipts use the invoice month, because actual receipt dates are incomplete.',
        ),
        const SizedBox(height: 12),
        const Text(
          'Combined rows overlap individual models. Use either the combined forecast or the individual forecasts for stock planning.',
        ),
        const SizedBox(height: 20),
      ],
    );
  }

  Widget _forecast() {
    final rows = _forecasts
        .where((item) => item.product.toLowerCase().contains(_search))
        .toList();
    if (_forecasts.isEmpty) {
      return const Text(
        'No recorded quantities are available for forecasting.',
      );
    }
    final selected = _forecasts.firstWhere(
      (item) => _forecastKey(item) == _chosenForecast,
      orElse: () => _forecasts.first,
    );
    final page = _visible(rows);
    final next = DateTime(
      selected.lastMonth.year,
      selected.lastMonth.month + 1,
    );
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Text(
          'Demand forecast & stock planning',
          style: Theme.of(context).textTheme.titleLarge,
        ),
        Text(
          'History through ${_monthFormat.format(selected.lastMonth)} · Forecast begins ${_monthFormat.format(next)}.',
        ),
        const Text(
          'Six-month moving average of recorded billed quantities, by product and unit. Months with missing quantities are excluded; months with other imported bills and no observed sales of the product count as zero. Forecasts are indicative and assume comparable demand.',
        ),
        const SizedBox(height: 14),
        _invertechComparison(),
        Wrap(
          spacing: 12,
          runSpacing: 8,
          crossAxisAlignment: WrapCrossAlignment.center,
          children: [
            _searchField('Search product or model'),
            DropdownButton<int>(
              value: _horizon,
              items: [
                for (final horizon in _horizons)
                  DropdownMenuItem(
                    value: horizon,
                    child: Text('$horizon month${horizon == 1 ? '' : 's'}'),
                  ),
              ],
              onChanged: (value) => setState(() => _horizon = value!),
            ),
            SizedBox(
              width: 160,
              child: TextFormField(
                initialValue: '1',
                keyboardType: const TextInputType.numberWithOptions(
                  decimal: true,
                ),
                decoration: const InputDecoration(
                  labelText: 'Lead time (months)',
                  border: OutlineInputBorder(),
                ),
                onChanged: (value) {
                  final lead = double.tryParse(value);
                  if (lead != null && lead.isFinite && lead > 0 && lead <= 24) {
                    setState(() => _leadMonths = lead);
                  }
                },
              ),
            ),
          ],
        ),
        _pager(rows.length),
        _table(
          [
            'Product / model',
            'Unit',
            'Avg / month',
            '$_horizon-month demand',
            'Safety stock',
            'Stock target',
            'Months used',
            'Missing qty invoices',
            'Backtest MAE',
          ],
          [
            for (final item in page)
              [
                item.product,
                item.unit,
                item.sufficient ? _q(item.monthlyAverage) : 'Insufficient',
                item.sufficient ? _q(item.demand(_horizon)) : '—',
                item.sufficient && item.stockCandidate
                    ? '${item.safety(_leadMonths).ceil()}'
                    : '—',
                item.sufficient && item.stockCandidate
                    ? '${item.target(_horizon, _leadMonths).ceil()}'
                    : '—',
                '${item.actuals.length}/6',
                '${item.missingInvoices}',
                _q(item.backtestError),
              ],
          ],
          onTap: (index) => setState(() {
            _chosenForecast = _forecastKey(page[index]);
            _manualStock = '';
            _incoming = '';
          }),
        ),
        const SizedBox(height: 16),
        Text(
          'Selected product',
          style: Theme.of(context).textTheme.titleMedium,
        ),
        SizedBox(
          width: 500,
          child: DropdownButtonFormField<String>(
            initialValue: _forecastKey(selected),
            key: ValueKey(_forecastKey(selected)),
            isExpanded: true,
            decoration: const InputDecoration(border: OutlineInputBorder()),
            items: [
              for (final item in _forecasts)
                DropdownMenuItem(
                  value: _forecastKey(item),
                  child: Text(
                    '${item.product} (${item.unit})',
                    overflow: TextOverflow.ellipsis,
                  ),
                ),
            ],
            onChanged: (value) => setState(() {
              _chosenForecast = value;
              _manualStock = '';
              _incoming = '';
            }),
          ),
        ),
        const SizedBox(height: 12),
        if (!selected.sufficient)
          const Text(
            'At least three usable recent months and positive demand are required for a forecast.',
          )
        else ...[
          Wrap(
            children: [
              _metric(
                'Average monthly demand',
                '${_q(selected.monthlyAverage)} ${selected.unit}',
              ),
              _metric('Sample deviation', _q(selected.deviation)),
              _metric('Historical MAE', _q(selected.backtestError)),
              _metric('Usable months', '${selected.actuals.length}/6'),
            ],
          ),
          _table(
            ['Period', 'Recorded quantity'],
            [
              for (var i = 0; i < selected.months.length; i++)
                [
                  _monthFormat.format(selected.months[i]),
                  _q(selected.actuals[i]),
                ],
            ],
          ),
          const SizedBox(height: 12),
          _table(
            [
              'Horizon',
              'Through',
              'Expected demand',
              'Approx. variability range',
              'Stock target incl. buffer',
            ],
            [
              for (final horizon in _horizons)
                [
                  '$horizon months',
                  _monthFormat.format(
                    DateTime(next.year, next.month + horizon - 1),
                  ),
                  _q(selected.demand(horizon)),
                  '${_q(math.max(0, selected.demand(horizon) - selected.variability(horizon)))} – ${_q(selected.demand(horizon) + selected.variability(horizon))}',
                  selected.stockCandidate
                      ? '${selected.target(horizon, _leadMonths).ceil()}'
                      : '—',
                ],
            ],
          ),
          const SizedBox(height: 12),
          if (selected.stockCandidate)
            _stockPlan(selected)
          else
            const Text(
              'This description represents a service, rental, or generic item group. Stock planning requires an identifiable stock item.',
            ),
        ],
      ],
    );
  }

  Widget _stockPlan(
    DemandForecast selected,
  ) => FutureBuilder<List<Map<String, dynamic>>>(
    future: _stock,
    builder: (context, snapshot) {
      final matching = (snapshot.data ?? []).where((data) {
        if (normalizedSalesKey(data['name']?.toString() ?? '') !=
            normalizedSalesKey(selected.product)) {
          return false;
        }
        final unit = normalizedSalesKey(
          data['uom']?.toString() ?? data['unitOfMeasure']?.toString() ?? '',
        ).replaceAll('.', '');
        return selected.unit == 'Sets'
            ? ['set', 'sets'].contains(unit)
            : [
                'no',
                'nos',
                'pcs',
                'pc',
                'pieces',
                'piece',
                'each',
                'unit',
                'units',
              ].contains(unit);
      }).toList();
      final autoStock = matching.length == 1
          ? salesNumber(matching.single['stockOnHand'])
          : null;
      final manual = double.tryParse(_manualStock);
      final onHand = _manualStock.isEmpty
          ? autoStock
          : manual != null && manual.isFinite && manual >= 0
          ? manual
          : null;
      final incoming = double.tryParse(_incoming.isEmpty ? '0' : _incoming);
      final target = selected.target(_horizon, _leadMonths).ceil();
      final order =
          onHand != null &&
              incoming != null &&
              incoming.isFinite &&
              incoming >= 0
          ? math.max(0, target - onHand - incoming).ceil()
          : null;
      return Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Text(
            'Stock planning · ${selected.unit}',
            style: Theme.of(context).textTheme.titleMedium,
          ),
          Text(
            autoStock == null
                ? selected.product == invertechCombinedName
                      ? 'Enter combined on-hand and incoming stock for both interchangeable models.'
                      : 'Inventory match unavailable or ambiguous. Enter current stock to calculate suggested purchase.'
                : 'Current stock from matching inventory item: ${_q(autoStock)}. Override below if needed.',
          ),
          const SizedBox(height: 8),
          Wrap(
            spacing: 12,
            runSpacing: 8,
            children: [
              SizedBox(
                width: 200,
                child: TextFormField(
                  key: ValueKey('stock-${_forecastKey(selected)}'),
                  initialValue: _manualStock,
                  keyboardType: const TextInputType.numberWithOptions(
                    decimal: true,
                  ),
                  decoration: const InputDecoration(
                    labelText: 'Current stock override',
                    border: OutlineInputBorder(),
                  ),
                  onChanged: (value) => setState(() => _manualStock = value),
                ),
              ),
              SizedBox(
                width: 200,
                child: TextFormField(
                  key: ValueKey('incoming-${_forecastKey(selected)}'),
                  initialValue: _incoming,
                  keyboardType: const TextInputType.numberWithOptions(
                    decimal: true,
                  ),
                  decoration: const InputDecoration(
                    labelText: 'Incoming confirmed stock',
                    border: OutlineInputBorder(),
                  ),
                  onChanged: (value) => setState(() => _incoming = value),
                ),
              ),
            ],
          ),
          Wrap(
            children: [
              _metric(
                'Lead-time safety stock',
                '${selected.safety(_leadMonths).ceil()}',
              ),
              _metric(
                'Reorder level',
                '${selected.reorder(_leadMonths).ceil()}',
              ),
              _metric('Stock target', '$target'),
              _metric('Suggested purchase', order?.toString() ?? 'Enter stock'),
            ],
          ),
          const Text(
            'Safety stock = 1.645 × monthly sample deviation × √lead time. Target covers the longer of the selected horizon and lead time, plus safety stock. Suggested purchase subtracts on-hand and incoming stock. The variability band is an approximation, not a guaranteed service level.',
          ),
        ],
      );
    },
  );
}
