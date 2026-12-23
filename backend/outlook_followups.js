const {createHash} = require("node:crypto");

const DAY = 86400000;
const INDIA_OFFSET = 330 * 60000;
const KINDS = {proforma: "proforma_reminder", greeting: "customer_greeting"};
const str = (v) => String(v ?? "").trim();
const millis = (v) => typeof v?.toMillis === "function" ? v.toMillis() : new Date(v).getTime();
const keyFor = (kind, value) => "outlook_" + createHash("sha256").update(kind + ":" + value).digest("hex");
const amount = (p) => Number(str(p.finalTotal ?? p.grandTotal ?? p.totalAmount).replace(/,/g, ""));
const fail = (message, status = 400) => Object.assign(new Error(message), {status});
function nextDate(from, days) {
  let next = from + days * DAY;
  if (new Date(next + INDIA_OFFSET).getUTCDay() === 0) next += DAY;
  return new Date(next);
}

function proformaStopReason(p) {
  if (!p || p.isDeleted === true) return "proforma_missing";
  if (p.isLatest === false) return "revised";
  const status = str(p.status).toLowerCase();
  if (["rejected", "cancelled", "canceled", "converted", "paid", "revised", "closed"].includes(status)) return status;
  if (p.convertedToInvoice === true || p.convertedToInvoiceId) return "converted";
  if (!Number.isFinite(amount(p)) || amount(p) <= 0) return "no_amount";
  return null;
}

async function checkProforma(company, id) {
  const proformas = company.collection("proforma_invoices");
  const snap = await proformas.doc(id).get();
  const data = snap.exists ? snap.data() : null;
  const reason = proformaStopReason(data);
  if (reason) return reason;
  const revisions = await proformas.where("referenceProformaId", "==", id).limit(1).get();
  return revisions.empty ? null : "revised";
}

function createProformaMail(p, id, mail, companyName) {
  const number = str(p.proformaNumber) || id;
  const name = str(p.customerName ?? p.clientName) || "Customer";
  return {
    to: mail.to, cc: mail.cc || "", bcc: mail.bcc || "",
    subject: "Payment Reminder: Proforma Invoice " + number,
    body: `Dear ${name},\n\nThis is a gentle reminder regarding Proforma Invoice ${number} for ₹${amount(p).toFixed(2)}.\n\nRegards,\n${companyName}`,
  };
}

class OutlookFollowups {
  constructor({db, graph, companyId, proformaEnabled, greetingEnabled, now = Date.now}) {
    if (!companyId || companyId !== graph.memcoCompanyId) throw new Error("Outlook follow-ups require MEMCO_COMPANY_ID");
    Object.assign(this, {db, graph, companyId, proformaEnabled, greetingEnabled, now});
    this.company = db.collection("companies").doc(companyId);
    this.jobs = db.collection("server_secrets").doc("outlook_followups")
      .collection("companies").doc(companyId).collection("jobs");
    this.queue = this.company.collection("email_queue");
  }

  enabled(kind) {
    return kind === KINDS.proforma ? this.proformaEnabled :
      kind === KINDS.greeting ? this.greetingEnabled : false;
  }

  // Public queue entries are display-only. Prefixing every status prevents the
  // existing Gmail scheduler (which queries status == pending) from sending them.
  mirror(tx, ref, job) {
    tx.set(this.queue.doc(ref.id), {
      companyId: this.companyId, kind: job.kind, provider: "outlook",
      status: "outlook_" + job.state, scheduledAt: job.nextAt || job.pausedUntil || null,
      toEmail: job.mail.to, ccEmail: job.mail.cc, bccEmail: job.mail.bcc,
      subject: job.mail.subject, body: job.mail.body,
      createdAt: job.createdAt, reminderCount: job.count,
      ...(job.proformaId ? {proformaId: job.proformaId} : {}),
      reason: job.reason || null,
    });
  }

  async save(ref, job, {replace = false} = {}) {
    return this.db.runTransaction(async (tx) => {
      const existing = (await tx.get(ref)).data();
      // In-flight or uncertain sends never get restarted by scheduling again.
      // A cancelled greeting remains cancelled even after a new quotation.
      if (existing && (!replace || !["pending", "completed"].includes(existing.state))) return false;
      tx.set(ref, job);
      this.mirror(tx, ref, job);
      return true;
    });
  }

  async scheduleProforma({proforma, mail, sentAt = this.now(), nextAt, intervalDays = 2, manual = false}) {
    if (!this.proformaEnabled) return false;
    if (proforma.ref.parent.parent.id !== this.companyId) throw fail("Wrong workspace", 403);
    if (proformaStopReason(proforma.data()) || await checkProforma(this.company, proforma.id)) return false;
    if (!Number.isInteger(intervalDays) || intervalDays < 1 || intervalDays > 30) throw fail("Choose a reminder interval of 1 to 30 days.");
    const due = nextAt == null ? nextDate(sentAt, intervalDays) : nextDate(nextAt, 0);
    if (!Number.isFinite(due.getTime()) || due.getTime() <= this.now()) throw fail("Choose a future reminder date.");
    const company = (await this.company.get()).data() || {};
    const companyName = str(company.companyName || company.name || company.entityName);
    const message = manual ? mail : createProformaMail(proforma.data(), proforma.id, mail, companyName);
    // Only persist the text envelope; no PDF and no undefined fields.
    const envelope = {to: message.to, cc: message.cc || "", bcc: message.bcc || "", subject: message.subject, body: message.body};
    const ref = this.jobs.doc(keyFor(KINDS.proforma, proforma.id));
    const job = {companyId: this.companyId, kind: KINDS.proforma, proformaId: proforma.id,
      state: "pending", nextAt: due, intervalDays, mail: envelope, count: 0, createdAt: new Date(this.now())};
    return this.save(ref, job, {replace: !manual});
  }

