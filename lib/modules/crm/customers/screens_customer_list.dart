import 'dart:async';
import 'dart:math' as math;
import 'package:flutter/material.dart';
import 'package:cloud_firestore/cloud_firestore.dart';
import 'package:firebase_auth/firebase_auth.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'package:QUIK/models/customer.dart';
import 'package:QUIK/modules/crm/customers/screens_add_customer.dart';
import 'package:QUIK/modules/crm/customers/screens_customer_timeline.dart';
import 'package:QUIK/modules/crm/customers/screens_customer_360.dart';
import 'package:QUIK/modules/crm/contacts/screens_add_contact.dart';
import 'package:QUIK/modules/crm/customers/customer_duplicate_helper.dart';
import 'package:QUIK/modules/crm/contacts/screens_contact_list.dart';

// ==========================================
// CACHED ENTERPRISE STYLES
// ==========================================
const _kCompanyNameStyle = TextStyle(fontSize: 14, fontWeight: FontWeight.w700, color: Color(0xFF1E293B));
const _kCustomerCodeStyle = TextStyle(fontSize: 12, fontWeight: FontWeight.w700, color: Color(0xFF3B82F6));
const _kSecondaryTextStyle = TextStyle(fontSize: 12, color: Color(0xFF475569), fontWeight: FontWeight.w500);
const _kActivityTextStyle = TextStyle(fontSize: 11, color: Color(0xFF94A3B8), fontWeight: FontWeight.w500);
const _kTableTextStyle = TextStyle(fontSize: 13, color: Color(0xFF1E293B));
const _kTableMutedStyle = TextStyle(fontSize: 12, color: Color(0xFF64748B));
const _kTableHeaderStyle = TextStyle(fontWeight: FontWeight.w700, fontSize: 13, color: Color(0xFF334155));

const _kRowPadding = EdgeInsets.symmetric(horizontal: 16, vertical: 12);
const _kCardPadding = EdgeInsets.symmetric(horizontal: 16, vertical: 16);
const _kTableContainerPadding = EdgeInsets.symmetric(horizontal: 16, vertical: 12);

final _kRowBorder = Border(bottom: BorderSide(color: Colors.grey.shade200));
final _kRowDecoration = BoxDecoration(color: Colors.white, border: _kRowBorder);
final _kSelectedRowDecoration = BoxDecoration(color: Colors.blue.shade50.withOpacity(0.3), border: _kRowBorder);

// ==========================================
// ENTERPRISE HELPERS & SAFETY PARSERS
// ==========================================

void _logError(String module, String method, dynamic error, StackTrace? stack) {
  debugPrint('[$module] ERROR in $method: $error\n$stack');
  try {
    FirebaseFirestore.instance.collection('system_logs').add({
      'timestamp': FieldValue.serverTimestamp(),
      'module': module,
      'method': method,
      'error': error.toString(),
      'stack': stack?.toString(),
      'uid': FirebaseAuth.instance.currentUser?.uid ?? 'unknown',
      'type': 'ERROR',
    });
  } catch (_) {}
}

bool _safeBool(dynamic val) {
  if (val == null) return false;
  if (val is bool) return val;
  if (val is int) return val == 1;
  final s = val.toString().trim().toLowerCase();
  return s == 'true' || s == '1' || s == 'yes';
}

String _safeString(dynamic val) {
  if (val == null) return '';
  final s = val.toString().trim();
  return (s.toLowerCase() == 'null') ? '' : s;
}

DateTime? _extractDate(dynamic value) {
  if (value is Timestamp) return value.toDate();
  if (value is DateTime) return value;
  if (value is String) return DateTime.tryParse(value);
  return null;
}

String _formatCompactDate(DateTime? d) {
  if (d == null) return '-';
  final day = d.day.toString().padLeft(2, '0');
  final month = d.month.toString().padLeft(2, '0');
  final year = d.year.toString();
  return '$day/$month/$year';
}

Map<String, dynamic>? _extractPrimaryAddress(List<dynamic>? addresses) {
  if (addresses == null || addresses.isEmpty) return null;
  for (var a in addresses) {
    if (a is Map<String, dynamic> && _safeBool(a['isPrimary'])) {
      return a;
    }
  }
  final first = addresses.first;
  return first is Map<String, dynamic> ? first : null;
}

String _formatCustomerCode(dynamic value) {
  final raw = _safeString(value).toUpperCase();
  final numericMatch = RegExp(r'^CUST[-\s]?(\d+)$').firstMatch(raw);
  if (numericMatch != null) {
    final number = int.tryParse(numericMatch.group(1) ?? '');
    if (number != null && number > 0) {
      return 'CUST-${number.toString().padLeft(4, '0')}';
    }
  }
  return '';
}

// ==========================================
// LIGHTWEIGHT DATA MODEL (MEMORY OPTIMIZED)
// ==========================================

class CustomerListItem {
  final String id;
  final DocumentReference<Map<String, dynamic>> reference;

  final String displayName;
  final String customerCode;
  final String contactName;
  final String phone;
  final String email;
  final String locationText;

  final String createdByUid;
  final String assignedToUid;
  final String recordOwnerUid;

  final String assignedToName;
  final String status;
  final String customerStage;

  final DateTime? lastActivityAt;
  final DateTime? createdAt;
  final DateTime? updatedAt;

  final bool isDeleted;
  final String updatedByUid;
  final String priority;
  final String customerType;
  final String industry;
  final String citySearch;
  final String stateSearch;

  CustomerListItem._({
    required this.id,
    required this.reference,
    required this.displayName,
    required this.customerCode,
    required this.contactName,
    required this.phone,
    required this.email,
    required this.locationText,
    required this.createdByUid,
    required this.assignedToUid,
    required this.recordOwnerUid,
    required this.assignedToName,
    required this.status,
    required this.customerStage,
    required this.lastActivityAt,
    required this.createdAt,
    required this.updatedAt,
    required this.isDeleted,
    required this.updatedByUid,
    required this.priority,
    required this.customerType,
    required this.industry,
    required this.citySearch,
    required this.stateSearch,
  });

  factory CustomerListItem.fromSnapshot(QueryDocumentSnapshot<Map<String, dynamic>> doc) {
    final data = doc.data();
    final addressesList = data['addresses'] as List<dynamic>? ?? [];
    final primaryAddr = _extractPrimaryAddress(addressesList);

    final city = primaryAddr != null ? _safeString(primaryAddr['city']) : _safeString(data['city']);
    final state = primaryAddr != null ? _safeString(primaryAddr['state']) : _safeString(data['state']);
    final locText = [city.trim(), state.trim()].where((e) => e.isNotEmpty).join(', ');

    String cByUid = _safeString(data['createdByUid']);
    if (cByUid.isEmpty) cByUid = _safeString(data['createdBy']);

    return CustomerListItem._(
      id: doc.id,
      reference: doc.reference,
      displayName: _safeString(data['companyName'].toString().isEmpty ? data['name'] : data['companyName']),
      customerCode: _formatCustomerCode(data['customerCode']),
      contactName: _safeString(data['contactName']),
      phone: _safeString(data['companyPhone'].toString().isEmpty ? data['phone'] : data['companyPhone']),
      email: _safeString(data['businessEmail'].toString().isEmpty ? data['email'] : data['businessEmail']),
      locationText: locText,

      createdByUid: cByUid,
      assignedToUid: _safeString(data['assignedToUid']),
      recordOwnerUid: _safeString(data['recordOwnerUid']),

      assignedToName: _safeString(data['assignedToName']),
      status: _safeString(data['status']),
      customerStage: _safeString(data['customerStage']),
      lastActivityAt: _extractDate(data['lastActivityAt']) ?? _extractDate(data['updatedAt']),
      createdAt: _extractDate(data['createdAt']),
      updatedAt: _extractDate(data['updatedAt']),
      isDeleted: _safeBool(data['isDeleted']),
      updatedByUid: _safeString(data['updatedByUid'] ?? data['updatedBy']),
      priority: _safeString(data['priority']),
      customerType: _safeString(data['customerType']),
      industry: _safeString(data['industry']),
      citySearch: city.toLowerCase(),
      stateSearch: state.toLowerCase(),
    );
  }
}

