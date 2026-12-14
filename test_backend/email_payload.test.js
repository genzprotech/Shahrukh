const test = require("node:test");
const assert = require("node:assert/strict");
const {
  MAX_SINGLE_ATTACHMENT_BYTES,
  MAX_TOTAL_ATTACHMENT_BYTES,
  validateMailPayload,
} = require("../backend/email_payload");

function mailPayload(attachments) {
  return {
    to: "customer@example.com",
    subject: "Quotation",
    body: "Please see attached.",
    attachments,
  };
}

function attachment(size, filename = "quotation.pdf") {
  return {filename, contentBase64: Buffer.alloc(size).toString("base64")};
}

test("validates the exact decoded Base64 size at the per-file boundary", () => {
  assert.doesNotThrow(() => validateMailPayload(mailPayload([attachment(MAX_SINGLE_ATTACHMENT_BYTES)])));
  assert.throws(
    () => validateMailPayload(mailPayload([attachment(MAX_SINGLE_ATTACHMENT_BYTES + 1)])),
    /20 MB or smaller/,
  );
});

test("rejects total attachments above the configured limit", () => {
  const perFileSize = MAX_TOTAL_ATTACHMENT_BYTES / 5;
  assert.doesNotThrow(() => validateMailPayload(mailPayload(Array.from({length: 5}, () => attachment(perFileSize)))));
  assert.throws(
    () => validateMailPayload(mailPayload([...Array.from({length: 5}, () => attachment(perFileSize)), attachment(1)])),
    /25 MB or less total/,
  );
});

test("rejects invalid Base64 and empty attachments", () => {
  assert.throws(() => validateMailPayload(mailPayload([{filename: "bad", contentBase64: "not-base64"}])), /valid Base64/);
  assert.throws(() => validateMailPayload(mailPayload([{filename: "bad", contentBase64: "a=b="}])), /valid Base64/);
  assert.throws(
    () => validateMailPayload(mailPayload([{filename: "empty.pdf", contentBase64: ""}])),
    /empty\.pdf is empty/,
  );
});

test("keeps or infers the attachment content type", () => {
  const mail = validateMailPayload(mailPayload([
    attachment(10),
    attachment(10, "sheet.xlsx"),
    {...attachment(10, "sheet.xlsx"), contentType: "application/vnd.ms-excel"},
  ]));
  assert.deepEqual(mail.attachments.map((item) => item.contentType), [
    "application/pdf",
    "application/octet-stream",
    "application/vnd.ms-excel",
  ]);
});
