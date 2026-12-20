import 'dart:convert';

import 'package:cloud_firestore/cloud_firestore.dart';
import 'package:file_picker/file_picker.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';

class YearlyComparisonScreen extends StatefulWidget {
  final String companyId;

  const YearlyComparisonScreen({super.key, required this.companyId});

  @override
  State<YearlyComparisonScreen> createState() => _YearlyComparisonScreenState();
}

class _YearlyComparisonScreenState extends State<YearlyComparisonScreen> {
  static final int _currentFyStartYear =
      DateTime.now().month >= 4 ? DateTime.now().year : DateTime.now().year - 1;
  String _baseFy = _fyLabel(_currentFyStartYear - 1);
  String _compareFy = _fyLabel(_currentFyStartYear);
  bool _correspondingPeriodOnly = true; // Same months of each FY, up to the current month
  final int _maxMonthInPeriod = DateTime.now().month;
  String _drillTab = 'monthly'; // monthly, product, customer, geo, invertech, forecast

  static String _fyLabel(int startYear) =>
      '$startYear-${(startYear + 1).toString().substring(2)}';

  late final Stream<List<Map<String, dynamic>>> _pipelineStream =
      _pipelineOrdersStream();

  /// Open sales orders (not completed, cancelled or dispatched) make up the
  /// production pipeline, one row per line item.
  Stream<List<Map<String, dynamic>>> _pipelineOrdersStream() {
    return FirebaseFirestore.instance
        .collection('companies')
        .doc(widget.companyId)
        .collection('sales_orders')
        .snapshots()
        .map((snapshot) {
      final rows = <Map<String, dynamic>>[];
      for (final doc in snapshot.docs) {
        final data = doc.data();
        if (data['isDeleted'] == true) continue;
        final status = (data['status'] ?? 'draft').toString().toLowerCase();
        final dispatchStatus = (data['dispatchStatus'] ?? '').toString().toLowerCase();
        const closed = {'completed', 'cancelled', 'shipped', 'delivered', 'dispatched'};
        if (closed.contains(status) || closed.contains(dispatchStatus)) continue;

        final project = (data['customerName'] ?? data['clientName'] ?? '').toString().trim();
        final items = (data['items'] as List?) ?? const [];
        for (final raw in items.whereType<Map>()) {
          if (raw['isScopeItem'] == true) continue;
          final model = (raw['name'] ?? raw['productName'] ?? raw['description'] ?? '').toString().trim();
          final qty = (raw['quantity'] as num?)?.round() ?? 0;
          if (model.isEmpty || qty <= 0) continue;
          rows.add({
            'project': project.isEmpty ? '-' : project,
            'model': model,
            'qty': qty,
            'status': status.isEmpty ? '-' : '${status[0].toUpperCase()}${status.substring(1)}',
          });
        }
      }
      return rows;
    });
  }

  static const List<int> _fyMonths = [4, 5, 6, 7, 8, 9, 10, 11, 12, 1, 2, 3];
  static const Map<int, String> _monthNames = {
    4: 'Apr', 5: 'May', 6: 'Jun', 7: 'Jul', 8: 'Aug', 9: 'Sep',
    10: 'Oct', 11: 'Nov', 12: 'Dec', 1: 'Jan', 2: 'Feb', 3: 'Mar',
  };

  bool _inCorrespondingPeriod(int month) {
    if (!_correspondingPeriodOnly) return true;
    final idx = _fyMonths.indexOf(month);
    final maxIdx = _fyMonths.indexOf(_maxMonthInPeriod);
    return idx >= 0 && maxIdx >= 0 && idx <= maxIdx;
  }

  String _fmtInr(double val) => '₹${val.toStringAsFixed(2)}';

  String _fmtGrowth(double baseVal, double compVal) {
    final diff = compVal - baseVal;
    final pct = baseVal > 0 ? (diff / baseVal) * 100 : (compVal > 0 ? 100.0 : 0.0);
    final sign = diff >= 0 ? '+' : '';
    return '$sign${_fmtInr(diff)} ($sign${pct.toStringAsFixed(1)}%)';
  }