// ==========================================
// ACTION CALLBACKS CONFIGURATION
// ==========================================
class CustomerActionCallbacks {
  final Function(CustomerListItem) onProfile;
  final Function(CustomerListItem) onEdit;
  final Function(CustomerListItem) onContacts;
  final Function(CustomerListItem) onTimeline;
  final Function(CustomerListItem) onAddContact;
  final Function(CustomerListItem) onDelete;

  const CustomerActionCallbacks({
    required this.onProfile,
    required this.onEdit,
    required this.onContacts,
    required this.onTimeline,
    required this.onAddContact,
    required this.onDelete,
  });
}

// ==========================================
// TARGETED REBUILD WIDGET (O(1) Checkboxes)
// ==========================================
class SelectiveRowBuilder extends StatefulWidget {
  final ValueNotifier<Set<String>> notifier;
  final String itemId;
  final Widget Function(BuildContext context, bool isSelected) builder;

  const SelectiveRowBuilder({
    Key? key,
    required this.notifier,
    required this.itemId,
    required this.builder,
  }) : super(key: key);

  @override
  State<SelectiveRowBuilder> createState() => _SelectiveRowBuilderState();
}

class _SelectiveRowBuilderState extends State<SelectiveRowBuilder> {
  late bool _isSelected;

  @override
  void initState() {
    super.initState();
    _isSelected = widget.notifier.value.contains(widget.itemId);
    widget.notifier.addListener(_handleChange);
  }

  @override
  void didUpdateWidget(SelectiveRowBuilder oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.notifier != widget.notifier) {
      oldWidget.notifier.removeListener(_handleChange);
      widget.notifier.addListener(_handleChange);
    }
    if (oldWidget.itemId != widget.itemId) {
      _isSelected = widget.notifier.value.contains(widget.itemId);
    }
  }

  @override
  void dispose() {
    widget.notifier.removeListener(_handleChange);
    super.dispose();
  }

  void _handleChange() {
    final currentlySelected = widget.notifier.value.contains(widget.itemId);
    if (currentlySelected != _isSelected) {
      setState(() => _isSelected = currentlySelected);
    }
  }

  @override
  Widget build(BuildContext context) {
    return widget.builder(context, _isSelected);
  }
}

// ==========================================
// MAIN SCREEN
// ==========================================

class ScreensCustomerList extends StatefulWidget {
  const ScreensCustomerList({Key? key}) : super(key: key);

  @override
  State<ScreensCustomerList> createState() => _ScreensCustomerListState();
}

class _ScreensCustomerListState extends State<ScreensCustomerList> {
  final TextEditingController _searchController = TextEditingController();
  final ScrollController _scrollController = ScrollController();
  Timer? _debounceTimer;

  String _searchQuery = '';
  String _ownershipFilter = 'all';
  String _statusFilter = '';
  String _priorityFilter = '';
  String _customerTypeFilter = '';
  String _industryFilter = '';
  String _cityFilter = '';
  String _customerStageFilter = '';

  bool _isLoading = true;
  bool _isChangingPage = false;
  final int _pageSize = 20;
  int _currentPage = 1;
  int _totalServerRecords = 0;

  List<CustomerListItem> _currentItems = [];
  List<CustomerListItem> _filteredItems = [];

  final Map<int, DocumentSnapshot?> _pageCursors = {1: null};

  bool _isTableView = true;
  String _sortBy = 'updatedAt';
  bool _sortDesc = true;
  final ValueNotifier<Set<String>> _selectedCustomerIdsNotifier = ValueNotifier({});

  Map<String, dynamic>? _currentUserData;
  String _companyId = '';
  String _userRole = 'sales';
  String _currentUserName = '';
  final Map<String, String> _userNameCache = {};

  @override
  void initState() {
    super.initState();
    _loadPreferences();
    _initializeUserAndData();
  }

  @override
  void dispose() {
    _debounceTimer?.cancel();
    _searchController.dispose();
    _scrollController.dispose();
    _selectedCustomerIdsNotifier.dispose();
    super.dispose();
  }

  Future<void> _loadPreferences() async {
    try {
      final prefs = await SharedPreferences.getInstance();
      setState(() {
        _isTableView = prefs.getBool('erp_customer_view_preference') ?? true;
        _sortBy = prefs.getString('erp_customer_sort_by') ?? 'updatedAt';
        _sortDesc = prefs.getBool('erp_customer_sort_desc') ?? true;
      });
    } catch (e, stack) {
      _logError('CRM', '_loadPreferences', e, stack);
    }
  }

  Future<void> _toggleViewMode() async {
    setState(() => _isTableView = !_isTableView);
    try {
      final prefs = await SharedPreferences.getInstance();
      await prefs.setBool('erp_customer_view_preference', _isTableView);
    } catch (_) {}
  }

  Future<void> _updateSort(String sortField, bool desc) async {
    setState(() {
      _sortBy = sortField;
      _sortDesc = desc;
      _currentPage = 1;
      _pageCursors.clear();
      _pageCursors[1] = null;
    });
    try {
      final prefs = await SharedPreferences.getInstance();
      await prefs.setString('erp_customer_sort_by', sortField);
      await prefs.setBool('erp_customer_sort_desc', desc);
    } catch (_) {}
    _fetchPageData(1);
  }

  Future<void> _initializeUserAndData() async {
    try {
      final user = FirebaseAuth.instance.currentUser;
      if (user == null) return;

      final data = await _loadCurrentUserProfile(user.uid);
      if (data == null) return;

      _companyId = _safeString(data['companyId']);

      // Strict role assignment from the robust extraction pipeline
      _userRole = _safeString(data['resolvedStrictRole']);
      if (_userRole.isEmpty) _userRole = 'sales';

      _currentUserName = _safeString(data['name'] ?? data['userName'] ?? data['displayName']);
      _currentUserData = data;

      _loadCompanyUsersCache();
      await _fetchPageData(1);
    } catch (e, stack) {
      _logError('CRM', '_initializeUserAndData', e, stack);
    }
  }

