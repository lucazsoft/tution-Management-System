import assert from 'node:assert/strict';
import type { UserPayload } from '@tms/types';
import prisma from '../utils/db';

// Control Center reminders: GET /cron/automation, the scheduled-run pause, the
// fee-reminder cooldown on POST /cron/trigger, scheduled runs across tenants and
// contract-expiry alerts, with an in-memory Prisma double.
const tenantAdmin: UserPayload = { id: 'ta', tenantId: 'tenant-a', email: 'ta@example.test', firstName: 'Jeena', lastName: 'Bhattarai', roles: [{ roleName: 'Tenant Admin', branchId: null, permissions: [] }] };
const branchAdmin: UserPayload = { id: 'ba', tenantId: 'tenant-a', email: 'ba@example.test', firstName: 'B', lastName: 'A', roles: [{ roleName: 'Branch Admin', branchId: 'branch-a', permissions: [] }] };
let actor: UserPayload = tenantAdmin;

const authPath = require.resolve('../utils/auth');
require.cache[authPath] = { id: authPath, filename: authPath, loaded: true, exports: { auth: { api: { getSession: async () => ({ user: actor }) } } } } as NodeModule;
const texts: string[] = [];
const smsPath = require.resolve('../utils/sms');
require.cache[smsPath] = { id: smsPath, filename: smsPath, loaded: true, exports: { getSmsSender: () => ({ sendSms: async (to: string) => { texts.push(to); return { success: true }; } }) } } as NodeModule;
const router = require('./cron').default;
const { runScheduledTask } = require('../services/automation-tasks');

const runs: any[] = [];
(prisma as any).automationRun = {
  findFirst: async ({ where }: any) => runs.filter((run) => run.tenantId === where.tenantId && run.taskName === where.taskName)
    .sort((a, b) => b.createdAt.getTime() - a.createdAt.getTime())[0] ?? null,
  create: async ({ data }: any) => { const row = { id: `run-${runs.length + 1}`, createdAt: new Date(), ...data }; runs.push(row); return row; },
};
prisma.user.findMany = (async () => [{ id: 'ta', firstName: 'Jeena', lastName: 'Bhattarai' }]) as any;
const tenants: any[] = [
  { id: 'tenant-a', status: 'ACTIVE', automationPausedAt: null, automationPausedById: null },
  { id: 'tenant-paused', status: 'ACTIVE', automationPausedAt: new Date('2026-12-01'), automationPausedById: 'ta' },
];
const pick = (row: any, select: any) => (select ? Object.fromEntries(Object.keys(select).map((key) => [key, row[key]])) : row);
prisma.tenant.findUnique = (async ({ where, select }: any) => { const row = tenants.find((t) => t.id === where.id); return row ? pick(row, select) : null; }) as any;
prisma.tenant.findMany = (async ({ where, select }: any) => tenants.filter((t) => t.status === where.status).map((t) => pick(t, select))) as any;
prisma.tenant.update = (async ({ where, data, select }: any) => { const row = tenants.find((t) => t.id === where.id); Object.assign(row, data); return pick(row, select); }) as any;
const notifications: any[] = [];
(prisma as any).notification = {
  findFirst: async ({ where }: any) => notifications.find((n) => n.tenantId === where.tenantId && n.userId === where.userId && n.entityId === where.entityId) ?? null,
  create: async ({ data }: any) => { const row = { id: `n-${notifications.length + 1}`, ...data }; notifications.push(row); return row; },
};
const expiresSoon = new Date(Date.now() + 10 * 86_400_000);
(prisma as any).staffDocument = {
  findMany: async ({ where }: any) => (where.staffRecord.user.tenantId === 'tenant-a' ? [{
    id: 'doc-1', documentType: 'CONTRACT', expiryDate: expiresSoon,
    staffRecord: { user: { firstName: 'Ram', lastName: 'Karki' } },
  }] : []),
};
prisma.invoice.findMany = (async () => [{
  status: 'OVERDUE', dueDate: new Date('2026-10-01'), netPayable: 4500, studentId: 's1', branch: { name: 'Damak' },
  student: {
    user: { firstName: 'Sushanta', lastName: 'Thapa' },
    enrollments: [],
    studentParents: [
      { parent: { user: { id: 'mum', phone: '9800000001', status: 'ACTIVE' } } },
      { parent: { user: { id: 'dad', phone: null, status: 'ACTIVE' } } },
    ],
  },
}]) as any;

async function call(method: 'get' | 'post' | 'put', path: string, body: any = {}, as: UserPayload = tenantAdmin) {
  actor = as;
  const route = router.stack.find((layer: any) => layer.route?.path === path && layer.route.methods[method]).route;
  const req: any = { headers: {}, body, params: {}, query: {} };
  let status = 200; let payload: any;
  const res: any = { status(code: number) { status = code; return this; }, json(value: any) { payload = value; return this; } };
  for (const layer of route.stack) { let next = false; await layer.handle(req, res, () => { next = true; }); if (!next) break; }
  return { status, payload };
}

