import { Router, Response } from 'express';
import crypto from 'node:crypto';
import { Prisma } from '@prisma/client';
import prisma from '../utils/db';
import { TenantRequest } from '../middleware/tenant';
import { authMiddleware } from '../middleware/auth';
import { previewFeeReminders } from '../services/fee-reminders';
import { isTenantAdmin } from '../utils/access-control';
import {
  FEE_REMINDER_COOLDOWN_HOURS,
  isAutomationTask,
  lastAutomationRun,
  recentFeeReminderRun,
  recordAutomationRun,
  runAutomationTask,
} from '../services/automation-tasks';
import {
  compensationStructure,
  money,
} from '../services/payroll-service';
import {
  countApprovedLeaveDaysInMonth,
  distinctPresentDays,
  runMonthlyPayrollAutomation,
  type AutomationPersistRow,
  type AutomationStaffInput,
} from '../services/payroll-automation';
import { handlePayrollCron } from './cron-payroll';

const router = Router();

/** Reminder and alert tasks offered on the Control Center "Reminders" tab. */
export const REMINDER_TASKS = [
  'fee-reminder-sms',
  'monthly-due-verification',
  'leave-escalation',
  'salary-reminder',
  'financial-anomaly-alerts',
  'task-escalation',
  'contract-expiry-alerts',
] as const;

export { FEE_REMINDER_COOLDOWN_HOURS };

/** Shown as "by" for runs the scheduler started (startedById is null). */
export const SCHEDULED_RUN_LABEL = 'Scheduled run';

function fullName(user: { firstName: string; lastName: string }) {
  return `${user.firstName} ${user.lastName}`.trim();
}

// Status for the Control Center Reminders tab: last run of each task, whether
// scheduled runs are paused, and what a fee-reminder send would do right now.
router.get('/automation', authMiddleware, async (req: TenantRequest, res: Response) => {
  if (!isTenantAdmin(req.user!)) {
    return res.status(403).json({ error: 'Only the Tenant Admin may view institution automation.' });
  }
  try {
    const [runs, tenant] = await Promise.all([
      Promise.all(REMINDER_TASKS.map((taskName) => lastAutomationRun(req.tenantId!, taskName))),
      prisma.tenant.findUnique({ where: { id: req.tenantId! }, select: { automationPausedAt: true, automationPausedById: true } }),
    ]);
    const userIds = [...new Set([
      ...runs.flatMap((run) => (run?.startedById ? [run.startedById] : [])),
      ...(tenant?.automationPausedById ? [tenant.automationPausedById] : []),
    ])];
    const users = userIds.length
      ? await prisma.user.findMany({ where: { id: { in: userIds } }, select: { id: true, firstName: true, lastName: true } })
      : [];
    const names = new Map(users.map((user) => [user.id, fullName(user)]));
    const feeReminderPreview = await previewFeeReminders(prisma, req.tenantId!);
    return res.json({
      tasks: REMINDER_TASKS.map((taskName, index) => {
        const run = runs[index];
        if (!run) return { taskName, lastRun: null };
        const by = run.startedById ? names.get(run.startedById) ?? 'Unknown user' : SCHEDULED_RUN_LABEL;
        return { taskName, lastRun: { at: run.createdAt, by, summary: run.summary, scheduled: !run.startedById } };
      }),
      scheduledPause: tenant?.automationPausedAt
        ? { at: tenant.automationPausedAt, by: (tenant.automationPausedById && names.get(tenant.automationPausedById)) || 'Unknown user' }
        : null,
      feeReminderPreview,
      feeReminderCooldownHours: FEE_REMINDER_COOLDOWN_HOURS,
    });
  } catch {
    return res.status(500).json({ error: 'Failed to load automation status.' });
  }
});

