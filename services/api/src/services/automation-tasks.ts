import prisma from '../utils/db';
import { getSmsSender } from '../utils/sms';
import { sendFeeReminders } from './fee-reminders';
import { PushNotificationService } from './push-notification';
import { recordNotification } from './notification-records';
import { reconcilePendingConnectIps } from '../utils/connectips';
import { generateDailyTeacherSessions } from './timetable-service';
import { markOverdueInvoices } from './billing-access';
import { recoverAdmissionDeliveries } from './admission-delivery';
import { runAutoCheckout } from './auto-checkout';
import { runBranchExpenseAnomalyAlerts } from './financial-anomaly-alerts';
import { executeDueSocialPosts, MissingCredentialsAdapter } from './social-publishing';
import { prismaSocialPublishingRepository } from './social-publishing-store';
import { nepalDateKey } from './leave-routing';
import { notifyEscalatedLeaves } from './leave-notifications';

/**
 * Every task POST /cron/trigger accepts. The same code runs for a click in the
 * Control Center and for a scheduled run (scripts/run-scheduled-tasks).
 */
export const AUTOMATION_TASKS = [
  'fee-reminder-sms',
  'monthly-due-verification',
  'leave-escalation',
  'salary-reminder',
  'financial-anomaly-alerts',
  'task-escalation',
  'contract-expiry-alerts',
  'connectips-revalidate',
  'admission-delivery-recovery',
  'daily-teacher-sessions',
  'auto-checkout-teachers',
  'social-publishing',
] as const;
export type AutomationTaskName = (typeof AUTOMATION_TASKS)[number];

export function isAutomationTask(value: unknown): value is AutomationTaskName {
  return typeof value === 'string' && (AUTOMATION_TASKS as readonly string[]).includes(value);
}

/** A second fee-reminder SMS blast inside this window needs explicit confirmation. */
export const FEE_REMINDER_COOLDOWN_HOURS = 20;

/** Staff documents expiring within this many days are alerted. */
export const CONTRACT_EXPIRY_WINDOW_DAYS = 30;

export type AutomationResult = {
  logs: string[];
  financialAnomalyAlerts?: Awaited<ReturnType<typeof runBranchExpenseAnomalyAlerts>>;
};

export async function lastAutomationRun(tenantId: string, taskName: string) {
  return prisma.automationRun.findFirst({
    where: { tenantId, taskName },
    orderBy: { createdAt: 'desc' },
  });
}

/** When fee reminders went out inside the cooldown window, the time they went out; otherwise null. */
export async function recentFeeReminderRun(tenantId: string, now = new Date()): Promise<Date | null> {
  const previous = await lastAutomationRun(tenantId, 'fee-reminder-sms');
  const cutoff = now.getTime() - FEE_REMINDER_COOLDOWN_HOURS * 3_600_000;
  return previous && previous.createdAt.getTime() > cutoff ? previous.createdAt : null;
}

/** History for the Control Center; never fails the task that already ran. */
export async function recordAutomationRun(tenantId: string, taskName: string, startedById: string | null, logs: string[]) {
  await prisma.automationRun.create({
    data: { tenantId, taskName, startedById, summary: logs.join(' ').slice(0, 2000) },
  }).catch(() => undefined);
}

async function activeTenantAdminIds(tenantId: string): Promise<string[]> {
  const admins = await prisma.user.findMany({
    where: { tenantId, status: 'ACTIVE', userRoles: { some: { role: { name: 'Tenant Admin' } } } },
    select: { id: true },
  });
  return admins.map((admin) => admin.id);
}

/**
 * Alerts Tenant Admins about staff documents (contracts, NID, certifications)
 * expiring within 30 days. Each admin is told once per document and expiry
 * date, so a daily run does not repeat itself, and renewing a document with a
 * new expiry date alerts again when that one comes due.
 */
