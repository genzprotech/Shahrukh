require("dotenv").config({path: process.env.ENV_FILE || (process.env.APP_ENV === "local" ? ".env.local" : ".env")});

const express = require("express");
const path = require("path");
const admin = require("firebase-admin");
const {validateMailPayload} = require("./backend/email_payload");
const {MicrosoftGraphService} = require("./backend/microsoft_graph");
const {OutlookFollowups} = require("./backend/outlook_followups");
const {QuotationReminders, holidayCalendar, cutoffFor, nextSlot} = require("./backend/quotation_reminders");

function initializeFirebase() {
  if (admin.apps.length) return admin.app();
  const rawCredential = process.env.FIREBASE_SERVICE_ACCOUNT_JSON;
  let credential;
  let credentialProjectId = "";
  if (rawCredential) {
    let serviceAccount;
    try {
      serviceAccount = JSON.parse(rawCredential);
    } catch (error) {
      throw new Error(`FIREBASE_SERVICE_ACCOUNT_JSON is not valid JSON: ${error.message}`);
    }
    credentialProjectId = stringValue(serviceAccount.project_id);
    credential = admin.credential.cert(serviceAccount);
  } else if (process.env.APP_ENV === "local" && process.env.FIRESTORE_EMULATOR_HOST) {
    credential = null;
  } else {
    credential = admin.credential.applicationDefault();
  }
  const configuredProjectId = stringValue(process.env.FIREBASE_PROJECT_ID);
  if (configuredProjectId && credentialProjectId && configuredProjectId !== credentialProjectId) {
    throw new Error(`Firebase project mismatch: FIREBASE_PROJECT_ID=${configuredProjectId}, service-account project_id=${credentialProjectId}`);
  }
  const options = {...(credential ? {credential} : {}), ...(configuredProjectId ? {projectId: configuredProjectId} : {})};
  const app = admin.initializeApp(options);
  console.info("Firebase Admin initialized", {
    projectId: app.options.projectId || credentialProjectId || "application-default",
    credentialSource: rawCredential ? "FIREBASE_SERVICE_ACCOUNT_JSON" : "application-default",
  });
  return app;
}

function assertLocalIsolation() {
  if (process.env.APP_ENV !== "local") return;
  if (stringValue(process.env.FIREBASE_SERVICE_ACCOUNT_JSON)) {
    throw new Error("Local mode refuses FIREBASE_SERVICE_ACCOUNT_JSON; use Firebase emulators without production credentials");
  }
  const missing = ["FIRESTORE_EMULATOR_HOST", "FIREBASE_AUTH_EMULATOR_HOST"]
    .filter((name) => !stringValue(process.env[name]));
  if (missing.length) {
    throw new Error(`Local mode requires Firebase emulators: ${missing.join(", ")}`);
  }
  if (process.env.MICROSOFT_EMAIL_ALLOW_EXTERNAL === "true") {
    throw new Error("Local mode cannot enable external customer email delivery");
  }
  if (["QUOTATION_REMINDERS_ENABLED", "PROFORMA_REMINDERS_ENABLED", "CUSTOMER_GREETING_EMAILS_ENABLED"].some((key) => process.env[key] === "true")) {
    throw new Error("Local mode cannot enable customer reminders");
  }
}

assertLocalIsolation();
initializeFirebase();
const db = admin.firestore();
const graph = new MicrosoftGraphService({db});
const proformaEnabled = process.env.PROFORMA_REMINDERS_ENABLED === "true";
const greetingEnabled = process.env.CUSTOMER_GREETING_EMAILS_ENABLED === "true";
const followups = proformaEnabled || greetingEnabled ? new OutlookFollowups({
  db, graph, companyId: graph.memcoCompanyId, proformaEnabled, greetingEnabled,
}) : null;
if (greetingEnabled && !graph.reminderCompanyId) throw new Error("Customer greetings require Outlook quotation reminders.");
function createReminderWorker() {
  if (process.env.QUOTATION_REMINDERS_ENABLED !== "true") return null;
  if (!graph.reminderCompanyId) throw new Error("Set MEMCO_COMPANY_ID before enabling quotation reminders.");
  return new QuotationReminders({db, graph, companyId: graph.reminderCompanyId, calendar: holidayCalendar(process.env), onCompleted: greetingEnabled ? (job) => followups.scheduleGreetings(job) : undefined});
}
const reminders = createReminderWorker();
const app = express();

