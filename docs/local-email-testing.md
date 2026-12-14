# Safe local email-integration testing

Local mode is intentionally fail-closed. The Flutter app uses Firebase Auth, Firestore, Storage, and Functions emulators automatically when opened from `localhost` or `127.0.0.1`. All local emulators use the non-production project ID `memco-erp-local`; the production project remains `salman-1ce8f`. The Node backend refuses `APP_ENV=local` unless Auth and Firestore emulator hosts are configured, quotation reminders are disabled, and external recipients are disabled.

The backend stores Microsoft OAuth state and encrypted tokens at `server_secrets/microsoft_oauth`. In local mode this collection is served by the Firestore emulator only. Production tokens remain in the production Firebase project and are never read by local mode.

## One-time setup

```sh
cd "/Users/apple/Desktop/Android Studio Projects/Shahrukh"
cp .env.local.example .env.local
openssl rand -base64 32
```

Put the generated value in `.env.local` as `MICROSOFT_TOKEN_ENCRYPTION_KEY`. Obtain the Microsoft client-secret value from the approved secret manager and put it in `.env.local` as `MICROSOFT_CLIENT_SECRET`. Do not paste either value into source, commit them, print them, or pass them with Flutter `--dart-define`.

For local OAuth, `.env.local` must use the following non-production settings:

```text
APP_ENV=local
GCLOUD_PROJECT=memco-erp-local
FIREBASE_PROJECT_ID=memco-erp-local
MEMCO_COMPANY_ID=memco-demo
MICROSOFT_REDIRECT_URI=http://localhost:5000/api/auth/microsoft/callback
FIRESTORE_EMULATOR_HOST=127.0.0.1:8085
FIREBASE_AUTH_EMULATOR_HOST=127.0.0.1:9099
FIREBASE_STORAGE_EMULATOR_HOST=127.0.0.1:9199
MICROSOFT_EMAIL_ALLOW_EXTERNAL=false
QUOTATION_REMINDERS_ENABLED=false
```

## Run locally

Use separate terminals. The explicit `--project` flag is required; do not rely on the repository's production `.firebaserc` default:

```sh
cd "/Users/apple/Desktop/Android Studio Projects/Shahrukh"
firebase emulators:start --config firebase.local.json --project memco-erp-local --only auth,firestore,storage,functions
```

```sh
cd "/Users/apple/Desktop/Android Studio Projects/Shahrukh"
APP_ENV=local ENV_FILE=.env.local npm start
```

In another terminal, seed only the emulator:

```sh
cd "/Users/apple/Desktop/Android Studio Projects/Shahrukh"
read -r -s "LOCAL_ADMIN_PASSWORD?Enter a local demo password (12+ characters): "
export LOCAL_ADMIN_PASSWORD
npm run seed:local
unset LOCAL_ADMIN_PASSWORD
```

The seed creates `admin@memco-demo.local`, company `memco-demo`, a demo customer, and quotation `quotation-demo`. The password is supplied only through the current shell and is never printed by the seed script.

Verify the actual Auth emulator account, Firebase project namespace, Firestore profile, company membership, permissions, and password sign-in:

```sh
cd "/Users/apple/Desktop/Android Studio Projects/Shahrukh"
read -r -s "LOCAL_ADMIN_PASSWORD?Enter the same local demo password: "
export LOCAL_ADMIN_PASSWORD
APP_ENV=local ENV_FILE=.env.local GCLOUD_PROJECT=memco-erp-local FIRESTORE_EMULATOR_HOST=127.0.0.1:8085 FIREBASE_AUTH_EMULATOR_HOST=127.0.0.1:9099 npm run smoke:local-auth
unset LOCAL_ADMIN_PASSWORD
```

The smoke test reports project ID, authentication success, UID-match status, company ID, and sanitized account-list metadata (HTTP status, top-level keys, array/count, and UID-match flag). The account-list endpoint is diagnostic only; the test fails on Admin lookup, direct password sign-in, UID mismatch, or workspace authorization. It never prints passwords, hashes, tokens, or refresh tokens.

```sh
cd "/Users/apple/Desktop/Android Studio Projects/Shahrukh"
flutter run -d chrome --web-port=8080
```

The browser app must be opened at `http://localhost:8080`. Do not use a production Firebase user for this run; create a test user in the Auth emulator and seed only test workspace data in the Firestore emulator. The local backend will reject external customer recipients and will not start quotation reminders. Email delivery remains disabled until the controlled test settings below are explicitly enabled.

## Controlled manual email test

Local Graph delivery remains disabled unless both variables are explicitly set in the untracked `.env.local` file:

```text
LOCAL_EMAIL_TEST_ENABLED=true
LOCAL_EMAIL_TEST_RECIPIENT=approved-test-mailbox@example.test
```

The configured address must be a mailbox you explicitly approve for this manual test. Every To, Cc, and Bcc address must match it case-insensitively after trimming; any other address is rejected before Microsoft Graph is called. Reminders remain disabled and the local Functions email path remains disabled. Delivery occurs only when you press `Send Email` in the ERP UI.

After changing `.env.local`, restart only the Node backend so it reloads the environment:

```sh
cd "/Users/apple/Desktop/Android Studio Projects/Shahrukh"
APP_ENV=local ENV_FILE=.env.local npm start
```

Leave the emulators running. In the ERP, verify the displayed `From` mailbox, enter the approved address in To (and, if needed, the same address in CC/BCC), attach the quotation PDF and catalogues, and click `Send Email` manually. Do not use a customer address. Set `LOCAL_EMAIL_TEST_ENABLED=false` again and restart the backend when finished.

The quotation popup displays the connected Microsoft mailbox and preserves the generated PDF and catalogue filenames/content in the Graph attachment payload. A Graph rejection is reported as a failure and does not mark the quotation as sent.

Attachments are limited to 10 files, 20 MB per file, and 25 MB combined. Files at or below 3 MB use Microsoft Graph's direct message attachment method; larger files use a Graph draft plus upload session. The message and upload request must still fit the Microsoft 365 tenant's message-size policy. Draft/upload-session sending requires delegated `Mail.ReadWrite` in addition to `Mail.Send`; reconnect Outlook after consent is granted. No Azure permission changes are made by this repository.

The local Storage rules allow authenticated access only below `companies/memco-demo/**`; all other paths are denied. The production `firebase.json` is unchanged; `firebase.local.json` and `storage.local.rules` are used only by the explicit local emulator command.

## Production secret handling

Production secrets must be configured only in the approved backend secret store, with `FIREBASE_PROJECT_ID=salman-1ce8f`. Never add them to `.env.example`, Flutter configuration, Git, browser build variables, logs, or client-side code. No production deployment is implied by these instructions.
