/* eslint-disable max-len */

/** One product line of an uploaded invoice. */
export type InvoicePdfItem = {
  description: string;
  hsn: string;
  quantity: number;
  rate: number;
  taxableAmount: number;
  gstRate: number;
  gstAmount: number;
  total: number;
};

/** Fields read from the text of an e-invoice, E-Way bill or tax invoice PDF. */
export type InvoicePdfFields = {
  invoiceNumber: string;
  invoiceDate: string;
  customerName: string;
  customerGstin: string;
  billingAddress: string;
  shippingAddress: string;
  placeOfSupply: string;
  irn: string;
  ackNo: string;
  ackDate: string;
  ewayBillNumber: string;
  lrNumber: string;
  transporterName: string;
  poNumber: string;
  otherCharges: string;
  totalValue: string;
  items: InvoicePdfItem[];
};

// The e-invoice table wraps long words over two lines, such as "Transfor mer".
const WRAPPED_WORDS = ["Transformer", "Machine", "Potentiometer", "Welding", "For", "MEMCO", "Invertech"]
  .map((word) => ({word, pattern: new RegExp(`\\b${word.split("").join("\\s?")}\\b`, "gi")}));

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
 * Reads an amount such as 1,18,000.00.
 * @param {string} value source amount
 * @return {number}
 */
function amount(value: string): number {
  return Number(value.replace(/,/g, "")) || 0;
}

/**
 * Rounds an amount to two decimals.
 * @param {number} value source amount
 * @return {number}
 */
function round(value: number): number {
  return Number(value.toFixed(2));
}

/**
 * Joins the lines of an item description and repairs words split by wrapping.
 * @param {string} value source description
 * @return {string}
 */
function cleanDescription(value: string): string {
  const text = value.replace(/\s+/g, " ").trim();
  return WRAPPED_WORDS.reduce((result, {word, pattern}) =>
    result.replace(pattern, (match) => match.includes(" ") ? word : match), text);
}

/**
 * Reads the product lines: number, description, HSN, quantity, unit, rate,
 * discount, taxable amount and GST rate.
 * @param {string} text text of all pages
 * @return {InvoicePdfItem[]}
 */
function parseItems(text: string): InvoicePdfItem[] {
  const number = "([\\d,]+(?:\\.\\d+)?)";
  const row = new RegExp(
    `(?:^|\\n)\\d{1,3}\\s*\\n([\\s\\S]{3,220}?)\\n(\\d{4,8})\\s+${number}\\s+(?:NOS|PCS|SET|KG|KGS|MTR|UNIT|UNT)\\s+` +
    `${number}\\s+${number}\\s+${number}\\s+(\\d+(?:\\.\\d+)?)`, "gi");
  return [...text.matchAll(row)].map((match) => {
    const taxableAmount = amount(match[6]);
    const gstRate = Number(match[7]);
    const gstAmount = round(taxableAmount * gstRate / 100);
    return {
      description: cleanDescription(match[1]),
      hsn: match[2],
      quantity: amount(match[3]),
      rate: amount(match[4]),
      taxableAmount,
      gstRate,
      gstAmount,
      total: round(taxableAmount + gstAmount),
    };
  });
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

  // The address follows the name, up to the phone, email or item table.
  const addressBlock = text.match(new RegExp(`Recipient[\\s\\S]{0,120}?GSTIN\\s*[:-]?\\s*${GSTIN}[^\\n]*\\n[^\\n]+\\n([\\s\\S]{0,200}?)\\n(?:\\d{10}\\b|[^\\s@]+@|4\\.\\s*Details)`, "i"));
  const billingAddress = (addressBlock?.[1] ?? "").replace(/Place of Supply\s*:[^\n]+/gi, "").replace(/\s+/g, " ").trim();

  const items = parseItems(text);
  const itemsTotal = round(items.reduce((sum, item) => sum + item.total, 0));
  const totalValue = amount(pick(text, /Value of Goods\s*[:-]?\s*([\d,]+\.\d{2})/i)) || itemsTotal;
  const otherCharges = items.length > 0 ? round(totalValue - itemsTotal) : 0;

  return {
    // The lookahead needs a digit, so a following label is not read as the number.
    invoiceNumber: pick(text, /(?:Document|Invoice) No\.?\s*[:-]?\s*((?=[A-Z/-]*\d)[A-Z0-9/-]+)/i),
    invoiceDate: isoDate(pick(text, /(?:Document|Invoice) Date\s*[:-]?\s*(\d{2}[-/.]\d{2}[-/.]\d{4})/i)),
    customerName: (recipient?.[2] ?? "").trim(),
    customerGstin: recipient?.[1].toUpperCase() ?? otherGstin,
    billingAddress,
    shippingAddress: pick(text, /Place of Delivery\s*[:-]?\s*([^\n\t]+)/i) || billingAddress,
    placeOfSupply: pick(text, /Place of Supply\s*[:-]?\s*(?:\d{2}\s*-\s*)?([A-Z&][A-Z& ]*?)(?=\s*(?:Document|\d|[\n\t]|$))/i),
    // The 64 character IRN is often printed over two lines.
    irn: pick(text, /\bIRN\s*[:-]?\s*((?:[a-f0-9][\s-]*){64})/i).replace(/[\s-]/g, "").toLowerCase(),
    ackNo: pick(text, /Ack\.?\s*No\.?\s*[:-]?\s*(\d{10,20})/i),
    ackDate: pick(text, /Ack\.?\s*Date\s*[:-]?\s*([^\n\t]+)/i),
    ewayBillNumber: pick(text, /E-?Way Bill No\.?\s*[:-]?\s*(\d{4} ?\d{4} ?\d{4})\b/i).replace(/ /g, ""),
    lrNumber: pick(text, /\b(?:L\.?R\.?|Consignment|CN|Docket)\s*No\.?\s*[:-]?\s*((?=[A-Z/-]*\d)[A-Z0-9/-]{4,24})/i),
    transporterName: pick(text, /Transporter\s*[:-]?\s*[A-Z0-9]+\s*-\s*([^\n\t]+)/i),
    // A long PO number can continue as digits on the next line.
    poNumber: pick(text, /\bPO No\.?\s*[:-]*\s*((?=[A-Z/-]*\d)[A-Z0-9/-]+(?:\n\d{4,8}(?=\n|$))?)/i).replace(/\n/g, ""),
    otherCharges: otherCharges > 0 ? otherCharges.toFixed(2) : "",
    totalValue: totalValue > 0 ? totalValue.toFixed(2) : "",
    items,
  };
}
