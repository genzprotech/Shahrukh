const test = require("node:test");
const assert = require("node:assert/strict");
const {holidayCalendar, cutoffFor, nextSlot, nextMemcoSlot, quoteStopReason, stopReason, followUpBody, QuotationReminders} =
  require("../backend/quotation_reminders");

const calendar = holidayCalendar({
  QUOTATION_HOLIDAYS_FROM: "2026-12-01",
  QUOTATION_HOLIDAYS_THROUGH: "2027-01-31",
  QUOTATION_BANK_HOLIDAYS: "2026-12-25",
});
const sentAt = Date.parse("2026-12-08T08:00:00Z");
const cutoff = cutoffFor({}, sentAt);

test("schedules four IST follow-ups and ends after the last one", () => {
  const dates = [0, 1, 2, 3].map((fromIndex) =>
    new Date(nextSlot({sentAt, cutoff, fromIndex, calendar}).due).toISOString());
  assert.deepEqual(dates, [
    "2026-12-11T05:00:00.000Z", "2026-12-15T05:00:00.000Z",
    "2026-12-22T05:00:00.000Z", "2027-01-05T05:00:00.000Z",
  ]);
  assert.equal(nextSlot({sentAt, cutoff, fromIndex: 4, calendar}), null);
});

test("MEMCO schedules all ten dates at 10:30 IST without bank-holiday filtering", () => {
  const memcoSentAt = Date.parse("2026-12-01T08:00:00Z");
  const cutoff = cutoffFor({}, memcoSentAt);
  const dates = Array.from({length: 10}, (_, fromIndex) => nextMemcoSlot({sentAt: memcoSentAt, cutoff, fromIndex}).due);
  assert.deepEqual(dates.map((value) => new Date(value).toISOString()), [
    "2026-12-04T05:00:00.000Z", "2026-12-07T05:00:00.000Z", "2026-12-10T05:00:00.000Z",
    "2026-12-14T05:00:00.000Z", "2026-12-16T05:00:00.000Z", "2026-12-19T05:00:00.000Z",
    "2026-12-22T05:00:00.000Z", "2026-12-25T05:00:00.000Z", "2026-12-28T05:00:00.000Z",
    "2026-12-31T05:00:00.000Z",
  ]);
});

test("MEMCO follow-up body contains the quotation number and Indian date", () => {
  assert.equal(followUpBody({quoteNumber: "Q-100", quoteDate: "2026-12-01T08:00:00Z"}), "Dear Sir/Madam,\n\nThis is a gentle follow-up regarding our quotation Q-100 dated 01/12/2026.\n\nWe would appreciate an update on the status of our offer. Please let us know if you require any further technical or commercial clarification.\n\nWe look forward to your response.\n\nThanks & Regards,\nMEMCO Sales Team");
});

test("MEMCO shifts Sunday to Monday without shifting later cadence dates", () => {
  const sentAt = Date.parse("2026-12-01T08:00:00Z");
  const cutoff = cutoffFor({}, sentAt);
  assert.equal(new Date(nextMemcoSlot({sentAt, cutoff, fromIndex: 3}).due).toISOString(), "2026-12-14T05:00:00.000Z");
  assert.equal(new Date(nextMemcoSlot({sentAt, cutoff, fromIndex: 4}).due).toISOString(), "2026-12-16T05:00:00.000Z");
});

test("MEMCO allows Saturdays, crosses month and year boundaries, and respects expiry", () => {
  const sentAt = Date.parse("2026-12-26T08:00:00Z");
  const cutoff = cutoffFor({}, sentAt);
  assert.equal(new Date(nextMemcoSlot({sentAt, cutoff, fromIndex: 0}).due).toISOString(), "2026-12-29T05:00:00.000Z");
  assert.equal(new Date(nextMemcoSlot({sentAt, cutoff, fromIndex: 1}).due).toISOString(), "2027-01-01T05:00:00.000Z");
  assert.equal(nextMemcoSlot({sentAt, cutoff: cutoffFor({validUntil: "2026-12-28"}, sentAt)}), null);
});

test("MEMCO skips Sunday Day 30 when shifting to Monday exceeds the deadline", () => {
  const sentAt = Date.parse("2026-11-06T08:00:00Z");
  const cutoff = cutoffFor({}, sentAt);
  assert.equal(new Date(sentAt + 30 * 86400000).getUTCDay(), 0);
  assert.equal(nextMemcoSlot({sentAt, cutoff, fromIndex: 9}), null);
});

test("MEMCO downtime does not replay multiple overdue reminders", () => {
  const sentAt = Date.parse("2026-12-01T08:00:00Z");
  const cutoff = cutoffFor({}, sentAt);
  const afterDowntime = Date.parse("2026-12-20T06:00:00Z");
  const next = nextMemcoSlot({sentAt, cutoff, fromIndex: 0, now: afterDowntime});
  assert.equal(new Date(next.due).toISOString(), "2026-12-22T05:00:00.000Z");
  assert.equal(next.index, 6);
});

test("rolls a Friday holiday past the fourth Saturday and Sunday", () => {
  const sentAt = Date.parse("2026-12-22T08:00:00Z");
  const now = Date.parse("2026-12-28T05:01:00Z");
  assert.deepEqual(nextSlot({sentAt, now, cutoff: cutoffFor({}, sentAt), calendar}),
    {index: 0, due: Date.parse("2026-12-28T05:00:00Z")});
});

