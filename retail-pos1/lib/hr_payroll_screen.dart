import 'dart:typed_data';

import 'package:csv/csv.dart';
import 'package:file_picker/file_picker.dart';
import 'package:flutter/material.dart';
import 'package:pdf/pdf.dart';
import 'package:pdf/widgets.dart' as pw;
import 'package:provider/provider.dart';

import 'hr_payroll_models.dart';
import 'main.dart' show AppState;

class HrPayrollScreen extends StatefulWidget {
  const HrPayrollScreen({super.key});

  @override
  State<HrPayrollScreen> createState() => _HrPayrollScreenState();
}

class _HrPayrollScreenState extends State<HrPayrollScreen>
    with SingleTickerProviderStateMixin {
  late final TabController _tabs = TabController(length: 4, vsync: this);
  final _deviceName = TextEditingController();
  final _deviceHost = TextEditingController();
  final _deviceSerial = TextEditingController();
  final _attendancePayload = TextEditingController();
  final _employeeId = TextEditingController();
  final _linkEmployeeId = TextEditingController();
  final _linkDeviceUserId = TextEditingController();
  final _amount = TextEditingController();
  final _itemName = TextEditingController();
  final _overtimeHours = TextEditingController(text: '0');
  final _undertimeHours = TextEditingController(text: '0');
  final _holidayDays = TextEditingController(text: '0');
  final _hoursPerDay = TextEditingController(text: '8');
  String _payPeriodType = 'MONTHLY';
  final Set<String> _selectedEmployeeIds = <String>{};

  @override
  void dispose() {
    _tabs.dispose();
    for (final controller in [
      _deviceName,
      _deviceHost,
      _deviceSerial,
      _attendancePayload,
      _employeeId,
      _linkEmployeeId,
      _linkDeviceUserId,
      _amount,
      _itemName,
      _overtimeHours,
      _undertimeHours,
      _holidayDays,
      _hoursPerDay,
    ]) {
      controller.dispose();
    }
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final state = context.watch<AppState>();
    if (!state.hasPermission('HR')) {
      return const Scaffold(
        body: Center(child: Text('HR permission is required.')),
      );
    }
    return Scaffold(
      appBar: AppBar(
        title: const Text('HR, Attendance & Payroll'),
        bottom: TabBar(
          controller: _tabs,
          tabs: const [
            Tab(text: 'Devices'),
            Tab(text: 'Attendance'),
            Tab(text: 'Allowances / Deductions'),
            Tab(text: 'Payroll'),
          ],
        ),
      ),
      body: TabBarView(
        controller: _tabs,
        children: [
          _devices(state),
          _attendance(state),
          _adjustments(state),
          _payroll(state),
        ],
      ),
    );
  }

  Widget _devices(AppState state) => ListView(
    padding: const EdgeInsets.all(16),
    children: [
      const Text(
        'ZKTeco iClock / ZK protocol configuration',
        style: TextStyle(fontSize: 18, fontWeight: FontWeight.bold),
      ),
      const SizedBox(height: 6),
      const Text(
        'The app stores device metadata and parses exported ADMS/ZK attendance payloads. Live device polling requires a secure connector service; device passwords are not stored in the APK.',
      ),
      const SizedBox(height: 12),
      _field(_deviceName, 'Device name'),
      _field(_deviceHost, 'IP address or hostname'),
      _field(_deviceSerial, 'Serial number'),
      FilledButton.icon(
        onPressed: () {
          final storeId = state.currentStore?.id;
          if (storeId == null || _deviceName.text.trim().isEmpty) return;
          state.saveBiometricDevice(
            BiometricDevice(
              id: 'bio-${DateTime.now().microsecondsSinceEpoch}',
              storeId: storeId,
              name: _deviceName.text.trim(),
              host: _deviceHost.text.trim(),
              serialNumber: _deviceSerial.text.trim(),
            ),
          );
          _deviceName.clear();
          _deviceHost.clear();
          _deviceSerial.clear();
        },
        icon: const Icon(Icons.add),
        label: const Text('Add device'),
      ),
      const SizedBox(height: 16),
      const Text(
        'Employee biometric link',
        style: TextStyle(fontWeight: FontWeight.bold),
      ),
      DropdownButtonFormField<String>(
        value: state.employees.isEmpty ? null : state.employees.first.id,
        items: state.employees
            .map(
              (employee) => DropdownMenuItem(
                value: employee.id,
                child: Text(employee.fullName),
              ),
            )
            .toList(),
        onChanged: (value) => _linkEmployeeId.text = value ?? '',
        decoration: const InputDecoration(labelText: 'Employee'),
      ),
      _field(_linkDeviceUserId, 'ZKTeco device user ID'),
      FilledButton.icon(
        onPressed: state.biometricDevices.isEmpty || state.employees.isEmpty
            ? null
            : () {
                final employeeId = _linkEmployeeId.text.isEmpty
                    ? state.employees.first.id
                    : _linkEmployeeId.text;
                final device = state.biometricDevices.first;
                final deviceUserId = _linkDeviceUserId.text.trim();
                if (deviceUserId.isEmpty) return;
                final matches = state.employees.where(
                  (employee) => employee.id == employeeId,
                );
                state.saveBiometricEmployeeLink(
                  BiometricEmployeeLink(
                    id: 'bio-link-${device.id}-$deviceUserId',
                    storeId: device.storeId,
                    employeeId: employeeId,
                    deviceId: device.id,
                    deviceUserId: deviceUserId,
                    displayName: matches.isEmpty ? '' : matches.first.fullName,
                  ),
                );
                _linkDeviceUserId.clear();
              },
        icon: const Icon(Icons.link),
        label: const Text('Save biometric link'),
      ),
      const Divider(height: 28),
      ...state.biometricDevices.map(
        (device) => Card(
          child: ListTile(
            leading: const Icon(Icons.fingerprint),
            title: Text(device.name),
            subtitle: Text(
              '${device.model} • ${device.protocol} • ${device.host}:${device.port}\nSerial: ${device.serialNumber}',
            ),
            trailing: Switch(
              value: device.enabled,
              onChanged: (value) {
                device.enabled = value;
                state.saveBiometricDevice(device);
              },
            ),
          ),
        ),
      ),
    ],
  );

  Widget _attendance(AppState state) => ListView(
    padding: const EdgeInsets.all(16),
    children: [
      const Text(
        'Attendance log import',
        style: TextStyle(fontSize: 18, fontWeight: FontWeight.bold),
      ),
      const Text(
        'Paste ADMS/ZK export lines in the form user ID, timestamp, punch type. Imported events are idempotent by device serial, user, timestamp, and punch type.',
      ),
      const SizedBox(height: 8),
      DropdownButtonFormField<String>(
        value: state.biometricDevices.isEmpty
            ? null
            : state.biometricDevices.first.id,
        items: state.biometricDevices
            .map((d) => DropdownMenuItem(value: d.id, child: Text(d.name)))
            .toList(),
        onChanged: (value) {},
      ),
      const SizedBox(height: 8),
      TextField(
        controller: _attendancePayload,
        minLines: 5,
        maxLines: 10,
        decoration: const InputDecoration(
          border: OutlineInputBorder(),
          hintText: '1001, 2025-01-15T08:00:00, IN',
        ),
      ),
      const SizedBox(height: 8),
      FilledButton.icon(
        onPressed: state.biometricDevices.isEmpty
            ? null
            : () {
                final device = state.biometricDevices.first;
                state.importAttendancePayload(device, _attendancePayload.text);
                _attendancePayload.clear();
              },
        icon: const Icon(Icons.sync),
        label: const Text('Import and synchronize'),
      ),
      const Divider(height: 28),
      ...state.attendanceLogs.reversed.map(
        (log) => ListTile(
          dense: true,
          leading: const Icon(Icons.access_time),
          title: Text('${log.punchedAt} • ${log.punchType}'),
          subtitle: Text(
            'User ${log.biometricUserId} • Employee ${log.employeeId.isEmpty ? 'unmapped' : log.employeeId} • ${log.source}',
          ),
        ),
      ),
    ],
  );

  Widget _adjustments(AppState state) => ListView(
    padding: const EdgeInsets.all(16),
    children: [
      const Text(
        'Dynamic payroll items',
        style: TextStyle(fontSize: 18, fontWeight: FontWeight.bold),
      ),
      CheckboxListTile(
        value:
            state.employees.isNotEmpty &&
            _selectedEmployeeIds.length == state.employees.length,
        title: const Text('Select all employees for this allowance/deduction'),
        controlAffinity: ListTileControlAffinity.leading,
        onChanged: (checked) => setState(() {
          _selectedEmployeeIds.clear();
          if (checked == true) {
            _selectedEmployeeIds.addAll(state.employees.map((e) => e.id));
          }
        }),
      ),
      ...state.employees.map(
        (employee) => CheckboxListTile(
          dense: true,
          value: _selectedEmployeeIds.contains(employee.id),
          title: Text(employee.fullName),
          controlAffinity: ListTileControlAffinity.leading,
          onChanged: (checked) => setState(() {
            if (checked == true) {
              _selectedEmployeeIds.add(employee.id);
            } else {
              _selectedEmployeeIds.remove(employee.id);
            }
          }),
        ),
      ),
      DropdownButtonFormField<String>(
        value: state.employees.isEmpty ? null : state.employees.first.id,
        items: state.employees
            .map((e) => DropdownMenuItem(value: e.id, child: Text(e.fullName)))
            .toList(),
        onChanged: (value) {
          if (value != null) _employeeId.text = value;
        },
        decoration: const InputDecoration(labelText: 'Employee'),
      ),
      _field(_itemName, 'Allowance or deduction name'),
      _field(_amount, 'Amount', numeric: true),
      Row(
        children: [
          Expanded(
            child: FilledButton(
              onPressed: () => _saveAllowance(state),
              child: const Text('Add allowance'),
            ),
          ),
          const SizedBox(width: 8),
          Expanded(
            child: OutlinedButton(
              onPressed: () => _saveDeduction(state),
              child: const Text('Add deduction'),
            ),
          ),
        ],
      ),
      const Divider(height: 28),
      ...state.payrollAllowances.map(
        (item) => ListTile(
          leading: const Icon(Icons.add_circle, color: Colors.green),
          title: Text(item.name),
          subtitle: Text(item.employeeId),
          trailing: Text('₱${item.amount.toStringAsFixed(2)}'),
        ),
      ),
      ...state.payrollDeductions.map(
        (item) => ListTile(
          leading: const Icon(Icons.remove_circle, color: Colors.red),
          title: Text(item.name),
          subtitle: Text(item.employeeId),
          trailing: Text('₱${item.amount.toStringAsFixed(2)}'),
        ),
      ),
    ],
  );

  Widget _payroll(AppState state) => ListView(
    padding: const EdgeInsets.all(16),
    children: [
      const Text(
        'Monthly payroll calculation',
        style: TextStyle(fontSize: 18, fontWeight: FontWeight.bold),
      ),
      const Text(
        'SSS, PhilHealth, Pag-IBIG, BIR withholding tax, and configurable dynamic items are calculated locally and synchronized as payroll items.',
      ),
      const SizedBox(height: 12),
      DropdownButtonFormField<String>(
        value: _payPeriodType,
        decoration: const InputDecoration(labelText: 'Payroll period'),
        items: const [
          DropdownMenuItem(value: 'MONTHLY', child: Text('Monthly')),
          DropdownMenuItem(
            value: 'SEMI_MONTHLY_15',
            child: Text('Semi-monthly: 1–15'),
          ),
          DropdownMenuItem(
            value: 'SEMI_MONTHLY_30',
            child: Text('Semi-monthly: 16–end / 30'),
          ),
        ],
        onChanged: (value) =>
            setState(() => _payPeriodType = value ?? 'MONTHLY'),
      ),
      Row(
        children: [
          Expanded(child: _field(_hoursPerDay, 'Hours per workday')),
          const SizedBox(width: 8),
          Expanded(child: _field(_overtimeHours, 'Overtime hours')),
        ],
      ),
      Row(
        children: [
          Expanded(child: _field(_undertimeHours, 'Undertime hours')),
          const SizedBox(width: 8),
          Expanded(child: _field(_holidayDays, 'Holiday days')),
        ],
      ),
      FilledButton.icon(
        onPressed: state.payrollRecords.isEmpty
            ? null
            : () => _exportPayroll(state),
        icon: const Icon(Icons.file_download),
        label: const Text('Download payroll to Excel (CSV)'),
      ),
      CheckboxListTile(
        value:
            state.employees.isNotEmpty &&
            _selectedEmployeeIds.length == state.employees.length,
        title: const Text('Select all employees'),
        controlAffinity: ListTileControlAffinity.leading,
        onChanged: (checked) => setState(() {
          _selectedEmployeeIds.clear();
          if (checked == true) {
            _selectedEmployeeIds.addAll(state.employees.map((e) => e.id));
          }
        }),
      ),
      FilledButton.icon(
        onPressed: _selectedEmployeeIds.isEmpty
            ? null
            : () => _prepareSelectedPayroll(state),
        icon: const Icon(Icons.playlist_add_check),
        label: const Text('Prepare payroll for selected employees'),
      ),
      ...state.employees.map((employee) {
        final basic = state.employeeMonthlyBasicPay(employee.id);
        final bounds = _periodBounds;
        final attendance = state.employeeAttendanceWork(
          employee.id,
          periodStart: bounds.$1,
          periodEnd: bounds.$2,
          minimumHoursPerDay: double.tryParse(_hoursPerDay.text) ?? 8,
        );
        final calculation = PhilippinePayrollCalculator.calculateForPeriod(
          monthlyBasicSalary: basic,
          payPeriod: _payPeriodType,
          allowances: state.payrollAllowances.where(
            (x) => x.employeeId == employee.id,
          ),
          deductions: state.payrollDeductions.where(
            (x) => x.employeeId == employee.id,
          ),
          regularHours: attendance.regularHours,
          hoursPerDay: double.tryParse(_hoursPerDay.text) ?? 8,
          overtimeHours:
              attendance.overtimeHours +
              (double.tryParse(_overtimeHours.text) ?? 0),
          undertimeHours:
              attendance.undertimeHours +
              (double.tryParse(_undertimeHours.text) ?? 0),
          holidayDays: double.tryParse(_holidayDays.text) ?? 0,
          restDayHours: attendance.restDayHours,
          restDayOvertimeHours: attendance.restDayOvertimeHours,
        );
        final period = _currentPeriod;
        final matchingRecords = state.payrollRecords
            .where(
              (item) => item.employeeId == employee.id && item.period == period,
            )
            .toList();
        final record = matchingRecords.isEmpty ? null : matchingRecords.first;
        return Card(
          child: Padding(
            padding: const EdgeInsets.all(12),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                ListTile(
                  contentPadding: EdgeInsets.zero,
                  leading: Checkbox(
                    value: _selectedEmployeeIds.contains(employee.id),
                    onChanged: (checked) => setState(() {
                      if (checked == true) {
                        _selectedEmployeeIds.add(employee.id);
                      } else {
                        _selectedEmployeeIds.remove(employee.id);
                      }
                    }),
                  ),
                  title: Text(employee.fullName),
                  subtitle: Text(
                    'Period $period • Worked: ${attendance.workedHours.toStringAsFixed(2)}h • Regular: ${attendance.regularHours.toStringAsFixed(2)}h • Undertime: ${attendance.undertimeHours.toStringAsFixed(2)}h\nOT: ${attendance.overtimeHours.toStringAsFixed(2)}h • Rest-day: ${attendance.restDayHours.toStringAsFixed(2)}h (${attendance.restDayOvertimeHours.toStringAsFixed(2)}h OT) • Gross taxable: ₱${(calculation.basicPay + calculation.taxableAllowances).toStringAsFixed(2)}\nSSS ₱${calculation.sssEmployee.toStringAsFixed(2)} • PhilHealth ₱${calculation.philhealthEmployee.toStringAsFixed(2)} • Pag-IBIG ₱${calculation.pagibigEmployee.toStringAsFixed(2)} • Tax ₱${calculation.withholdingTax.toStringAsFixed(2)}',
                  ),
                  trailing: Text(
                    'Net\n₱${calculation.netPay.toStringAsFixed(2)}',
                    textAlign: TextAlign.right,
                    style: const TextStyle(fontWeight: FontWeight.bold),
                  ),
                ),
                Wrap(
                  spacing: 8,
                  runSpacing: 8,
                  children: [
                    if (record == null || record.approvalStatus == 'REJECTED')
                      OutlinedButton(
                        onPressed: () =>
                            _preparePayroll(state, employee.id, calculation),
                        child: const Text('Prepare payroll'),
                      ),
                    if (record != null)
                      Chip(
                        label: Text(
                          '${record.approvalStatus} / ${record.paymentStatus}',
                        ),
                      ),
                    if (record != null)
                      OutlinedButton(
                        onPressed: () =>
                            _exportPayslip(state, employee, record),
                        child: const Text('Download payslip'),
                      ),
                    if (record != null)
                      OutlinedButton(
                        onPressed: () => _exportPayslipPdf(
                          state,
                          employee,
                          record,
                          receipt: true,
                        ),
                        child: const Text('PDF receipt'),
                      ),
                    if (record != null)
                      OutlinedButton(
                        onPressed: () => _exportPayslipPdf(
                          state,
                          employee,
                          record,
                          receipt: false,
                        ),
                        child: const Text('PDF half-legal'),
                      ),
                    if (state.isAdmin && record?.approvalStatus == 'PENDING')
                      FilledButton(
                        onPressed: () => state.approvePayroll(record!.id, true),
                        child: const Text('Approve salary'),
                      ),
                    if (state.isAdmin && record?.approvalStatus == 'PENDING')
                      OutlinedButton(
                        onPressed: () =>
                            state.approvePayroll(record!.id, false),
                        child: const Text('Reject'),
                      ),
                    if (state.isAdmin && record?.approvalStatus == 'APPROVED')
                      FilledButton(
                        onPressed: () =>
                            state.setPayrollPaymentStatus(record!.id, true),
                        child: const Text('Mark paid'),
                      ),
                    if (state.isAdmin && record?.approvalStatus == 'APPROVED')
                      OutlinedButton(
                        onPressed: () =>
                            state.setPayrollPaymentStatus(record!.id, false),
                        child: const Text('Mark unpaid'),
                      ),
                  ],
                ),
              ],
            ),
          ),
        );
      }),
      if (state.employees.isEmpty)
        const Padding(
          padding: EdgeInsets.all(24),
          child: Text('Create employees first to calculate payroll.'),
        ),
    ],
  );

  String get _currentPeriod {
    final now = DateTime.now();
    if (_payPeriodType == 'SEMI_MONTHLY_15') {
      return '${now.year}-${now.month.toString().padLeft(2, '0')}-01-15';
    }
    if (_payPeriodType == 'SEMI_MONTHLY_30') {
      return '${now.year}-${now.month.toString().padLeft(2, '0')}-16-END';
    }
    return '${now.year}-${now.month.toString().padLeft(2, '0')}';
  }

  (DateTime, DateTime) get _periodBounds {
    final now = DateTime.now();
    final first = DateTime(now.year, now.month, 1);
    if (_payPeriodType == 'SEMI_MONTHLY_15') {
      return (first, DateTime(now.year, now.month, 16));
    }
    if (_payPeriodType == 'SEMI_MONTHLY_30') {
      return (
        DateTime(now.year, now.month, 16),
        DateTime(now.year, now.month + 1, 1),
      );
    }
    return (first, DateTime(now.year, now.month + 1, 1));
  }

  void _preparePayroll(
    AppState state,
    String employeeId,
    PayrollCalculation calculation,
  ) {
    final storeId = state.currentStore?.id;
    if (storeId == null || !state.hasPermission('HR')) return;
    state.savePayrollRecord(
      PayrollRecord(
        id: 'payroll-$storeId-$employeeId-$_currentPeriod',
        storeId: storeId,
        employeeId: employeeId,
        period: _currentPeriod,
        calculation: calculation.toJson(),
        payPeriod: _payPeriodType,
        periodStart: _periodBounds.$1,
        periodEnd: _periodBounds.$2,
      ),
    );
  }

  void _prepareSelectedPayroll(AppState state) {
    for (final employee in state.employees.where(
      (item) => _selectedEmployeeIds.contains(item.id),
    )) {
      final basic = state.employeeMonthlyBasicPay(employee.id);
      final bounds = _periodBounds;
      final attendance = state.employeeAttendanceWork(
        employee.id,
        periodStart: bounds.$1,
        periodEnd: bounds.$2,
        minimumHoursPerDay: double.tryParse(_hoursPerDay.text) ?? 8,
      );
      final calculation = PhilippinePayrollCalculator.calculateForPeriod(
        monthlyBasicSalary: basic,
        payPeriod: _payPeriodType,
        allowances: state.payrollAllowances.where(
          (x) => x.employeeId == employee.id,
        ),
        deductions: state.payrollDeductions.where(
          (x) => x.employeeId == employee.id,
        ),
        regularHours: attendance.regularHours,
        hoursPerDay: double.tryParse(_hoursPerDay.text) ?? 8,
        overtimeHours:
            attendance.overtimeHours +
            (double.tryParse(_overtimeHours.text) ?? 0),
        undertimeHours:
            attendance.undertimeHours +
            (double.tryParse(_undertimeHours.text) ?? 0),
        holidayDays: double.tryParse(_holidayDays.text) ?? 0,
        restDayHours: attendance.restDayHours,
        restDayOvertimeHours: attendance.restDayOvertimeHours,
      );
      _preparePayroll(state, employee.id, calculation);
    }
  }

  Future<void> _exportPayslip(
    AppState state,
    dynamic employee,
    PayrollRecord record,
  ) async {
    final c = record.calculation;
    final branch = state.currentStore;
    final owner = branch == null
        ? null
        : state.ownerAccounts
              .where((item) => item.id == branch.ownerId)
              .firstOrNull;
    final companyName = owner?.fullName.trim().isNotEmpty == true
        ? owner!.fullName
        : (branch?.name ?? 'Retail POS');
    final branchName = branch?.name ?? record.storeId;
    final branchAddress = branch?.address ?? '';
    final branchPhone = branch?.phone ?? '';
    final money = (String key) =>
        '₱${((c[key] as num?)?.toDouble() ?? 0).toStringAsFixed(2)}';
    final html =
        '''<!doctype html><html><head><meta charset="utf-8"><title>Payslip</title>
<style>body{font-family:Arial;max-width:760px;margin:24px auto;color:#222}h1{text-align:center}table{width:100%;border-collapse:collapse;margin:12px 0}td,th{border:1px solid #bbb;padding:8px;text-align:left}.amount{text-align:right}.total{font-weight:bold;background:#eee}.meta{display:grid;grid-template-columns:1fr 1fr}</style></head><body>
<h1>${companyName}</h1><h2 style="text-align:center">${branchName}</h2><div style="text-align:center">${branchAddress}${branchPhone.isEmpty ? '' : ' • $branchPhone'}</div><h1>EMPLOYEE PAYSLIP</h1><div class="meta"><div><b>Employee:</b> ${employee.fullName}</div><div><b>Employee ID:</b> ${employee.id}</div><div><b>Pay period:</b> ${record.period}</div><div><b>Status:</b> ${record.paymentStatus}</div></div>
<h3>Earnings</h3><table><tr><th>Description</th><th class="amount">Amount</th></tr><tr><td>Basic pay</td><td class="amount">${money('basicPay')}</td></tr><tr><td>Daily basic / hourly basic</td><td class="amount">${money('dailyBasic')} / ${money('hourlyBasic')}</td></tr><tr><td>Taxable allowances</td><td class="amount">${money('taxableAllowances')}</td></tr><tr><td>Non-taxable allowances</td><td class="amount">${money('nonTaxableAllowances')}</td></tr><tr><td>Overtime pay</td><td class="amount">${money('overtimePay')}</td></tr><tr><td>Holiday pay</td><td class="amount">${money('holidayPay')}</td></tr></table>
<h3>Deductions</h3><table><tr><th>Description</th><th class="amount">Amount</th></tr><tr><td>Undertime deduction</td><td class="amount">${money('undertimeDeduction')}</td></tr><tr><td>Custom deductions</td><td class="amount">${money('customDeductions')}</td></tr><tr><td>SSS / PhilHealth / Pag-IBIG</td><td class="amount">${money('sssEmployee')} / ${money('philhealthEmployee')} / ${money('pagibigEmployee')}</td></tr><tr><td>Withholding tax</td><td class="amount">${money('withholdingTax')}</td></tr></table>
<table><tr class="total"><td>NET PAY</td><td class="amount">${money('netPay')}</td></tr></table><p>Prepared: ${record.createdAt.toIso8601String()}<br>Approval: ${record.approvalStatus}</p><p>Employee signature: ____________________ &nbsp; Payroll/Admin: ____________________</p></body></html>''';
    final path = await FilePicker.platform.saveFile(
      dialogTitle: 'Download payslip',
      fileName: 'payslip_${employee.id}_${record.period}.html',
      type: FileType.custom,
      allowedExtensions: const ['html'],
      bytes: Uint8List.fromList(html.codeUnits),
    );
    if (path != null && mounted) {
      ScaffoldMessenger.of(context)
          .showSnackBar(SnackBar(content: Text('Payslip exported: $path')));
    }
  }

  Future<void> _exportPayslipPdf(
    AppState state,
    dynamic employee,
    PayrollRecord record, {
    required bool receipt,
  }) async {
    final c = record.calculation;
    final branch = state.currentStore;
    final owner = branch == null
        ? null
        : state.ownerAccounts
              .where((item) => item.id == branch.ownerId)
              .firstOrNull;
    final companyName = owner?.fullName.trim().isNotEmpty == true
        ? owner!.fullName
        : (branch?.name ?? 'Retail POS');
    final branchName = branch?.name ?? record.storeId;
    final branchAddress = branch?.address ?? '';
    final branchPhone = branch?.phone ?? '';
    String value(String key) =>
        '₱${((c[key] as num?)?.toDouble() ?? 0).toStringAsFixed(2)}';
    final document = pw.Document();
    final pageFormat = receipt
        ? PdfPageFormat(
            80 * PdfPageFormat.mm,
            220 * PdfPageFormat.mm,
            marginAll: 5 * PdfPageFormat.mm,
          )
        : PdfPageFormat(
            8.5 * PdfPageFormat.inch,
            7 * PdfPageFormat.inch,
            marginAll: 24,
          );
    final heading = pw.TextStyle(
      fontSize: receipt ? 12 : 18,
      fontWeight: pw.FontWeight.bold,
    );
    final body = pw.TextStyle(fontSize: receipt ? 7 : 10);
    pw.Widget row(String label, String amount) => pw.Row(
      mainAxisAlignment: pw.MainAxisAlignment.spaceBetween,
      children: [
        pw.Expanded(child: pw.Text(label, style: body)),
        pw.Text(amount, style: body),
      ],
    );
    document.addPage(
      pw.Page(
        pageFormat: pageFormat,
        build: (context) => pw.Column(
          crossAxisAlignment: pw.CrossAxisAlignment.stretch,
          children: [
            pw.Center(child: pw.Text(companyName, style: heading)),
            pw.Center(child: pw.Text(branchName, style: body)),
            if (branchAddress.isNotEmpty)
              pw.Center(child: pw.Text(branchAddress, style: body)),
            if (branchPhone.isNotEmpty)
              pw.Center(child: pw.Text(branchPhone, style: body)),
            pw.SizedBox(height: 4),
            pw.Center(child: pw.Text('EMPLOYEE PAYSLIP', style: heading)),
            pw.SizedBox(height: 6),
            pw.Text('Employee: ${employee.fullName}', style: body),
            pw.Text('Employee ID: ${employee.id}', style: body),
            pw.Text('Pay period: ${record.period}', style: body),
            pw.Text('Payment status: ${record.paymentStatus}', style: body),
            pw.Divider(),
            pw.Text('EARNINGS', style: heading),
            row('Basic pay', value('basicPay')),
            row(
              'Daily / hourly basic',
              '${value('dailyBasic')} / ${value('hourlyBasic')}',
            ),
            row('Taxable allowances', value('taxableAllowances')),
            row('Non-taxable allowances', value('nonTaxableAllowances')),
            row('Overtime pay', value('overtimePay')),
            row('Rest-day pay', value('restDayPay')),
            row('Holiday pay', value('holidayPay')),
            pw.SizedBox(height: 6),
            pw.Text('DEDUCTIONS', style: heading),
            row('Undertime deduction', value('undertimeDeduction')),
            row('Custom deductions', value('customDeductions')),
            row('SSS', value('sssEmployee')),
            row('PhilHealth', value('philhealthEmployee')),
            row('Pag-IBIG', value('pagibigEmployee')),
            row('Withholding tax', value('withholdingTax')),
            pw.Divider(),
            row('NET PAY', value('netPay')),
            pw.SizedBox(height: 8),
            pw.Text('Approval: ${record.approvalStatus}', style: body),
            pw.Text(
              'Prepared: ${record.createdAt.toIso8601String()}',
              style: body,
            ),
            pw.SizedBox(height: receipt ? 18 : 40),
            pw.Text(
              'Employee signature: __________________________',
              style: body,
            ),
            pw.SizedBox(height: 12),
            pw.Text(
              'Payroll/Admin: _______________________________',
              style: body,
            ),
          ],
        ),
      ),
    );
    final bytes = await document.save();
    final suffix = receipt ? 'receipt' : 'half_legal';
    final path = await FilePicker.platform.saveFile(
      dialogTitle: 'Download PDF payslip',
      fileName: 'payslip_${employee.id}_${record.period}_$suffix.pdf',
      type: FileType.custom,
      allowedExtensions: const ['pdf'],
      bytes: Uint8List.fromList(bytes),
    );
    if (path != null && mounted) {
      ScaffoldMessenger.of(context)
          .showSnackBar(SnackBar(content: Text('PDF payslip exported: $path')));
    }
  }

  Future<void> _exportPayroll(AppState state) async {
    final employeeNames = {
      for (final employee in state.employees) employee.id: employee.fullName,
    };
    final rows = <List<dynamic>>[
      [
        'Employee',
        'Employee ID',
        'Period',
        'Pay Period Type',
        'Approval Status',
        'Payment Status',
        'Basic Pay',
        'Daily Basic',
        'Hourly Basic',
        'Overtime Hours',
        'Overtime Pay',
        'Undertime Hours',
        'Undertime Deduction',
        'Holiday Days',
        'Holiday Pay',
        'Taxable Allowances',
        'Non-taxable Allowances',
        'Custom Deductions',
        'Net Pay',
        'SSS Employee',
        'PhilHealth Employee',
        'Pag-IBIG Employee',
        'Withholding Tax',
        'Approved At',
        'Paid At',
      ],
      for (final record in state.payrollRecords)
        [
          employeeNames[record.employeeId] ?? record.employeeId,
          record.employeeId,
          record.period,
          record.payPeriod,
          record.approvalStatus,
          record.paymentStatus,
          record.calculation['basicPay'] ?? 0,
          record.calculation['dailyBasic'] ?? 0,
          record.calculation['hourlyBasic'] ?? 0,
          record.calculation['overtimeHours'] ?? 0,
          record.calculation['overtimePay'] ?? 0,
          record.calculation['undertimeHours'] ?? 0,
          record.calculation['undertimeDeduction'] ?? 0,
          record.calculation['holidayDays'] ?? 0,
          record.calculation['holidayPay'] ?? 0,
          record.calculation['taxableAllowances'] ?? 0,
          record.calculation['nonTaxableAllowances'] ?? 0,
          record.calculation['customDeductions'] ?? 0,
          record.calculation['netPay'] ?? 0,
          record.calculation['sssEmployee'] ?? 0,
          record.calculation['philhealthEmployee'] ?? 0,
          record.calculation['pagibigEmployee'] ?? 0,
          record.calculation['withholdingTax'] ?? 0,
          record.approvedAt?.toIso8601String() ?? '',
          record.paidAt?.toIso8601String() ?? '',
        ],
    ];
    final path = await FilePicker.platform.saveFile(
      dialogTitle: 'Export payroll',
      fileName: 'payroll_${DateTime.now().millisecondsSinceEpoch}.csv',
      type: FileType.custom,
      allowedExtensions: const ['csv'],
      bytes: Uint8List.fromList(
        const ListToCsvConverter().convert(rows).codeUnits,
      ),
    );
    if (path != null && mounted) {
      ScaffoldMessenger.of(context)
          .showSnackBar(SnackBar(content: Text('Payroll exported: $path')));
    }
  }

  Widget _field(
    TextEditingController controller,
    String label, {
    bool numeric = false,
  }) => Padding(
    padding: const EdgeInsets.only(bottom: 8),
    child: TextField(
      controller: controller,
      keyboardType: numeric
          ? const TextInputType.numberWithOptions(decimal: true)
          : null,
      decoration: InputDecoration(
        labelText: label,
        border: const OutlineInputBorder(),
      ),
    ),
  );

  void _saveAllowance(AppState state) {
    final storeId = state.currentStore?.id;
    final amount = double.tryParse(_amount.text);
    if (storeId == null ||
        (_employeeId.text.isEmpty && _selectedEmployeeIds.isEmpty) ||
        amount == null ||
        amount <= 0 ||
        _itemName.text.trim().isEmpty) {
      return;
    }
    final employeeIds = _selectedEmployeeIds.isNotEmpty
        ? _selectedEmployeeIds.toList()
        : [_employeeId.text];
    for (final employeeId in employeeIds) {
      state.savePayrollAllowance(
        PayrollAllowance(
          id: 'allow-${DateTime.now().microsecondsSinceEpoch}-$employeeId',
          storeId: storeId,
          employeeId: employeeId,
          name: _itemName.text.trim(),
          amount: amount,
        ),
      );
    }
    _itemName.clear();
    _amount.clear();
  }

  void _saveDeduction(AppState state) {
    final storeId = state.currentStore?.id;
    final amount = double.tryParse(_amount.text);
    if (storeId == null ||
        (_employeeId.text.isEmpty && _selectedEmployeeIds.isEmpty) ||
        amount == null ||
        amount <= 0 ||
        _itemName.text.trim().isEmpty) {
      return;
    }
    final employeeIds = _selectedEmployeeIds.isNotEmpty
        ? _selectedEmployeeIds.toList()
        : [_employeeId.text];
    for (final employeeId in employeeIds) {
      state.savePayrollDeduction(
        PayrollDeduction(
          id: 'deduct-${DateTime.now().microsecondsSinceEpoch}-$employeeId',
          storeId: storeId,
          employeeId: employeeId,
          name: _itemName.text.trim(),
          amount: amount,
        ),
      );
    }
    _itemName.clear();
    _amount.clear();
  }
}
