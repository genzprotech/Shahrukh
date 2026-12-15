# MEMCO Microsoft Outlook delegated email

The ERP uses Microsoft OAuth 2.0 Authorization Code Flow with PKCE and delegated `Mail.Send`. It does not use application permissions or client-credentials flow.

## Microsoft Entra configuration

In app registration `25210be3-7c29-4a84-843d-06453b4949e4`:

1. Under **Authentication**, add a **Web** redirect URI: `https://erp.memcoin.com/api/auth/microsoft/callback`.
2. Under **API permissions**, keep delegated `User.Read`, `Mail.Send`, and `Mail.ReadWrite` for the authorized MEMCO workspace's draft/upload-session large-attachment flow. `offline_access` is requested during authorization. Remove application-level `Mail.Send` if it was added earlier. This repository does not change Azure permissions.
3. Under **Certificates & secrets**, create a client secret. Copy its value directly into DigitalOcean as an encrypted environment variable; never save it in Flutter, Firestore client documents, or Git.
4. Supported account type must be **Accounts in this organizational directory only**.

## DigitalOcean encrypted environment variables

Copy the public values from `.env.example` and configure these sensitive values as encrypted secrets:

- `MICROSOFT_CLIENT_SECRET`: Entra client-secret value.
- `MICROSOFT_TOKEN_ENCRYPTION_KEY`: base64 encoding of 32 cryptographically random bytes.
- `FIREBASE_SERVICE_ACCOUNT_JSON`: single-line Firebase Admin service-account JSON, unless the runtime already provides Application Default Credentials.
- `MEMCO_COMPANY_ID`: the production MEMCO Firestore company document ID.

Keep `MICROSOFT_EMAIL_ALLOW_EXTERNAL=false` for initial deployment. Do not expose any of these backend variables through Flutter `--dart-define` or client-visible DigitalOcean build variables.

## Controlled activation

1. Deploy the backend with external email disabled.
2. Sign in to QUIK ERP, open Email Configuration → General Settings, and select **Connect Microsoft Outlook**.
3. Sign in only as `memcosarfaraz@memcoin.com` and accept delegated access.
4. Select **Test Configuration**. This sends one email to `MICROSOFT_INTERNAL_TEST_RECIPIENT` and records the transaction.
5. Confirm the message arrived and the sender, PDF behavior, and transaction log are correct.
6. Only then change `MICROSOFT_EMAIL_ALLOW_EXTERNAL=true` and redeploy. The backend also verifies that a successful internal test was recorded before accepting an external recipient.

If Microsoft revokes or expires the refresh token, the status changes to reconnect-required and sending is blocked until Outlook is connected again.

## Local development

1. In Entra Authentication, add the Web redirect URI `http://localhost:5000/api/auth/microsoft/callback`. Keep the production URI as a separate entry.
2. Copy `.env.local.example` to `.env.local` and fill the secret values locally. The local file is ignored by Git.
3. Run `npm install`, followed by `npm run start:local`.
4. Run Flutter with `flutter run -d chrome --dart-define=ERP_API_BASE_URL=http://localhost:5000`.

Localhost cross-origin requests are accepted only when `APP_ENV=local`. Production continues to accept only `ERP_PUBLIC_ORIGIN`. The backend status response reports missing configuration variable names but never their values.

## Quotation follow-up reminders

Reminders are disabled by default. The authorized `MEMCO_COMPANY_ID` requests
delegated `Mail.ReadWrite` even while reminders are disabled because large
attachments use Outlook drafts and upload sessions. Reconnect Outlook after
consent so the encrypted connection contains the required scope. If an existing
connection lacks it, sending is blocked with a reconnect instruction. When
reminders are enabled, the same permission also lets the backend create the
initial offer as an Outlook draft, retain its immutable message ID, and then send
it. Existing offers sent before activation have no thread reference and are not
enrolled retroactively.

The MEMCO worker uses fixed days 3, 6, 9, 12, 15, 18, 21, 24, 27 and 30 after
the initial send at 10:30 IST. It shifts only a Sunday occurrence to Monday;
Saturdays and bank holidays remain eligible, so the MEMCO worker does not
require `QUOTATION_HOLIDAYS_FROM`, `QUOTATION_HOLIDAYS_THROUGH`, or
`QUOTATION_BANK_HOLIDAYS`. Those variables remain available for any legacy or
non-MEMCO scheduler that still uses the holiday-aware cadence.

A continuously running Node backend checks due reminders every five minutes.
The first offer carries its selected attachments. Follow-ups are text-only
Outlook replies on days 3, 6, 9, 12, 15, 18, 21, 24, 27 and 30 at 10:30 IST.
Only a Sunday occurrence moves to Monday; later cadence dates do not shift. The sequence stops at 30 days or earlier
quotation expiry, after the last reminder, on rejection/cancellation/revision,
after manual stop, or when a linked sales order exists, including a draft order.
Structured expiry fields and plain validity terms such as `30 days` are supported.
Sales must use **Stop automatic reminders** for orders or replies received
outside ERP. Incoming mailbox replies are not monitored.

Job state and the Outlook thread ID are stored in the backend-only
`server_secrets/quotation_reminders/jobs` collection, separate from the legacy
SMTP queue. There are no stored attachment bytes in reminder jobs. If Outlook
acceptance is uncertain or a process dies after claiming a job, review the
original Outlook thread and the `needs_review` or `sending` job before taking
action. The worker does not retry that send automatically. Review any old SMTP
reminder jobs for the MEMCO workspace before activation.

### MEMCO follow-up activation checklist

Keep `QUOTATION_REMINDERS_ENABLED=false` until approval. After approval, configure
the production Node backend with `QUOTATION_REMINDERS_ENABLED=true` and the exact
`MEMCO_COMPANY_ID`, then restart that backend. Do not enable the legacy Firebase
SMTP scheduler for MEMCO. Verify that a newly sent quotation response contains
`remindersScheduled: true`, a pending job exists under
`server_secrets/quotation_reminders/jobs`, and its `nextAt` is the next 10:30 IST
cadence date. Historical quotations are not enrolled automatically; review and
approve any migration separately before creating jobs.
