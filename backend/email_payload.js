const MAX_SINGLE_ATTACHMENT_BYTES = 20 * 1024 * 1024;
const MAX_TOTAL_ATTACHMENT_BYTES = 25 * 1024 * 1024;
const MAX_ATTACHMENTS = 10;

function stringValue(value) {
  return typeof value === "string" ? value.trim() : "";
}

function badRequest(message) {
  return Object.assign(new Error(message), {status: 400});
}

function base64ByteLength(value) {
  if (!value || value.length % 4 !== 0 || /[^A-Za-z0-9+/=]/.test(value) || (value.indexOf('=') >= 0 && !/={1,2}$/.test(value))) {
    throw badRequest("Attachment data must be valid Base64");
  }
  return Buffer.from(value, "base64").length;
}

function validateMailPayload(body) {
  const source = body && typeof body === "object" ? body : {};
  const attachments = Array.isArray(source.attachments) ? source.attachments : [];
  if (attachments.length > MAX_ATTACHMENTS) throw badRequest(`Attachments must be ${MAX_ATTACHMENTS} files or less`);

  let totalBytes = 0;
  const mailAttachments = attachments.map((item) => {
    if (!item || typeof item !== "object") throw badRequest("Each attachment must include valid data");
    const contentBase64 = stringValue(item.contentBase64);
    const bytes = base64ByteLength(contentBase64);
    if (bytes > MAX_SINGLE_ATTACHMENT_BYTES) throw badRequest("Each attachment must be 20 MB or smaller");
    totalBytes += bytes;
    return {
      filename: stringValue(item.filename) || "attachment",
      contentType: stringValue(item.contentType) || (String(item.filename || "").toLowerCase().endsWith(".pdf") ? "application/pdf" : "application/octet-stream"),
      contentBase64,
    };
  });
  if (totalBytes > MAX_TOTAL_ATTACHMENT_BYTES) throw badRequest("Attachments must be 25 MB or less total");

  const mail = {
    to: stringValue(source.to),
    cc: stringValue(source.cc),
    bcc: stringValue(source.bcc),
    subject: stringValue(source.subject),
    body: stringValue(source.body),
    attachments: mailAttachments,
  };
  if (!mail.to || !mail.subject || !mail.body) throw badRequest("Recipient, subject and message are required");
  return mail;
}

module.exports = {MAX_SINGLE_ATTACHMENT_BYTES, MAX_TOTAL_ATTACHMENT_BYTES, validateMailPayload};
