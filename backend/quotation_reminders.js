const {createHash} = require("node:crypto");

const DAY = 86400000;
const INDIA_OFFSET = 330 * 60000;
const CADENCE = [3, 7, 14, 28];
const STOP_STATUSES = new Set(["accepted", "rejected", "declined", "cancelled", "converted", "revised", "expired", "ordered"]);
const TEXT = [
  "I’m following up to confirm you received our quotation. Please let us know if you have any questions about the specifications.",
  "Do you have an expected review date? We’re happy to clarify any technical or commercial details.",
  "Would a revised offer, demonstration, or delivery information help with your review?",
  "This is our final scheduled follow-up. If the requirement is still open, please reply and we’ll be happy to help.",
];

const dayKey = (time) => new Date(time + INDIA_OFFSET).toISOString().slice(0, 10);
const millis = (value) => {
  if (value == null || value === "") return NaN;
  if (typeof value.toMillis === "function") return value.toMillis();
  return new Date(value).getTime();
};
const validDay = (value) => /^\d{4}-\d{2}-\d{2}$/.test(value || "") &&
  Number.isFinite(Date.parse(value)) && new Date(value).toISOString().slice(0, 10) === value;

function holidayCalendar(env) {
  const from = env.QUOTATION_HOLIDAYS_FROM;
  const through = env.QUOTATION_HOLIDAYS_THROUGH;
  const days = (env.QUOTATION_BANK_HOLIDAYS || "").split(",").map((date) => date.trim()).filter(Boolean);
  if (!validDay(from) || !validDay(through) || from > through ||
      days.some((date) => !validDay(date) || date < from || date > through)) {
    throw new Error("Configure the verified Mumbai bank-holiday calendar and its coverage dates.");
  }
  return {from, through, days: new Set(days)};
}

function cutoffFor(quote, sentAt) {
  const explicit = [quote.validUntil, quote.validityDate, quote.expiryDate]
    .map((value) => validDay(value) ? Date.parse(value) + DAY - INDIA_OFFSET - 1 : millis(value))
    .filter(Number.isFinite);
  const duration = /^(?:valid\s+for\s+)?(\d{1,3})\s*(?:calendar\s+)?days?\.?$/i.exec(String(quote.validity || "").trim());
  if (duration) {
    const quoteAt = millis(quote.quoteDate);
    explicit.push((Number.isFinite(quoteAt) ? quoteAt : sentAt) + Number(duration[1]) * DAY);
  }
  return Math.min(sentAt + 30 * DAY, ...explicit);
}

function nextSlot({sentAt, cutoff, fromIndex = 0, now = sentAt, calendar}) {
  if (cutoff < now) return null;
  if (dayKey(now) < calendar.from || dayKey(cutoff) > calendar.through) {
    throw new Error("The verified bank-holiday calendar does not cover the reminder window.");
  }
  for (let index = fromIndex; index < CADENCE.length; index++) {
    const targetDay = dayKey(sentAt + CADENCE[index] * DAY);
    // 10:30 IST = 05:00 UTC.
    let due = Date.parse(targetDay + "T05:00:00Z");
    while (due <= cutoff) {
      const date = new Date(due + INDIA_OFFSET);
      const weekday = date.getUTCDay();
      const week = Math.ceil(date.getUTCDate() / 7);
      const bankSaturday = weekday === 6 && (week === 2 || week === 4);
      if (weekday !== 0 && !bankSaturday && !calendar.days.has(dayKey(due))) {
        if (dayKey(due) >= dayKey(now)) return {index, due};
        break;
      }
      due += DAY;
    }
  }
  return null;
}

function quoteStopReason(quote) {
  if (!quote) return "quotation_missing";
  if (quote.remindersStopped === true) return quote.reminderStopReason || "manual";
  if (quote.convertedToSalesOrder === true || quote.convertedToSalesOrderId) return "sales_order_recorded";
  if (quote.isLatest === false) return "revised";
  const status = String(quote.status || "").trim().toLowerCase();
  const approval = String(quote.approvalStatus || "").trim().toLowerCase();
  return STOP_STATUSES.has(status) ? status : approval === "rejected" ? "rejected" : null;
}

async function stopReason(company, quotationId) {
  const quote = await company.collection("quotations").doc(quotationId).get();
  const reason = quoteStopReason(quote.exists ? quote.data() : null);
  if (reason) return reason;
  const orders = company.collection("sales_orders");
  for (const field of ["sourceQuotationId", "quotationId", "referenceQuotationId"]) {
    const linked = await orders.where(field, "==", quotationId).limit(1).get();
    if (!linked.empty) return "sales_order_recorded";
  }
  return null;
}

class QuotationReminders {
  constructor({db, graph, calendar, companyId, now = Date.now, onCompleted}) {
    Object.assign(this, {db, graph, calendar, companyId, now, onCompleted});
    this.jobs = db.collection("server_secrets").doc("quotation_reminders").collection("jobs");
  }

