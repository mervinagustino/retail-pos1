import 'dart:convert';

class BiometricDevice {
  final String id;
  final String storeId;
  String name;
  String model;
  String protocol;
  String host;
  int port;
  String serialNumber;
  bool enabled;
  DateTime? lastSyncAt;
  Map<String, dynamic> configuration;

  BiometricDevice({
    required this.id,
    required this.storeId,
    this.name = '',
    this.model = 'ZKTeco iClock',
    this.protocol = 'ADMS',
    this.host = '',
    this.port = 4370,
    this.serialNumber = '',
    this.enabled = true,
    this.lastSyncAt,
    Map<String, dynamic>? configuration,
  }) : configuration = Map<String, dynamic>.from(configuration ?? const {});

  Map<String, dynamic> toJson() => {
    'id': id,
    'storeId': storeId,
    'name': name,
    'model': model,
    'protocol': protocol,
    'host': host,
    'port': port,
    'serialNumber': serialNumber,
    'enabled': enabled,
    'lastSyncAt': lastSyncAt?.toIso8601String(),
    'configuration': configuration,
  };

  factory BiometricDevice.fromJson(Map<String, dynamic> json) =>
      BiometricDevice(
        id: '${json['id'] ?? ''}',
        storeId: '${json['storeId'] ?? ''}',
        name: '${json['name'] ?? ''}',
        model: '${json['model'] ?? 'ZKTeco iClock'}',
        protocol: '${json['protocol'] ?? 'ADMS'}',
        host: '${json['host'] ?? ''}',
        port: (json['port'] as num?)?.toInt() ?? 4370,
        serialNumber: '${json['serialNumber'] ?? ''}',
        enabled: json['enabled'] as bool? ?? true,
        lastSyncAt: DateTime.tryParse('${json['lastSyncAt'] ?? ''}'),
        configuration: json['configuration'] is Map
            ? Map<String, dynamic>.from(json['configuration'] as Map)
            : const {},
      );
}

class BiometricEmployeeLink {
  final String id;
  final String storeId;
  final String employeeId;
  final String deviceId;
  final String deviceUserId;
  String displayName;

  BiometricEmployeeLink({
    required this.id,
    required this.storeId,
    required this.employeeId,
    required this.deviceId,
    required this.deviceUserId,
    this.displayName = '',
  });

  Map<String, dynamic> toJson() => {
    'id': id,
    'storeId': storeId,
    'employeeId': employeeId,
    'deviceId': deviceId,
    'deviceUserId': deviceUserId,
    'displayName': displayName,
  };

  factory BiometricEmployeeLink.fromJson(Map<String, dynamic> json) =>
      BiometricEmployeeLink(
        id: '${json['id'] ?? ''}',
        storeId: '${json['storeId'] ?? ''}',
        employeeId: '${json['employeeId'] ?? ''}',
        deviceId: '${json['deviceId'] ?? ''}',
        deviceUserId: '${json['deviceUserId'] ?? ''}',
        displayName: '${json['displayName'] ?? ''}',
      );
}

class AttendanceLog {
  final String id;
  final String deduplicationKey;
  final String storeId;
  final String deviceId;
  final String deviceSerial;
  final String biometricUserId;
  final String employeeId;
  final DateTime punchedAt;
  final String punchType;
  final String source;
  final String rawPayload;

  AttendanceLog({
    required this.id,
    required this.deduplicationKey,
    required this.storeId,
    required this.deviceId,
    required this.deviceSerial,
    required this.biometricUserId,
    required this.employeeId,
    required this.punchedAt,
    this.punchType = 'UNKNOWN',
    this.source = 'ZK_ICOLOCK',
    this.rawPayload = '',
  });

  Map<String, dynamic> toJson() => {
    'id': id,
    'deduplicationKey': deduplicationKey,
    'storeId': storeId,
    'deviceId': deviceId,
    'deviceSerial': deviceSerial,
    'biometricUserId': biometricUserId,
    'employeeId': employeeId,
    'punchedAt': punchedAt.toIso8601String(),
    'punchType': punchType,
    'source': source,
    'rawPayload': rawPayload,
  };

