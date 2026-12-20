const merchantExporterTreatment = 'Merchant Exporter - concessional GST (0.1%)';

String gstStateKey(String state, [String gstin = '']) {
  final value = state.trim().toLowerCase();
  if (value.isEmpty) {
    final match = RegExp(
      r'^(\d{2})[A-Z0-9]{13}$',
    ).firstMatch(gstin.trim().toUpperCase());
    return match == null ? '' : gstStateKey(match.group(1)!);
  }
  const aliases = {
    'maharashtra': '27',
    'mh': '27',
    '27 - maharashtra': '27',
    'maharashtra (27)': '27',
    'jammu and kashmir': '01',
    'jammu & kashmir': '01',
    'himachal pradesh': '02',
    'punjab': '03',
    'chandigarh': '04',
    'uttarakhand': '05',
    'haryana': '06',
    'delhi': '07',
    'new delhi': '07',
    'rajasthan': '08',
    'uttar pradesh': '09',
    'bihar': '10',
    'sikkim': '11',
    'arunachal pradesh': '12',
    'nagaland': '13',
    'manipur': '14',
    'mizoram': '15',
    'tripura': '16',
    'meghalaya': '17',
    'assam': '18',
    'west bengal': '19',
    'jharkhand': '20',
    'odisha': '21',
    'orissa': '21',
    'chhattisgarh': '22',
    'madhya pradesh': '23',
    'gujarat': '24',
    'daman and diu': '26',
    'dadra and nagar haveli': '26',
    'dadra and nagar haveli and daman and diu': '26',
    'dadra & nagar haveli and daman & diu': '26',
    'andhra pradesh': '37',
    'karnataka': '29',
    'goa': '30',
    'lakshadweep': '31',
    'kerala': '32',
    'tamil nadu': '33',
    'puducherry': '34',
    'pondicherry': '34',
    'andaman and nicobar islands': '35',
    'andaman & nicobar islands': '35',
    'telangana': '36',
    'ladakh': '38',
    'other territory': '97',
  };
  if (aliases.containsKey(value)) return aliases[value]!;
  if (value == '25') return '26';
  if (value == '28') return '37';

  return value;
}

const _gstStateNames = {
  '01': 'Jammu and Kashmir',
  '02': 'Himachal Pradesh',
  '03': 'Punjab',
  '04': 'Chandigarh',
  '05': 'Uttarakhand',
  '06': 'Haryana',
  '07': 'Delhi',
  '08': 'Rajasthan',
  '09': 'Uttar Pradesh',
  '10': 'Bihar',
  '11': 'Sikkim',
  '12': 'Arunachal Pradesh',
  '13': 'Nagaland',
  '14': 'Manipur',
  '15': 'Mizoram',
  '16': 'Tripura',
  '17': 'Meghalaya',
  '18': 'Assam',
  '19': 'West Bengal',
  '20': 'Jharkhand',
  '21': 'Odisha',
  '22': 'Chhattisgarh',
  '23': 'Madhya Pradesh',
  '24': 'Gujarat',
  '26': 'Dadra and Nagar Haveli and Daman and Diu',
  '27': 'Maharashtra',
  '29': 'Karnataka',
  '30': 'Goa',
  '31': 'Lakshadweep',
  '32': 'Kerala',
  '33': 'Tamil Nadu',
  '34': 'Puducherry',
  '35': 'Andaman and Nicobar Islands',
  '36': 'Telangana',
  '37': 'Andhra Pradesh',
  '38': 'Ladakh',
  '97': 'Other Territory',
};

/// GSTIN jurisdiction takes priority; unregistered customers use their state.
String registeredGstState(String gstin, String customerState) {
  final code = gstStateKey('', gstin);
  if (_gstStateNames.containsKey(code)) return _gstStateNames[code]!;
  return _gstStateNames[gstStateKey(customerState)] ?? customerState.trim();
}

bool isUtgstState(String state) =>
    const {'04', '26', '31', '35', '38', '97'}.contains(gstStateKey(state));

({double cgst, double sgst, double igst}) proformaGstRates({
  required String treatment,
  required bool interState,
  required double nominalRate,
}) {
  final merchant = treatment == merchantExporterTreatment;
  final rate = treatment.endsWith('without IGST')
      ? 0.0
      : (merchant ? 0.1 : nominalRate);
  final useIgst = interState || (!merchant && treatment != 'Domestic');
  return useIgst
      ? (cgst: 0.0, sgst: 0.0, igst: rate)
      : (cgst: rate / 2, sgst: rate / 2, igst: 0.0);
}