  Future<Map<String, dynamic>?> _loadCurrentUserProfile(String uid) async {
    final firestore = FirebaseFirestore.instance;
    final globalDoc = await firestore.collection('users').doc(uid).get();
    final globalData = globalDoc.data() ?? <String, dynamic>{};

    String companyId = (globalData['companyId'] ?? '').toString();
    if (companyId.isEmpty) {
      final companyIds = globalData['companyIds'];
      if (companyIds is List && companyIds.isNotEmpty) {
        companyId = companyIds.first.toString();
      } else {
        final memberships = globalData['memberships'];
        if (memberships is Map && memberships.isNotEmpty) {
          companyId = memberships.keys.first.toString();
        }
      }
    }

    if (companyId.isEmpty) return globalData;

    final companyUserDoc = await firestore.collection('companies').doc(companyId).collection('users').doc(uid).get();
    final companyData = companyUserDoc.data() ?? <String, dynamic>{};

    // 🚨 CRITICAL ROLE RESOLUTION
    // Strictly isolates roles so global tests cannot bleed into company-specific security limits
    String resolvedRole = 'sales';
    if (companyData['role'] != null && companyData['role'].toString().trim().isNotEmpty) {
      resolvedRole = companyData['role'].toString().trim().toLowerCase();
    } else if (globalData['memberships'] is Map && globalData['memberships'][companyId] is Map && globalData['memberships'][companyId]['role'] != null) {
      resolvedRole = globalData['memberships'][companyId]['role'].toString().trim().toLowerCase();
    } else if (globalData['role'] != null && globalData['role'].toString().trim().isNotEmpty) {
      resolvedRole = globalData['role'].toString().trim().toLowerCase();
    }

    return {
      ...globalData,
      ...companyData,
      'companyId': companyId,
      'resolvedStrictRole': resolvedRole,
    };
  }

  Future<void> _loadCompanyUsersCache() async {
    if (_companyId.isEmpty) return;
    try {
      final snap = await FirebaseFirestore.instance.collection('companies').doc(_companyId).collection('users').get();
      for (var doc in snap.docs) {
        final d = doc.data();
        final name = _safeString(d['name'] ?? d['userName'] ?? d['displayName']);
        if (name.isNotEmpty) _userNameCache[doc.id] = name;
      }
      if (mounted) setState(() {});
    } catch (_) {}
  }

  // 🚨 CRITICAL FIX: "manager" and "sales_manager" are NO LONGER considered Admins
  // Based strictly on your business rule: "ADMIN / OWNER / SUPERADMIN Can see ALL customers"
  bool _isStrictAdmin(String role) {
    final r = role.toLowerCase().trim();
    return r == 'owner' || r == 'superadmin' || r == 'admin';
  }

  bool _hasCustomerPermission(Map<String, dynamic>? userData, {String action = 'view'}) {
    if (userData == null) return false;
    final role = (userData['resolvedStrictRole'] ?? userData['role'] ?? '').toString();
    if (_isStrictAdmin(role)) return true;

    final permissions = userData['permissions'];
    if (permissions is! Map) return false;

    final crm = permissions['crm'];
    if (crm is Map) {
      final customers = crm['customers'];
      if (customers is Map && customers[action] == true) return true;
    }

    if (permissions['customers'] == true && action == 'view') return true;
    if (permissions['customers'] is Map && permissions['customers'][action] == true) return true;

    return false;
  }

  // =======================================================
  // 🔒 ERP SECURITY: SERVER-SIDE OWNERSHIP QUERY
  // =======================================================
  Query<Map<String, dynamic>> _buildBaseQuery() {
    final currentUserUid = FirebaseAuth.instance.currentUser?.uid ?? '';
    final isAdmin = _isStrictAdmin(_userRole);

    Query<Map<String, dynamic>> query = FirebaseFirestore.instance
        .collection('companies')
        .doc(_companyId)
        .collection('customers');

    // NATIVE FIRESTORE SECURITY ENFORCEMENT
    // Guaranteed to block unauthorized data from entering memory or pagination.
    if (!isAdmin) {
      query = query.where(Filter.or(
        Filter('createdByUid', isEqualTo: currentUserUid),
        Filter('assignedToUid', isEqualTo: currentUserUid),
        Filter('recordOwnerUid', isEqualTo: currentUserUid),
        Filter('createdBy', isEqualTo: currentUserUid), // Support Legacy Data
      ));
    }

    if (_searchQuery.isNotEmpty) {
      final normalizedQuery = normalizeCustomerName(_searchQuery);
      query = query.where('searchKeywords', arrayContains: normalizedQuery.isNotEmpty ? normalizedQuery : _searchQuery.trim().toLowerCase());
    }

    if (_sortBy == 'companyName') {
      query = query.orderBy('companyNameLower', descending: _sortDesc);
    } else {
      query = query.orderBy(_sortBy, descending: _sortDesc);
    }

    return query;
  }

