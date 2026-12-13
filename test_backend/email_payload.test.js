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

function attachment(size) {
  return {
    filename: "quotation.pdf",
    contentBase64: Buffer.alloc(size).toString("base64"),
  };
}

test("validates the exact decoded Base64 size at the per-file boundary", () => {
  assert.doesNotThrow(() => validateMailPayload(mailPayload([
    attachment(MAX_SINGLE_ATTACHMENT_BYTES),
  ])));
  assert.throws(
    () => validateMailPayload(mailPayload([
      attachment(MAX_SINGLE_ATTACHMENT_BYTES + 1),
    ])),
    /smaller than 3 MB/,
  );
});

test("rejects total attachments above the configured limit", () => {
  const perFileSize = 2.5 * 1024 * 1024;
  assert.doesNotThrow(() => validateMailPayload(mailPayload(
    Array.from({length: 6}, () => attachment(perFileSize)),
  )));
  assert.throws(
    () => validateMailPayload(mailPayload(
      Array.from({length: 7}, () => attachment(perFileSize)),
    )),
    /15 MB or less total/,
  );
});

test("rejects empty attachments", () => {
  assert.throws(
    () => validateMailPayload(mailPayload([{filename: "empty.pdf", contentBase64: ""}])),
    /empty\.pdf is empty/,
  );
});
