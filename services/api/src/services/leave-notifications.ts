import prisma from '../utils/db';
import { getPushSender } from '../utils/push';
import { recordNotification } from './notification-records';

// Leave notifications shared by the leaves route and scheduled automation.
// Kept out of routes/leaves so scripts can use them without loading auth.

export const TYPE_LABEL: Record<string, string> = { CASUAL: 'casual', SICK: 'sick', LONG_SICK: 'long sick', EARLY_OUT: 'early-out' };

export async function notify(userIds: Iterable<string>, input: { tenantId: string; branchId: string; title: string; body: string; entityId: string }) {
  await Promise.all([...new Set(userIds)].map(async (userId) => {
    await getPushSender(input.tenantId).sendPush(userId, input.title, input.body);
    // Persistent inbox record. Fail-open: never rolls back the saved leave.
    await recordNotification(prisma, { ...input, userId, category: 'LEAVE', destination: 'leave' });
  }));
}

export async function tenantAdminIds(tenantId: string): Promise<string[]> {
  const admins = await prisma.user.findMany({
    where: { tenantId, status: 'ACTIVE', userRoles: { some: { role: { name: 'Tenant Admin' } } } },
    select: { id: true },
  });
  return admins.map((admin) => admin.id);
}

/**
 * Alerts Tenant Admins once about staff requests their branch left unanswered.
 * The escalation itself is time-based (see `escalatesAt`), so requests become
 * actionable even if this never runs; this only sends the alert.
 */
export async function notifyEscalatedLeaves(tenantId: string, now = new Date()): Promise<number> {
  const due = await prisma.leave.findMany({
    where: { tenantId, status: 'PENDING', subjectType: 'STAFF', escalatesAt: { lte: now }, escalationNotifiedAt: null },
    select: { id: true, branchId: true, days: true, leaveType: true },
  });
  if (!due.length) return 0;
  const admins = await tenantAdminIds(tenantId);
  for (const leave of due) {
    const claimed = await prisma.leave.updateMany({
      where: { id: leave.id, escalationNotifiedAt: null },
      data: { escalationNotifiedAt: now },
    });
    if (claimed.count !== 1) continue;
    await notify(admins, {
      tenantId, branchId: leave.branchId, entityId: leave.id,
      title: 'Leave escalated to you',
      body: `A ${leave.days}-day ${TYPE_LABEL[leave.leaveType] ?? ''} leave has had no branch decision for 48 hours. You can now decide it.`,
    });
  }
  return due.length;
}
