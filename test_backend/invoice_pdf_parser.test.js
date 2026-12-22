const test = require("node:test");
const assert = require("node:assert/strict");

// The parser is TypeScript, which older Node versions cannot load directly.
const skip = !process.features.typescript;
const parse = (text, gstin = "27AAAAA0000A1Z5") =>
  require("../functions/src/invoice_pdf_parser.ts").parseInvoicePdfText(text, gstin);

const irn = "0123456789abcdef".repeat(4);
const invoice = [
  `IRN : ${irn.slice(0, 40)}-`, irn.slice(40),
  "Ack No. : 112233445566778", "Ack Date : 05-02-2026 10:00:00", "Document No. : INV/25-26/001",
  "Document Date : 05-02-2026",
  "Supplier", "GSTIN : 27AAAAA0000A1Z5", "Example Seller",
  "Recipient", "GSTIN : 29BBBBB1111B1Z4", "Acme Industries",
  "Plot 1, Example Road", "Bengaluru 560001", "9000000000",
  "Place of Supply : KARNATAKA\tDocument Type : Tax Invoice",
  "PO No :- PO-42",
  "1", "Weldi", "ng Transfor", "mer For Model A", "85153100 2 NOS 40,000.00 0.00 80,000.00 18 0",
  "2", "Spare cable", "85444999 10 MTR 1,500.00 0 15,000.00 18 0",
].join("\n");
const eway = [
  "E-Way Bill No : 1234 5678 9012", "Value of Goods : 1,12,600.00", "LR No : LR-2001",
  "Transporter : 27CCCCC2222C1Z3 - Example Transport",
].join("\n");

test("reads e-invoice and E-Way bill fields", {skip}, () => {
  assert.deepEqual(parse(`${invoice}\n${eway}`), {
    invoiceNumber: "INV/25-26/001",
    invoiceDate: "2026-02-05",
    customerName: "Acme Industries",
    customerGstin: "29BBBBB1111B1Z4",
    billingAddress: "Plot 1, Example Road Bengaluru 560001",
    shippingAddress: "Plot 1, Example Road Bengaluru 560001",
    placeOfSupply: "KARNATAKA",
    irn,
    ackNo: "112233445566778",
    ackDate: "05-02-2026 10:00:00",
    ewayBillNumber: "123456789012",
    lrNumber: "LR-2001",
    transporterName: "Example Transport",
    poNumber: "PO-42",
    otherCharges: "500.00",
    totalValue: "112600.00",
    items: [
      {description: "Welding Transformer For Model A", hsn: "85153100", quantity: 2, rate: 40000,
        taxableAmount: 80000, gstRate: 18, gstAmount: 14400, total: 94400},
      {description: "Spare cable", hsn: "85444999", quantity: 10, rate: 1500,
        taxableAmount: 15000, gstRate: 18, gstAmount: 2700, total: 17700},
    ],
  });
});

test("never returns the company's own GSTIN as the customer", {skip}, () => {
  const text = "GSTIN 27AAAAA0000A1Z5\nGSTIN 29BBBBB1111B1Z4";
  assert.equal(parse(text).customerGstin, "29BBBBB1111B1Z4");
  assert.equal(parse("GSTIN 27AAAAA0000A1Z5").customerGstin, "");
  assert.equal(parse(text, "").customerGstin, "");
});

test("does not read a label as the invoice number", {skip}, () => {
  assert.equal(parse("Invoice No. Date\nINV-7").invoiceNumber, "");
  assert.equal(parse("nothing useful").invoiceNumber, "");
});

test("joins a wrapped PO number but not the next field", {skip}, () => {
  assert.equal(parse("PO No :- 450\n0000001\nTransport").poNumber, "4500000001");
  assert.equal(parse("PO No :- PO-42\nTransport").poNumber, "PO-42");
});