app.disable("x-powered-by");
app.use((req, res, next) => {
  const origin = req.get("origin");
  const isLocal = process.env.APP_ENV === "local";
  const configuredOrigin = stringValue(process.env.ERP_PUBLIC_ORIGIN) || "https://erp.memcoin.com";
  const localOrigin = isLocal && /^https?:\/\/(localhost|127\.0\.0\.1)(:\d+)?$/.test(origin || "");
  if (origin && (origin === configuredOrigin || localOrigin)) {
    res.set("Access-Control-Allow-Origin", origin);
    res.set("Vary", "Origin");
    res.set("Access-Control-Allow-Headers", "Authorization, Content-Type");
    res.set("Access-Control-Allow-Methods", "GET, POST, OPTIONS");
  }
  if (req.method === "OPTIONS") return res.sendStatus(204);
  next();
});
// Base64 expands binary data by roughly 4/3. 25 MiB of attachments plus the
// message envelope therefore needs a request limit above 33 MiB.
app.use(express.json({limit: "40mb"}));

function asyncRoute(handler) {
  return (req, res, next) => Promise.resolve(handler(req, res, next)).catch(next);
}

async function authenticate(req, res, next) {
  const header = req.get("authorization") || "";
  if (!header.startsWith("Bearer ")) return res.status(401).json({error: "Firebase authentication is required"});
  try {
    const token = header.slice(7).trim();
    if (!token) return res.status(401).json({error: "Firebase authentication is required", code: "FIREBASE_AUTH_MISSING"});
    req.erpUser = await admin.auth().verifyIdToken(token, true);
    next();
  } catch (error) {
    console.error("Firebase token verification failed", {
      code: error.code || "FIREBASE_AUTH_FAILED",
      message: error.message,
      projectId: admin.app().options.projectId || "unknown",
    });
    const revoked = error.code === "auth/id-token-revoked";
    res.status(401).json({
      error: revoked ? "Firebase session has been revoked. Sign in again." : "Firebase authentication token is invalid or expired",
      code: revoked ? "FIREBASE_AUTH_REVOKED" : "FIREBASE_AUTH_INVALID",
    });
  }
}

function stringValue(value) {
  return typeof value === "string" ? value.trim() : "";
}

async function assertMemcoAccess(uid, companyId) {
  if (!companyId) throw Object.assign(new Error("Company is required"), {status: 400});
  const [user, company] = await Promise.all([db.collection("users").doc(uid).get(), db.collection("companies").doc(companyId).get()]);
  if (!user.exists || !company.exists) throw Object.assign(new Error("MEMCO workspace access was not found"), {status: 403});
  const userData = user.data() || {};
  const memberships = userData.memberships && typeof userData.memberships === "object" ? Object.keys(userData.memberships) : [];
  const companyIds = Array.isArray(userData.companyIds) ? userData.companyIds.map(String) : [];
  const hasAccess = stringValue(userData.companyId) === companyId || stringValue(userData.activeCompanyId) === companyId || companyIds.includes(companyId) || memberships.includes(companyId);
  const configuredCompanyId = stringValue(process.env.MEMCO_COMPANY_ID);
  const isPlatformAdmin = userData.isPlatformAdmin === true;
  if ((!hasAccess && !isPlatformAdmin) || (configuredCompanyId && configuredCompanyId !== companyId)) {
    throw Object.assign(new Error("This Microsoft connection is restricted to the MEMCO workspace"), {status: 403});
  }
}