  Future<void> _exportCsv(
    Map<String, _FySummary> summaries,
    List<int> months,
  ) async {
    final b = summaries[_baseFy]!;
    final c = summaries[_compareFy]!;
    final buf = StringBuffer();
    buf.writeln('Metric,$_baseFy,$_compareFy,Diff,Growth %');
    void addRow(String name, double v1, double v2) {
      final diff = v2 - v1;
      final pct = v1 > 0 ? (diff / v1) * 100 : 0.0;
      buf.writeln('"$name",${v1.toStringAsFixed(2)},${v2.toStringAsFixed(2)},${diff.toStringAsFixed(2)},${pct.toStringAsFixed(2)}%');
    }

    addRow('Invoices', b.count.toDouble(), c.count.toDouble());
    addRow('Sales Before GST', b.taxable, c.taxable);
    addRow('GST Billed', b.gst, c.gst);
    addRow('Total Invoice Value', b.total, c.total);
    addRow('Payments Received', b.received, c.received);
    addRow('Outstanding Amount', b.outstanding, c.outstanding);
    addRow('Monthly Avg Sales', b.avgSales, c.avgSales);
    addRow('Monthly Avg Receipts', b.avgReceived, c.avgReceived);
    addRow('Invertech 240 Revenue', b.inv240Rev, c.inv240Rev);
    addRow('Invertech 400 Revenue', b.inv400Rev, c.inv400Rev);
    addRow('Invertech Combined Revenue', b.inv240Rev + b.inv400Rev, c.inv240Rev + c.inv400Rev);

    buf.writeln('\nMonth,$_baseFy Sales,$_compareFy Sales,$_baseFy Receipts,$_compareFy Receipts');
    for (final m in months) {
      final bm = b.byMonth[m] ?? _Bucket();
      final cm = c.byMonth[m] ?? _Bucket();
      buf.writeln('${_monthNames[m]},${bm.total.toStringAsFixed(2)},${cm.total.toStringAsFixed(2)},${bm.received.toStringAsFixed(2)},${cm.received.toStringAsFixed(2)}');
    }

    await FilePicker.platform.saveFile(
      dialogTitle: 'Export Yearly Comparison',
      fileName: 'yearly_comparison_${_baseFy}_vs_$_compareFy.csv',
      bytes: Uint8List.fromList(utf8.encode(buf.toString())),
    );
  }

