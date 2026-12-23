const test = require("node:test");
const assert = require("node:assert/strict");
const {OutlookFollowups, nextDate, proformaStopReason, keyFor, KINDS} = require("../backend/outlook_followups");

function fakeDb() {
  const data = new Map();
  const snap = (ref) => ({ref, id: ref.id, exists: data.has(ref.path), data: () => data.get(ref.path)});
  function collection(path) {
    return {path, get parent() {return doc(path.split("/").slice(0, -1).join("/"));},
      doc(id) {return doc(path + "/" + id);},
      where(field, op, val) {
        assert.equal(op, "==");
        return {limit: () => ({get: async () => ({
          empty: ![...data.entries()].some(([key, v]) => key.startsWith(path + "/") && v[field] === val),
        })})};
      }};
  }
  function doc(path) {
    return {path, id: path.split("/").at(-1), get parent() {return collection(path.split("/").slice(0, -1).join("/"));},
      collection(name) {return collection(path + "/" + name);}, get: async function() {return snap(this);}};
  }
  let tail = Promise.resolve();
  const db = {collection, runTransaction(fn) {
    // Serialize transactions; writes are applied only after successful action.
    const task = tail.then(async () => {
      const changes = [];
      const result = await fn({get: async (ref) => snap(ref), set: (ref, value) => changes.push([ref.path, value])});
      for (const [path, value] of changes) data.set(path, value);
      return result;
    });
    tail = task.catch(() => {});
    return task;
  }};
  return {db, data, doc};
}

function fixture(options = {}) {
  const {db, data, doc} = fakeDb();
  let now = Date.parse("2026-12-23T05:00:00Z");
  const sent = [];
  const graph = {memcoCompanyId: "memco", async sendMail(companyId, mail) {
    sent.push({companyId, mail});
    if (options.sendError) throw Object.assign(new Error("uncertain"), {code: "TIMEOUT"});
  }};
  const worker = new OutlookFollowups({db, graph, companyId: "memco", proformaEnabled: true,
    greetingEnabled: true, now: () => now, ...options.worker});
  const proforma = doc("companies/memco/proforma_invoices/pi");
  data.set("companies/memco", {companyName: "MEMCO"});
  data.set(proforma.path, {proformaNumber: "PI/1", finalTotal: 500, status: "Sent"});
  const mail = {to: "buyer@example.com", cc: "", bcc: "", subject: "Proforma", body: "Hello"};
  const advance = (days) => now += days * 86400000;
  return {data, worker, proforma, mail, sent, advance, now: () => now, doc};
}

test("calendar uses IST Sundays and two-day/30-day intervals", () => {
  assert.equal(nextDate(Date.parse("2026-12-25T05:00:00Z"), 2).toISOString(), "2026-12-28T05:00:00.000Z");
  assert.equal(nextDate(Date.parse("2026-12-23T05:00:00Z"), 30).toISOString(), "2027-01-22T05:00:00.000Z");
  assert.equal(nextDate(Date.parse("2026-12-26T20:00:00Z"), 0).toISOString(), "2026-12-27T20:00:00.000Z");
});

test("MEMCO scope is mandatory and disabled kinds cannot create records", async () => {
  assert.throws(() => new OutlookFollowups({graph: {memcoCompanyId: "memco"}, companyId: "other"}), /MEMCO/);
  const f = fixture({worker: {proformaEnabled: false, greetingEnabled: false}});
  assert.equal(await f.worker.scheduleProforma({proforma: await f.proforma.get(), mail: f.mail}), false);
  await f.worker.scheduleGreetings({companyId: "memco", to: "buyer@example.com", completedAt: f.now()});
  assert.equal(f.data.size, 2);
  const active = fixture();
  const other = active.doc("companies/other/proforma_invoices/pi");
  active.data.set(other.path, {finalTotal: 100});
  await assert.rejects(active.worker.scheduleProforma({proforma: await other.get(), mail: active.mail}), /Wrong workspace/);
  await active.worker.scheduleGreetings({companyId: "other", to: "buyer@example.com", completedAt: active.now()});
  assert.equal(active.data.size, 3);
});