  factory AttendanceLog.fromJson(Map<String, dynamic> json) => AttendanceLog(
    id: '${json['id'] ?? ''}',
    deduplicationKey: '${json['deduplicationKey'] ?? json['id'] ?? ''}',
    storeId: '${json['storeId'] ?? ''}',
    deviceId: '${json['deviceId'] ?? ''}',
    deviceSerial: '${json['deviceSerial'] ?? ''}',
    biometricUserId: '${json['biometricUserId'] ?? ''}',
    employeeId: '${json['employeeId'] ?? ''}',
    punchedAt:
        DateTime.tryParse('${json['punchedAt'] ?? ''}') ??
        DateTime.fromMillisecondsSinceEpoch(0),
    punchType: '${json['punchType'] ?? 'UNKNOWN'}',
    source: '${json['source'] ?? 'ZK_ICOLOCK'}',
    rawPayload: '${json['rawPayload'] ?? ''}',
  );

  static String makeDeduplicationKey({
    required String deviceSerial,
    required String biometricUserId,
    required DateTime punchedAt,
    required String punchType,
  }) =>
      '${deviceSerial.trim()}|${biometricUserId.trim()}|${punchedAt.toUtc().toIso8601String()}|${punchType.trim().toUpperCase()}';
}

class AttendanceDailySummary {
  final String id;
  final String storeId;
  final String employeeId;
  final DateTime workDate;
  double regularHours;
  int lateMinutes;
  int undertimeMinutes;
  double overtimeHours;
  bool absent;
  String approvalState;

  AttendanceDailySummary({
    required this.id,
    required this.storeId,
    required this.employeeId,
    required this.workDate,
    this.regularHours = 0,
    this.lateMinutes = 0,
    this.undertimeMinutes = 0,
    this.overtimeHours = 0,
    this.absent = false,
    this.approvalState = 'PENDING',
  });

  Map<String, dynamic> toJson() => {
    'id': id,
    'storeId': storeId,
    'employeeId': employeeId,
    'workDate': workDate.toIso8601String(),
    'regularHours': regularHours,
    'lateMinutes': lateMinutes,
    'undertimeMinutes': undertimeMinutes,
    'overtimeHours': overtimeHours,
    'absent': absent,
    'approvalState': approvalState,
  };

  factory AttendanceDailySummary.fromJson(Map<String, dynamic> json) =>
      AttendanceDailySummary(
        id: '${json['id'] ?? ''}',
        storeId: '${json['storeId'] ?? ''}',
        employeeId: '${json['employeeId'] ?? ''}',
        workDate:
            DateTime.tryParse('${json['workDate'] ?? ''}') ??
            DateTime.fromMillisecondsSinceEpoch(0),
        regularHours: (json['regularHours'] as num?)?.toDouble() ?? 0,
        lateMinutes: (json['lateMinutes'] as num?)?.toInt() ?? 0,
        undertimeMinutes: (json['undertimeMinutes'] as num?)?.toInt() ?? 0,
        overtimeHours: (json['overtimeHours'] as num?)?.toDouble() ?? 0,
        absent: json['absent'] as bool? ?? false,
        approvalState: '${json['approvalState'] ?? 'PENDING'}',
      );
}

class AttendanceWorkComputation {
  final double workedHours;
  final double regularHours;
  final double undertimeHours;
  final double overtimeHours;
  final double restDayHours;
  final double restDayOvertimeHours;
  final int daysWorked;
  final int restDaysWorked;

  const AttendanceWorkComputation({
    this.workedHours = 0,
    this.regularHours = 0,
    this.undertimeHours = 0,
    this.overtimeHours = 0,
    this.restDayHours = 0,
    this.restDayOvertimeHours = 0,
    this.daysWorked = 0,
    this.restDaysWorked = 0,
  });