export async function runContractExpiryAlerts(tenantId: string, now = new Date()) {
  const until = new Date(now.getTime() + CONTRACT_EXPIRY_WINDOW_DAYS * 86_400_000);
  const documents = await prisma.staffDocument.findMany({
    where: {
      expiryDate: { gte: now, lte: until },
      staffRecord: { user: { tenantId } },
    },
    select: {
      id: true,
      documentType: true,
      expiryDate: true,
      staffRecord: { select: { user: { select: { firstName: true, lastName: true } } } },
    },
    orderBy: { expiryDate: 'asc' },
  });
  const admins = documents.length ? await activeTenantAdminIds(tenantId) : [];
  let alerts = 0;
  const newPerAdmin = new Map<string, number>();
  for (const document of documents) {
    const expiry = document.expiryDate!;
    const entityId = `staff-document:${document.id}:${nepalDateKey(expiry)}`;
    const owner = `${document.staffRecord.user.firstName} ${document.staffRecord.user.lastName}`.trim();
    const daysLeft = Math.max(0, Math.ceil((expiry.getTime() - now.getTime()) / 86_400_000));
    for (const userId of admins) {
      const already = await prisma.notification.findFirst({ where: { tenantId, userId, entityId }, select: { id: true } });
      if (already) continue;
      const stored = await recordNotification(prisma, {
        tenantId,
        userId,
        category: 'GENERAL',
        title: `${document.documentType} expiring: ${owner}`,
        body: `${owner}'s ${document.documentType.toLowerCase()} document expires on ${nepalDateKey(expiry)} (${daysLeft} day${daysLeft === 1 ? '' : 's'}). Collect a renewed copy.`,
        destination: '/tenant/control-center',
        entityId,
      });
      if (!stored) continue;
      alerts += 1;
      newPerAdmin.set(userId, (newPerAdmin.get(userId) ?? 0) + 1);
    }
  }
  // One device message per admin, however many documents are new.
  await Promise.all([...newPerAdmin].map(([userId, count]) => PushNotificationService.sendPush(
    tenantId,
    userId,
    'Staff documents expiring',
    `${count} staff document${count === 1 ? '' : 's'} expire within ${CONTRACT_EXPIRY_WINDOW_DAYS} days.`,
    { deepLink: '/tenant/home', webDeepLink: '/tenant/control-center' },
  ).catch(() => undefined)));
  return { expiring: documents.length, alerts, admins: admins.length };
}

/** Runs one task for one tenant. Access checks and the fee-reminder cooldown belong to the caller. */
export async function runAutomationTask(tenantId: string, taskName: AutomationTaskName): Promise<AutomationResult> {
  const logs: string[] = [];
  let financialAnomalyAlerts: AutomationResult['financialAnomalyAlerts'];

  if (taskName === 'monthly-due-verification') {
    await prisma.$transaction((tx) => markOverdueInvoices(tx, tenantId));
    logs.push('Marked past-due unpaid invoices OVERDUE and blocked active enrollments in their issuing branches.');
  } else if (taskName === 'fee-reminder-sms') {
    const reminders = await sendFeeReminders(prisma, getSmsSender(), tenantId);
    logs.push(
      `Fee reminders for ${reminders.students} student(s) with overdue fees: ${reminders.sent} SMS sent, `
      + `${reminders.failed} failed, ${reminders.withoutPhone} parent(s) without a mobile number, `
      + `${reminders.withoutGuardian} student(s) with no linked parent.`,
    );
  } else if (taskName === 'salary-reminder') {
    const tenantAdmins = await activeTenantAdminIds(tenantId);
    const inboxResults = await Promise.all(tenantAdmins.map((userId) => recordNotification(prisma, {
      tenantId, userId, category: 'PAYROLL',
      title: 'Payroll calculation reminder',
      body: 'Open payroll to review the monthly calculation.',
      destination: '/tenant/payroll',
    })));
    const stored = inboxResults.filter(Boolean).length;
    logs.push(`Payroll inbox: ${stored} record(s) stored, ${inboxResults.length - stored} persistence failure(s).`);
    const deliveries = await Promise.all(tenantAdmins.map((userId) => PushNotificationService.sendPush(
      tenantId,
      userId,
      'Payroll Calculation Reminder',
      'It is the 25th of the month. Please run and calculate payrolls for all staff.',
      { deepLink: '/tenant/home', webDeepLink: '/tenant/payroll' },
    )));
    const accepted = deliveries.reduce((sum, result) => sum + (result.sent ?? 0), 0);
    const failed = deliveries.reduce((sum, result) => sum + (result.failed ?? 0), 0);
    const skipped = deliveries.filter((result) => result.skipped).length;
    logs.push(`Payroll reminder: ${accepted} device message(s) accepted by provider, ${failed} failed, ${skipped} recipient(s) skipped. Device delivery is not confirmed.`);
  } else if (taskName === 'contract-expiry-alerts') {
    const result = await runContractExpiryAlerts(tenantId);
    logs.push(
      `${result.expiring} staff document(s) expire within ${CONTRACT_EXPIRY_WINDOW_DAYS} days; `
      + `sent ${result.alerts} new alert(s) to ${result.admins} Tenant Admin(s). Documents already alerted are not repeated.`,
    );
  } else if (taskName === 'task-escalation') {
    const now = new Date();
    const candidates = await prisma.maintenanceTask.findMany({
      where: { branch: { tenantId }, status: { not: 'COMPLETED' }, escalatedAt: null },
      select: { id: true, createdAt: true, escalationDaysSnapshot: true },
    });
    const overdueIds = candidates
      .filter((task) => task.createdAt.getTime() + task.escalationDaysSnapshot * 86_400_000 < now.getTime())
      .map((task) => task.id);
    if (overdueIds.length) await prisma.maintenanceTask.updateMany({
      where: { id: { in: overdueIds }, escalatedAt: null },
      data: { status: 'ESCALATED', escalatedAt: now },
    });
    logs.push(`Escalated ${overdueIds.length} overdue maintenance task(s) using each task's configured window.`);
  } else if (taskName === 'leave-escalation') {
    const alerted = await notifyEscalatedLeaves(tenantId);
    logs.push(`Alerted Tenant Admins about ${alerted} leave request(s) unanswered by their branch for 48 hours.`);
  } else if (taskName === 'connectips-revalidate') {
    const result = await reconcilePendingConnectIps({ tenantId });
    logs.push(`Revalidated ${result.checked} pending connectIPS payment(s); confirmed ${result.confirmed}.`);
  } else if (taskName === 'admission-delivery-recovery') {
    const result = await recoverAdmissionDeliveries(tenantId);
    logs.push(`Checked ${result.checked} admission(s); completed ${result.delivered}; failed ${result.failed}.`);
  } else if (taskName === 'daily-teacher-sessions') {
    const result = await generateDailyTeacherSessions({ tenantId });
    logs.push(`Generated ${result.created} teacher session(s) for ${result.day}; ${result.eligible} scheduled class(es) were eligible.`);
  } else if (taskName === 'auto-checkout-teachers') {
    const result = await runAutoCheckout({ tenantId });
    logs.push(`Auto-checkout for ${result.day}: examined ${result.examined} teacher(s); closed ${result.closed} open day(s).`);
  } else if (taskName === 'financial-anomaly-alerts') {
    financialAnomalyAlerts = await runBranchExpenseAnomalyAlerts({ tenantId });
    const anomalyLabel = financialAnomalyAlerts.anomalies.length === 1 ? 'anomaly' : 'anomalies';
    const notificationLabel = financialAnomalyAlerts.attemptedDeliveries === 1 ? 'notification' : 'notifications';
    logs.push(
      `Detected ${financialAnomalyAlerts.anomalies.length} branch expense ${anomalyLabel}; `
      + `delivered ${financialAnomalyAlerts.delivered} of ${financialAnomalyAlerts.attemptedDeliveries} alert ${notificationLabel}.`,
    );
  } else if (taskName === 'social-publishing') {
    const result = await executeDueSocialPosts({
      tenantId,
      repository: prismaSocialPublishingRepository,
      adapters: {
        META: new MissingCredentialsAdapter('META'),
        TIKTOK: new MissingCredentialsAdapter('TIKTOK'),
        LINKEDIN: new MissingCredentialsAdapter('LINKEDIN'),
      },
    });
    logs.push(`Social publishing claimed ${result.claimed}; published ${result.published}; blocked ${result.blocked}; failed ${result.failed}.`);
  }

  return { logs, ...(financialAnomalyAlerts ? { financialAnomalyAlerts } : {}) };
}