function callbackPage(success, message) {
  const safeMessage = String(message).replace(/[&<>"']/g, (value) => ({"&": "&amp;", "<": "&lt;", ">": "&gt;", "\"": "&quot;", "'": "&#39;"}[value]));
  return `<!doctype html><html><head><meta charset="utf-8"><title>Microsoft Outlook</title></head><body style="font-family:Arial;padding:32px"><h2>${success ? "Microsoft Outlook connected" : "Connection failed"}</h2><p>${safeMessage}</p><script>if(window.opener){window.opener.postMessage({type:"microsoft-oauth",success:${success}},window.location.origin)};setTimeout(()=>window.close(),1500);</script></body></html>`;
}

app.post("/api/auth/microsoft/start", authenticate, asyncRoute(async (req, res) => {
  const companyId = stringValue(req.body.companyId);
  await assertMemcoAccess(req.erpUser.uid, companyId);
  res.json(await graph.createAuthorization({uid: req.erpUser.uid, companyId}));
}));

app.get("/api/auth/microsoft/callback", asyncRoute(async (req, res) => {
  if (req.query.error) return res.status(400).send(callbackPage(false, stringValue(req.query.error_description) || "Microsoft authorization was cancelled"));
  try {
    const result = await graph.exchangeCallback({code: stringValue(req.query.code), state: stringValue(req.query.state)});
    res.send(callbackPage(true, `${result.mailbox} is ready to send quotation emails.`));
  } catch (error) {
    console.error("Microsoft OAuth callback failed", {message: error.message});
    res.status(400).send(callbackPage(false, error.message));
  }
}));

app.get("/api/auth/microsoft/status", authenticate, asyncRoute(async (req, res) => {
  const companyId = stringValue(req.query.companyId);
  await assertMemcoAccess(req.erpUser.uid, companyId);
  res.json(await graph.status(companyId));
}));

app.post("/api/auth/microsoft/disconnect", authenticate, asyncRoute(async (req, res) => {
  const companyId = stringValue(req.body.companyId);
  await assertMemcoAccess(req.erpUser.uid, companyId);
  await graph.connectionRef(companyId).delete();
  res.json({ok: true});
}));

async function sendAndLog({companyId, quotationId, proformaId, uid, mail, kind, internalOnly, trackThread}) {
  const logRef = db.collection("companies").doc(companyId).collection("email_transactions").doc();
  await logRef.set({kind, quotationId: quotationId || null, ...(proformaId ? {proformaId} : {}), sender: graph.sender, recipient: mail.to, cc: mail.cc, bcc: mail.bcc, subject: mail.subject, attachmentNames: mail.attachments.map((item) => item.filename), status: "sending", requestedBy: uid, attemptedAt: admin.firestore.FieldValue.serverTimestamp()});
  try {
    const messageId = await graph.sendMail(companyId, mail, {internalOnly, trackThread});
    await logRef.set({status: "sent", sentAt: admin.firestore.FieldValue.serverTimestamp()}, {merge: true});
    return {transactionId: logRef.id, messageId};
  } catch (error) {
    await logRef.set({status: "failed", errorCode: error.code || "SEND_FAILED", error: error.message, failedAt: admin.firestore.FieldValue.serverTimestamp()}, {merge: true});
    throw error;
  }
}

app.post("/api/email/microsoft/test", authenticate, asyncRoute(async (req, res) => {
  const companyId = stringValue(req.body.companyId);
  await assertMemcoAccess(req.erpUser.uid, companyId);
  const mail = {to: graph.internalTestRecipient, cc: "", bcc: "", subject: "QUIK ERP Microsoft Outlook connection test", body: "The delegated Microsoft Outlook connection is ready for MEMCO quotation emails.", attachments: []};
  const {transactionId} = await sendAndLog({companyId, uid: req.erpUser.uid, mail, kind: "internal_test", internalOnly: true});
  await graph.connectionRef(companyId).set({internalTestPassedAt: new Date(), internalTestRecipient: graph.internalTestRecipient}, {merge: true});
  res.json({ok: true, transactionId, recipient: graph.internalTestRecipient});
}));

