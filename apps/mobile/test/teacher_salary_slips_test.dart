import 'package:flutter_test/flutter_test.dart';
import 'package:tms_mobile/features/teacher/models/teacher_portal_dto.dart';
import 'package:tms_mobile/features/teacher/screens/teacher_salary_slips_screen.dart';

void main() {
  test('payroll slip reads string decimals and numbers', () {
    final slip = TeacherPayrollSlip.fromJson({
      'id': 'p1',
      'month': 9,
      'year': '2026',
      'baseSalary': '25000.00',
      'attendanceDeductions': 500,
      'bonuses': '1000.50',
      'netPayable': '25500.50',
      'status': 'MANUALLY_PAID',
      'payslipNumber': 'PS-1',
      'paymentDate': '2026-10-01T00:00:00.000Z',
    });
    expect(slip.year, 2026);
    expect(slip.baseSalary, 25000);
    expect(slip.attendanceDeductions, 500);
    expect(slip.netPayable, 25500.5);
    expect(slip.statusLabel, 'Paid');
    expect(slip.paymentDate, isNotNull);
  });

  test('missing payrolls array gives an empty list', () {
    final ws = TeacherWorkspace.fromJson({'teacher': {'name': 'T'}});
    expect(ws.payrolls, isEmpty);
  });

  test('money and period labels', () {
    expect(salaryMoney(1234567.5), 'Rs 1,234,567.50');
    expect(salaryMoney(0), 'Rs 0.00');
    expect(salaryPeriodLabel(9, 2026), 'September 2026');
  });
}