  Future<void> _fetchPageData(int targetPage) async {
    if (_companyId.isEmpty) return;

    setState(() {
      if (targetPage == 1) _isLoading = true;
      _isChangingPage = true;
    });

    try {
      final query = _buildBaseQuery();

      if (targetPage == 1) {
        final countSnap = await query.count().get();
        _totalServerRecords = countSnap.count ?? 0;
      }

      if (targetPage > 1 && _pageCursors[targetPage] == null) {
        final skipCount = (targetPage - 1) * _pageSize;
        final skipSnap = await query.limit(skipCount).get();
        if (skipSnap.docs.isNotEmpty) {
          _pageCursors[targetPage] = skipSnap.docs.last;
        }
      }

      Query<Map<String, dynamic>> pagedQuery = query.limit(_pageSize);
      if (targetPage > 1 && _pageCursors[targetPage] != null) {
        pagedQuery = pagedQuery.startAfterDocument(_pageCursors[targetPage]!);
      } else if (targetPage > 1) {
        setState(() => _isChangingPage = false);
        return;
      }

      final snapshot = await pagedQuery.get();

      if (snapshot.docs.isNotEmpty) {
        _pageCursors[targetPage + 1] = snapshot.docs.last;
        _currentItems = snapshot.docs.map((doc) => CustomerListItem.fromSnapshot(doc)).toList();
        _currentPage = targetPage;
      } else if (targetPage == 1) {
        _currentItems = [];
      }

      _applyLocalFilters();

      if (_scrollController.hasClients) {
        _scrollController.jumpTo(0);
      }

    } catch (e, stack) {
      _logError('CRM', '_fetchPageData', e, stack);
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text('Data load failed: $e'), backgroundColor: Colors.red));
      }
    } finally {
      if (mounted) {
        setState(() {
          _isLoading = false;
          _isChangingPage = false;
        });
      }
    }
  }

  void _onSearchChanged(String query) {
    if (_debounceTimer?.isActive ?? false) _debounceTimer!.cancel();
    _debounceTimer = Timer(const Duration(milliseconds: 600), () {
      if (_searchQuery != query) {
        setState(() {
          _searchQuery = query;
          _pageCursors.clear();
          _pageCursors[1] = null;
        });
        _fetchPageData(1);
      }
    });
  }

  // =======================================================
  // 🔍 DEBUGGING & LOCAL DEFENSIVE FILTERS
  // =======================================================
  void _applyLocalFilters() {
    final currentUserUid = FirebaseAuth.instance.currentUser?.uid ?? '';
    final isAdmin = _isStrictAdmin(_userRole);

    // 🔥 REQUIRED AUDIT LOGS FOR TERMINAL INSPECTION
    debugPrint('\n=========================================================');
    debugPrint('🔍 CRM SECURITY AUDIT LOG');
    debugPrint('Current User UID: $currentUserUid');
    debugPrint('Current User Role: $_userRole');
    debugPrint('isAdmin result: $isAdmin');
    debugPrint('=========================================================');

    final filtered = _currentItems.where((doc) {
      if (doc.isDeleted) return false;

      // 🔥 DEFENSIVE LAYER 2: Ensure strictly only correct users pass rendering
      bool isVisible = true;
      if (!isAdmin) {
        final isOwner = (doc.createdByUid == currentUserUid) ||
            (doc.assignedToUid == currentUserUid) ||
            (doc.recordOwnerUid == currentUserUid);
        if (!isOwner) isVisible = false;
      }

      debugPrint('Customer ID: ${doc.id}');
      debugPrint('Customer Name: ${doc.displayName}');
      debugPrint('createdByUid: ${doc.createdByUid}');
      debugPrint('assignedToUid: ${doc.assignedToUid}');
      debugPrint('recordOwnerUid: ${doc.recordOwnerUid}');
      debugPrint('Visibility Decision: ${isVisible ? "VISIBLE" : "BLOCKED"}');
      debugPrint('---');

      if (!isVisible) return false;

      // Standard user-selected UI filters
      if (_statusFilter.isNotEmpty && doc.status.toLowerCase() != _statusFilter.trim().toLowerCase()) return false;
      if (_priorityFilter.isNotEmpty && doc.priority.toLowerCase() != _priorityFilter.trim().toLowerCase()) return false;
      if (_customerTypeFilter.isNotEmpty && doc.customerType.toLowerCase() != _customerTypeFilter.trim().toLowerCase()) return false;
      if (_industryFilter.isNotEmpty && doc.industry.toLowerCase() != _industryFilter.trim().toLowerCase()) return false;
      if (_customerStageFilter.isNotEmpty && doc.customerStage.toLowerCase() != _customerStageFilter.trim().toLowerCase()) return false;

      if (_ownershipFilter == 'assigned_to_me' && doc.assignedToUid != currentUserUid) return false;
      if (_ownershipFilter == 'created_by_me' && doc.createdByUid != currentUserUid) return false;

      if (_cityFilter.isNotEmpty) {
        final citySearch = _cityFilter.trim().toLowerCase();
        if (!doc.citySearch.contains(citySearch) && !doc.stateSearch.contains(citySearch)) return false;
      }

      return true;
    }).toList();

    setState(() {
      _filteredItems = filtered;
    });
  }

  bool get _hasActiveFilters {
    return _ownershipFilter != 'all' || _statusFilter.isNotEmpty || _priorityFilter.isNotEmpty ||
        _customerTypeFilter.isNotEmpty || _industryFilter.isNotEmpty || _cityFilter.isNotEmpty ||
        _customerStageFilter.isNotEmpty;
  }

  void _resetFilters() {
    setState(() {
      _ownershipFilter = 'all';
      _statusFilter = '';
      _priorityFilter = '';
      _customerTypeFilter = '';
      _industryFilter = '';
      _cityFilter = '';
      _customerStageFilter = '';
    });
    _applyLocalFilters();
  }

  void _toggleSelection(String id) {
    final current = Set<String>.from(_selectedCustomerIdsNotifier.value);
    if (current.contains(id)) {
      current.remove(id);
    } else {
      current.add(id);
    }
    _selectedCustomerIdsNotifier.value = current;
  }

  // --- ACTIONS ---
  void _openCustomer360(DocumentReference<Map<String, dynamic>> customerRef) {
    Navigator.push(context, MaterialPageRoute(builder: (_) => ScreensCustomer360(customerRef: customerRef, companyId: _companyId)));
  }

  void _openAddCustomer({
    required BuildContext context,
    required String companyId,
    required String userUid,
    required String role,
    DocumentReference<Map<String, dynamic>>? existingDoc,
  }) async {
    final result = await Navigator.push(context, MaterialPageRoute(
        builder: (_) => ScreensAddCustomer(existingDoc: existingDoc, companyId: companyId, currentUserUid: userUid, currentUserRole: role)));
    if (result == true) _fetchPageData(_currentPage);
  }

  Future<void> _deleteCustomer(CustomerListItem customerDoc) async {
    final confirm = await showDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: const Text('Delete customer?'),
        content: Text('Are you sure you want to delete "${customerDoc.displayName}"?\n\nThis will archive the customer and hide it from views.'),
        actions: [
          TextButton(onPressed: () => Navigator.pop(ctx, false), child: const Text('Cancel')),
          TextButton(onPressed: () => Navigator.pop(ctx, true), child: const Text('Delete', style: TextStyle(color: Colors.red))),
        ],
      ),
    );

    if (confirm != true) return;

    try {
      final batch = FirebaseFirestore.instance.batch();
      batch.update(customerDoc.reference, {
        'isDeleted': true,
        'deletedAt': FieldValue.serverTimestamp(),
        'deletedByUid': FirebaseAuth.instance.currentUser?.uid ?? '',
        'status': 'Deleted'
      });
      await batch.commit();

      _fetchPageData(_currentPage);

      if (!mounted) return;
      ScaffoldMessenger.of(context).showSnackBar(const SnackBar(content: Text('Customer deleted successfully'), backgroundColor: Colors.green));
    } catch (e, stack) {
      _logError('CRM', '_deleteCustomer', e, stack);
      if (!mounted) return;
      ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text('Failed to delete customer: $e'), backgroundColor: Colors.red));
    }
  }

  Future<void> _openFilterSheet() async {
    String tempOwnership = _ownershipFilter;
    String tempStatus = _statusFilter;
    String tempPriority = _priorityFilter;
    String tempCustomerType = _customerTypeFilter;
    String tempIndustry = _industryFilter;
    String tempCustomerStage = _customerStageFilter;
    final cityController = TextEditingController(text: _cityFilter);

    await showModalBottomSheet(
      context: context,
      isScrollControlled: true,
      showDragHandle: true,
      backgroundColor: Colors.white,
      builder: (context) {
        return Padding(
          padding: EdgeInsets.fromLTRB(16, 6, 16, MediaQuery.of(context).viewInsets.bottom + 16),
          child: SingleChildScrollView(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                const Text('Filters', style: TextStyle(fontSize: 16, fontWeight: FontWeight.w700)),
                const SizedBox(height: 14),
                DropdownButtonFormField<String>(
                  initialValue: tempOwnership,
                  decoration: const InputDecoration(labelText: 'Ownership', isDense: true, border: OutlineInputBorder()),
                  items: const [
                    DropdownMenuItem(value: 'all', child: Text('All')),
                    DropdownMenuItem(value: 'assigned_to_me', child: Text('Assigned to Me')),
                    DropdownMenuItem(value: 'created_by_me', child: Text('Created by Me')),
                  ],
                  onChanged: (value) => tempOwnership = value ?? 'all',
                ),
                const SizedBox(height: 10),
                DropdownButtonFormField<String>(
                  initialValue: tempCustomerStage.isEmpty ? null : tempCustomerStage,
                  decoration: const InputDecoration(labelText: 'Customer Stage', isDense: true, border: OutlineInputBorder()),
                  items: const [
                    DropdownMenuItem(value: 'potential customer', child: Text('Potential Customer')),
                    DropdownMenuItem(value: 'existing customer', child: Text('Existing Customer')),
                  ],
                  onChanged: (value) => tempCustomerStage = value ?? '',
                ),
                const SizedBox(height: 10),
                DropdownButtonFormField<String>(
                  initialValue: tempStatus.isEmpty ? null : tempStatus,
                  decoration: const InputDecoration(labelText: 'Status', isDense: true, border: OutlineInputBorder()),
                  items: const [
                    DropdownMenuItem(value: 'active', child: Text('Active')),
                    DropdownMenuItem(value: 'prospect', child: Text('Prospect')),
                    DropdownMenuItem(value: 'lead', child: Text('Lead')),
                    DropdownMenuItem(value: 'dormant', child: Text('Dormant')),
                    DropdownMenuItem(value: 'blocked', child: Text('Blocked')),
                  ],
                  onChanged: (value) => tempStatus = value ?? '',
                ),
                const SizedBox(height: 10),
                TextField(controller: cityController, decoration: const InputDecoration(labelText: 'City / State', isDense: true, border: OutlineInputBorder())),
                const SizedBox(height: 14),
                Row(
                  children: [
                    Expanded(child: TextButton(onPressed: () { _resetFilters(); Navigator.pop(context); }, child: const Text('Reset'))),
                    Expanded(child: ElevatedButton(onPressed: () {
                      setState(() {
                        _ownershipFilter = tempOwnership;
                        _statusFilter = tempStatus;
                        _customerStageFilter = tempCustomerStage;
                        _cityFilter = cityController.text.trim();
                      });
                      _applyLocalFilters();
                      Navigator.pop(context);
                    }, child: const Text('Apply'))),
                  ],
                ),
              ],
            ),
          ),
        );
      },
    );
  }

  // --- UI RENDERING ---
  @override
  Widget build(BuildContext context) {
    if (_currentUserData == null) {
      return const Scaffold(body: Center(child: CircularProgressIndicator()));
    }

    final firebaseUser = FirebaseAuth.instance.currentUser;
    if (firebaseUser == null || _companyId.isEmpty || !_hasCustomerPermission(_currentUserData, action: 'view')) {
      return const Scaffold(body: Center(child: Text('Permission Denied or Unauthenticated')));
    }

    final bool canCreate = _hasCustomerPermission(_currentUserData, action: 'create');

    final actionCallbacks = CustomerActionCallbacks(
      onProfile: (doc) => _openCustomer360(doc.reference),
      onEdit: (doc) => _openAddCustomer(context: context, companyId: _companyId, userUid: firebaseUser.uid, role: _userRole, existingDoc: doc.reference),
      onContacts: (doc) => Navigator.push(context, MaterialPageRoute(builder: (_) => ScreensContactList(companyRef: doc.reference, companyName: doc.displayName))),
      onTimeline: (doc) => Navigator.push(context, MaterialPageRoute(builder: (_) => ScreensCustomerTimeline(customerRef: doc.reference, companyId: _companyId, currentUserUid: firebaseUser.uid, currentUserName: _currentUserName, customerName: doc.displayName))),
      onAddContact: (doc) => Navigator.push(context, MaterialPageRoute(builder: (_) => ScreensAddContact(companyRef: doc.reference))),
      onDelete: (doc) => _deleteCustomer(doc),
    );

    return Scaffold(
      appBar: AppBar(elevation: 0, toolbarHeight: 6, automaticallyImplyLeading: false, backgroundColor: Colors.white),
      floatingActionButton: canCreate ? FloatingActionButton(tooltip: 'Add Customer', onPressed: () => _openAddCustomer(context: context, companyId: _companyId, userUid: firebaseUser.uid, role: _userRole), child: const Icon(Icons.add)) : null,
      floatingActionButtonLocation: FloatingActionButtonLocation.endFloat,
      backgroundColor: Colors.grey.shade50,
      body: LayoutBuilder(
        builder: (context, constraints) {
          final forceCardView = constraints.maxWidth < 1100;
          final effectiveTableView = forceCardView ? false : _isTableView;

          return Column(
            children: [
              // ENTERPRISE HEADER
              Container(
                color: Colors.white,
                padding: const EdgeInsets.fromLTRB(16, 6, 16, 8),
                child: Row(
                  children: [
                    ConstrainedBox(
                      constraints: const BoxConstraints(maxWidth: 320),
                      child: SizedBox(
                        height: 38,
                        child: TextField(
                          controller: _searchController,
                          onChanged: _onSearchChanged,
                          decoration: InputDecoration(
                            hintText: 'Search...',
                            prefixIcon: const Icon(Icons.search, size: 18),
                            suffixIcon: _searchQuery.trim().isEmpty ? null : IconButton(icon: const Icon(Icons.close, size: 17), onPressed: () { _searchController.clear(); _onSearchChanged(''); }),
                            isDense: true, filled: true, fillColor: Colors.grey.shade100,
                            contentPadding: const EdgeInsets.symmetric(horizontal: 10, vertical: 8),
                            border: OutlineInputBorder(borderRadius: BorderRadius.circular(10), borderSide: BorderSide.none),
                          ),
                        ),
                      ),
                    ),
                    const SizedBox(width: 8),
                    SizedBox(height: 38, width: 38, child: Material(color: Colors.grey.shade100, borderRadius: BorderRadius.circular(10), child: InkWell(borderRadius: BorderRadius.circular(10), onTap: _openFilterSheet, child: Stack(alignment: Alignment.center, children: [Icon(Icons.tune_rounded, size: 18, color: Colors.grey.shade800), if (_hasActiveFilters) Positioned(right: 8, top: 8, child: Container(width: 7, height: 7, decoration: BoxDecoration(color: Colors.blue.shade700, shape: BoxShape.circle)))])))),
                    const SizedBox(width: 8),
                    PopupMenuButton<String>(
                      icon: Icon(Icons.sort, size: 20, color: Colors.grey.shade700),
                      onSelected: (val) { final parts = val.split('_'); _updateSort(parts[0], parts[1] == 'desc'); },
                      itemBuilder: (ctx) => const [
                        PopupMenuItem(value: 'updatedAt_desc', child: Text('Last Activity (Newest)')),
                        PopupMenuItem(value: 'createdAt_desc', child: Text('Created Date (Newest)')),
                        PopupMenuItem(value: 'companyName_asc', child: Text('Company Name (A-Z)')),
                      ],
                    ),
                    const SizedBox(width: 8),
                    IconButton(icon: Icon(_isTableView ? Icons.grid_view_rounded : Icons.table_rows_rounded, size: 20), onPressed: _toggleViewMode, color: Colors.grey.shade700),
                  ],
                ),
              ),
              if (_hasActiveFilters) Container(color: Colors.white, padding: const EdgeInsets.fromLTRB(16, 0, 16, 4), child: Row(children: [Expanded(child: Text('Filters applied', style: TextStyle(fontSize: 12, color: Colors.grey.shade700, fontWeight: FontWeight.w500))), TextButton(onPressed: _resetFilters, child: const Text('Clear'))])),
              const Divider(height: 1, thickness: 1),

              // MAIN CONTENT LIST OR TABLE
              Expanded(
                child: _isLoading
                    ? const _SkeletonLoader()
                    : _filteredItems.isEmpty
                    ? _EmptyCustomersState(hasSearch: _searchQuery.trim().isNotEmpty || _hasActiveFilters, onReset: () { _searchController.clear(); _onSearchChanged(''); _resetFilters(); })
                    : effectiveTableView
                    ? _buildTableView(actionCallbacks, constraints.maxWidth, canEdit: _hasCustomerPermission(_currentUserData, action: 'edit'), canDelete: _hasCustomerPermission(_currentUserData, action: 'delete'), canCreate: canCreate)
                    : _buildListView(actionCallbacks, canEdit: _hasCustomerPermission(_currentUserData, action: 'edit'), canDelete: _hasCustomerPermission(_currentUserData, action: 'delete'), currentUserId: firebaseUser.uid, canCreate: canCreate),
              ),
            ],
          );
        },
      ),
    );
  }

  Widget _buildPaginationBar(bool hasFab) {
    int totalPages = (_totalServerRecords / _pageSize).ceil();
    if (totalPages == 0) totalPages = 1;

    int startIndex = ((_currentPage - 1) * _pageSize) + 1;
    int endIndex = startIndex + _currentItems.length - 1;
    if (_totalServerRecords == 0) {
      startIndex = 0;
      endIndex = 0;
    }

    List<Widget> pageButtons = [];
    int startPage = math.max(1, _currentPage - 2);
    int endPage = math.min(totalPages, startPage + 4);
    if (endPage - startPage < 4) {
      startPage = math.max(1, endPage - 4);
    }

    for (int i = startPage; i <= endPage; i++) {
      bool isCurrent = i == _currentPage;
      pageButtons.add(
          InkWell(
            onTap: isCurrent ? null : () => _fetchPageData(i),
            borderRadius: BorderRadius.circular(6),
            child: Container(
              margin: const EdgeInsets.symmetric(horizontal: 2),
              padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 6),
              decoration: BoxDecoration(
                  color: isCurrent ? Colors.blue.shade50 : Colors.transparent,
                  borderRadius: BorderRadius.circular(6),
                  border: Border.all(color: isCurrent ? Colors.blue.shade200 : Colors.transparent)
              ),
              child: Text('$i', style: TextStyle(fontWeight: isCurrent ? FontWeight.bold : FontWeight.w600, color: isCurrent ? Colors.blue.shade800 : Colors.grey.shade600, fontSize: 13)),
            ),
          )
      );
    }

    return Container(
      padding: EdgeInsets.only(
        left: 16,
        right: hasFab ? 88.0 : 16.0,
        top: 12,
        bottom: 12 + MediaQuery.of(context).padding.bottom,
      ),
      decoration: BoxDecoration(
        color: Colors.white,
        border: Border(top: BorderSide(color: Colors.grey.shade200)),
      ),
      child: Row(
        children: [
          Text(
            '$startIndex - $endIndex of $_totalServerRecords',
            style: const TextStyle(fontSize: 12, color: Colors.black87, fontWeight: FontWeight.w600),
          ),
          const Spacer(),
          if (_isChangingPage)
            const Padding(
              padding: EdgeInsets.only(right: 16),
              child: SizedBox(width: 14, height: 14, child: CircularProgressIndicator(strokeWidth: 2)),
            ),
          Row(
            mainAxisSize: MainAxisSize.min,
            children: [
              OutlinedButton(
                style: OutlinedButton.styleFrom(
                    padding: const EdgeInsets.symmetric(horizontal: 10),
                    minimumSize: const Size(0, 32),
                    textStyle: const TextStyle(fontWeight: FontWeight.w600, fontSize: 12)
                ),
                onPressed: _currentPage > 1 ? () => _fetchPageData(_currentPage - 1) : null,
                child: const Text('Prev'),
              ),
              const SizedBox(width: 4),
              ...pageButtons,
              const SizedBox(width: 4),
              OutlinedButton(
                style: OutlinedButton.styleFrom(
                    padding: const EdgeInsets.symmetric(horizontal: 10),
                    minimumSize: const Size(0, 32),
                    textStyle: const TextStyle(fontWeight: FontWeight.w600, fontSize: 12)
                ),
                onPressed: _currentPage < totalPages ? () => _fetchPageData(_currentPage + 1) : null,
                child: const Text('Next'),
              ),
            ],
          )
        ],
      ),
    );
  }

  Widget _buildListView(CustomerActionCallbacks callbacks, {required bool canEdit, required bool canDelete, required String currentUserId, required bool canCreate}) {
    return CustomScrollView(
      controller: _scrollController,
      physics: const AlwaysScrollableScrollPhysics(),
      slivers: [
        SliverList(
          delegate: SliverChildBuilderDelegate(
                (context, index) {
              final doc = _filteredItems[index];
              return SelectiveRowBuilder(
                notifier: _selectedCustomerIdsNotifier,
                itemId: doc.id,
                builder: (context, isSelected) {
                  return CustomerCardWidget(
                    doc: doc,
                    isSelected: isSelected,
                    onToggleSelection: _toggleSelection,
                    userNameCache: _userNameCache,
                    canEdit: canEdit,
                    canDelete: canDelete,
                    currentUserId: currentUserId,
                    callbacks: callbacks,
                  );
                },
              );
            },
            childCount: _filteredItems.length,
          ),
        ),
        SliverToBoxAdapter(
          child: _buildPaginationBar(canCreate),
        )
      ],
    );
  }

  Widget _buildTableView(CustomerActionCallbacks callbacks, double maxWidth, {required bool canEdit, required bool canDelete, required bool canCreate}) {
    final double minWidth = math.max(1140.0, maxWidth);
    return SingleChildScrollView(
      scrollDirection: Axis.horizontal,
      child: ConstrainedBox(
        constraints: BoxConstraints(minWidth: minWidth),
        child: SizedBox(
          width: minWidth,
          child: CustomScrollView(
            controller: _scrollController,
            physics: const AlwaysScrollableScrollPhysics(),
            slivers: [
              SliverToBoxAdapter(
                child: Container(
                  color: Colors.grey.shade100,
                  padding: _kTableContainerPadding,
                  child: const Row(
                    children: [
                      SizedBox(width: 40),
                      SizedBox(width: 12),
                      SizedBox(width: 250, child: Text('Company', style: _kTableHeaderStyle)),
                      SizedBox(width: 12),
                      SizedBox(width: 160, child: Text('Location', style: _kTableHeaderStyle)),
                      SizedBox(width: 12),
                      SizedBox(width: 140, child: Text('Contact', style: _kTableHeaderStyle)),
                      SizedBox(width: 12),
                      SizedBox(width: 120, child: Text('Status / Stage', style: _kTableHeaderStyle)),
                      SizedBox(width: 12),
                      SizedBox(width: 130, child: Text('Assigned To', style: _kTableHeaderStyle)),
                      SizedBox(width: 12),
                      SizedBox(width: 120, child: Text('Activity & Audit', style: _kTableHeaderStyle)),
                      SizedBox(width: 12),
                      SizedBox(width: 60, child: Center(child: Text('Actions', style: _kTableHeaderStyle))),
                    ],
                  ),
                ),
              ),
              SliverFixedExtentList(
                itemExtent: 72.0,
                delegate: SliverChildBuilderDelegate(
                      (context, index) {
                    final doc = _filteredItems[index];
                    return SelectiveRowBuilder(
                      notifier: _selectedCustomerIdsNotifier,
                      itemId: doc.id,
                      builder: (context, isSelected) {
                        return CustomerTableRowWidget(
                          doc: doc,
                          isSelected: isSelected,
                          onToggleSelection: _toggleSelection,
                          userNameCache: _userNameCache,
                          canEdit: canEdit,
                          canDelete: canDelete,
                          callbacks: callbacks,
                        );
                      },
                    );
                  },
                  childCount: _filteredItems.length,
                ),
              ),
              SliverToBoxAdapter(
                child: _buildPaginationBar(canCreate),
              )
            ],
          ),
        ),
      ),
    );
  }
}

