import 'dart:typed_data';

import 'package:excel/excel.dart' as excel;
import 'package:file_picker/file_picker.dart';
import 'package:flutter/material.dart';
import 'package:intl/intl.dart';

import 'sales_report_controller.dart';
import 'sales_intelligence_model.dart';

const _headers = [
  'INV.NO',
  'DATE',
  'CUSTOMER NAME',
  'Location',
  'State',
  'PO / PI No',
  'PO Date',
  'PRODUCT DESCRIPTION',
  'M/c Serial No',
  'M.O. BY',
  'Qty',
  'EACH VALUE',
  'BASIC VALUE',
  '18% GST',
  'TOTAL VALUE',
  'REC Amount',
  'BAL Amount',
  'REC Date',
  'REC/BAL',
  'Contact Person Name',
  'Mob No',
  'E Mail ID',
];

final _money = NumberFormat('#,##,##0.00', 'en_IN');
final _date = DateFormat('dd.MM.yyyy');

String _key(String value) =>
    value.toUpperCase().replaceAll(RegExp(r'[^A-Z0-9]'), '');

Object? _source(InvoiceData invoice, String header) =>
    salesSourceField(invoice, header);

double? _number(Object? value) => salesNumber(value);

List<Object?> _values(InvoiceData invoice) => [
  invoice.invoiceNo,
  _date.format(invoice.date),
  invoice.customerName,
  _source(invoice, 'Location'),
  _source(invoice, 'State'),
  _source(invoice, 'PO / PI No'),
  _source(invoice, 'PO Date'),
  invoice.productDescription,
  _source(invoice, 'M/c Serial No'),
  _source(invoice, 'M.O. BY'),
  _source(invoice, 'Qty'),
  _number(_source(invoice, 'EACH VALUE')),
  _number(_source(invoice, 'BASIC VALUE')),
  _number(_source(invoice, '18% GST')),
  invoice.sourceRow.keys.any((key) => _key(key) == 'TOTALVALUE')
      ? _number(_source(invoice, 'TOTAL VALUE'))
      : invoice.totalAmount,
  invoice.paymentDataAvailable ? invoice.paidAmount : null,
  invoice.paymentDataAvailable ? invoice.balanceAmount : null,
  _source(invoice, 'REC Date'),
  _source(invoice, 'REC/BAL'),
  _source(invoice, 'Contact Person Name'),
  _source(invoice, 'Mob No'),
  _source(invoice, 'E Mail ID'),
];

String _display(Object? value, int column) {
  if (value == null) return '';
  if (column >= 11 && column <= 16 && value is num) {
    return _money.format(value);
  }
  return value.toString();
}

List<Object?> _totals(List<InvoiceData> invoices) {
  final result = List<Object?>.filled(_headers.length, null);
  result[0] = 'TOTAL';
  for (final invoice in invoices) {
    final row = _values(invoice);
    for (final column in [12, 13, 14, 15, 16]) {
      final amount = row[column];
      if (amount is num) {
        result[column] = (result[column] as num? ?? 0) + amount;
      }
    }
  }
  return result;
}

