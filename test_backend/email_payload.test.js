const test = require("node:test");
const assert = require("node:assert/strict");
const {MAX_SINGLE_ATTACHMENT_BYTES, validateMailPayload} = require("../backend/email_payload");

const mail = (attachments) => ({to: "customer@example.com", subject: "Quotation", body: "Please see attached.", attachments});
const attachment = (size) => ({filename: "quotation.pdf", contentBase64: Buffer.alloc(size).toString("base64")});

test("validates decoded Base64 size per attachment", () => {
  assert.doesNotThrow(() => validateMailPayload(mail([attachment(MAX_SINGLE_ATTACHMENT_BYTES)])));
  assert.throws(() => validateMailPayload(mail([attachment(MAX_SINGLE_ATTACHMENT_BYTES + 1)])), /20 MB or smaller/);
});

test("rejects invalid Base64 and total attachment overflow", () => {
  assert.throws(() => validateMailPayload(mail([{filename: "bad", contentBase64: "not-base64"}])), /valid Base64/);
  assert.throws(() => validateMailPayload(mail(Array.from({length: 2}, () => attachment(13 * 1024 * 1024)))), /25 MB or less/);
});
