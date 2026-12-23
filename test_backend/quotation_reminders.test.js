const test = require("node:test");
const assert = require("node:assert/strict");
const {holidayCalendar, cutoffFor, nextSlot, quoteStopReason, stopReason, QuotationReminders} =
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
  let greetings = 0;
  const record = {status: "Sent"};
  const quote = {get: async () => ({exists: true, data: () => record})};
  const job = {
    companyId: "memco", quotationId: "quote-1", messageId: "offer-id", to: "buyer@example.com",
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
  const graph = {async replyToOffer(companyId, messageId, to, body, beforeSend) {
    linkedOrder = true;
    const reason = await beforeSend();
    if (!reason) graphSends++;
    return {stopReason: reason};
  }};
  const worker = new QuotationReminders({db, graph, calendar, companyId: "memco", now: () => now, onCompleted: async () => { greetings++; }});
  await worker.process(ref);
  assert.equal(graphSends, 0);
  assert.equal(greetings, 0);
  assert.equal(job.state, "stopped");
  assert.equal(record.reminderStopReason, "sales_order_recorded");
  assert.equal(job.nextAt, null);
});

test("only the final successfully accepted quotation follow-up triggers greeting enrollment", async () => {
  const now = Date.parse("2027-01-05T05:01:00Z");
  const record = {status: "Sent"};
  const quote = {get: async () => ({exists: true, data: () => record})};
  const job = {
    companyId: "memco", quotationId: "quote-1", messageId: "offer-id", to: "buyer@example.com",
    state: "pending", index: 3, nextAt: new Date(now), sentAt, cutoff,
  };
  const ref = {id: "job", get: async () => ({data: () => job})};
  const company = {collection(name) {
    if (name === "quotations") return {doc: () => quote};
    return {where: () => ({limit: () => ({get: async () => ({empty: true})})})};
  }};
  const db = {
    collection: (name) => ({doc: () => name === "companies" ? company : {collection: () => ({})}}),
    runTransaction: async (action) => action({
      get: (target) => target.get(),
      update: (target, patch) => Object.assign(target === ref ? job : record, patch),
    }),
  };
  const enrolled = [];
  const graph = {async replyToOffer(companyId, messageId, to, body, beforeSend) {
    return {stopReason: await beforeSend()};
  }};
  const worker = new QuotationReminders({db, graph, calendar, companyId: "memco", now: () => now,
    onCompleted: async (event) => enrolled.push(event)});
  await worker.process(ref);
  await worker.process(ref);
  assert.deepEqual(enrolled, [{companyId: "memco", to: "buyer@example.com", completedAt: now}]);
  assert.equal(job.state, "completed");
});