  async schedule({quotation, messageId, to, sentAt}) {
    const quote = quotation.data();
    const cutoff = cutoffFor(quote, sentAt);
    const slot = nextSlot({sentAt, cutoff, calendar: this.calendar});
    if (!slot || quoteStopReason(quote)) return false;
    const company = quotation.ref.parent.parent;
    if (await stopReason(company, quotation.id)) return false;
    const ref = this.jobs.doc(createHash("sha256").update(quotation.ref.path).digest("hex"));
    return this.db.runTransaction(async (tx) => {
      const [job, current] = await Promise.all([tx.get(ref), tx.get(quotation.ref)]);
      if (job.data()?.state === "sending" || quoteStopReason(current.data())) return false;
      tx.set(ref, {
        companyId: this.companyId, quotationId: quotation.id, messageId, to, sentAt, cutoff,
        state: "pending", index: slot.index, nextAt: new Date(slot.due),
      });
      tx.update(quotation.ref, {nextReminderAt: new Date(slot.due)});
      return true;
    });
  }

  async runDue() {
    const due = await this.jobs.where("nextAt", ">", new Date(0))
      .where("nextAt", "<=", new Date(this.now())).orderBy("nextAt").limit(25).get();
    for (const doc of due.docs) await this.process(doc.ref);
  }

  async process(ref) {
    const job = await this.db.runTransaction(async (tx) => {
      const snap = await tx.get(ref);
      const data = snap.data();
      if (!data || data.state !== "pending" || data.companyId !== this.companyId ||
          millis(data.nextAt) > this.now()) return null;
      tx.update(ref, {state: "sending", nextAt: null, attemptedAt: new Date(this.now())});
      return data;
    });
    if (!job) return;
    const company = this.db.collection("companies").doc(job.companyId);
    const quote = company.collection("quotations").doc(job.quotationId);
    const finish = async (patch, status) => {
      await this.db.runTransaction(async (tx) => {
        const currentQuote = await tx.get(quote);
        tx.update(ref, patch);
        if (currentQuote.exists && !currentQuote.data().remindersStopped) {
          tx.update(quote, status);
        }
      });
    };
    const stop = (reason) => finish(
      {state: "stopped", nextAt: null, reason},
      {remindersStopped: true, reminderStopReason: reason, nextReminderAt: null},
    );
    try {
      const now = this.now();
      const snapshot = await quote.get();
      const cutoff = Math.min(job.cutoff, cutoffFor(snapshot.data() || {}, job.sentAt));
      if (now > cutoff) return await stop("period_completed");
      const reason = await stopReason(company, job.quotationId);
      if (reason) return await stop(reason);
      const slot = nextSlot({sentAt: job.sentAt, cutoff, fromIndex: job.index, now, calendar: this.calendar});
      if (!slot) return await stop("period_completed");
      if (slot.due > now) {
        return await finish({state: "pending", index: slot.index, nextAt: new Date(slot.due)},
          {nextReminderAt: new Date(slot.due)});
      }
      const sent = await this.graph.replyToOffer(job.companyId, job.messageId, job.to, TEXT[slot.index],
        async () => {
          if (this.now() > cutoff || dayKey(this.now()) !== dayKey(slot.due)) return "send_window_closed";
          return stopReason(company, job.quotationId);
        });
      if (sent.stopReason) return await stop(sent.stopReason);
      const sentDate = new Date(this.now());
      const next = nextSlot({sentAt: job.sentAt, cutoff, fromIndex: slot.index + 1, now: this.now(), calendar: this.calendar});
      const nextAt = next ? new Date(next.due) : null;
      await finish(
        {state: next ? "pending" : "completed", index: next?.index ?? slot.index, nextAt, lastSentAt: sentDate},
        {nextReminderAt: nextAt, lastReminderAt: sentDate, remindersStopped: !next,
          reminderStopReason: next ? null : "period_completed"},
      );
      if (!next && this.onCompleted) {
        // Quotation delivery is already confirmed. A greeting setup failure
        // must not mark the sent reply as failed or cause another reply.
        try {
          await this.onCompleted({companyId: job.companyId, to: job.to, completedAt: sentDate.getTime()});
        } catch (error) {
          console.error("Customer greeting setup needs review", {jobId: ref.id, code: error.code || "greeting_setup_failed"});
        }
      }
    } catch (error) {
      // Graph may have accepted a request before a timeout. Do not retry an uncertain send.
      await finish({state: "needs_review", nextAt: null, reason: error.code || "reminder_failed"},
        {nextReminderAt: null, remindersStopped: true, reminderStopReason: "needs_review"});
      console.error("Quotation reminder needs review", {jobId: ref.id, code: error.code || "reminder_failed"});
    }
  }
}

module.exports = {QuotationReminders, holidayCalendar, cutoffFor, nextSlot, quoteStopReason, stopReason};
