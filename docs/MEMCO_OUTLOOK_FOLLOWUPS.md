# MEMCO Outlook follow-ups

The Node worker sends MEMCO-only proforma follow-ups using the already connected
Microsoft Graph mailbox. Automatic proforma follow-ups run every two days
(default; Sunday moves to Monday in IST) when the invoice remains open.
Manual proforma reminders must link a real invoice, and support day-based
intervals. A completed, successfully sent Outlook quotation reminder sequence
enrolls each To recipient in a greeting every 30 days (Sunday moves to Monday).
The first greeting is 30 days after the final scheduled quotation reply, not
30 days after the original quotation. No historical customers are backfilled.
Stopped/converted quotations do not enroll recipients; cancelling a greeting
prevents future quotation sequences from restarting it.

## Deployment checklist

- Keep both new worker flags off until all deployment checks are complete.
- Verify the deployed Firestore rules deny client reads and writes under
  `server_secrets`. Private jobs live there; public queue entries are display
  mirrors and have an `outlook_` status prefix, never Gmail's pending status.
- Confirm the real MEMCO company ID and the existing Graph mailbox connection.
- Read-only inventory of all pending shared Gmail jobs. Do not migrate or send
  any outstanding reminder, pending legacy proforma, or greeting automatically.
- Patch the **currently deployed** Firebase `processQuotationEmails` scheduler
  with the scope guard in this branch and verify that unrelated workspaces'
  behavior is unchanged. Set `MEMCO_OUTLOOK_FOLLOWUPS_COMPANY_ID` to the exact
  MEMCO company ID in the Functions runtime environment. Only deploy
  `processQuotationEmails`, not all Firebase functions. A stale client writing
  a MEMCO legacy proforma/greeting job must not cause a Gmail send. Do not
  deploy a newer shared scheduler blindly if it would change other tenants.
- Keep the original DigitalOcean settings including the configured holiday
  calendar and `QUOTATION_REMINDERS_ENABLED=true`. Build Flutter with the
  additional flag `--dart-define=MEMCO_COMPANY_ID=<configured MEMCO company ID>`,
  along with any existing production build flags. This is a document ID, not
  a credential. Do not embed any secrets in the web build.
- Run the complete backend and Flutter tests, production Functions lint/build,
  and dependency audits before switching the release.
- After the shared Gmail exclusion is confirmed and the new build is ready,
  set `PROFORMA_REMINDERS_ENABLED=true` and
  `CUSTOMER_GREETING_EMAILS_ENABLED=true` in the MEMCO systemd environment.
  Restart only the MEMCO service using the established release/rollback workflow.
- Internal test only: send a proforma to an approved internal address,
  confirm a single Outlook pending row in Reminder Management, and pause or
  cancel it after checking. Check no legacy pending proforma row was created.
  Never trigger a mass send to validate the migration.

## Operational behavior

Delivery jobs are claimed transactionally; unknown Graph delivery results
are marked needs_review (or remain sending if the process dies mid-attempt)
and must not be automatically retried. Review the actual Outlook Sent Items
before deciding to send again. Pausing or cancelling a queued job is supported
in Reminder Management; in-flight messages cannot be recalled. The existing
Gmail outstanding reminder and manually scheduled legacy quotation path are
not migrated by this change. There is no automatic historical enrollment.
