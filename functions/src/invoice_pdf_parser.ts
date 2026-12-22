/* eslint-disable max-len */

/** Fields read from the text of an e-invoice, E-Way bill or tax invoice PDF. */
export type InvoicePdfFields = {
  invoiceNumber: string;
  invoiceDate: string;
  customerName: string;
  customerGstin: string;
  placeOfSupply: string;
  irn: string;
  ackNo: string;
  ewayBillNumber: string;
  transporterName: string;
  poNumber: string;
  totalValue: string;
};

const GSTIN = "\\d{2}[A-Z]{5}\\d{4}[A-Z][A-Z\\d]Z[A-Z\\d]";

/**
 * Returns the first capture group of a pattern, or a blank string.
 * @param {string} text source text
 * @param {RegExp} pattern pattern with one capture group
 * @return {string}
 */
function pick(text: string, pattern: RegExp): string {
  return (text.match(pattern)?.[1] ?? "").trim();
}

/**
 * Converts a DD-MM-YYYY date (also with / or .) to YYYY-MM-DD.
 * @param {string} value source date
 * @return {string}
 */
function isoDate(value: string): string {
  const [day, month, year] = value.split(/[-/.]/);
  if (!year || Number(month) < 1 || Number(month) > 12 || Number(day) < 1 || Number(day) > 31) return "";
  return `${year}-${month}-${day}`;
}

/**
 * Reads the invoice fields out of extracted PDF text.
 * @param {string} text text of all pages
 * @param {string} companyGstin GSTIN of the seller, never returned as customer
 * @return {InvoicePdfFields}
 */
export function parseInvoicePdfText(text: string, companyGstin: string): InvoicePdfFields {
  const recipient = text.match(new RegExp(`Recipient[\\s\\S]{0,120}?GSTIN\\s*[:-]?\\s*(${GSTIN})[^\\n]*\\n([^\\n]+)`, "i"));
  const ownGstin = companyGstin.trim().toUpperCase();
  const gstins = text.match(new RegExp(`\\b${GSTIN}\\b`, "g")) ?? [];
  // Without the company GSTIN the first match may be the seller, so leave it blank.
  const otherGstin = ownGstin ? gstins.find((value) => value !== ownGstin) ?? "" : "";

  return {
    // The lookahead needs a digit, so a following label is not read as the number.
    invoiceNumber: pick(text, /(?:Document|Invoice) No\.?\s*[:-]?\s*((?=[A-Z/-]*\d)[A-Z0-9/-]+)/i),
    invoiceDate: isoDate(pick(text, /(?:Document|Invoice) Date\s*[:-]?\s*(\d{2}[-/.]\d{2}[-/.]\d{4})/i)),
    customerName: (recipient?.[2] ?? "").trim(),
    customerGstin: recipient?.[1].toUpperCase() ?? otherGstin,
    placeOfSupply: pick(text, /Place of Supply\s*[:-]?\s*(?:\d{2}\s*-\s*)?([A-Z&][A-Z& ]*?)(?=\s*(?:Document|\d|[\n\t]|$))/i),
    // The 64 character IRN is often printed over two lines.
    irn: pick(text, /\bIRN\s*[:-]?\s*((?:[a-f0-9][\s-]*){64})/i).replace(/[\s-]/g, "").toLowerCase(),
    ackNo: pick(text, /Ack\.?\s*No\.?\s*[:-]?\s*(\d{10,20})/i),
    ewayBillNumber: pick(text, /E-?Way Bill No\.?\s*[:-]?\s*(\d{4} ?\d{4} ?\d{4})\b/i).replace(/ /g, ""),
    transporterName: pick(text, /Transporter\s*[:-]?\s*[A-Z0-9]+\s*-\s*([^\n\t]+)/i),
    poNumber: pick(text, /\bPO No\.?\s*[:-]*\s*((?=[A-Z/-]*\d)[A-Z0-9/-]+)/i),
    totalValue: pick(text, /Value of Goods\s*[:-]?\s*([\d,]+\.\d{2})/i).replace(/,/g, ""),
  };
}
