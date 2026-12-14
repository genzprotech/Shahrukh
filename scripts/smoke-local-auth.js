require("dotenv").config({path: process.env.ENV_FILE || ".env.local"});

const admin = require("firebase-admin");

const projectId = "memco-erp-local";
const email = "admin@memco-demo.local";
const password = String(process.env.LOCAL_ADMIN_PASSWORD || "");
if (process.env.APP_ENV !== "local" || process.env.GCLOUD_PROJECT !== projectId ||
    !process.env.FIRESTORE_EMULATOR_HOST || !process.env.FIREBASE_AUTH_EMULATOR_HOST ||
    process.env.FIREBASE_SERVICE_ACCOUNT_JSON || password.length < 12) {
  throw new Error("Refusing to run: configure the local Auth/Firestore emulators and LOCAL_ADMIN_PASSWORD.");
}

admin.initializeApp({projectId});
const auth = admin.auth();
const db = admin.firestore();

async function main() {
  const user = await auth.getUserByEmail(email);
  const accountsResponse = await fetch("http://127.0.0.1:9099/emulator/v1/projects/memco-erp-local/accounts");
  const accounts = await accountsResponse.json();
  const listedUsers = Array.isArray(accounts.users) ? accounts.users : [];
  const accountListDiagnostic = {
    httpStatus: accountsResponse.status,
    topLevelKeys: Object.keys(accounts).sort(),
    usersArray: Array.isArray(accounts.users),
    userCount: listedUsers.length,
    matchedUid: listedUsers.some((item) => item.localId === user.uid),
  };
  const profile = await db.collection("users").doc(user.uid).get();
  if (!profile.exists) throw new Error("Seeded administrator profile is missing");
  const data = profile.data() || {};
  if (data.companyId !== "memco-demo" || data.isActive !== true ||
      !Array.isArray(data.companyIds) || !data.companyIds.includes("memco-demo") ||
      !data.memberships || data.memberships["memco-demo"] !== "admin") {
    throw new Error("Seeded administrator workspace membership or permissions are incomplete");
  }

  const response = await fetch("http://127.0.0.1:9099/identitytoolkit.googleapis.com/v1/accounts:signInWithPassword?key=local-emulator-api-key", {
    method: "POST",
    headers: {"Content-Type": "application/json"},
    body: JSON.stringify({email, password, returnSecureToken: true}),
  });
  const result = await response.json();
  if (!response.ok || result.localId !== user.uid || !result.idToken) {
    throw new Error(`Auth emulator sign-in failed (${response.status})`);
  }
  console.log(JSON.stringify({projectId, authenticated: true, uidMatchesSeed: true, companyId: data.companyId, accountListDiagnostic}));
}

main().catch((error) => { console.error(error.message); process.exitCode = 1; });
