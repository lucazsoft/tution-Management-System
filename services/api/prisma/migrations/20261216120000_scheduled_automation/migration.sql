-- Scheduled automation (scripts/run-scheduled-tasks): runs started by the
-- scheduler have no user, and a Tenant Admin can pause scheduled runs.
ALTER TABLE "AutomationRun" ALTER COLUMN "startedById" DROP NOT NULL;

ALTER TABLE "Tenant" ADD COLUMN "automationPausedAt" TIMESTAMP(3);
ALTER TABLE "Tenant" ADD COLUMN "automationPausedById" TEXT;