  Map<String, dynamic> toJson() => {
    'workedHours': workedHours,
    'regularHours': regularHours,
    'undertimeHours': undertimeHours,
    'overtimeHours': overtimeHours,
    'restDayHours': restDayHours,
    'restDayOvertimeHours': restDayOvertimeHours,
    'daysWorked': daysWorked,
    'restDaysWorked': restDaysWorked,
  };
}

class PayrollAllowance {
  final String id;
  final String storeId;
  final String employeeId;
  String name;
  double amount;
  bool taxable;
  bool recurring;
  DateTime? effectiveFrom;
  DateTime? effectiveTo;

  PayrollAllowance({
    required this.id,
    required this.storeId,
    required this.employeeId,
    required this.name,
    required this.amount,
    this.taxable = true,
    this.recurring = false,
    this.effectiveFrom,
    this.effectiveTo,
  });

  Map<String, dynamic> toJson() => {
    'id': id,
    'storeId': storeId,
    'employeeId': employeeId,
    'name': name,
    'amount': amount,
    'taxable': taxable,
    'recurring': recurring,
    'effectiveFrom': effectiveFrom?.toIso8601String(),
    'effectiveTo': effectiveTo?.toIso8601String(),
  };

  factory PayrollAllowance.fromJson(Map<String, dynamic> json) =>
      PayrollAllowance(
        id: '${json['id'] ?? ''}',
        storeId: '${json['storeId'] ?? ''}',
        employeeId: '${json['employeeId'] ?? ''}',
        name: '${json['name'] ?? ''}',
        amount: (json['amount'] as num?)?.toDouble() ?? 0,
        taxable: json['taxable'] as bool? ?? true,
        recurring: json['recurring'] as bool? ?? false,
        effectiveFrom: DateTime.tryParse('${json['effectiveFrom'] ?? ''}'),
        effectiveTo: DateTime.tryParse('${json['effectiveTo'] ?? ''}'),
      );
}

class PayrollDeduction {
  final String id;
  final String storeId;
  final String employeeId;
  String name;
  double amount;
  bool recurring;
  DateTime? effectiveFrom;
  DateTime? effectiveTo;

  PayrollDeduction({
    required this.id,
    required this.storeId,
    required this.employeeId,
    required this.name,
    required this.amount,
    this.recurring = false,
    this.effectiveFrom,
    this.effectiveTo,
  });

  Map<String, dynamic> toJson() => {
    'id': id,
    'storeId': storeId,
    'employeeId': employeeId,
    'name': name,
    'amount': amount,
    'recurring': recurring,
    'effectiveFrom': effectiveFrom?.toIso8601String(),
    'effectiveTo': effectiveTo?.toIso8601String(),
  };

  factory PayrollDeduction.fromJson(Map<String, dynamic> json) =>
      PayrollDeduction(
        id: '${json['id'] ?? ''}',
        storeId: '${json['storeId'] ?? ''}',
        employeeId: '${json['employeeId'] ?? ''}',
        name: '${json['name'] ?? ''}',
        amount: (json['amount'] as num?)?.toDouble() ?? 0,
        recurring: json['recurring'] as bool? ?? false,
        effectiveFrom: DateTime.tryParse('${json['effectiveFrom'] ?? ''}'),
        effectiveTo: DateTime.tryParse('${json['effectiveTo'] ?? ''}'),
      );
}

class PhilippinePayrollSettings {
  final String effectiveDate;
  final double sssEmployeeRate;
  final double sssEmployerRate;
  final double sssMscCap;
  final double philhealthRate;
  final double philhealthFloor;
  final double philhealthCeiling;
  final double pagibigEmployeeRate;
  final double pagibigEmployerRate;
  final double pagibigFundSalaryCap;
  final double pagibigShareCap;