test("proforma sends via Outlook, mirror never has Gmail pending status; concurrent ticks send once", async () => {
  const f = fixture();
  const p = await f.proforma.get();
  assert.equal(await f.worker.scheduleProforma({proforma: p, mail: f.mail}), true);
  const id = keyFor(KINDS.proforma, "pi");
  const ref = f.worker.jobs.doc(id);
  const mirror = f.worker.queue.doc(id);
  const job = f.data.get(ref.path);
  assert.equal(job.nextAt.toISOString(), "2026-12-25T05:00:00.000Z");
  assert.equal(f.data.get(mirror.path).status, "outlook_pending");
  // Mutating the public mirror cannot change the private recipient or state.
  f.data.set(mirror.path, {...f.data.get(mirror.path), toEmail: "wrong@example.com", status: "pending"});
  await f.worker.process(ref);
  assert.equal(f.sent.length, 0);
  f.advance(2);
  await Promise.all([f.worker.process(ref), f.worker.process(ref)]);
  assert.equal(f.sent.length, 1);
  assert.equal(f.sent[0].mail.to, "buyer@example.com");
  assert.equal(f.sent[0].companyId, "memco");
  assert.equal(f.data.get(ref.path).count, 1);
  assert.equal(f.data.get(ref.path).nextAt.toISOString(), "2026-12-28T05:00:00.000Z");
  assert.equal(f.data.get(mirror.path).status, "outlook_pending");
});

test("paid, converted, deleted, zero or revised proformas are stopped", async () => {
  assert.equal(proformaStopReason({finalTotal: 0}), "no_amount");
  assert.equal(proformaStopReason({status: "Paid", finalTotal: 100}), "paid");
  assert.equal(proformaStopReason({isDeleted: true}), "proforma_missing");
  assert.equal(proformaStopReason({status: "Converted", finalTotal: 100}), "converted");
  const f = fixture();
  await f.worker.scheduleProforma({proforma: await f.proforma.get(), mail: f.mail});
  f.data.set("companies/memco/proforma_invoices/pi-r2", {referenceProformaId: "pi"});
  f.advance(2);
  const ref = f.worker.jobs.doc(keyFor(KINDS.proforma, "pi"));
  await f.worker.process(ref);
  assert.equal(f.sent.length, 0);
  assert.equal(f.data.get(ref.path).state, "completed");
  assert.equal(f.data.get(ref.path).reason, "revised");
});

test("greetings deduplicate per recipient and never revive cancellation", async () => {
  const f = fixture();
  const args = {companyId: "memco", to: "Buyer@EXAMPLE.com;buyer@example.com,other@example.com", completedAt: f.now()};
  await Promise.all([f.worker.scheduleGreetings(args), f.worker.scheduleGreetings(args)]);
  const ref = f.worker.jobs.doc(keyFor(KINDS.greeting, "buyer@example.com"));
  const other = f.worker.jobs.doc(keyFor(KINDS.greeting, "other@example.com"));
  assert.equal(f.data.get(ref.path).mail.to, "buyer@example.com");
  assert.equal(f.data.get(other.path).mail.to, "other@example.com");
  assert.equal(f.data.get(ref.path).mail.cc, "");
  assert.equal(f.data.get(ref.path).nextAt.toISOString(), "2027-01-22T05:00:00.000Z");
  await f.worker.control(ref.id, "cancel");
  await f.worker.scheduleGreetings(args);
  f.advance(30);
  await f.worker.process(ref);
  await f.worker.process(other);
  assert.equal(f.sent.length, 1);
  assert.equal(f.sent[0].mail.to, "other@example.com");
  assert.equal(f.data.get(other.path).nextAt.toISOString(), "2027-02-22T05:00:00.000Z");
  assert.equal(f.data.get(ref.path).state, "cancelled");
});

test("paused jobs stay paused and uncertain send is never retried automatically", async () => {
  const f = fixture({sendError: true});
  await f.worker.scheduleProforma({proforma: await f.proforma.get(), mail: f.mail});
  const ref = f.worker.jobs.doc(keyFor(KINDS.proforma, "pi"));
  await f.worker.control(ref.id, "pause");
  f.advance(2);
  await f.worker.process(ref);
  assert.equal(f.sent.length, 0);
  await f.worker.control(ref.id, "resume");
  f.advance(2);
  await f.worker.process(ref);
  assert.equal(f.sent.length, 0); // Sunday deferred
  f.advance(1);
  await f.worker.process(ref);
  assert.equal(f.data.get(ref.path).state, "needs_review");
  await f.worker.process(ref);
  assert.equal(f.sent.length, 1);
  await assert.rejects(f.worker.control(ref.id, "resume"), /cannot be restarted/);
});
