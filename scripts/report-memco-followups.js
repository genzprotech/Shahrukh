require("dotenv").config({path: process.env.ENV_FILE || (process.env.APP_ENV === "local" ? ".env.local" : ".env")});

const admin = require("firebase-admin");
const {cutoffFor, nextMemcoSlot, quoteStopReason, stopReason} = require("../backend/quotation_reminders");

const projectId = String(process.env.FIREBASE_PROJECT_ID || process.env.GCLOUD_PROJECT || "").trim();
const companyId = String(process.env.MEMCO_COMPANY_ID || "").trim();
if (process.env.APP_ENV === "local" && (!process.env.FIRESTORE_EMULATOR_HOST || projectId !== "memco-erp-local")) {
  throw new Error("Local report requires FIRESTORE_EMULATOR_HOST and project memco-erp-local");
}
if (process.env.APP_ENV !== "local" && process.env.REPORT_PRODUCTION_READ_ONLY !== "true") {
  throw new Error("Refusing non-local access without REPORT_PRODUCTION_READ_ONLY=true");
}
if (!companyId) throw new Error("MEMCO_COMPANY_ID is required");

admin.initializeApp({projectId: projectId || undefined});
const db = admin.firestore();

function timestampMillis(value) {
  if (value && typeof value.toMillis === "function") return value.toMillis();
  const parsed = new Date(value || "").getTime();
  return Number.isFinite(parsed) ? parsed : NaN;
}

async function report() {
  const company = db.collection("companies").doc(companyId);
  const [quotations, transactions, jobs] = await Promise.all([
    company.collection("quotations").get(),
    company.collection("email_transactions").where("kind", "==", "quotation").get(),
    db.collection("server_secrets").doc("quotation_reminders").collection("jobs").where("companyId", "==", companyId).get(),
  ]);
  const sentByQuotation = new Map();
  for (const transaction of transactions.docs) {
    const data = transaction.data() || {};
    if (data.status === "sent" && data.messageId && data.quotationId) sentByQuotation.set(String(data.quotationId), data);
  }
  const jobByQuotation = new Map(jobs.docs.map((job) => [String(job.data()?.quotationId || ""), job.data()]));
  const now = Date.now();
  const result = [];
  for (const quotation of quotations.docs) {
    const data = quotation.data() || {};
    const transaction = sentByQuotation.get(quotation.id);
    const job = jobByQuotation.get(quotation.id);
    const threadReference = transaction?.messageId || job?.messageId || null;
    const sentAt = timestampMillis(transaction?.sentAt || job?.sentAt || data.emailedAt);
    const cutoff = Number.isFinite(sentAt) ? cutoffFor(data, sentAt) : NaN;
    const stop = await stopReason(company, quotation.id);
    const next = Number.isFinite(sentAt) ? nextMemcoSlot({sentAt, cutoff, now}) : null;
    result.push({
      quotationId: quotation.id,
      quotationNumber: data.quoteNumber || data.quotationNumber || null,
      initialEmailSent: Boolean(transaction),
      outlookThreadReferencePresent: Boolean(threadReference),
      eligibleForManualReview: Boolean(threadReference && !stop && next),
      stopReason: stop || null,
      cutoff: Number.isFinite(cutoff) ? new Date(cutoff).toISOString() : null,
      nextNominalReminder: next ? new Date(next.due).toISOString() : null,
      automaticEnrollment: "not_performed",
    });
  }
  console.log(JSON.stringify({projectId, companyId, generatedAt: new Date(now).toISOString(), count: result.length, quotations: result}, null, 2));
}

report().catch((error) => {
  console.error("MEMCO follow-up eligibility report failed", {message: error.message});
  process.exitCode = 1;
});
