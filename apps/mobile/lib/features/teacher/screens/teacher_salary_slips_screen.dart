/// Teacher salary slips (read only).
///
/// Uses the `payrolls` array of `GET /api/teacher/workspace`, the same data
/// the web teacher panel shows. A projected slip for next month is added from
/// the latest issued slip, like the web panel does.
library;

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:tms_mobile/features/teacher/models/teacher_portal_dto.dart';
import 'package:tms_mobile/features/teacher/viewmodels/teacher_portal_viewmodel.dart';
import 'package:tms_mobile/features/teacher/widgets/teacher_navigation.dart';

const _months = [
  'January',
  'February',
  'March',
  'April',
  'May',
  'June',
  'July',
  'August',
  'September',
  'October',
  'November',
  'December',
];

String salaryPeriodLabel(int month, int year) =>
    month >= 1 && month <= 12 ? '${_months[month - 1]} $year' : '$month/$year';

/// "Rs 12,345.50" with thousands separators.
String salaryMoney(double value) {
  final fixed = value.abs().toStringAsFixed(2);
  final parts = fixed.split('.');
  final whole = parts[0].replaceAllMapped(
      RegExp(r'(\d)(?=(\d{3})+$)'), (m) => '${m[1]},');
  return '${value < 0 ? '-' : ''}Rs $whole.${parts[1]}';
}

class TeacherSalarySlipsScreen extends ConsumerWidget {
  const TeacherSalarySlipsScreen({super.key});

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final state = ref.watch(teacherPortalViewModelProvider);
    final vm = ref.read(teacherPortalViewModelProvider.notifier);
    final payrolls = state.workspace?.payrolls ?? const <TeacherPayrollSlip>[];

    Widget body;
    if (state.workspace == null && state.isLoading) {
      body = const Center(child: CircularProgressIndicator());
    } else if (state.workspace == null) {
      body = ListView(
        padding: const EdgeInsets.all(16),
        children: [
          Card(
            child: ListTile(
              leading: const Icon(Icons.cloud_off_outlined),
              title: const Text('Could not load salary slips'),
              subtitle: Text(state.error ?? 'Check your connection.'),
              trailing: IconButton(
                onPressed: vm.refresh,
                icon: const Icon(Icons.refresh),
              ),
            ),
          ),
        ],
      );
    } else if (payrolls.isEmpty) {
      body = ListView(
        padding: const EdgeInsets.all(16),
        children: const [
          Card(
            child: ListTile(
              leading: Icon(Icons.receipt_long_outlined),
              title: Text('No salary slips issued'),
              subtitle: Text(
                  'Payroll history appears after the first salary calculation.'),
            ),
          ),
        ],
      );
    } else {
      final latest = payrolls.first;
      final now = DateTime.now();
      var nextMonth = now.month + 1;
      var nextYear = now.year;
      if (nextMonth > 12) {
        nextMonth = 1;
        nextYear += 1;
      }
      final projection = TeacherPayrollSlip(
        id: 'projection',
        month: nextMonth,
        year: nextYear,
        baseSalary: latest.baseSalary,
        attendanceDeductions: latest.attendanceDeductions,
        bonuses: latest.bonuses,
        netPayable: latest.netPayable,
        status: 'PROJECTED',
      );
      final slips = [projection, ...payrolls];
      body = RefreshIndicator(
        onRefresh: vm.refresh,
        child: ListView.separated(
          physics: const AlwaysScrollableScrollPhysics(),
          padding: const EdgeInsets.all(16),
          itemCount: slips.length,
          separatorBuilder: (_, __) => const SizedBox(height: 8),
          itemBuilder: (context, i) {
            final slip = slips[i];
            final projected = slip.id == 'projection';
            return Card(
              child: ListTile(
                leading: Icon(projected
                    ? Icons.trending_up_rounded
                    : Icons.receipt_long_outlined),
                title: Text(salaryPeriodLabel(slip.month, slip.year)),
                subtitle: Text(projected ? 'Projected' : slip.statusLabel),
                trailing: Text(salaryMoney(slip.netPayable),
                    style: const TextStyle(fontWeight: FontWeight.w700)),
                onTap: () => _showSlip(context, slip, projected),
              ),
            );
          },
        ),
      );
    }

    return TeacherPortalScaffold(title: 'Salary slips', body: body);
  }

  void _showSlip(BuildContext context, TeacherPayrollSlip slip, bool projected) {
    Widget row(String label, String value, {bool bold = false}) => Padding(
          padding: const EdgeInsets.symmetric(vertical: 6),
          child: Row(
            children: [
              Expanded(child: Text(label)),
              Text(value,
                  style: TextStyle(
                      fontWeight: bold ? FontWeight.w800 : FontWeight.w500)),
            ],
          ),
        );
    final paid = slip.paymentDate?.toLocal();
    showModalBottomSheet<void>(
      context: context,
      isScrollControlled: true,
      showDragHandle: true,
      builder: (context) => SafeArea(
        child: SingleChildScrollView(
          padding: const EdgeInsets.fromLTRB(20, 0, 20, 24),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            mainAxisSize: MainAxisSize.min,
            children: [
              Text(projected ? 'PROJECTED SLIP' : 'SALARY SLIP',
                  style: Theme.of(context).textTheme.labelMedium),
              Text(salaryPeriodLabel(slip.month, slip.year),
                  style: Theme.of(context).textTheme.headlineSmall),
              if (slip.payslipNumber != null && !projected)
                Text('Slip no. ${slip.payslipNumber}'),
              const Divider(height: 24),
              row('Regular-class base salary', salaryMoney(slip.baseSalary)),
              row('Attendance deductions',
                  '- ${salaryMoney(slip.attendanceDeductions)}'),
              row('Bonuses', '+ ${salaryMoney(slip.bonuses)}'),
              const Divider(height: 24),
              row('Net payable', salaryMoney(slip.netPayable), bold: true),
              row('Status', projected ? 'Projected' : slip.statusLabel),
              row(
                'Paid date',
                paid != null
                    ? '${paid.day} ${_months[paid.month - 1]} ${paid.year}'
                    : projected
                        ? 'Projection only'
                        : 'Not paid yet',
              ),
              if (!projected && (slip.remarks?.isNotEmpty ?? false)) ...[
                const SizedBox(height: 8),
                Text('Remarks: ${slip.remarks}'),
              ],
              if (projected) ...[
                const SizedBox(height: 12),
                const Text(
                    'This projection uses the latest issued slip. The final slip may change after attendance and Branch Admin adjustments.'),
              ],
            ],
          ),
        ),
      ),
    );
  }
}