// ==========================================
// OPTIMIZED ENTERPRISE UI COMPONENTS
// ==========================================

class _SkeletonLoader extends StatelessWidget {
  const _SkeletonLoader({Key? key}) : super(key: key);

  @override
  Widget build(BuildContext context) {
    return ListView.builder(
      itemCount: 15,
      itemBuilder: (ctx, i) => Container(
        decoration: _kRowDecoration,
        padding: _kRowPadding,
        child: Row(
          crossAxisAlignment: CrossAxisAlignment.center,
          children: [
            Container(height: 20, width: 20, color: Colors.grey.shade100),
            const SizedBox(width: 16),
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                mainAxisAlignment: MainAxisAlignment.center,
                children: [
                  Container(height: 14, width: 200, color: Colors.grey.shade100),
                  const SizedBox(height: 8),
                  Container(height: 12, width: 120, color: Colors.grey.shade100),
                ],
              ),
            ),
          ],
        ),
      ),
    );
  }
}

class CustomerCardWidget extends StatelessWidget {
  final CustomerListItem doc;
  final bool isSelected;
  final ValueChanged<String> onToggleSelection;
  final Map<String, String> userNameCache;
  final bool canEdit;
  final bool canDelete;
  final String currentUserId;
  final CustomerActionCallbacks callbacks;