  const PhilippinePayrollSettings({
    this.effectiveDate = '2025-01-01',
    this.sssEmployeeRate = .05,
    this.sssEmployerRate = .10,
    this.sssMscCap = 35000,
    this.philhealthRate = .05,
    this.philhealthFloor = 10000,
    this.philhealthCeiling = 100000,
    this.pagibigEmployeeRate = .02,
    this.pagibigEmployerRate = .02,
    this.pagibigFundSalaryCap = 10000,
    this.pagibigShareCap = 200,
  });
}

class PayrollCalculation {
  final double basicPay;
  final double taxableAllowances;
  final double nonTaxableAllowances;
  final double customDeductions;
  final double sssEmployee;
  final double sssEmployer;
  final double sssEcpEmployer;
  final double philhealthEmployee;
  final double philhealthEmployer;
  final double pagibigEmployee;
  final double pagibigEmployer;
  final double withholdingTax;
  final double netPay;
  final double dailyBasic;
  final double hourlyBasic;
  final double regularHours;
  final double hoursPerDay;
  final double overtimeHours;
  final double overtimePay;
  final double overtimeRate;
  final double restDayHours;
  final double restDayOvertimeHours;
  final double restDayPay;
  final double undertimeHours;
  final double undertimeDeduction;
  final double holidayDays;
  final double holidayPay;
  final String payPeriod;

  const PayrollCalculation({
    required this.basicPay,
    required this.taxableAllowances,
    required this.nonTaxableAllowances,
    required this.customDeductions,
    required this.sssEmployee,
    required this.sssEmployer,
    required this.sssEcpEmployer,
    required this.philhealthEmployee,
    required this.philhealthEmployer,
    required this.pagibigEmployee,
    required this.pagibigEmployer,
    required this.withholdingTax,
    required this.netPay,
    this.dailyBasic = 0,
    this.hourlyBasic = 0,
    this.regularHours = 0,
    this.hoursPerDay = 8,
    this.overtimeHours = 0,
    this.overtimePay = 0,
    this.overtimeRate = 1.25,
    this.restDayHours = 0,
    this.restDayOvertimeHours = 0,
    this.restDayPay = 0,
    this.undertimeHours = 0,
    this.undertimeDeduction = 0,
    this.holidayDays = 0,
    this.holidayPay = 0,
    this.payPeriod = 'MONTHLY',
  });

  Map<String, dynamic> toJson() => {
    'basicPay': basicPay,
    'taxableAllowances': taxableAllowances,
    'nonTaxableAllowances': nonTaxableAllowances,
    'customDeductions': customDeductions,
    'sssEmployee': sssEmployee,
    'sssEmployer': sssEmployer,
    'sssEcpEmployer': sssEcpEmployer,
    'philhealthEmployee': philhealthEmployee,
    'philhealthEmployer': philhealthEmployer,
    'pagibigEmployee': pagibigEmployee,
    'pagibigEmployer': pagibigEmployer,
    'withholdingTax': withholdingTax,
    'netPay': netPay,
    'dailyBasic': dailyBasic,
    'hourlyBasic': hourlyBasic,
    'regularHours': regularHours,
    'hoursPerDay': hoursPerDay,
    'overtimeHours': overtimeHours,
    'overtimePay': overtimePay,
    'overtimeRate': overtimeRate,
    'restDayHours': restDayHours,
    'restDayOvertimeHours': restDayOvertimeHours,
    'restDayPay': restDayPay,
    'undertimeHours': undertimeHours,
    'undertimeDeduction': undertimeDeduction,
    'holidayDays': holidayDays,
    'holidayPay': holidayPay,
    'payPeriod': payPeriod,
  };
}

class PayrollRecord {
  final String id;
  final String storeId;
  final String employeeId;
  final String period;
  final DateTime createdAt;
  final Map<String, dynamic> calculation;
  final String payPeriod;
  final DateTime periodStart;
  final DateTime periodEnd;
  String approvalStatus;
  String paymentStatus;
  DateTime? approvedAt;
  DateTime? paidAt;

