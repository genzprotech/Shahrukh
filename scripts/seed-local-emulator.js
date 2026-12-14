require("dotenv").config({path: process.env.ENV_FILE || ".env.local"});

const admin = require("firebase-admin");

const projectId = "memco-erp-local";
const password = String(process.env.LOCAL_ADMIN_PASSWORD || "");
if (process.env.APP_ENV !== "local" || process.env.GCLOUD_PROJECT !== projectId ||
    !process.env.FIRESTORE_EMULATOR_HOST || !process.env.FIREBASE_AUTH_EMULATOR_HOST ||
    process.env.FIREBASE_SERVICE_ACCOUNT_JSON || password.length < 12) {
  throw new Error("Refusing to seed: configure local emulators, GCLOUD_PROJECT=memco-erp-local, and LOCAL_ADMIN_PASSWORD (12+ characters).");
}

admin.initializeApp({projectId});
const auth = admin.auth();
const db = admin.firestore();

async function main() {
  const email = "admin@memco-demo.local";
  let user;
  try {
    user = await auth.getUserByEmail(email);
    await auth.updateUser(user.uid, {password});
  } catch (error) {
    if (error.code !== "auth/user-not-found") throw error;
    user = await auth.createUser({email, password, displayName: "Local Demo Administrator"});
  }

  const companyRef = db.collection("companies").doc("memco-demo");
  await companyRef.set({companyId: "memco-demo", name: "MEMCO Local Demo", isMemcoWorkspace: true, workspaceType: "memco", isActive: true}, {merge: true});
  await db.collection("users").doc(user.uid).set({uid: user.uid, email, fullName: "Local Demo Administrator", role: "admin", isPlatformAdmin: true, isActive: true, companyId: "memco-demo", companyIds: ["memco-demo"], memberships: {"memco-demo": "admin"}}, {merge: true});
  await companyRef.collection("customers").doc("customer-demo").set({customerId: "customer-demo", name: "Local Demo Customer", email: "customer@example.test", isActive: true}, {merge: true});
  await companyRef.collection("quotations").doc("quotation-demo").set({quotationId: "quotation-demo", quoteNumber: "LOCAL-0001", clientName: "Local Demo Customer", contactEmail: "customer@example.test", customerId: "customer-demo", items: [], remindersStopped: true, reminderStopReason: "local_emulator", emailStatus: "not_sent"}, {merge: true});
  console.log(JSON.stringify({projectId, user: email, companyId: "memco-demo", quotationId: "quotation-demo"}));
}

main().catch((error) => { console.error(error.message); process.exitCode = 1; });