  const CustomerCardWidget({
    Key? key,
    required this.doc,
    required this.isSelected,
    required this.onToggleSelection,
    required this.userNameCache,
    required this.canEdit,
    required this.canDelete,
    required this.currentUserId,
    required this.callbacks,
  }) : super(key: key);

  String _resolveUserName(String uid, String fallback) {
    if (uid.isEmpty) return '';
    if (uid == currentUserId) return 'You';
    if (userNameCache.containsKey(uid)) return userNameCache[uid]!;
    return fallback.isNotEmpty ? fallback : uid;
  }

  @override
  Widget build(BuildContext context) {
    final assignedDisplay = _resolveUserName(doc.assignedToUid, doc.assignedToName);
    final createdByDisplay = _resolveUserName(doc.createdByUid, '');
    final updatedByDisplay = _resolveUserName(doc.updatedByUid, '');

    return InkWell(
      onTap: () => callbacks.onProfile(doc),
      child: Container(
        padding: _kCardPadding,
        decoration: isSelected ? _kSelectedRowDecoration : _kRowDecoration,
        child: Row(
          crossAxisAlignment: CrossAxisAlignment.center,
          children: [
            Checkbox(value: isSelected, onChanged: (_) => onToggleSelection(doc.id), shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(4))),
            const SizedBox(width: 8),
            Expanded(
              child: Column(
                mainAxisAlignment: MainAxisAlignment.center,
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Wrap(
                      crossAxisAlignment: WrapCrossAlignment.center,
                      spacing: 6,
                      children: [
                        Text(doc.displayName.isNotEmpty ? doc.displayName : '(Unnamed)', style: _kCompanyNameStyle),
                        if (doc.customerCode.isNotEmpty) Text(doc.customerCode, style: _kCustomerCodeStyle),
                        const SizedBox(width: 6),
                        if (doc.status.isNotEmpty) _CompactChip(label: doc.status, backgroundColor: _statusBg(doc.status), textColor: _statusFg(doc.status)),
                      ]
                  ),
                  const SizedBox(height: 6),
                  Wrap(
                    spacing: 16, runSpacing: 4,
                    children: [
                      if (doc.contactName.isNotEmpty) _IconText(Icons.person_outline, doc.contactName),
                      if (doc.phone.isNotEmpty) _IconText(Icons.phone_outlined, doc.phone),
                      if (assignedDisplay.isNotEmpty) _IconText(Icons.assignment_ind_outlined, assignedDisplay),
                    ],
                  ),
                  const SizedBox(height: 4),
                  // AUDIT TRAIL INFO ROW
                  Wrap(
                    spacing: 8, runSpacing: 4,
                    crossAxisAlignment: WrapCrossAlignment.center,
                    children: [
                      Text('Created: ${_formatCompactDate(doc.createdAt)} by $createdByDisplay', style: _kActivityTextStyle),
                      const Text('•', style: _kActivityTextStyle),
                      Text('Updated: ${_formatCompactDate(doc.updatedAt)} by $updatedByDisplay', style: _kActivityTextStyle),
                    ],
                  ),
                ],
              ),
            ),
            const SizedBox(width: 8),
            if (doc.email.isNotEmpty) Tooltip(message: doc.email, child: const Icon(Icons.email_outlined, size: 16, color: Color(0xFF94A3B8))),
            if (doc.email.isNotEmpty && doc.locationText.isNotEmpty) const SizedBox(width: 12),
            if (doc.locationText.isNotEmpty) Tooltip(message: doc.locationText, child: const Icon(Icons.location_on_outlined, size: 16, color: Color(0xFF94A3B8))),
            const SizedBox(width: 12),
            PopupMenuButton<String>(
              padding: EdgeInsets.zero,
              constraints: const BoxConstraints(),
              icon: const Icon(Icons.more_vert, size: 20, color: Color(0xFF64748B)),
              tooltip: 'Actions',
              onSelected: (value) {
                if (value == 'profile') callbacks.onProfile(doc);
                else if (value == 'edit') callbacks.onEdit(doc);
                else if (value == 'contacts') callbacks.onContacts(doc);
                else if (value == 'timeline') callbacks.onTimeline(doc);
                else if (value == 'add_contact') callbacks.onAddContact(doc);
                else if (value == 'delete') callbacks.onDelete(doc);
              },
              itemBuilder: (context) => [
                const PopupMenuItem(value: 'profile', child: Text('View Customer 360')),
                if (canEdit) const PopupMenuItem(value: 'edit', child: Text('Edit Customer')),
                const PopupMenuItem(value: 'contacts', child: Text('View Contacts')),
                const PopupMenuItem(value: 'timeline', child: Text('Activity Timeline')),
                if (canEdit) const PopupMenuItem(value: 'add_contact', child: Text('Add Contact')),
                if (canDelete) const PopupMenuDivider(),
                if (canDelete) const PopupMenuItem(value: 'delete', child: Text('Delete Customer', style: TextStyle(color: Colors.red))),
              ],
            ),
          ],
        ),
      ),
    );
  }
}