void _showInvoice(BuildContext context, InvoiceData invoice) {
  final values = _values(invoice);
  showDialog<void>(
    context: context,
    builder: (context) => AlertDialog(
      title: Text('Invoice ${invoice.invoiceNo}'),
      content: SizedBox(
        width: 640,
        child: SingleChildScrollView(
          child: Table(
            columnWidths: const {0: FixedColumnWidth(180)},
            defaultVerticalAlignment: TableCellVerticalAlignment.middle,
            children: [
              for (var i = 0; i < _headers.length; i++)
                TableRow(
                  children: [
                    Padding(
                      padding: const EdgeInsets.all(8),
                      child: Text(
                        _headers[i],
                        style: const TextStyle(fontWeight: FontWeight.w600),
                      ),
                    ),
                    Padding(
                      padding: const EdgeInsets.all(8),
                      child: SelectableText(_display(values[i], i)),
                    ),
                  ],
                ),
            ],
          ),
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

Future<void> exportSalesInvoices(List<InvoiceData> invoices) async {
  final workbook = excel.Excel.createExcel();
  final sheet = workbook['Sales invoices'];
  final defaultSheet = workbook.getDefaultSheet();
  if (defaultSheet != null && defaultSheet != 'Sales invoices') {
    workbook.delete(defaultSheet);
  }
  sheet.appendRow(_headers.map(excel.TextCellValue.new).toList());
  for (final row in [...invoices.map(_values), _totals(invoices)]) {
    sheet.appendRow(
      row.map<excel.CellValue?>((value) {
        if (value is num) return excel.DoubleCellValue(value.toDouble());
        return value == null ? null : excel.TextCellValue(value.toString());
      }).toList(),
    );
  }
  final bytes = workbook.encode();
  if (bytes == null) return;
  await FilePicker.platform.saveFile(
    fileName: 'sales-invoices.xlsx',
    type: FileType.custom,
    allowedExtensions: ['xlsx'],
    bytes: Uint8List.fromList(bytes),
  );
}

class SalesInvoiceDetails extends StatefulWidget {
  final List<InvoiceData> invoices;
  const SalesInvoiceDetails({super.key, required this.invoices});

  @override
  State<SalesInvoiceDetails> createState() => _SalesInvoiceDetailsState();
}

class _SalesInvoiceDetailsState extends State<SalesInvoiceDetails> {
  String _search = '';
  bool _detailed = true;
  static const _pageSize = 50;
  int _page = 0;
  final _vertical = ScrollController();
  final _horizontal = ScrollController();

  @override
  void dispose() {
    _horizontal.dispose();
    _vertical.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final invoices = widget.invoices
        .where(
          (invoice) =>
              _search.isEmpty ||
              _values(invoice).any(
                (value) => value.toString().toLowerCase().contains(_search),
              ),
        )
        .toList();
    final columns = _detailed
        ? List.generate(_headers.length, (index) => index)
        : [0, 1, 2, 7, 10, 11, 12, 13, 14, 15, 16];
    final frozen = [0, 1, 2];
    final remaining = columns
        .where((column) => !frozen.contains(column))
        .toList();
    final totals = _totals(invoices);
    final pageCount = invoices.isEmpty
        ? 1
        : (invoices.length / _pageSize).ceil();
    final page = _page.clamp(0, pageCount - 1);
    final first = page * _pageSize;
    final visible = invoices.skip(first).take(_pageSize).toList();
    final visibleValues = visible.map(_values).toList();

    void changePage(int next) {
      setState(() => _page = next);
      if (_vertical.hasClients) _vertical.jumpTo(0);
    }

    Widget cell(
      Object? value,
      int column, {
      bool header = false,
      bool total = false,
      VoidCallback? onTap,
    }) {
      final width = switch (column) {
        0 => 108.0,
        1 => 100.0,
        2 => 224.0,
        7 => 250.0,
        19 || 21 => 210.0,
        _ => 136.0,
      };
      return InkWell(
        onTap: onTap,
        child: Container(
          alignment: column >= 11 && column <= 16
              ? Alignment.centerRight
              : Alignment.centerLeft,
          width: width,
          height: 60,
          padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 4),
          decoration: BoxDecoration(
            color: header || total ? const Color(0xFFEFF4FA) : Colors.white,
            border: const Border(
              right: BorderSide(color: Color(0xFFE2E8F0)),
              bottom: BorderSide(color: Color(0xFFE2E8F0)),
            ),
          ),
          child: Tooltip(
            message: header ? _headers[column] : _display(value, column),
            child: Text(
              header ? _headers[column] : _display(value, column),
              maxLines: 3,
              overflow: TextOverflow.ellipsis,
              style: TextStyle(
                fontSize: 12,
                fontWeight: header || total
                    ? FontWeight.w600
                    : FontWeight.normal,
              ),
            ),
          ),
        ),
      );
    }

    Widget table(List<int> indices) => Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Row(
          children: [
            for (final index in indices) cell(null, index, header: true),
          ],
        ),
        for (var row = 0; row < visible.length; row++)
          Row(
            children: [
              for (final index in indices)
                cell(
                  visibleValues[row][index],
                  index,
                  onTap: () => _showInvoice(context, visible[row]),
                ),
            ],
          ),
        Row(
          children: [
            for (final index in indices)
              cell(totals[index], index, total: true),
          ],
        ),
      ],
    );

    return Column(
      children: [
        Padding(
          padding: const EdgeInsets.all(16),
          child: Wrap(
            spacing: 12,
            runSpacing: 8,
            crossAxisAlignment: WrapCrossAlignment.center,
            children: [
              SizedBox(
                width: 300,
                child: TextField(
                  onChanged: (value) => setState(() {
                    _search = value.trim().toLowerCase();
                    _page = 0;
                  }),
                  decoration: const InputDecoration(
                    prefixIcon: Icon(Icons.search),
                    hintText: 'Search customer, product or contact',
                    border: OutlineInputBorder(),
                  ),
                ),
              ),
              SegmentedButton<bool>(
                segments: const [
                  ButtonSegment(value: false, label: Text('Overview')),
                  ButtonSegment(value: true, label: Text('Full details')),
                ],
                selected: {_detailed},
                onSelectionChanged: (value) =>
                    setState(() => _detailed = value.first),
              ),
              OutlinedButton.icon(
                onPressed: invoices.isEmpty
                    ? null
                    : () => exportSalesInvoices(invoices),
                icon: const Icon(Icons.download),
                label: const Text('Excel'),
              ),
              Text(
                invoices.isEmpty
                    ? '0 invoices'
                    : '${first + 1}–${first + visible.length} of ${invoices.length} invoices',
              ),
              IconButton(
                tooltip: 'Previous page',
                onPressed: page > 0 ? () => changePage(page - 1) : null,
                icon: const Icon(Icons.chevron_left),
              ),
              IconButton(
                tooltip: 'Next page',
                onPressed: page + 1 < pageCount
                    ? () => changePage(page + 1)
                    : null,
                icon: const Icon(Icons.chevron_right),
              ),
            ],
          ),
        ),
        Expanded(
          child: LayoutBuilder(
            builder: (context, constraints) {
              if (constraints.maxWidth < 650) {
                return SingleChildScrollView(
                  controller: _vertical,
                  child: SingleChildScrollView(
                    scrollDirection: Axis.horizontal,
                    child: table(columns),
                  ),
                );
              }
              return SingleChildScrollView(
                controller: _vertical,
                child: Row(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    table(frozen),
                    Expanded(
                      child: Scrollbar(
                        controller: _horizontal,
                        thumbVisibility: true,
                        child: SingleChildScrollView(
                          controller: _horizontal,
                          scrollDirection: Axis.horizontal,
                          child: table(remaining),
                        ),
                      ),
                    ),
                  ],
                ),
              );
            },
          ),
        ),
      ],
    );
  }
}

class _ProductGroup {
  final String name;
  final List<InvoiceData> invoices = [];
  final Map<String, double> quantities = {};
  int missingQuantity = 0;
  _ProductGroup(this.name);

  void add(InvoiceData invoice) {
    invoices.add(invoice);
    final quantity = RecordedQuantity.fromInvoice(invoice);
    if (quantity == null) {
      missingQuantity++;
      return;
    }
    quantities.update(
      quantity.unit,
      (value) => value + quantity.value,
      ifAbsent: () => quantity.value,
    );
  }

  double get total =>
      invoices.fold(0, (sum, invoice) => sum + invoice.totalAmount);
  double? amount(int column) {
    final amounts = invoices
        .map((invoice) => _values(invoice)[column])
        .whereType<num>();
    return amounts.isEmpty
        ? null
        : amounts.fold<double>(0, (sum, amount) => sum + amount);
  }
}

class SalesProductAnalysis extends StatefulWidget {
  final List<InvoiceData> invoices;
  const SalesProductAnalysis({super.key, required this.invoices});

  @override
  State<SalesProductAnalysis> createState() => _SalesProductAnalysisState();
}

class _SalesProductAnalysisState extends State<SalesProductAnalysis> {
  String _search = '';
  String _unit = 'Nos';
  bool _sortByQuantity = true;

  @override
  Widget build(BuildContext context) {
    final groups = <String, _ProductGroup>{};
    for (final invoice in widget.invoices) {
      final name = invoice.productDescription.trim();
      if (!name.toLowerCase().contains(_search) &&
          !invoice.customerName.toLowerCase().contains(_search)) {
        continue;
      }
      groups
          .putIfAbsent(
            name.toLowerCase(),
            () => _ProductGroup(name.isEmpty ? 'Unspecified' : name),
          )
          .add(invoice);
    }
    final products = groups.values.toList()
      ..sort(
        (a, b) => _sortByQuantity
            ? (b.quantities[_unit] ?? 0).compareTo(a.quantities[_unit] ?? 0)
            : b.total.compareTo(a.total),
      );
    final ranked =
        products
            .where((product) => (product.quantities[_unit] ?? 0) > 0)
            .toList()
          ..sort(
            (a, b) => b.quantities[_unit]!.compareTo(a.quantities[_unit]!),
          );
    final top = ranked.take(10).toList();
    final max = top.isEmpty ? 1.0 : top.first.quantities[_unit]!;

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
              SizedBox(
                width: 320,
                child: TextField(
                  onChanged: (value) =>
                      setState(() => _search = value.trim().toLowerCase()),
                  decoration: const InputDecoration(
                    hintText: 'Search model, product or customer',
                    prefixIcon: Icon(Icons.search),
                    border: OutlineInputBorder(),
                  ),
                ),
              ),
              DropdownButton<String>(
                value: _unit,
                items: ['Nos', 'Sets']
                    .map(
                      (unit) =>
                          DropdownMenuItem(value: unit, child: Text(unit)),
                    )
                    .toList(),
                onChanged: (value) => setState(() => _unit = value!),
              ),
              DropdownButton<bool>(
                value: _sortByQuantity,
                items: const [
                  DropdownMenuItem(
                    value: true,
                    child: Text('Sort by quantity'),
                  ),
                  DropdownMenuItem(
                    value: false,
                    child: Text('Sort by sales value'),
                  ),
                ],
                onChanged: (value) => setState(() => _sortByQuantity = value!),
              ),
            ],
          ),
          const SizedBox(height: 16),
          Text(
            'Top 10 products by recorded quantity ($_unit)',
            style: Theme.of(context).textTheme.titleMedium,
          ),
          const SizedBox(height: 10),
          for (final product in top)
            Padding(
              padding: const EdgeInsets.symmetric(vertical: 5),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text('${product.name} — ${product.quantities[_unit]}'),
                  const SizedBox(height: 4),
                  LinearProgressIndicator(
                    value: product.quantities[_unit]! / max,
                    minHeight: 12,
                  ),
                ],
              ),
            ),
          const SizedBox(height: 16),
          const Text(
            'Quantities reflect the recorded units. Blank or ambiguous quantities are counted as unavailable. Product descriptions are grouped as recorded.',
          ),
          const SizedBox(height: 12),
          SingleChildScrollView(
            scrollDirection: Axis.horizontal,
            child: DataTable(
              columns: const [
                DataColumn(label: Text('Product / model')),
                DataColumn(label: Text('Quantity (Nos)'), numeric: true),
                DataColumn(label: Text('Quantity (Sets)'), numeric: true),
                DataColumn(label: Text('Qty unavailable'), numeric: true),
                DataColumn(label: Text('Invoices'), numeric: true),
                DataColumn(label: Text('Basic value'), numeric: true),
                DataColumn(label: Text('GST'), numeric: true),
                DataColumn(label: Text('Total sales'), numeric: true),
              ],
              rows: [
                for (final product in products)
                  DataRow(
                    cells: [
                      DataCell(
                        Text(product.name),
                        onTap: () => showDialog<void>(
                          context: context,
                          builder: (context) => AlertDialog(
                            title: Text(product.name),
                            content: SizedBox(
                              width: 640,
                              height: 400,
                              child: ListView(
                                children: [
                                  for (final invoice in product.invoices)
                                    ListTile(
                                      title: Text(invoice.customerName),
                                      subtitle: Text(
                                        '${invoice.invoiceNo} • ${_date.format(invoice.date)} • ${_source(invoice, 'Qty') ?? 'Qty unavailable'}',
                                      ),
                                      trailing: Text(
                                        _money.format(invoice.totalAmount),
                                      ),
                                      onTap: () =>
                                          _showInvoice(context, invoice),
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
                        ),
                      ),
                      DataCell(
                        Text(product.quantities['Nos']?.toString() ?? ''),
                      ),
                      DataCell(
                        Text(product.quantities['Sets']?.toString() ?? ''),
                      ),
                      DataCell(Text('${product.missingQuantity}')),
                      DataCell(Text('${product.invoices.length}')),
                      DataCell(Text(_display(product.amount(12), 12))),
                      DataCell(Text(_display(product.amount(13), 13))),
                      DataCell(Text(_money.format(product.total))),
                    ],
                  ),
              ],
            ),
          ),
        ],
      ),
    );
  }
}