export type ScheduledTenantOutcome =
  | { tenantId: string; outcome: 'ran'; summary: string }
  | { tenantId: string; outcome: 'skipped'; reason: 'paused' | 'recently-sent' }
  | { tenantId: string; outcome: 'failed'; error: string };

/**
 * One scheduled run of a task across every active tenant. Paused tenants are
 * skipped, fee reminders keep their 20-hour cooldown (a misconfigured
 * schedule cannot text parents twice a day), and one tenant failing does not
 * stop the others.
 */
export async function runScheduledTask(taskName: AutomationTaskName, now = new Date()): Promise<ScheduledTenantOutcome[]> {
  const tenants = await prisma.tenant.findMany({
    where: { status: 'ACTIVE' },
    select: { id: true, automationPausedAt: true },
    orderBy: { id: 'asc' },
  });
  const outcomes: ScheduledTenantOutcome[] = [];
  for (const tenant of tenants) {
    if (tenant.automationPausedAt) {
      outcomes.push({ tenantId: tenant.id, outcome: 'skipped', reason: 'paused' });
      continue;
    }
    try {
      if (taskName === 'fee-reminder-sms' && await recentFeeReminderRun(tenant.id, now)) {
        outcomes.push({ tenantId: tenant.id, outcome: 'skipped', reason: 'recently-sent' });
        continue;
      }
      const { logs } = await runAutomationTask(tenant.id, taskName);
      await recordAutomationRun(tenant.id, taskName, null, logs);
      outcomes.push({ tenantId: tenant.id, outcome: 'ran', summary: logs.join(' ') });
    } catch (error) {
      outcomes.push({ tenantId: tenant.id, outcome: 'failed', error: error instanceof Error ? error.message : 'Unknown error' });
    }
  }
  return outcomes;
}