  PayrollRecord({
    required this.id,
    required this.storeId,
    required this.employeeId,
    required this.period,
    required this.calculation,
    this.payPeriod = 'MONTHLY',
    DateTime? createdAt,
    DateTime? periodStart,
    DateTime? periodEnd,
    this.approvalStatus = 'PENDING',
    this.paymentStatus = 'UNPAID',
    this.approvedAt,
    this.paidAt,
  }) : createdAt = createdAt ?? DateTime.now(),
       periodStart = periodStart ?? DateTime.now(),
       periodEnd = periodEnd ?? DateTime.now();

  Map<String, dynamic> toJson() => {
    'id': id,
    'storeId': storeId,
    'employeeId': employeeId,
    'period': period,
    'createdAt': createdAt.toIso8601String(),
    'calculation': calculation,
    'payPeriod': payPeriod,
    'periodStart': periodStart.toIso8601String(),
    'periodEnd': periodEnd.toIso8601String(),
    'approvalStatus': approvalStatus,
    'paymentStatus': paymentStatus,
    'approvedAt': approvedAt?.toIso8601String(),
    'paidAt': paidAt?.toIso8601String(),
  };

  factory PayrollRecord.fromJson(Map<String, dynamic> json) => PayrollRecord(
    id: '${json['id'] ?? ''}',
    storeId: '${json['storeId'] ?? ''}',
    employeeId: '${json['employeeId'] ?? ''}',
    period: '${json['period'] ?? ''}',
    payPeriod: '${json['payPeriod'] ?? 'MONTHLY'}',
    createdAt: DateTime.tryParse('${json['createdAt'] ?? ''}'),
    periodStart: DateTime.tryParse('${json['periodStart'] ?? ''}'),
    periodEnd: DateTime.tryParse('${json['periodEnd'] ?? ''}'),
    calculation: json['calculation'] is Map
        ? Map<String, dynamic>.from(json['calculation'] as Map)
        : const {},
    approvalStatus: '${json['approvalStatus'] ?? 'PENDING'}',
    paymentStatus: '${json['paymentStatus'] ?? 'UNPAID'}',
    approvedAt: DateTime.tryParse('${json['approvedAt'] ?? ''}'),
    paidAt: DateTime.tryParse('${json['paidAt'] ?? ''}'),
  );
}