// Pause or resume scheduled runs for the institution, e.g. over a holiday.
// Running a task by hand from the Control Center still works while paused.
router.put('/automation/pause', authMiddleware, async (req: TenantRequest, res: Response) => {
  if (!isTenantAdmin(req.user!)) {
    return res.status(403).json({ error: 'Only the Tenant Admin may pause institution automation.' });
  }
  const paused = req.body?.paused;
  if (typeof paused !== 'boolean') {
    return res.status(400).json({ error: 'paused must be true or false.' });
  }
  try {
    const tenant = await prisma.tenant.update({
      where: { id: req.tenantId! },
      data: paused
        ? { automationPausedAt: new Date(), automationPausedById: req.user!.id }
        : { automationPausedAt: null, automationPausedById: null },
      select: { automationPausedAt: true },
    });
    return res.json({
      scheduledPause: tenant.automationPausedAt ? { at: tenant.automationPausedAt, by: fullName(req.user!) } : null,
    });
  } catch {
    return res.status(500).json({ error: 'Failed to update scheduled automation.' });
  }
});

// Run one automation task now for the caller's institution.
router.post(
  '/trigger',
  authMiddleware,
  async (req: TenantRequest, res: Response) => {
    if (!isTenantAdmin(req.user!)) {
      return res.status(403).json({ error: 'Only the Tenant Admin may run institution automation.' });
    }
    const { taskName } = req.body;

    if (!taskName) {
      return res.status(400).json({ error: 'Missing required parameter: taskName.' });
    }
    if (!isAutomationTask(taskName)) {
      return res.status(400).json({ error: `Unknown taskName: ${taskName}.` });
    }

    try {
      if (taskName === 'fee-reminder-sms' && req.body.force !== true) {
        const sentAt = await recentFeeReminderRun(req.tenantId!);
        if (sentAt) {
          return res.status(409).json({
            error: `Fee reminders were already sent at ${sentAt.toISOString()}. Confirm to send them again.`,
            code: 'RECENTLY_SENT',
            lastRunAt: sentAt,
          });
        }
      }

      const { logs, financialAnomalyAlerts } = await runAutomationTask(req.tenantId!, taskName);
      await recordAutomationRun(req.tenantId!, taskName, req.user!.id, logs);

      return res.status(200).json({
        message: `Cron automation '${taskName}' executed successfully.`,
        executionLogs: logs,
        ...(financialAnomalyAlerts ? { financialAnomalyAlerts } : {}),
      });
    } catch (error: any) {
      return res.status(500).json({ error: 'Failed to run cron automation task.', details: error.message });
    }
  }
);

