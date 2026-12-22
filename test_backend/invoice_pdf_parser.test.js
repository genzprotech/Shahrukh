const test = require("node:test");
const assert = require("node:assert/strict");

// The parser is TypeScript, which older Node versions cannot load directly.
const skip = !process.features.typescript;
const parse = (text, gstin = "27AAAAA0000A1Z5") =>
  require("../functions/src/invoice_pdf_parser.ts").parseInvoicePdfText(text, gstin);

const irn = "0123456789abcdef".repeat(4);
const invoice = [
  `IRN : ${irn.slice(0, 40)}-`, irn.slice(40),
  "Ack No. : 112233445566778", "Document No. : INV/25-26/001",
  "Document Date : 05-02-2026",
  "Supplier", "GSTIN : 27AAAAA0000A1Z5", "Example Seller",
  "Recipient", "GSTIN : 29BBBBB1111B1Z4", "Acme Industries",
  "Place of Supply : KARNATAKA\tDocument Type : Tax Invoice",
  "PO No :- PO-42",
].join("\n");
const eway = [
  "E-Way Bill No : 1234 5678 9012", "Value of Goods : 1,18,000.00",
  "Transporter : 27CCCCC2222C1Z3 - Example Transport",
].join("\n");

test("reads e-invoice and E-Way bill fields", {skip}, () => {
  assert.deepEqual(parse(`${invoice}\n${eway}`), {
    invoiceNumber: "INV/25-26/001",
    invoiceDate: "2026-02-05",
    customerName: "Acme Industries",
    customerGstin: "29BBBBB1111B1Z4",
    placeOfSupply: "KARNATAKA",
    irn,
    ackNo: "112233445566778",
    ewayBillNumber: "123456789012",
    transporterName: "Example Transport",
    poNumber: "PO-42",
    totalValue: "118000.00",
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