test("honors earlier expiry and refuses uncovered holiday dates", () => {
  const expiry = cutoffFor({validUntil: "2026-12-10"}, sentAt);
  assert.equal(nextSlot({sentAt, cutoff: expiry, calendar}), null);
  assert.equal(nextSlot({sentAt, cutoff, now: cutoff + 1, calendar}), null);
  assert.throws(() => nextSlot({sentAt, cutoff, calendar: {...calendar, through: "2026-12-31"}}), /does not cover/);
});

test("internal approval keeps reminders eligible while a sale or manual stop ends them", () => {
  assert.equal(quoteStopReason({status: "Approved"}), null);
  assert.equal(quoteStopReason({status: "Converted"}), "converted");
  assert.equal(quoteStopReason({remindersStopped: true}), "manual");
  assert.equal(quoteStopReason({remindersStopped: true, reminderStopReason: "memco_workspace"}), null);
});

test("all terminal quotation states stop automatic follow-ups", () => {
  for (const status of ["accepted", "rejected", "declined", "cancelled", "converted", "revised", "expired", "ordered"]) {
    assert.equal(quoteStopReason({status}), status);
  }
  assert.equal(quoteStopReason({approvalStatus: "rejected"}), "rejected");
  assert.equal(quoteStopReason({isLatest: false}), "revised");
  assert.equal(quoteStopReason({convertedToSalesOrderId: "draft-1"}), "sales_order_recorded");
});

test("a draft sales order linked by sourceQuotationId stops the reminder", async () => {
  const company = {collection(name) {
    if (name === "quotations") return {doc: () => ({get: async () => ({
      exists: true, data: () => ({status: "Sent"}),
    })})};
    assert.equal(name, "sales_orders");
    return {where(field, operator, id) {
      assert.equal(operator, "==");
      assert.equal(id, "quote-1");
      return {limit: () => ({get: async () => ({empty: field !== "sourceQuotationId"})})};
    }};
  }};
  assert.equal(await stopReason(company, "quote-1"), "sales_order_recorded");
});

test("worker rechecks for an order just before the Outlook reply", async () => {
  const now = Date.parse("2026-12-11T05:01:00Z");
  let linkedOrder = false;
  let graphSends = 0;
  const record = {status: "Sent"};
  const quote = {get: async () => ({exists: true, data: () => record})};
  const job = {
    companyId: "memco", quotationId: "quote-1", messageId: "offer-id", to: "buyer@example.com", cc: "sales@example.com",
    state: "pending", index: 0, nextAt: new Date(now), sentAt, cutoff,
  };
  const ref = {id: "job", get: async () => ({data: () => job})};
  const company = {collection(name) {
    if (name === "quotations") return {doc: () => quote};
    return {where(field) {
      return {limit: () => ({get: async () => ({empty: !linkedOrder || field !== "sourceQuotationId"})})};
    }};
  }};
  const db = {
    collection: (name) => ({doc: () => name === "companies" ? company : {collection: () => ({})}}),
    runTransaction: async (action) => action({
      get: (target) => target.get(),
      update: (target, patch) => Object.assign(target === ref ? job : record, patch),
    }),
  };
  const graph = {async replyToOffer(companyId, messageId, to, cc, body, beforeSend) {
    linkedOrder = true;
    const reason = await beforeSend();
    if (!reason) graphSends++;
    return {stopReason: reason};
  }};
  const worker = new QuotationReminders({db, graph, calendar, companyId: "memco", now: () => now});
  await worker.process(ref);
  assert.equal(graphSends, 0);
  assert.equal(job.state, "stopped");
  assert.equal(record.reminderStopReason, "sales_order_recorded");
  assert.equal(job.nextAt, null);
});

test("worker claims a reminder transactionally and preserves pending jobs across restart", async () => {
  let now = Date.parse("2026-12-04T05:01:00Z");
  const record = {status: "Sent"};
  const job = {companyId: "memco", quotationId: "quote-1", messageId: "offer-id", to: "buyer@example.com", state: "pending", index: 0, nextAt: new Date(now), sentAt: Date.parse("2026-12-01T08:00:00Z"), cutoff: Date.parse("2026-12-31T08:00:00Z"), reminderId: "job:0"};
  const ref = {id: "job", get: async () => ({data: () => job})};
  const quote = {get: async () => ({exists: true, data: () => record})};
  const company = {collection(name) {
    if (name === "quotations") return {doc: () => quote};
    return {where: () => ({limit: () => ({get: async () => ({empty: true})})})};
  }};
  let sends = 0;
  const db = {collection: (name) => ({doc: () => name === "companies" ? company : {collection: () => ({})}}), runTransaction: async (action) => action({get: (target) => target.get(), update: (target, patch) => Object.assign(target === ref ? job : record, patch)})};
  const worker = new QuotationReminders({db, graph: {replyToOffer: async () => { sends++; return {stopReason: null}; }}, memcoSchedule: true, companyId: "memco", now: () => now});
  await worker.process(ref);
  assert.equal(sends, 1);
  assert.equal(job.state, "pending");
  assert.equal(job.reminderId, "job:1");
  now = Date.parse("2026-12-07T05:01:00Z");
  job.state = "pending";
  job.nextAt = new Date(now);
  await worker.process(ref);
  assert.equal(sends, 2);
});