class CustomerTableRowWidget extends StatelessWidget {
  final CustomerListItem doc;
  final bool isSelected;
  final ValueChanged<String> onToggleSelection;
  final Map<String, String> userNameCache;
  final bool canEdit;
  final bool canDelete;
  final CustomerActionCallbacks callbacks;

  const CustomerTableRowWidget({
    Key? key,
    required this.doc,
    required this.isSelected,
    required this.onToggleSelection,
    required this.userNameCache,
    required this.canEdit,
    required this.canDelete,
    required this.callbacks,
  }) : super(key: key);

  String _resolveUserName(String uid, String fallback) {
    if (uid.isEmpty) return '';
    if (userNameCache.containsKey(uid)) return userNameCache[uid]!;
    return fallback.isNotEmpty ? fallback : uid;
  }

  @override
  Widget build(BuildContext context) {
    final assignedDisplay = doc.assignedToUid.isNotEmpty ? _resolveUserName(doc.assignedToUid, doc.assignedToName) : '-';
    final companyDisplay = doc.displayName.isNotEmpty ? doc.displayName : '(Unnamed)';
    final locationDisplay = doc.locationText.isNotEmpty ? doc.locationText : '-';

    return InkWell(
      onTap: () => callbacks.onProfile(doc),
      child: Container(
        decoration: isSelected ? _kSelectedRowDecoration : _kRowDecoration,
        padding: _kRowPadding,
        child: Row(
          crossAxisAlignment: CrossAxisAlignment.center,
          children: [
            SizedBox(
              width: 40,
              child: Center(
                child: Checkbox(value: isSelected, onChanged: (_) => onToggleSelection(doc.id)),
              ),
            ),
            const SizedBox(width: 12),
            SizedBox(
              width: 250,
              child: Container(
                alignment: Alignment.centerLeft,
                child: Column(
                  mainAxisAlignment: MainAxisAlignment.center,
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Tooltip(
                      message: companyDisplay,
                      child: Text(
                        companyDisplay,
                        style: const TextStyle(fontWeight: FontWeight.w700, fontSize: 13),
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                      ),
                    ),
                    if (doc.customerCode.isNotEmpty) ...[
                      const SizedBox(height: 4),
                      Text(doc.customerCode, style: _kCustomerCodeStyle, maxLines: 1, overflow: TextOverflow.ellipsis),
                    ],
                  ],
                ),
              ),
            ),
            const SizedBox(width: 12),
            SizedBox(
              width: 160,
              child: Container(
                alignment: Alignment.centerLeft,
                child: Tooltip(
                  message: locationDisplay,
                  child: Text(
                    locationDisplay,
                    style: _kTableTextStyle,
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                  ),
                ),
              ),
            ),
            const SizedBox(width: 12),
            SizedBox(
              width: 140,
              child: Container(
                alignment: Alignment.centerLeft,
                child: Column(
                  mainAxisAlignment: MainAxisAlignment.center,
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(doc.contactName.isNotEmpty ? doc.contactName : '-', style: _kTableTextStyle, maxLines: 1, overflow: TextOverflow.ellipsis),
                    if (doc.phone.isNotEmpty) ...[
                      const SizedBox(height: 4),
                      Text(doc.phone, style: _kTableMutedStyle, maxLines: 1, overflow: TextOverflow.ellipsis),
                    ],
                  ],
                ),
              ),
            ),
            const SizedBox(width: 12),
            SizedBox(
              width: 120,
              child: Container(
                alignment: Alignment.centerLeft,
                child: Column(
                  mainAxisAlignment: MainAxisAlignment.center,
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(doc.status.isNotEmpty ? doc.status : '-', style: TextStyle(fontSize: 12, color: _statusFg(doc.status), fontWeight: FontWeight.w600), maxLines: 1, overflow: TextOverflow.ellipsis),
                    if (doc.customerStage.isNotEmpty) ...[
                      const SizedBox(height: 4),
                      Text(doc.customerStage, style: _kTableMutedStyle, maxLines: 1, overflow: TextOverflow.ellipsis),
                    ],
                  ],
                ),
              ),
            ),
            const SizedBox(width: 12),
            SizedBox(width: 130, child: Container(alignment: Alignment.centerLeft, child: Text(assignedDisplay, style: _kTableTextStyle, maxLines: 1, overflow: TextOverflow.ellipsis))),
            const SizedBox(width: 12),
            SizedBox(
                width: 120,
                child: Container(
                  alignment: Alignment.centerLeft,
                  child: Column(
                    mainAxisAlignment: MainAxisAlignment.center,
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Text('C: ${_formatCompactDate(doc.createdAt)}', style: _kActivityTextStyle, maxLines: 1, overflow: TextOverflow.ellipsis),
                      const SizedBox(height: 4),
                      Text('U: ${_formatCompactDate(doc.updatedAt)}', style: _kActivityTextStyle, maxLines: 1, overflow: TextOverflow.ellipsis),
                    ],
                  ),
                )
            ),
            const SizedBox(width: 12),
            SizedBox(
                width: 60,
                child: Center(
                  child: PopupMenuButton<String>(
                    icon: Icon(Icons.more_vert, color: Colors.grey.shade600),
                    padding: EdgeInsets.zero,
                    constraints: const BoxConstraints(),
                    tooltip: 'Actions',
                    onSelected: (val) {
                      if (val == 'edit') callbacks.onEdit(doc);
                      if (val == 'profile') callbacks.onProfile(doc);
                      if (val == 'contacts') callbacks.onContacts(doc);
                      if (val == 'timeline') callbacks.onTimeline(doc);
                      if (val == 'add_contact') callbacks.onAddContact(doc);
                      if (val == 'delete') callbacks.onDelete(doc);
                    },
                    itemBuilder: (ctx) => [
                      const PopupMenuItem(value: 'profile', child: Text('View Customer 360')),
                      if (canEdit) const PopupMenuItem(value: 'edit', child: Text('Edit Customer')),
                      const PopupMenuItem(value: 'contacts', child: Text('View Contacts')),
                      const PopupMenuItem(value: 'timeline', child: Text('Activity Timeline')),
                      if (canEdit) const PopupMenuItem(value: 'add_contact', child: Text('Add Contact')),
                      if (canDelete) const PopupMenuDivider(),
                      if (canDelete) const PopupMenuItem(value: 'delete', child: Text('Delete Customer', style: TextStyle(color: Colors.red))),
                    ],
                  ),
                )
            ),
          ],
        ),
      ),
    );
  }
}

