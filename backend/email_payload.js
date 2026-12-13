const MAX_SINGLE_ATTACHMENT_BYTES = 3 * 1024 * 1024 - 1;
const MAX_TOTAL_ATTACHMENT_BYTES = 15 * 1024 * 1024;
const MAX_ATTACHMENTS = 10;

function stringValue(value) {
  return typeof value === "string" ? value.trim() : "";
}

function badRequest(message) {
  return Object.assign(new Error(message), {status: 400});
}

function base64ByteLength(value) {
  if (!value) return 0;
  if (!/^(?:[A-Za-z0-9+/]{4})*(?:[A-Za-z0-9+/]{2}==|[A-Za-z0-9+/]{3}=)?$/.test(value)) {
    throw badRequest("Attachment data must be valid Base64");
  }
  return Buffer.from(value, "base64").length;
}

function validateMailPayload(body) {
  const source = body && typeof body === "object" ? body : {};
  const attachments = Array.isArray(source.attachments) ? source.attachments : [];
  if (attachments.length > MAX_ATTACHMENTS) {
    throw badRequest(`Attachments must be ${MAX_ATTACHMENTS} files or less`);
  }

  const mailAttachments = attachments.map((item) => {
    if (!item || typeof item !== "object") {
      throw badRequest("Each attachment must include valid data");
    }
    return {
      filename: stringValue(item.filename) || "attachment",
      contentBase64: stringValue(item.contentBase64),
    };
  });

  let totalBytes = 0;
  for (const item of mailAttachments) {
    const itemBytes = base64ByteLength(item.contentBase64);
    if (itemBytes === 0) {
      throw badRequest(`Attachment ${item.filename} is empty`);
    }
    if (itemBytes > MAX_SINGLE_ATTACHMENT_BYTES) {
      throw badRequest("Each attachment must be smaller than 3 MB");
    }
    totalBytes += itemBytes;
  }
  if (totalBytes > MAX_TOTAL_ATTACHMENT_BYTES) {
    throw badRequest("Attachments must be 15 MB or less total");
  }

  const mail = {
    to: stringValue(source.to),
    cc: stringValue(source.cc),
    bcc: stringValue(source.bcc),
    subject: stringValue(source.subject),
    body: stringValue(source.body),
    attachments: mailAttachments,
  };
  if (!mail.to || !mail.subject || !mail.body) {
    throw badRequest("Recipient, subject and message are required");
  }
  return mail;
}

module.exports = {
  MAX_SINGLE_ATTACHMENT_BYTES,
  MAX_TOTAL_ATTACHMENT_BYTES,
  validateMailPayload,
};
