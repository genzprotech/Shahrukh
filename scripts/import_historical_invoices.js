#!/usr/bin/env node
/**
 * Bulk historical invoice importer for memco-erp-local (company: memco-demo).
 * Reads normalized JSON from reconcile_historical_invoices.py.
 * Usage: node scripts/import_historical_invoices.js <historical_invoices.json>
 */

const fs = require("fs");
const admin = require("firebase-admin");

const PROJECT_ID = process.env.GCLOUD_PROJECT || "memco-erp-local";
const COMPANY_ID = process.env.COMPANY_ID || "memco-demo";
const INPUT_PATH = process.argv[2];

if (!INPUT_PATH) {
  throw new Error(
    "Usage: node scripts/import_historical_invoices.js <historical_invoices.json>"
  );
}

if (!process.env.FIRESTORE_EMULATOR_HOST) {
  throw new Error("FIRESTORE_EMULATOR_HOST must be set for local import.");
}

admin.initializeApp({ projectId: PROJECT_ID });
const db = admin.firestore();

function normName(s) {
  return String(s || "")
    .trim()
    .toLowerCase()
    .replace(/\s+/g, " ");
}

async function main() {
  const payload = JSON.parse(fs.readFileSync(INPUT_PATH, "utf8"));
  const records = payload.records || [];

  const companyRef = db.collection("companies").doc(COMPANY_ID);

  // Load existing customers for matching
  const custSnap = await companyRef.collection("customers").get();
  const customerMap = new Map();
  for (const doc of custSnap.docs) {
    const data = doc.data();
    const key = normName(data.name || data.customerName);
    if (key) customerMap.set(key, { id: doc.id, ...data });
  }

  // Load existing locks to ensure idempotency
  const lockSnap = await companyRef.collection("invoice_number_locks").get();
  const existingLocks = new Set(lockSnap.docs.map((d) => d.id));

  let imported = 0;
  let skippedExisting = 0;
  let matchedCustomers = 0;
  let unmatchedCustomers = 0;

  const BATCH_SIZE = 150; // 150 * 3 = 450 writes (< 500 limit)
  for (let i = 0; i < records.length; i += BATCH_SIZE) {
    const chunk = records.slice(i, i + BATCH_SIZE);
    const batch = db.batch();
    let opsInBatch = 0;

    for (const r of chunk) {
      const sanitizedNo = String(r.invoiceNumber).replace(/\//g, "_");
      const lockId = `${r.financialYear}_${sanitizedNo}`;

      if (existingLocks.has(lockId)) {
        skippedExisting++;
        continue;
      }
      existingLocks.add(lockId);

      const cust = customerMap.get(normName(r.customerName));
      if (cust) matchedCustomers++;
      else unmatchedCustomers++;

      const invoiceRef = companyRef.collection("tax_invoices").doc();
      const lockRef = companyRef.collection("invoice_number_locks").doc(lockId);
      const ledgerRef = companyRef.collection("outstanding_ledger").doc(invoiceRef.id);

      const now = admin.firestore.FieldValue.serverTimestamp();
      const basic = r.basicValue != null ? r.basicValue : r.totalValue;
      const gst = r.gstValue != null ? r.gstValue : 0;

      batch.set(invoiceRef, {
        id: invoiceRef.id,
        companyId: COMPANY_ID,
        invoiceType: "DOMESTIC",
        status: "FINAL",
        invoiceNumber: r.invoiceNumber,
        financialYear: r.financialYear,
        invoiceDate: r.invoiceDate,
        customerId: cust ? cust.id : null,
        customerName: r.customerName,
        billToName: r.customerName,
        billToState: r.state || "",
        billToAddress: r.location || "",
        billToContactPerson: r.contactPerson || "",
        billToMobile: r.mobile || "",
        billToEmail: r.email || "",
        poNumber: r.poNumber || "",
        poDate: r.poDate || "",
        items: [
          {
            productName: r.productDescription || "Historical Item",
            description: r.productDescription || "",
            machineSerialNo: r.machineSerialNo || "",
            quantity: 1,
            qtyRaw: r.qtyRaw || "",
            unitPrice: r.eachValue != null ? r.eachValue : basic,
            taxableValue: basic,
            gstAmount: gst,
            totalAmount: r.totalValue,
            trackInventory: false,
          },
        ],
        totals: {
          totalTaxable: basic,
          totalGst: gst,
          grandTotal: r.totalValue,
        },
        paymentStatus: r.paymentStatus,
        hasMissingPaymentInfo: Boolean(r.hasMissingPaymentInfo),
        amountReceived: r.recAmount,
        amountOutstanding: r.balAmount,
        recordedBalance: r.balAmount,
        remarks: r.remarks || "",
        moBy: r.moBy || "",
        inventoryPosted: false,
        emailSent: false,
        autoEmailDisabled: true,
        isHistoricalImport: true,
        excludeFromDuplicateReporting: true,
        sourceSheet: r.sheet,
        sourceRow: r.row,
        isCancelled: false,
        isActive: true,
        isDeleted: false,
        createdAt: now,
        createdBy: "historical_import",
        updatedAt: now,
        updatedBy: "historical_import",
      });

      batch.set(lockRef, {
        invoiceNumber: r.invoiceNumber,
        financialYear: r.financialYear,
        invoiceId: invoiceRef.id,
        isHistoricalImport: true,
        isActive: true,
        isDeleted: false,
        createdAt: now,
        createdBy: "historical_import",
      });

      batch.set(ledgerRef, {
        invoiceId: invoiceRef.id,
        customerId: cust ? cust.id : null,
        customerName: r.customerName,
        invoiceNumber: r.invoiceNumber,
        financialYear: r.financialYear,
        invoiceDate: r.invoiceDate,
        invoiceType: "DOMESTIC",
        currency: "INR",
        exchangeRate: 1.0,
        totalAmount: r.totalValue,
        amountReceived: r.recAmount,
        amountOutstanding: r.balAmount,
        baseTotalAmount: r.totalValue,
        baseAmountReceived: r.recAmount,
        baseAmountOutstanding: r.balAmount,
        status: r.paymentStatus,
        hasMissingPaymentInfo: Boolean(r.hasMissingPaymentInfo),
        isHistoricalImport: true,
        excludeFromDuplicateReporting: true,
        createdAt: now,
        createdBy: "historical_import",
      });

      opsInBatch += 3;
      imported++;
    }

    if (opsInBatch > 0) {
      await batch.commit();
    }
  }

  console.log(
    JSON.stringify(
      {
        projectId: PROJECT_ID,
        companyId: COMPANY_ID,
        totalInput: records.length,
        imported,
        skippedExisting,
        customersLoaded: custSnap.size,
        matchedCustomers,
        unmatchedCustomers,
      },
      null,
      2
    )
  );
}

main().catch((err) => {
  console.error(err);
  process.exit(1);
});