async function main() {
  // Only the Tenant Admin may view or run reminders.
  assert.equal((await call('get', '/automation', {}, branchAdmin)).status, 403);
  assert.equal((await call('post', '/trigger', { taskName: 'fee-reminder-sms' }, branchAdmin)).status, 403);

  // Status: never run, with a live preview of who would be texted.
  let status = await call('get', '/automation');
  assert.equal(status.status, 200);
  assert.ok(status.payload.tasks.every((task: any) => task.lastRun === null));
  assert.ok(!status.payload.tasks.some((task: any) => task.taskName === 'petty-cash-reset'), 'petty-cash-reset is not offered');
  assert.ok(status.payload.tasks.some((task: any) => task.taskName === 'contract-expiry-alerts'), 'contract expiry alerts are offered');
  assert.equal(status.payload.scheduledPause, null);
  assert.deepEqual(status.payload.feeReminderPreview, { students: 1, parentNumbers: 1, withoutPhone: 1, withoutGuardian: 0, totalOverdue: 4500 });
  assert.equal(texts.length, 0, 'preview sends nothing');

  // First send goes out and is recorded.
  let sent = await call('post', '/trigger', { taskName: 'fee-reminder-sms' });
  assert.equal(sent.status, 200);
  assert.deepEqual(texts, ['9800000001']);
  assert.equal(runs.length, 1);
  assert.equal(runs[0].startedById, 'ta');
  assert.match(runs[0].summary, /1 SMS sent/);

  // A second send inside the cooldown is refused until confirmed.
  sent = await call('post', '/trigger', { taskName: 'fee-reminder-sms' });
  assert.equal(sent.status, 409);
  assert.equal(sent.payload.code, 'RECENTLY_SENT');
  assert.equal(texts.length, 1, 'no second SMS without confirmation');
  sent = await call('post', '/trigger', { taskName: 'fee-reminder-sms', force: true });
  assert.equal(sent.status, 200);
  assert.equal(texts.length, 2);

  // Old runs do not block.
  runs.forEach((run) => { run.createdAt = new Date(Date.now() - 21 * 3_600_000); });
  sent = await call('post', '/trigger', { taskName: 'fee-reminder-sms' });
  assert.equal(sent.status, 200);

  // Status now shows who ran it.
  status = await call('get', '/automation');
  const fee = status.payload.tasks.find((task: any) => task.taskName === 'fee-reminder-sms');
  assert.equal(fee.lastRun.by, 'Jeena Bhattarai');
  assert.equal(fee.lastRun.scheduled, false);

  // The petty cash cap is per period already, so there is nothing to reset.
  assert.equal((await call('post', '/trigger', { taskName: 'petty-cash-reset' })).status, 400);

  // Pausing scheduled runs: Tenant Admin only, boolean only, shown on the status.
  assert.equal((await call('put', '/automation/pause', { paused: true }, branchAdmin)).status, 403);
  assert.equal((await call('put', '/automation/pause', { paused: 'yes' })).status, 400);
  let pause = await call('put', '/automation/pause', { paused: true });
  assert.equal(pause.status, 200);
  assert.equal(pause.payload.scheduledPause.by, 'Jeena Bhattarai');
  status = await call('get', '/automation');
  assert.equal(status.payload.scheduledPause.by, 'Jeena Bhattarai');
  pause = await call('put', '/automation/pause', { paused: false });
  assert.equal(pause.payload.scheduledPause, null);
  assert.equal(tenants[0].automationPausedAt, null);
  assert.equal(tenants[0].automationPausedById, null);

  // Scheduled run: skips paused tenants, has no user, keeps the SMS cooldown.
  runs.length = 0;
  texts.length = 0;
  let outcomes = await runScheduledTask('fee-reminder-sms');
  assert.deepEqual(outcomes.map((o: any) => [o.tenantId, o.outcome]), [['tenant-a', 'ran'], ['tenant-paused', 'skipped']]);
  assert.equal(outcomes[1].reason, 'paused');
  assert.deepEqual(texts, ['9800000001']);
  assert.equal(runs.length, 1);
  assert.equal(runs[0].startedById, null, 'a scheduled run has no user');
  outcomes = await runScheduledTask('fee-reminder-sms');
  assert.equal(outcomes[0].outcome, 'skipped');
  assert.equal(outcomes[0].reason, 'recently-sent');
  assert.equal(texts.length, 1, 'a second scheduled run inside the cooldown texts no one');
  status = await call('get', '/automation');
  const scheduledFee = status.payload.tasks.find((task: any) => task.taskName === 'fee-reminder-sms');
  assert.equal(scheduledFee.lastRun.by, 'Scheduled run');
  assert.equal(scheduledFee.lastRun.scheduled, true);

  // Contract expiry alerts: one inbox alert per admin per document and expiry date.
  let expiry = await call('post', '/trigger', { taskName: 'contract-expiry-alerts' });
  assert.equal(expiry.status, 200);
  assert.match(expiry.payload.executionLogs[0], /1 staff document\(s\) expire within 30 days; sent 1 new alert/);
  assert.equal(notifications.length, 1);
  assert.match(notifications[0].title, /CONTRACT expiring: Ram Karki/);
  assert.match(notifications[0].entityId, /^staff-document:doc-1:\d{4}-\d{2}-\d{2}$/);
  expiry = await call('post', '/trigger', { taskName: 'contract-expiry-alerts' });
  assert.match(expiry.payload.executionLogs[0], /sent 0 new alert/);
  assert.equal(notifications.length, 1, 'the same document is not alerted twice');

  console.log('cron automation tests passed');
}

main().catch((error) => { console.error(error); process.exit(1); });
