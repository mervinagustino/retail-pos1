import 'package:flutter_test/flutter_test.dart';
import 'package:retail_pos_app/hr_payroll_models.dart';

void main() {
  test('calculates configurable Philippine statutory deductions and tax', () {
    final result = PhilippinePayrollCalculator.calculate(
      basicPay: 50000,
      allowances: [
        PayrollAllowance(
          id: 'a',
          storeId: 's',
          employeeId: 'e',
          name: 'Rice',
          amount: 1500,
          taxable: false,
        ),
        PayrollAllowance(
          id: 'b',
          storeId: 's',
          employeeId: 'e',
          name: 'Transport',
          amount: 2500,
        ),
      ],
      deductions: [
        PayrollDeduction(
          id: 'd',
          storeId: 's',
          employeeId: 'e',
          name: 'Loan',
          amount: 1000,
        ),
      ],
    );
    expect(result.sssEmployee, 1750);
    expect(result.sssEmployer, 3500);
    expect(result.sssEcpEmployer, 30);
    expect(result.philhealthEmployee, 1250);
    expect(result.philhealthEmployer, 1250);
    expect(result.pagibigEmployee, 200);
    expect(result.pagibigEmployer, 200);
    expect(result.withholdingTax, closeTo(5708.4, .01));
    expect(result.netPay, closeTo(44091.6, .01));
  });

  test('withholding tax brackets have zero at the tax-free threshold', () {
    expect(PhilippinePayrollCalculator.monthlyWithholdingTax(20833), 0);
    expect(
      PhilippinePayrollCalculator.monthlyWithholdingTax(30000),
      closeTo(1375.05, .01),
    );
    expect(
      PhilippinePayrollCalculator.monthlyWithholdingTax(700000),
      closeTo(195208.35, .01),
    );
  });

  test('computes daily, hourly, overtime, undertime, and rest-day pay', () {
    final result = PhilippinePayrollCalculator.calculateForPeriod(
      monthlyBasicSalary: 26000,
      payPeriod: 'SEMI_MONTHLY_15',
      hoursPerDay: 8,
      overtimeHours: 2,
      undertimeHours: 1,
      restDayHours: 10,
      restDayOvertimeHours: 2,
    );
    expect(result.basicPay, 13000);
    expect(result.dailyBasic, 1000);
    expect(result.hourlyBasic, 125);
    expect(result.overtimePay, 312.5);
    expect(result.undertimeDeduction, 125);
    expect(result.restDayPay, closeTo(1722.5, .01));
    expect(result.toJson()['payPeriod'], 'SEMI_MONTHLY_15');
  });

  test(
    'allocates monthly statutory deductions and tax across semi-monthly pay',
    () {
      final result = PhilippinePayrollCalculator.calculateForPeriod(
        monthlyBasicSalary: 50000,
        payPeriod: 'SEMI_MONTHLY_15',
      );

      expect(result.basicPay, 25000);
      expect(result.sssEmployee, 875);
      expect(result.sssEmployer, 1750);
      expect(result.sssEcpEmployer, 15);
      expect(result.philhealthEmployee, 625);
      expect(result.philhealthEmployer, 625);
      expect(result.pagibigEmployee, 100);
      expect(result.pagibigEmployer, 100);
      expect(result.withholdingTax, closeTo(2604.2, .01));
    },
  );

  test('attendance parser creates a stable idempotency key and resolves employee link', () {
    final device = BiometricDevice(
      id: 'device',
      storeId: 'store',
      serialNumber: 'SN-1',
    );
    final link = BiometricEmployeeLink(
      id: 'link',
      storeId: 'store',
      employeeId: 'employee',
      deviceId: 'device',
      deviceUserId: '1001',
    );
    final logs = ZkAttendanceParser.parse(
      payload: '1001,2025-01-15T08:00:00,IN\ninvalid',
      device: device,
      linksByDeviceUser: {'device|1001': link},
    );
    expect(logs, hasLength(1));
    expect(logs.single.employeeId, 'employee');
    expect(
      logs.single.deduplicationKey,
      'SN-1|1001|2025-01-15T08:00:00.000Z|IN',
    );
    expect(
      AttendanceLog.fromJson(logs.single.toJson()).toJson(),
      logs.single.toJson(),
    );
  });

  test(
    'payroll records preserve approval and payment state through serialization',
    () {
      final record = PayrollRecord(
        id: 'payroll-1',
        storeId: 'store',
        employeeId: 'employee',
        period: '2025-01',
        calculation: const {'netPay': 25000.0},
        approvalStatus: 'APPROVED',
        paymentStatus: 'PAID',
      );
      final restored = PayrollRecord.fromJson(record.toJson());
      expect(restored.id, record.id);
      expect(restored.approvalStatus, 'APPROVED');
      expect(restored.paymentStatus, 'PAID');
      expect(restored.calculation['netPay'], 25000.0);
    },
  );
}