// Monthly payroll automation (P3.2): auto-calculates FIXED-contract salaries from
// geo-attendance (TeacherAttendance), approved leaves, and Nepal tax/SSF rules.
// Tenant scope comes from the verified session only. Idempotent per staff/month.
router.post(
  '/payroll',
  authMiddleware,
  async (req: TenantRequest, res: Response) => {
    const tenantId = req.tenantId!;
    try {
      const outcome = await handlePayrollCron({
        tenantId,
        isTenantAdmin: isTenantAdmin(req.user!),
        month: req.body?.month,
        year: req.body?.year,
        runAutomation: async ({ tenantId: scopedTenantId, month, year }) => {
        const periodStart = new Date(Date.UTC(year, month - 1, 1));
        const periodEnd = new Date(Date.UTC(year, month, 1));

        const staffRecords = await prisma.staffRecord.findMany({
          where: { user: { tenantId: scopedTenantId, status: 'ACTIVE' } },
          include: { user: { include: { userRoles: true } } },
          orderBy: [{ id: 'asc' }],
        });

        let skippedUnsupported = 0;
        const eligible: typeof staffRecords = [];
        for (const record of staffRecords) {
          if (record.contractType !== 'FIXED') {
            skippedUnsupported += 1;
            continue;
          }
          const compensation = compensationStructure(record.contractType, record.salaryStructure);
          if (!compensation.success || compensation.value.baseMonthlySalary === undefined) {
            skippedUnsupported += 1;
            continue;
          }
          eligible.push(record);
        }

        const existing = await prisma.payroll.findMany({
          where: { tenantId: scopedTenantId, month, year },
          select: { staffRecordId: true },
        });
        const paidIds = new Set(existing.map((row) => row.staffRecordId));

        const staffInputs: AutomationStaffInput[] = [];
        for (const record of eligible) {
          const branchIds = [...new Set(record.user.userRoles.map((role) => role.branchId).filter((id): id is string => Boolean(id)))];
          if (branchIds.length !== 1) {
            skippedUnsupported += 1;
            continue;
          }
          const compensation = compensationStructure(record.contractType, record.salaryStructure);
          if (!compensation.success || compensation.value.baseMonthlySalary === undefined) {
            skippedUnsupported += 1;
            continue;
          }
          const [stamps, leaves] = await Promise.all([
            prisma.teacherAttendance.findMany({
              where: { userId: record.userId, timestamp: { gte: periodStart, lt: periodEnd } },
              select: { timestamp: true },
            }),
            prisma.leave.findMany({
              where: {
                userId: record.userId,
                status: 'APPROVED_LEVEL2',
                startDate: { lt: periodEnd },
                endDate: { gte: periodStart },
              },
              select: { startDate: true, endDate: true, status: true },
            }),
          ]);
          staffInputs.push({
            staffRecordId: record.id,
            branchId: branchIds[0],
            baseSalary: money(compensation.value.baseMonthlySalary),
            bonuses: 0,
            manualDeductions: 0,
            presentDayCount: distinctPresentDays(stamps.map((stamp) => stamp.timestamp)).length,
            approvedLeaveDays: countApprovedLeaveDaysInMonth(leaves, year, month),
            alreadyPaid: paidIds.has(record.id),
          });
        }

        const summary = await runMonthlyPayrollAutomation({
          tenantId: scopedTenantId,
          month,
          year,
          calculatedBy: req.user!.id,
          loadStaff: async () => staffInputs,
          persist: async (rows: AutomationPersistRow[]) => {
            try {
              await prisma.payroll.createMany({
                data: rows.map((row) => ({
                  tenantId: scopedTenantId,
                  branchId: row.branchId,
                  staffRecordId: row.staffRecordId,
                  month: row.month,
                  year: row.year,
                  payslipNumber: `PS-${row.year}${String(row.month).padStart(2, '0')}-${crypto.randomBytes(5).toString('hex').toUpperCase()}`,
                  baseSalary: row.baseSalary,
                  attendanceDeductions: money(row.attendanceDeduction + row.manualDeductions),
                  bonuses: row.bonuses,
                  netPayable: row.netPayable,
                  calculationBreakdown: {
                    ...row.breakdown,
                    ssfEmployeeShare: row.ssfEmployeeShare,
                    incomeTax: row.incomeTax,
                    source: 'AUTOMATED_MONTHLY_CRON',
                  },
                  calculatedBy: row.calculatedBy,
                  status: 'PENDING',
                })),
              });
            } catch (error) {
              if (error instanceof Prisma.PrismaClientKnownRequestError && error.code === 'P2002') {
                const conflict = new Error('Payroll already exists for one or more staff members in this period.');
                (conflict as { statusCode?: number }).statusCode = 409;
                throw conflict;
              }
              throw error;
            }
            return rows.length;
          },
        });
        return {
          created: summary.created,
          skipped: summary.skipped + skippedUnsupported,
          rows: summary.rows.map((row) => ({
            staffRecordId: row.staffRecordId,
            branchId: row.branchId,
            netPayable: row.netPayable,
          })),
        };
        },
      });
      return res.status(outcome.status).json(outcome.body);
    } catch (error) {
      const statusCode = (error as { statusCode?: number }).statusCode ?? 500;
      const message = error instanceof Error ? error.message : 'Monthly payroll automation failed.';
      return res.status(statusCode).json({ error: message });
    }
  },
);

export default router;