  @override
  Widget build(BuildContext context) {
    return StreamBuilder<QuerySnapshot<Map<String, dynamic>>>(
      stream: FirebaseFirestore.instance
          .collection('companies')
          .doc(widget.companyId)
          .collection('tax_invoices')
          .snapshots(),
      builder: (context, snapshot) {
        if (snapshot.hasError) {
          return Center(child: Text('Error: ${snapshot.error}', style: const TextStyle(color: Colors.red)));
        }
        if (!snapshot.hasData) {
          return const Center(child: CircularProgressIndicator());
        }

        final docs = snapshot.data!.docs.where((d) => d.data()['isDeleted'] != true).toList();
        final availableFys = docs
            .map((d) => (d.data()['financialYear'] ?? '').toString())
            .where((fy) => fy.isNotEmpty)
            .toSet()
            .toList()
          ..sort();

        if (availableFys.isNotEmpty && !availableFys.contains(_baseFy)) {
          _baseFy = availableFys.first;
        }
        if (availableFys.length > 1 && !availableFys.contains(_compareFy)) {
          _compareFy = availableFys.last;
        }

        final summaries = <String, _FySummary>{
          _baseFy: _FySummary(),
          _compareFy: _FySummary(),
        };
        final customersBeforeCompare = <String>{};

        for (final doc in docs) {
          final d = doc.data();
          final fy = (d['financialYear'] ?? '').toString();
          final dateStr = (d['invoiceDate'] ?? '').toString();
          final dt = DateTime.tryParse(dateStr);
          if (dt == null) continue;

          final cust = (d['customerName'] ?? '').toString().trim();
          if (fy == _baseFy) {
            customersBeforeCompare.add(cust.toLowerCase());
          }
          if (fy != _baseFy && fy != _compareFy) continue;
          if (!_inCorrespondingPeriod(dt.month)) continue;

          final s = summaries[fy]!;
          final totals = (d['totals'] as Map?) ?? {};
          final taxable = (totals['totalTaxable'] as num?)?.toDouble() ?? 0.0;
          final gst = (totals['totalGst'] as num?)?.toDouble() ?? 0.0;
          final grand = (totals['grandTotal'] as num?)?.toDouble() ?? 0.0;
          final rec = (d['amountReceived'] as num?)?.toDouble() ?? 0.0;
          final bal = (d['amountOutstanding'] as num?)?.toDouble() ?? 0.0;

          s.count++;
          s.taxable += taxable;
          s.gst += gst;
          s.total += grand;
          s.received += rec;
          s.outstanding += bal;
          s.activeMonths.add(dt.month);

          final mb = s.byMonth.putIfAbsent(dt.month, () => _Bucket());
          mb.count++;
          mb.total += grand;
          mb.received += rec;

          if (cust.isNotEmpty) {
            final cb = s.byCustomer.putIfAbsent(cust, () => _Bucket());
            cb.count++;
            cb.total += grand;
            cb.received += rec;
          }

          final state = (d['billToState'] ?? 'Unspecified').toString().trim();
          final city = (d['billToAddress'] ?? 'Unspecified').toString().trim();
          s.byState.putIfAbsent(state.isEmpty ? 'Unspecified' : state, () => _Bucket()).total += grand;
          s.byCity.putIfAbsent(city.isEmpty ? 'Unspecified' : city, () => _Bucket()).total += grand;

          final items = (d['items'] as List?) ?? [];
          for (final it in items) {
            final m = it as Map;
            final prod = (m['productName'] ?? 'Other').toString().trim();
            final qty = (m['quantity'] as num?)?.toDouble() ?? 1.0;
            final amt = (m['totalAmount'] as num?)?.toDouble() ?? grand;
            final pb = s.byProduct.putIfAbsent(prod.isEmpty ? 'Other' : prod, () => _Bucket());
            pb.count += qty.round();
            pb.total += amt;

            final lower = prod.toLowerCase();
            if (lower.contains('invertech') && lower.contains('240')) {
              s.inv240Qty += qty;
              s.inv240Rev += amt;
            } else if (lower.contains('invertech') && lower.contains('400')) {
              s.inv400Qty += qty;
              s.inv400Rev += amt;
            }
          }
        }

        final baseSum = summaries[_baseFy]!;
        final compSum = summaries[_compareFy]!;
        final activeMonths = _fyMonths.where(_inCorrespondingPeriod).toList();
        final newCustCount = compSum.byCustomer.keys.where((k) => !customersBeforeCompare.contains(k.toLowerCase())).length;
        final repeatCustCount = compSum.byCustomer.length - newCustCount;

        return SingleChildScrollView(
          padding: const EdgeInsets.all(16),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Wrap(
                spacing: 12,
                runSpacing: 8,
                crossAxisAlignment: WrapCrossAlignment.center,
                children: [
                  const Text('Yearly Comparison Report', style: TextStyle(fontSize: 18, fontWeight: FontWeight.w800)),
                  DropdownButton<String>(
                    value: availableFys.contains(_baseFy) ? _baseFy : null,
                    items: availableFys.map((f) => DropdownMenuItem(value: f, child: Text('Base: $f'))).toList(),
                    onChanged: (v) => setState(() => _baseFy = v ?? _baseFy),
                  ),
                  DropdownButton<String>(
                    value: availableFys.contains(_compareFy) ? _compareFy : null,
                    items: availableFys.map((f) => DropdownMenuItem(value: f, child: Text('Compare: $f'))).toList(),
                    onChanged: (v) => setState(() => _compareFy = v ?? _compareFy),
                  ),
                  FilterChip(
                    label: Text(_correspondingPeriodOnly ? 'Apr–${_monthNames[_maxMonthInPeriod]} (YoY)' : 'Full Financial Year'),
                    selected: _correspondingPeriodOnly,
                    onSelected: (v) => setState(() => _correspondingPeriodOnly = v),
                  ),
                  ElevatedButton.icon(
                    onPressed: () => _exportCsv(summaries, activeMonths),
                    icon: const Icon(Icons.download, size: 16),
                    label: const Text('Export Excel/CSV'),
                  ),
                ],
              ),
              const SizedBox(height: 16),
              Wrap(
                spacing: 12,
                runSpacing: 12,
                children: [
                  _kpiCard('Total Invoice Value', _fmtInr(baseSum.total), _fmtInr(compSum.total), _fmtGrowth(baseSum.total, compSum.total)),
                  _kpiCard('Sales Before GST', _fmtInr(baseSum.taxable), _fmtInr(compSum.taxable), _fmtGrowth(baseSum.taxable, compSum.taxable)),
                  _kpiCard('GST Billed', _fmtInr(baseSum.gst), _fmtInr(compSum.gst), _fmtGrowth(baseSum.gst, compSum.gst)),
                  _kpiCard('Payments Received', _fmtInr(baseSum.received), _fmtInr(compSum.received), _fmtGrowth(baseSum.received, compSum.received)),
                  _kpiCard('Outstanding', _fmtInr(baseSum.outstanding), _fmtInr(compSum.outstanding), _fmtGrowth(baseSum.outstanding, compSum.outstanding)),
                  _kpiCard('Monthly Avg Sales', _fmtInr(baseSum.avgSales), _fmtInr(compSum.avgSales), _fmtGrowth(baseSum.avgSales, compSum.avgSales)),
                  _kpiCard('Monthly Avg Receipts', _fmtInr(baseSum.avgReceived), _fmtInr(compSum.avgReceived), _fmtGrowth(baseSum.avgReceived, compSum.avgReceived)),
                  _kpiCard('Customers ($_compareFy)', 'New: $newCustCount', 'Repeat: $repeatCustCount', 'Total: ${compSum.byCustomer.length}'),
                ],
              ),
              const SizedBox(height: 16),
              Wrap(
                spacing: 8,
                children: [
                  ChoiceChip(label: const Text('Month-wise'), selected: _drillTab == 'monthly', onSelected: (_) => setState(() => _drillTab = 'monthly')),
                  ChoiceChip(label: const Text('Invertech 240 & 400'), selected: _drillTab == 'invertech', onSelected: (_) => setState(() => _drillTab = 'invertech')),
                  ChoiceChip(label: const Text('Products'), selected: _drillTab == 'product', onSelected: (_) => setState(() => _drillTab = 'product')),
                  ChoiceChip(label: const Text('Customers'), selected: _drillTab == 'customer', onSelected: (_) => setState(() => _drillTab = 'customer')),
                  ChoiceChip(label: const Text('State & City'), selected: _drillTab == 'geo', onSelected: (_) => setState(() => _drillTab = 'geo')),
                  ChoiceChip(label: const Text('Forecast & Six Sigma'), selected: _drillTab == 'forecast', onSelected: (_) => setState(() => _drillTab = 'forecast')),
                ],
              ),
              const SizedBox(height: 12),
              if (_drillTab == 'monthly') _buildMonthlyTable(activeMonths, baseSum, compSum),
              if (_drillTab == 'invertech') _buildInvertechCard(baseSum, compSum),
              if (_drillTab == 'product') _buildTopTable('Product', baseSum.byProduct, compSum.byProduct),
              if (_drillTab == 'customer') _buildTopTable('Customer', baseSum.byCustomer, compSum.byCustomer),
              if (_drillTab == 'geo') _buildTopTable('State', baseSum.byState, compSum.byState),
              if (_drillTab == 'forecast') _buildForecastSixSigma(activeMonths, baseSum, compSum),
            ],
          ),
        );
      },
    );
  }

  Widget _buildForecastSixSigma(List<int> months, _FySummary b, _FySummary c) {
    final series = <double>[
      ...months.map((m) => (b.byMonth[m]?.total ?? 0.0)),
      ...months.map((m) => (c.byMonth[m]?.total ?? 0.0)),
    ].where((v) => v > 0).toList();

    if (series.length < 2) {
      return const Text('Insufficient monthly data for forecasting.');
    }

    final n = series.length;
    final mean = series.reduce((a, b) => a + b) / n;
    double sumSq = 0.0;
    for (final v in series) {
      sumSq += (v - mean) * (v - mean);
    }
    final stdDev = n > 1 ? _sqrt(sumSq / (n - 1)) : 0.0;
    final ucl = mean + 3 * stdDev;
    final lcl = (mean - 3 * stdDev) < 0 ? 0.0 : (mean - 3 * stdDev);

    // Linear regression Y = a + b*t (t = 1..n)
    double sumT = 0, sumY = 0, sumTY = 0, sumTT = 0;
    for (var i = 0; i < n; i++) {
      final t = (i + 1).toDouble();
      final y = series[i];
      sumT += t;
      sumY += y;
      sumTY += t * y;
      sumTT += t * t;
    }
    final denom = (n * sumTT - sumT * sumT);
    final slope = denom != 0 ? (n * sumTY - sumT * sumY) / denom : 0.0;
    final intercept = (sumY - slope * sumT) / n;

    // Minitab accuracy metrics: MAD, MAPE, MSD
    double absErr = 0, pctErr = 0, sqErr = 0;
    for (var i = 0; i < n; i++) {
      final pred = intercept + slope * (i + 1);
      final err = (series[i] - pred).abs();
      absErr += err;
      sqErr += err * err;
      if (series[i] > 0) pctErr += (err / series[i]) * 100;
    }
    final mad = absErr / n;
    final msd = sqErr / n;
    final mape = pctErr / n;

    final next1 = (intercept + slope * (n + 1)).clamp(0.0, double.infinity);
    final next2 = (intercept + slope * (n + 2)).clamp(0.0, double.infinity);
    final next3 = (intercept + slope * (n + 3)).clamp(0.0, double.infinity);

    return Card(
      elevation: 0,
      shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(10), side: BorderSide(color: Colors.grey.shade300)),
      child: Padding(
        padding: const EdgeInsets.all(16),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            const Text('Minitab Trend Analysis & Six Sigma SPC Forecast', style: TextStyle(fontSize: 16, fontWeight: FontWeight.w800)),
            const SizedBox(height: 8),
            Text('Trend Equation: Y = ${_fmtInr(intercept)} + ${_fmtInr(slope)} · t', style: const TextStyle(fontWeight: FontWeight.w600)),
            Text('Accuracy — MAD: ${_fmtInr(mad)} | MAPE: ${mape.toStringAsFixed(1)}% | MSD: ${msd.toStringAsFixed(0)}'),
            const Divider(height: 18),
            Text('Six Sigma Control Limits (I-MR): Mean = ${_fmtInr(mean)} | σ = ${_fmtInr(stdDev)}'),
            Text('UCL (+3σ) = ${_fmtInr(ucl)} | LCL (-3σ) = ${_fmtInr(lcl)}'),
            const Divider(height: 18),
            const Text('Next 3 Months Sales Forecast:', style: TextStyle(fontWeight: FontWeight.w700)),
            Text('• Month +1: ${_fmtInr(next1)}'),
            Text('• Month +2: ${_fmtInr(next2)}'),
            Text('• Month +3: ${_fmtInr(next3)}'),
            const Divider(height: 24),
            const Text('Model-Wise Projected Sales & Production Plan (Pipeline)', style: TextStyle(fontSize: 15, fontWeight: FontWeight.w800)),
            const SizedBox(height: 8),
            StreamBuilder<List<Map<String, dynamic>>>(
              stream: _pipelineStream,
              builder: (context, pipelineSnapshot) {
                if (pipelineSnapshot.hasError) {
                  return Text('Error: ${pipelineSnapshot.error}', style: const TextStyle(color: Colors.red));
                }
                if (!pipelineSnapshot.hasData) {
                  return const Center(child: CircularProgressIndicator());
                }
                final pipelineOrders = pipelineSnapshot.data!;
                if (pipelineOrders.isEmpty) {
                  return const Text('No open sales orders in the pipeline.');
                }
                final byModel = <String, int>{};
                int totalUnits = 0;
                for (final o in pipelineOrders) {
                  final m = o['model'].toString();
                  final q = o['qty'] as int;
                  byModel[m] = (byModel[m] ?? 0) + q;
                  totalUnits += q;
                }
                return Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    SingleChildScrollView(
                      scrollDirection: Axis.horizontal,
                      child: DataTable(
                        columns: const [
                          DataColumn(label: Text('Project / Customer')),
                          DataColumn(label: Text('Model')),
                          DataColumn(label: Text('Qty (Machines)')),
                          DataColumn(label: Text('Status')),
                        ],
                        rows: pipelineOrders.map((o) => DataRow(cells: [
                          DataCell(Text(o['project'].toString())),
                          DataCell(Text(o['model'].toString(), style: const TextStyle(fontWeight: FontWeight.w600))),
                          DataCell(Text('${o['qty']}')),
                          DataCell(Text(o['status'].toString())),
                        ])).toList(),
                      ),
                    ),
                    const SizedBox(height: 10),
                    Wrap(
                      spacing: 12,
                      runSpacing: 6,
                      children: [
                        ...byModel.entries.map((e) => Chip(label: Text('${e.key}: ${e.value} machines'))),
                        Chip(label: Text('Total Pipeline: $totalUnits machines', style: const TextStyle(fontWeight: FontWeight.w700))),
                      ],
                    ),
                  ],
                );
              },
            ),
          ],
        ),
      ),
    );
  }

  double _sqrt(double x) {
    if (x <= 0) return 0.0;
    double r = x;
    for (int i = 0; i < 20; i++) {
      r = 0.5 * (r + x / r);
    }
    return r;
  }

  Widget _kpiCard(String title, String baseText, String compText, String growth) {
    return SizedBox(
      width: 240,
      child: Card(
        elevation: 0,
        shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(10), side: BorderSide(color: Colors.grey.shade300)),
        child: Padding(
          padding: const EdgeInsets.all(12),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Text(title, style: const TextStyle(fontSize: 12, fontWeight: FontWeight.w700, color: Colors.grey)),
              const SizedBox(height: 6),
              Text('$_baseFy: $baseText', style: const TextStyle(fontSize: 12)),
              Text('$_compareFy: $compText', style: const TextStyle(fontSize: 13, fontWeight: FontWeight.w800)),
              const SizedBox(height: 4),
              Text(growth, style: const TextStyle(fontSize: 11, fontWeight: FontWeight.w600, color: Colors.blueGrey)),
            ],
          ),
        ),
      ),
    );
  }

  Widget _buildMonthlyTable(List<int> months, _FySummary b, _FySummary c) {
    return SingleChildScrollView(
      scrollDirection: Axis.horizontal,
      child: DataTable(
        columns: [
          const DataColumn(label: Text('Month')),
          DataColumn(label: Text('$_baseFy Sales')),
          DataColumn(label: Text('$_compareFy Sales')),
          const DataColumn(label: Text('YoY Growth')),
          DataColumn(label: Text('$_baseFy Receipts')),
          DataColumn(label: Text('$_compareFy Receipts')),
        ],
        rows: months.map((m) {
          final bm = b.byMonth[m] ?? _Bucket();
          final cm = c.byMonth[m] ?? _Bucket();
          return DataRow(cells: [
            DataCell(Text(_monthNames[m] ?? '$m')),
            DataCell(Text(_fmtInr(bm.total))),
            DataCell(Text(_fmtInr(cm.total))),
            DataCell(Text(_fmtGrowth(bm.total, cm.total))),
            DataCell(Text(_fmtInr(bm.received))),
            DataCell(Text(_fmtInr(cm.received))),
          ]);
        }).toList(),
      ),
    );
  }

  Widget _buildInvertechCard(_FySummary b, _FySummary c) {
    return Card(
      elevation: 0,
      shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(10), side: BorderSide(color: Colors.grey.shade300)),
      child: Padding(
        padding: const EdgeInsets.all(16),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            const Text('Invertech 240 & 400 Performance', style: TextStyle(fontSize: 15, fontWeight: FontWeight.w700)),
            const SizedBox(height: 8),
            Text('Invertech 240 — $_baseFy: ${b.inv240Qty.toStringAsFixed(0)} (${_fmtInr(b.inv240Rev)}) | $_compareFy: ${c.inv240Qty.toStringAsFixed(0)} (${_fmtInr(c.inv240Rev)})'),
            Text('Invertech 400 — $_baseFy: ${b.inv400Qty.toStringAsFixed(0)} (${_fmtInr(b.inv400Rev)}) | $_compareFy: ${c.inv400Qty.toStringAsFixed(0)} (${_fmtInr(c.inv400Rev)})'),
            const Divider(height: 16),
            Text('Combined — $_baseFy: ${_fmtInr(b.inv240Rev + b.inv400Rev)} | $_compareFy: ${_fmtInr(c.inv240Rev + c.inv400Rev)} | Growth: ${_fmtGrowth(b.inv240Rev + b.inv400Rev, c.inv240Rev + c.inv400Rev)}',
                style: const TextStyle(fontWeight: FontWeight.w700)),
          ],
        ),
      ),
    );
  }

  Widget _buildTopTable(String label, Map<String, _Bucket> bMap, Map<String, _Bucket> cMap) {
    final keys = {...bMap.keys, ...cMap.keys}.toList()
      ..sort((a, b) => (cMap[b]?.total ?? 0).compareTo(cMap[a]?.total ?? 0));
    final top = keys.take(25).toList();
    return SingleChildScrollView(
      scrollDirection: Axis.horizontal,
      child: DataTable(
        columns: [
          DataColumn(label: Text(label)),
          DataColumn(label: Text('$_baseFy Sales')),
          DataColumn(label: Text('$_compareFy Sales')),
          const DataColumn(label: Text('Growth')),
        ],
        rows: top.map((k) {
          final bv = bMap[k]?.total ?? 0.0;
          final cv = cMap[k]?.total ?? 0.0;
          return DataRow(cells: [
            DataCell(Text(k)),
            DataCell(Text(_fmtInr(bv))),
            DataCell(Text(_fmtInr(cv))),
            DataCell(Text(_fmtGrowth(bv, cv))),
          ]);
        }).toList(),
      ),
    );
  }
}

class _Bucket {
  int count = 0;
  double total = 0.0;
  double received = 0.0;
}

class _FySummary {
  int count = 0;
  double taxable = 0.0;
  double gst = 0.0;
  double total = 0.0;
  double received = 0.0;
  double outstanding = 0.0;
  double inv240Qty = 0.0;
  double inv240Rev = 0.0;
  double inv400Qty = 0.0;
  double inv400Rev = 0.0;
  final Set<int> activeMonths = {};
  final Map<int, _Bucket> byMonth = {};
  final Map<String, _Bucket> byProduct = {};
  final Map<String, _Bucket> byCustomer = {};
  final Map<String, _Bucket> byState = {};
  final Map<String, _Bucket> byCity = {};

  double get avgSales => activeMonths.isEmpty ? 0.0 : total / activeMonths.length;
  double get avgReceived => activeMonths.isEmpty ? 0.0 : received / activeMonths.length;
}
