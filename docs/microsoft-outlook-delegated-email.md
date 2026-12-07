# MEMCO Microsoft Outlook delegated email

The ERP uses Microsoft OAuth 2.0 Authorization Code Flow with PKCE and delegated `Mail.Send`. It does not use application permissions or client-credentials flow.

## Microsoft Entra configuration

In app registration `25210be3-7c29-4a84-843d-06453b4949e4`:

1. Under **Authentication**, add a **Web** redirect URI: `https://erp.memcoin.com/api/auth/microsoft/callback`.
2. Under **API permissions**, keep delegated `User.Read` and delegated `Mail.Send`. `offline_access` is requested during authorization. Remove application-level `Mail.Send` if it was added earlier.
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