class PhilippinePayrollCalculator {
  static PayrollCalculation calculate({
    required double basicPay,
    Iterable<PayrollAllowance> allowances = const [],
    Iterable<PayrollDeduction> deductions = const [],
    PhilippinePayrollSettings settings = const PhilippinePayrollSettings(),
    double dailyBasic = 0,
    double regularHours = 0,
    double hoursPerDay = 8,
    double overtimeHours = 0,
    double overtimeRate = 1.25,
    double undertimeHours = 0,
    double holidayDays = 0,
    double holidayMultiplier = 2,
    double restDayHours = 0,
    double restDayOvertimeHours = 0,
    double restDayRate = 1.30,
    double restDayOvertimeRate = 1.69,
    String payPeriod = 'MONTHLY',
    double? monthlyStatutoryBasicPay,
    double? monthlyTaxablePay,
    double statutoryDeductionFraction = 1,
    double withholdingTaxFraction = 1,
  }) {
    double taxable = 0;
    double nonTaxable = 0;
    for (final item in allowances) {
      if (item.amount <= 0) continue;
      if (item.taxable) {
        taxable += item.amount;
      } else {
        nonTaxable += item.amount;
      }
    }
    final custom = deductions.fold<double>(
      0,
      (sum, item) => sum + (item.amount > 0 ? item.amount : 0),
    );
    final statutoryBasic = monthlyStatutoryBasicPay ?? basicPay;
    final deductionFraction = statutoryDeductionFraction.clamp(0, 1).toDouble();
    final taxFraction = withholdingTaxFraction.clamp(0, 1).toDouble();
    final sssMsc = statutoryBasic.clamp(0, settings.sssMscCap).toDouble();
    final sssEmployee = sssMsc * settings.sssEmployeeRate * deductionFraction;
    final sssEmployer = sssMsc * settings.sssEmployerRate * deductionFraction;
    final ecp =
        (sssMsc <= 14500 ? 10.0 : (sssMsc > 0 ? 30.0 : 0.0)) *
        deductionFraction;
    final philhealthBase = statutoryBasic
        .clamp(settings.philhealthFloor, settings.philhealthCeiling)
        .toDouble();
    final philhealthTotal =
        philhealthBase * settings.philhealthRate * deductionFraction;
    final philhealthEmployee = philhealthTotal / 2;
    final pagibigBase = statutoryBasic
        .clamp(0, settings.pagibigFundSalaryCap)
        .toDouble();
    final pagibigEmployee = (pagibigBase * settings.pagibigEmployeeRate)
        .clamp(0, settings.pagibigShareCap)
        .toDouble();
    final pagibigEmployer = (pagibigBase * settings.pagibigEmployerRate)
        .clamp(0, settings.pagibigShareCap)
        .toDouble();
    final pagibigEmployeeForPeriod = pagibigEmployee * deductionFraction;
    final pagibigEmployerForPeriod = pagibigEmployer * deductionFraction;
    final withholdingTax =
        monthlyWithholdingTax(monthlyTaxablePay ?? basicPay + taxable) *
        taxFraction;
    final daily = dailyBasic > 0 ? dailyBasic : basicPay / 26;
    final hourly = daily / (hoursPerDay <= 0 ? 8 : hoursPerDay);
    final overtimePay = hourly * overtimeHours * overtimeRate;
    final restDayPay =
        hourly *
        ((restDayHours - restDayOvertimeHours).clamp(0, double.infinity) *
                restDayRate +
            restDayOvertimeHours * restDayOvertimeRate);
    final undertimeDeduction = hourly * undertimeHours;
    final holidayPay =
        daily * holidayDays * (holidayMultiplier < 1 ? 1 : holidayMultiplier);
    final net =
        basicPay +
        taxable +
        nonTaxable -
        custom -
        sssEmployee -
        philhealthEmployee -
        pagibigEmployeeForPeriod -
        withholdingTax +
        overtimePay +
        restDayPay +
        holidayPay -
        undertimeDeduction;
    return PayrollCalculation(
      basicPay: basicPay,
      taxableAllowances: taxable,
      nonTaxableAllowances: nonTaxable,
      customDeductions: custom,
      sssEmployee: sssEmployee,
      sssEmployer: sssEmployer,
      sssEcpEmployer: ecp,
      philhealthEmployee: philhealthEmployee,
      philhealthEmployer: philhealthTotal / 2,
      pagibigEmployee: pagibigEmployeeForPeriod,
      pagibigEmployer: pagibigEmployerForPeriod,
      withholdingTax: withholdingTax,
      netPay: net,
      dailyBasic: daily,
      hourlyBasic: hourly,
      regularHours: regularHours,
      hoursPerDay: hoursPerDay,
      overtimeHours: overtimeHours,
      overtimePay: overtimePay,
      overtimeRate: overtimeRate,
      restDayHours: restDayHours,
      restDayOvertimeHours: restDayOvertimeHours,
      restDayPay: restDayPay,
      undertimeHours: undertimeHours,
      undertimeDeduction: undertimeDeduction,
      holidayDays: holidayDays,
      holidayPay: holidayPay,
      payPeriod: payPeriod,
    );
  }

