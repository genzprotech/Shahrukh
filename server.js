require("dotenv").config({path: process.env.ENV_FILE || ".env.local"});

const express = require("express");
const path = require("path");
const admin = require("firebase-admin");
const {MicrosoftGraphService} = require("./backend/microsoft_graph");
const {QuotationReminders, holidayCalendar, cutoffFor, nextSlot} = require("./backend/quotation_reminders");

function initializeFirebase() {
  if (admin.apps.length) return admin.app();
  const rawCredential = process.env.FIREBASE_SERVICE_ACCOUNT_JSON;
  const options = rawCredential ? {credential: admin.credential.cert(JSON.parse(rawCredential))} : {credential: admin.credential.applicationDefault()};
  if (process.env.FIREBASE_PROJECT_ID) options.projectId = process.env.FIREBASE_PROJECT_ID;
  return admin.initializeApp(options);
}

initializeFirebase();
const db = admin.firestore();
const graph = new MicrosoftGraphService({db});
function createReminderWorker() {
  if (process.env.QUOTATION_REMINDERS_ENABLED !== "true") return null;
  if (!graph.reminderCompanyId) throw new Error("Set MEMCO_COMPANY_ID before enabling quotation reminders.");
  return new QuotationReminders({db, graph, companyId: graph.reminderCompanyId, calendar: holidayCalendar(process.env)});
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
app.use(express.json({limit: "12mb"}));

function asyncRoute(handler) {
  return (req, res, next) => Promise.resolve(handler(req, res, next)).catch(next);
}

async function authenticate(req, res, next) {
  const header = req.get("authorization") || "";
  if (!header.startsWith("Bearer ")) return res.status(401).json({error: "Firebase authentication is required"});
  try {
    req.erpUser = await admin.auth().verifyIdToken(header.slice(7), true);
    next();
  } catch (_) {
    res.status(401).json({error: "Firebase session is invalid or expired"});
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

function validateMailPayload(body) {
  const attachments = Array.isArray(body.attachments) ? body.attachments : [];
  const totalBytes = attachments.reduce((sum, item) => sum + Math.floor(stringValue(item.contentBase64).length * 0.75), 0);
  if (attachments.length > 10 || totalBytes > 8 * 1024 * 1024) throw Object.assign(new Error("Attachments must be 10 files or less and under 8 MB total"), {status: 400});
  const mail = {to: stringValue(body.to), cc: stringValue(body.cc), bcc: stringValue(body.bcc), subject: stringValue(body.subject), body: stringValue(body.body), attachments: attachments.map((item) => ({filename: stringValue(item.filename) || "attachment", contentBase64: stringValue(item.contentBase64)}))};
  if (!mail.to || !mail.subject || !mail.body) throw Object.assign(new Error("Recipient, subject and message are required"), {status: 400});
  return mail;
}

async function sendAndLog({companyId, quotationId, uid, mail, kind, internalOnly, trackThread}) {
  const logRef = db.collection("companies").doc(companyId).collection("email_transactions").doc();
  await logRef.set({kind, quotationId: quotationId || null, sender: graph.sender, recipient: mail.to, cc: mail.cc, bcc: mail.bcc, subject: mail.subject, attachmentNames: mail.attachments.map((item) => item.filename), status: "sending", requestedBy: uid, attemptedAt: admin.firestore.FieldValue.serverTimestamp()});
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
  };
  const status = error.status || statusByCode[error.code] || 500;
  res.status(status).json({error: error.message, code: error.code || "REQUEST_FAILED"});
});

const PORT = process.env.PORT || 5000;
if (require.main === module) {
  app.listen(PORT, () => console.log(`Server running on port ${PORT}`));
  if (reminders) {
    let running = false;
    const tick = async () => {
      if (running) return;
      running = true;
      try {
        await reminders.runDue();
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
