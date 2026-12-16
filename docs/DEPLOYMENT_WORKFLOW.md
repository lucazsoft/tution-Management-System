# Staging-first delivery workflow

## Environments

| Environment | Git branch | Web | API |
| --- | --- | --- | --- |
| Staging | `staging` | `https://staging.sanskardipshikshalaya.com.np` | `https://api.staging.sanskardipshikshalaya.com.np` |
| Production | `main` | `https://tms.sanskardipshikshalaya.com.np` | `https://api.tms.sanskardipshikshalaya.com.np` |

Coolify must use two separate applications. Each application must have its own
PostgreSQL volume, credentials, Better Auth secret, webhook secret, domains,
and backups. Neither environment publishes PostgreSQL to the VPS host.

## Team workflow

1. Branch from the latest `staging` using `feature/<short-name>` or
   `fix/<short-name>`.
2. Make a focused change and run the relevant local checks.
3. Open a pull request into `staging`. Never open routine feature pull requests
   directly into `main`.
4. Merge only after CI and review pass. Coolify then deploys `staging`.
5. Verify the staging web application, `/api/health`, authentication, and the
   affected role/tenant/branch workflow.
6. Open one reviewed promotion pull request from `staging` into `main`.
7. Merge after approval. Coolify then deploys production from `main`.
8. Verify production health and the critical login/logout flow. Roll back in
   Coolify if validation fails; investigate on a fix branch and repeat staging.

Do not force-push, commit directly, or enable automatic deletion on `main` or
`staging`. Do not test migrations for the first time against production.

## Required GitHub branch protection

Configure rulesets for both `staging` and `main`:

- Require pull requests and at least one approval.
- Require the `Build, lint, schema, and authorization checks` status check.
- Require branches to be current before merging.
- Dismiss stale approvals after new commits.
- Block force pushes and branch deletion.
- Require conversation resolution.
- Restrict direct pushes to repository administrators responsible for recovery.

For `main`, allow pull requests only from `staging` as a team convention and
verify the source branch during review. GitHub rulesets should enforce this with
the repository's available plan/features when possible.

## Coolify configuration

- Enable deployment webhooks for `staging` and `main` only after branch
  protection is active.
- Route each web service to container port `80` and each API service to `3001`.
- Keep `SMS_PROVIDER=DISABLED` until Aakash SMS is provisioned. For live SMS,
  use `SMS_PROVIDER=AAKASH` with `AAKASH_SMS_AUTH_TOKEN`.
- Keep `PLATFORM_ADMIN_ENABLED=false` in both hosted environments after onboarding. The one-time production bootstrap requires both `PLATFORM_ADMIN_ENABLED=true` and `PLATFORM_ADMIN_PRODUCTION_ACK=INITIAL_TENANT_BOOTSTRAP`; clear both immediately after verifying the Tenant Admin login.
- Take a verified database backup before migrations and production promotion.
- Configure the connectIPS reconciliation schedule only after UAT is enabled.

Local development still receives host ports through `compose.override.yml`.
Coolify explicitly deploys `compose.yml`, which exposes only internal container
ports and avoids collisions between staging and production.

## Scheduled automation (Coolify Scheduled Tasks)

Reminders and alert checks run from the API container with
`scripts/run-scheduled-tasks`, the same code as the Control Center
**Reminders** buttons. Each run covers every active institution:

- An institution whose Tenant Admin pressed **Pause automatic runs** is skipped.
- Fee reminders keep their 20-hour cooldown, so a wrong schedule cannot text
  parents twice in a day.
- The run is recorded on the Reminders tab as "ran automatically".
- The command prints one JSON line per task. It exits `1` if any institution
  failed, so Coolify shows the run as failed, and `2` for an unknown task name.

In Coolify, open the production application, then **Scheduled Tasks → Add**.
Set the container to `api` and the working directory to the image default
(`/app/services/api`). The containers run on UTC, and these frequencies are
written in UTC. Check the server timezone in Coolify before copying them.

| Name | Command | Frequency (UTC) | Nepal time |
| --- | --- | --- | --- |
| Leave escalation | `node dist/scripts/run-scheduled-tasks.js leave-escalation` | `5 * * * *` | hourly |
| Daily checks | `node dist/scripts/run-scheduled-tasks.js monthly-due-verification contract-expiry-alerts auto-checkout-teachers` | `15 0 * * *` | 06:00 daily |
| Fee reminder SMS | `node dist/scripts/run-scheduled-tasks.js fee-reminder-sms` | `15 4 * * 0` | Sunday 10:00 |

The daily overdue check runs before the weekly SMS, so reminders use current
overdue status. `auto-checkout-teachers` closes the previous Nepal day for
teachers who never checked out. Without it, those days stay open.

Optional, if the institution wants them: `salary-reminder` monthly
(`15 4 25 * *`, the 25th at 10:00 NPT), and `task-escalation` or
`financial-anomaly-alerts` daily. `daily-teacher-sessions` doesn't need a
schedule, because sessions are generated when a teacher opens the app.
`connectips-revalidate` stays off until connectIPS UAT is enabled (see
`scripts/reconcile-connectips`).

Set this up on staging first. Run each command once by hand in the container
terminal and confirm it on the Reminders tab before adding the schedule.
Fee reminders need `SMS_PROVIDER=AAKASH` to reach anyone.