  static PayrollCalculation calculateForPeriod({
    required double monthlyBasicSalary,
    required String payPeriod,
    Iterable<PayrollAllowance> allowances = const [],
    Iterable<PayrollDeduction> deductions = const [],
    double regularHours = 0,
    double hoursPerDay = 8,
    double overtimeHours = 0,
    double overtimeRate = 1.25,
    double undertimeHours = 0,
    double holidayDays = 0,
    double holidayMultiplier = 2,
    double restDayHours = 0,
    double restDayOvertimeHours = 0,
    double restDayRate = 1.30,
    double restDayOvertimeRate = 1.69,
    PhilippinePayrollSettings settings = const PhilippinePayrollSettings(),
  }) {
    final allowanceItems = allowances.toList(growable: false);
    final deductionItems = deductions.toList(growable: false);
    final isMonthly = payPeriod == 'MONTHLY';
    final fraction = isMonthly ? 1.0 : 0.5;
    final taxableAllowanceForPeriod = allowanceItems
        .where((item) => item.taxable && item.amount > 0)
        .fold<double>(0, (sum, item) => sum + item.amount);
    final monthlyTaxablePay =
        monthlyBasicSalary + taxableAllowanceForPeriod / fraction;
    return calculate(
      basicPay: isMonthly ? monthlyBasicSalary : monthlyBasicSalary / 2,
      allowances: allowanceItems,
      deductions: deductionItems,
      settings: settings,
      dailyBasic: monthlyBasicSalary / 26,
      regularHours: regularHours,
      hoursPerDay: hoursPerDay,
      overtimeHours: overtimeHours,
      overtimeRate: overtimeRate,
      undertimeHours: undertimeHours,
      holidayDays: holidayDays,
      holidayMultiplier: holidayMultiplier,
      restDayHours: restDayHours,
      restDayOvertimeHours: restDayOvertimeHours,
      restDayRate: restDayRate,
      restDayOvertimeRate: restDayOvertimeRate,
      payPeriod: payPeriod,
      monthlyStatutoryBasicPay: monthlyBasicSalary,
      monthlyTaxablePay: monthlyTaxablePay,
      statutoryDeductionFraction: fraction,
      withholdingTaxFraction: fraction,
    );
  }

  static double monthlyWithholdingTax(double monthlyTaxable) {
    final income = monthlyTaxable < 0 ? 0 : monthlyTaxable;
    if (income <= 20833) return 0;
    if (income <= 33332) return (income - 20833) * .15;
    if (income <= 66666) return 1875 + (income - 33333) * .20;
    if (income <= 166666) return 8541.80 + (income - 66667) * .25;
    if (income <= 666666) return 33541.80 + (income - 166667) * .30;
    return 183541.80 + (income - 666667) * .35;
  }
}

class ZkAttendanceParser {
  static List<AttendanceLog> parse({
    required String payload,
    required BiometricDevice device,
    required Map<String, BiometricEmployeeLink> linksByDeviceUser,
  }) {
    final result = <AttendanceLog>[];
    for (final rawLine in payload.split(RegExp(r'[\r\n]+'))) {
      final line = rawLine.trim();
      if (line.isEmpty) continue;
      final parts = line.contains('\t')
          ? line.split('\t')
          : line.split(RegExp(r'[,|]+'));
      if (parts.length < 2) continue;
      final userId = parts[0].trim();
      final timestamp = DateTime.tryParse(parts[1].trim());
      if (userId.isEmpty || timestamp == null) continue;
      final punchType = parts.length >= 3 && parts[2].trim().isNotEmpty
          ? parts[2].trim().toUpperCase()
          : 'UNKNOWN';
      final link = linksByDeviceUser['${device.id}|$userId'];
      final key = AttendanceLog.makeDeduplicationKey(
        deviceSerial: device.serialNumber,
        biometricUserId: userId,
        punchedAt: timestamp,
        punchType: punchType,
      );
      result.add(
        AttendanceLog(
          id: base64Url.encode(utf8.encode(key)).replaceAll('=', ''),
          deduplicationKey: key,
          storeId: device.storeId,
          deviceId: device.id,
          deviceSerial: device.serialNumber,
          biometricUserId: userId,
          employeeId: link?.employeeId ?? '',
          punchedAt: timestamp,
          punchType: punchType,
          rawPayload: line,
        ),
      );
    }
    return result;
  }
}