app.post("/api/email/quotation", authenticate, asyncRoute(async (req, res) => {
  const companyId = stringValue(req.body.companyId);
  const quotationId = stringValue(req.body.quotationId);
  await assertMemcoAccess(req.erpUser.uid, companyId);
  if (!quotationId) throw Object.assign(new Error("Quotation is required"), {status: 400});
  const quotation = await db.collection("companies").doc(companyId).collection("quotations").doc(quotationId).get();
  if (!quotation.exists) throw Object.assign(new Error("Quotation was not found"), {status: 404});
  const mail = validateMailPayload(req.body);
  const reminderWorker = reminders?.companyId === companyId ? reminders : null;
  const sentAt = Date.now();
  if (reminderWorker) {
    nextSlot({sentAt, cutoff: cutoffFor(quotation.data(), sentAt), calendar: reminderWorker.calendar});
  }
  const {transactionId, messageId} = await sendAndLog({
    companyId, quotationId, uid: req.erpUser.uid, mail, kind: "quotation", trackThread: Boolean(reminderWorker),
  });
  let remindersScheduled = false;
  let reminderWarning;
  try {
    await quotation.ref.update({emailStatus: "delivered", emailedAt: new Date(sentAt)});
    if (reminderWorker && messageId) {
      remindersScheduled = await reminderWorker.schedule({quotation, messageId, to: mail.to, sentAt});
    }
  } catch (error) {
    console.error("Quotation email accepted but follow-up setup failed", {transactionId, code: error.code || "follow_up_setup_failed"});
    reminderWarning = "Offer sent. Follow-up setup failed. Review the quotation before retrying.";
  }
  res.json({ok: true, transactionId, remindersScheduled, reminderWarning});
}));

app.post("/api/email/proforma", authenticate, asyncRoute(async (req, res) => {
  const companyId = stringValue(req.body.companyId);
  const proformaId = stringValue(req.body.proformaId);
  await assertMemcoAccess(req.erpUser.uid, companyId);
  if (!proformaId) throw Object.assign(new Error("Proforma invoice is required"), {status: 400});
  const proforma = await db.collection("companies").doc(companyId).collection("proforma_invoices").doc(proformaId).get();
  if (!proforma.exists || proforma.data().isDeleted === true) {
    throw Object.assign(new Error("Proforma invoice was not found"), {status: 404});
  }
  const mail = validateMailPayload(req.body);
  const sentAt = Date.now();
  const {transactionId} = await sendAndLog({companyId, proformaId, uid: req.erpUser.uid, mail, kind: "proforma"});
  let remindersScheduled = false;
  let reminderWarning;
  const outlookRemindersManaged = Boolean(proformaEnabled && followups?.companyId === companyId);
  try {
    await proforma.ref.update({emailStatus: "delivered", emailedAt: new Date(sentAt)});
  } catch (error) {
    // The email is already out, so do not report a failed send.
    console.error("Proforma email accepted but status update failed", {transactionId, code: error.code || "status_update_failed"});
  }
  if (outlookRemindersManaged) {
    try {
      remindersScheduled = await followups.scheduleProforma({proforma, mail, sentAt});
    } catch (error) {
      console.error("Proforma email accepted but Outlook reminder setup failed", {transactionId, code: error.code || "follow_up_setup_failed"});
      reminderWarning = "Proforma sent. Outlook reminder setup failed. Review before retrying.";
    }
  }
  res.json({ok: true, transactionId, outlookRemindersManaged, remindersScheduled, reminderWarning});
}));