  async scheduleGreetings({companyId, to, completedAt}) {
    if (!this.greetingEnabled || companyId !== this.companyId) return;
    const company = (await this.company.get()).data() || {};
    const name = str(company.companyName || company.name || company.entityName);
    // One recurring message per actual To recipient; never copy or expose the
    // other customers/CC/BCC from the original offer.
    const recipients = [...new Set(str(to).split(/[;,]/).map((v) => v.trim().toLowerCase()).filter(Boolean))];
    for (const recipient of recipients) {
      const ref = this.jobs.doc(keyFor(KINDS.greeting, recipient));
      const mail = {to: recipient, cc: "", bcc: "",
        subject: name ? "Greetings from " + name : "Greetings",
        body: `Dear Customer,\n\nWarm greetings${name ? " from " + name : ""}. We hope you are doing well! Please let us know if we can assist you with any upcoming requirements.\n\nBest Regards,${name ? "\n" + name : ""}`};
      await this.save(ref, {companyId, kind: KINDS.greeting, state: "pending",
        nextAt: nextDate(completedAt, 30), intervalDays: 30, mail,
        count: 0, createdAt: new Date(this.now())});
    }
  }

  async control(id, action, scheduledAt) {
    if (!/^outlook_[a-f0-9]{64}$/.test(id)) throw fail("Invalid reminder");
    const ref = this.jobs.doc(id);
    return this.db.runTransaction(async (tx) => {
      const job = (await tx.get(ref)).data();
      if (!job || job.companyId !== this.companyId) throw fail("Reminder not found", 404);
      if (!["pending", "paused"].includes(job.state)) throw fail("This reminder cannot be restarted; review its status first.", 409);
      let patch;
      if (action === "cancel") patch = {state: "cancelled", nextAt: null};
      else if (action === "pause") patch = {state: "paused", pausedUntil: job.nextAt, nextAt: null};
      else if (action === "resume") {
        if (job.state !== "paused") throw fail("Reminder is not paused", 409);
        patch = {state: "pending", pausedUntil: null, nextAt: nextDate(Math.max(this.now() + 60000, millis(job.pausedUntil)), 0)};
      } else if (action === "reschedule") {
        const date = Number(scheduledAt);
        if (!Number.isFinite(date) || date <= this.now()) throw fail("Choose a future reminder date");
        patch = {state: "pending", pausedUntil: null, nextAt: nextDate(date, 0)};
      } else throw fail("Invalid reminder action");
      const next = {...job, ...patch};
      tx.set(ref, next);
      this.mirror(tx, ref, next);
      return true;
    });
  }

  async runDue() {
    const query = this.jobs.where("nextAt", ">", new Date(0))
      .where("nextAt", "<=", new Date(this.now())).orderBy("nextAt").limit(50);
    let cursor;
    do {
      const page = await (cursor ? query.startAfter(cursor) : query).get();
      for (const doc of page.docs) await this.process(doc.ref);
      cursor = page.docs.length === 50 ? page.docs[49] : null;
    } while (cursor);
  }

  async process(ref) {
    const job = await this.db.runTransaction(async (tx) => {
      const data = (await tx.get(ref)).data();
      if (!data || data.companyId !== this.companyId || !this.enabled(data.kind) ||
          data.state !== "pending" || !(millis(data.nextAt) <= this.now())) return null;
      const sending = {...data, state: "sending", nextAt: null, attemptedAt: new Date(this.now())};
      tx.set(ref, sending);
      this.mirror(tx, ref, sending);
      return data;
    });
    if (!job) return;
    const finish = (patch) => this.db.runTransaction(async (tx) => {
      const current = (await tx.get(ref)).data();
      if (current?.state !== "sending") throw new Error("Unexpected reminder state");
      const updated = {...current, ...patch};
      tx.set(ref, updated);
      this.mirror(tx, ref, updated);
    });
    try {
      if (job.kind === KINDS.proforma) {
        const reason = await checkProforma(this.company, job.proformaId);
        if (reason) return await finish({state: "completed", reason});
      }
      if (new Date(this.now() + INDIA_OFFSET).getUTCDay() === 0) {
        return await finish({state: "pending", nextAt: nextDate(this.now(), 0)});
      }
      await this.graph.sendMail(this.companyId, {...job.mail, attachments: []});
      await finish({state: "pending", nextAt: nextDate(this.now(), job.intervalDays),
        count: job.count + 1, lastSentAt: new Date(this.now())});
    } catch (error) {
      // A network timeout can mean Graph accepted the mail. Never auto-retry.
      await finish({state: "needs_review", reason: error.code || "followup_failed", nextAt: null});
      console.error("Outlook follow-up needs review", {jobId: ref.id, code: error.code || "followup_failed"});
    }
  }
}
module.exports = {OutlookFollowups, nextDate, proformaStopReason, checkProforma, keyFor, KINDS};