class _IconText extends StatelessWidget {
  final IconData icon;
  final String text;
  const _IconText(this.icon, this.text);

  @override
  Widget build(BuildContext context) {
    return Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          Icon(icon, size: 14, color: const Color(0xFF64748B)),
          const SizedBox(width: 4),
          Flexible(child: Text(text, maxLines: 1, overflow: TextOverflow.ellipsis, style: _kSecondaryTextStyle))
        ]
    );
  }
}

class _CompactChip extends StatelessWidget {
  final String label;
  final Color backgroundColor;
  final Color textColor;
  const _CompactChip({required this.label, required this.backgroundColor, required this.textColor});

  @override
  Widget build(BuildContext context) {
    return Container(
        padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 2),
        decoration: BoxDecoration(color: backgroundColor, borderRadius: BorderRadius.circular(4)),
        child: Text(label, style: TextStyle(fontSize: 10, fontWeight: FontWeight.w700, color: textColor))
    );
  }
}

class _EmptyCustomersState extends StatelessWidget {
  final bool hasSearch;
  final VoidCallback onReset;
  const _EmptyCustomersState({Key? key, required this.hasSearch, required this.onReset}) : super(key: key);
  @override Widget build(BuildContext context) { return Center(child: Column(mainAxisSize: MainAxisSize.min, children: [Icon(hasSearch ? Icons.search_off : Icons.business, size: 40, color: Colors.grey.shade400), const SizedBox(height: 16), Text(hasSearch ? 'No matching customers found' : 'No customers yet', style: TextStyle(fontSize: 16, fontWeight: FontWeight.w600, color: Colors.grey.shade800)), if (hasSearch) Padding(padding: const EdgeInsets.only(top: 16), child: OutlinedButton(onPressed: onReset, child: const Text('Reset Filters')))])); }
}

Color _statusBg(String status) {
  switch (status.toLowerCase()) {
    case 'active': return Colors.green.shade50;
    case 'prospect': return Colors.blue.shade50;
    case 'lead': return Colors.orange.shade50;
    case 'dormant': return Colors.grey.shade100;
    case 'blocked': return Colors.red.shade50;
    default: return Colors.grey.shade50;
  }
}

Color _statusFg(String status) {
  switch (status.toLowerCase()) {
    case 'active': return Colors.green.shade800;
    case 'prospect': return Colors.blue.shade800;
    case 'lead': return Colors.orange.shade800;
    case 'dormant': return Colors.grey.shade700;
    case 'blocked': return Colors.red.shade800;
    default: return Colors.grey.shade700;
  }
}