// Manual proforma reminders must be linked to a real invoice in MEMCO.
app.post("/api/email/outlook-reminders/proforma", authenticate, asyncRoute(async (req, res) => {
  const companyId = stringValue(req.body.companyId);
  if (!proformaEnabled || companyId !== followups?.companyId) return res.json({managed: false});
  await assertMemcoAccess(req.erpUser.uid, companyId);
  const number = stringValue(req.body.proformaNumber);
  if (!number) throw Object.assign(new Error("Select a proforma invoice."), {status: 400});
  const matches = await followups.company.collection("proforma_invoices")
    .where("proformaNumber", "==", number).limit(2).get();
  if (matches.size !== 1) throw Object.assign(new Error("Select a unique proforma invoice."), {status: 400});
  const mail = validateMailPayload({...req.body, attachments: []});
  await graph.assertSendAllowed(companyId, mail);
  const intervalDays = Number(req.body.intervalDays);
  const nextAt = Number(req.body.scheduledAt);
  const scheduled = await followups.scheduleProforma({
    proforma: matches.docs[0], mail, intervalDays, nextAt, manual: true,
  });
  if (!scheduled) throw Object.assign(new Error("Proforma is closed or an Outlook reminder already exists. Review Reminder Management."), {status: 409});
  res.json({managed: true, scheduled: true});
}));

app.post("/api/email/outlook-reminders/control", authenticate, asyncRoute(async (req, res) => {
  const companyId = stringValue(req.body.companyId);
  await assertMemcoAccess(req.erpUser.uid, companyId);
  if (!followups || followups.companyId !== companyId) throw Object.assign(new Error("Outlook follow-ups are disabled."), {status: 409});
  await followups.control(stringValue(req.body.id), stringValue(req.body.action), req.body.scheduledAt);
  res.json({ok: true});
}));

app.use("/api", (req, res) => res.status(404).json({error: "API route not found", code: "NOT_FOUND"}));

app.use(express.static(path.join(__dirname, "build/web")));
app.use((req, res) => res.sendFile(path.join(__dirname, "build/web", "index.html")));

app.use((error, req, res, next) => {
  console.error("API request failed", {path: req.path, message: error.message, code: error.code});
  if (res.headersSent) return next(error);
  const statusByCode = {
    EMAIL_NOT_CONFIGURED: 503,
    RECONNECT_REQUIRED: 409,
    EXTERNAL_EMAIL_DISABLED: 403,
    INTERNAL_TEST_REQUIRED: 403,
    LOCAL_EMAIL_DISABLED: 403,
    LOCAL_EMAIL_RECIPIENT_NOT_ALLOWED: 403,
    MAIL_READWRITE_REQUIRED: 409,
  };
  if (error.type === "entity.too.large" || error.status === 413) {
    return res.status(413).json({
      error: "Attachment payload is too large. Keep each file at 20 MB or less and total attachments at 25 MB or less.",
      code: "PAYLOAD_TOO_LARGE",
    });
  }
  const status = error.status || statusByCode[error.code] || 500;
  res.status(status).json({error: error.message, code: error.code || "REQUEST_FAILED"});
});

const PORT = process.env.PORT || 5000;
if (require.main === module) {
  app.listen(PORT, () => console.log(`Server running on port ${PORT}`));
  if (reminders || followups) {
    let running = false;
    const tick = async () => {
      if (running) return;
      running = true;
      try {
        // Handle the queues independently: a failed quotation scan must not
        // prevent proforma and greeting processing.
        const results = await Promise.allSettled([
          reminders?.runDue(), followups?.runDue(),
        ]);
        for (const result of results) if (result.status === "rejected") throw result.reason;
      } catch (error) {
        console.error("Quotation reminder worker failed", {code: error.code || "worker_failed"});
      } finally {
        running = false;
      }
    };
    void tick();
    setInterval(tick, 5 * 60 * 1000).unref();
  }
}

module.exports = {app, assertMemcoAccess};
