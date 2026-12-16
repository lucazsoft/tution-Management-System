import 'dotenv/config';
import prisma from '../utils/db';
import { AUTOMATION_TASKS, isAutomationTask, runScheduledTask } from '../services/automation-tasks';

/**
 * Runs automation tasks for every active institution, for Coolify Scheduled
 * Tasks (or any cron) on the API container:
 *
 *   node dist/scripts/run-scheduled-tasks.js leave-escalation
 *   node dist/scripts/run-scheduled-tasks.js monthly-due-verification contract-expiry-alerts
 *
 * Institutions whose Tenant Admin paused scheduled runs are skipped. Fee
 * reminders keep their 20-hour cooldown. Prints one JSON line per task and
 * exits 1 if any institution failed, so the scheduler shows the run as failed.
 * See docs/DEPLOYMENT_WORKFLOW.md for the recommended schedule.
 */
async function main(): Promise<void> {
  const names = process.argv.slice(2);
  const unknown = names.filter((name) => !isAutomationTask(name));
  if (!names.length || unknown.length) {
    console.error(JSON.stringify({
      event: 'SCHEDULED_TASKS_USAGE',
      error: names.length ? `Unknown task: ${unknown.join(', ')}` : 'Name at least one task.',
      tasks: AUTOMATION_TASKS,
    }));
    process.exitCode = 2;
    return;
  }

  for (const taskName of names) {
    if (!isAutomationTask(taskName)) continue;
    const startedAt = Date.now();
    const outcomes = await runScheduledTask(taskName);
    const failed = outcomes.filter((item) => item.outcome === 'failed');
    console.log(JSON.stringify({
      event: failed.length ? 'SCHEDULED_TASK_FAILED' : 'SCHEDULED_TASK_COMPLETE',
      taskName,
      ms: Date.now() - startedAt,
      ran: outcomes.filter((item) => item.outcome === 'ran').length,
      skipped: outcomes.filter((item) => item.outcome === 'skipped').length,
      failed: failed.length,
      outcomes,
    }));
    if (failed.length) process.exitCode = 1;
  }
}

main()
  .catch((error: unknown) => {
    console.error(JSON.stringify({
      event: 'SCHEDULED_TASKS_CRASHED',
      error: error instanceof Error ? error.message : 'Unknown error',
    }));
    process.exitCode = 1;
  })
  .finally(async () => {
    await prisma.$disconnect();
  });
