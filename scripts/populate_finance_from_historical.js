#!/usr/bin/env node
/**
 * Populates `payments`, `outstanding`, and GST/TDS reconciliation fields
 * from the historically imported `tax_invoices` in memco-erp-local (memco-demo).
 * Idempotent: uses deterministic doc IDs (`hist_pay_${invoiceId}` and `${invoiceId}`).
 */

const admin = require("firebase-admin");

const PROJECT_ID = process.env.GCLOUD_PROJECT || "memco-erp-local";
const COMPANY_ID = process.env.COMPANY_ID || "memco-demo";

if (!process.env.FIRESTORE_EMULATOR_HOST) {
  throw new Error("FIRESTORE_EMULATOR_HOST must be set.");
}

admin.initializeApp({ projectId: PROJECT_ID });
const db = admin.firestore();

async function main() {
  const companyRef = db.collection("companies").doc(COMPANY_ID);
  const tiSnap = await companyRef
    .collection("tax_invoices")
    .where("isHistoricalImport", "==", true)
    .get();

  let paymentsCreated = 0;
  let outstandingSynced = 0;
  let gstFlagged = 0;

  const docs = tiSnap.docs;
  const BATCH_SIZE = 120; // <= 360 ops per batch

  for (let i = 0; i < docs.length; i += BATCH_SIZE) {
    const chunk = docs.slice(i, i + BATCH_SIZE);
    const batch = db.batch();

    for (const doc of chunk) {
      const d = doc.data();
      const invId = doc.id;
      const totals = d.totals || {};
      const grandTotal = Number(totals.grandTotal || 0);
      const basicTaxable = Number(totals.totalTaxable || 0);
      const gstBilled = Number(totals.totalGst || 0);
      const rec = Number(d.amountReceived || 0);
      const bal = Number(d.amountOutstanding || 0);
      const hasMissingPay = Boolean(d.hasMissingPaymentInfo);
      const invDate = d.invoiceDate ? new Date(d.invoiceDate) : new Date();
      const invTs = admin.firestore.Timestamp.fromDate(
        isNaN(invDate.getTime()) ? new Date() : invDate
      );

      const gstRatio = grandTotal > 0 ? gstBilled / grandTotal : 0;
      const gstOutstanding = Number((bal * gstRatio).toFixed(2));
      const basicOutstanding = Number((bal - gstOutstanding).toFixed(2));
      const reconciliationFlag = hasMissingPay
        ? "MISSING_PAYMENT_INFO"
        : gstBilled === 0 && grandTotal > 0
        ? "MISSING_TAX_INFO"
        : "RECONCILED";

      if (reconciliationFlag !== "RECONCILED") gstFlagged++;

      // 1. Payments Received (only if rec > 0)
      if (rec > 0) {
        const payRef = companyRef.collection("payments").doc(`hist_pay_${invId}`);
        batch.set(
          payRef,
          {
            companyId: COMPANY_ID,
            customerId: d.customerId || "",
            customerName: d.customerName || "",
            receiptNumber: `HIST-${d.financialYear || ""}-${d.invoiceNumber || invId}`,
            paymentDate: invTs,
            totalAmount: rec,
            allocatedAmount: rec,
            advanceAmount: 0,
            currency: "INR",
            exchangeRate: 1.0,
            amountInr: rec,
            paymentMode: "Historical Import",
            referenceNo: d.invoiceNumber || "",
            notes: `Historical receipt for ${d.invoiceNumber || ""}`,
            paymentType: "AGAINST_INVOICE",
            invoiceId: invId,
            invoiceNumber: d.invoiceNumber || "",
            isHistoricalImport: true,
            createdBy: "historical_import",
            createdByName: "Historical Import",
            createdAt: invTs,
          },
          { merge: true }
        );
        paymentsCreated++;
      }

      // 2. Outstanding Management (`outstanding` collection)
      const outRef = companyRef.collection("outstanding").doc(invId);
      batch.set(
        outRef,
        {
          invoiceId: invId,
          invoiceNumber: d.invoiceNumber || "",
          financialYear: d.financialYear || "",
          invoiceType: "DOMESTIC",
          customerId: d.customerId || "",
          customerName: d.customerName || "",
          invoiceDate: invTs,
          dueDate: invTs,
          currency: "INR",
          exchangeRate: 1.0,
          totalAmount: grandTotal,
          paidAmount: rec,
          outstandingAmount: bal,
          basicTaxableValue: basicTaxable,
          gstBilled,
          tdsDeducted: 0.0,
          tdsReceivable: 0.0,
          basicValueOutstanding: basicOutstanding,
          gstOutstanding,
          otherAdjustments: 0.0,
          reconciliationFlag,
          status: d.paymentStatus || (bal <= 0 ? "PAID" : rec > 0 ? "PARTIAL" : "UNPAID"),
          hasMissingPaymentInfo: hasMissingPay,
          contactPerson: d.billToContactPerson || "",
          mobile: d.billToMobile || "",
          email: d.billToEmail || "",
          isHistoricalImport: true,
        },
        { merge: true }
      );
      outstandingSynced++;

      // 3. GST/TDS fields on tax_invoices
      batch.set(
        doc.ref,
        {
          gstTdsReconciliation: {
            basicTaxableValue: basicTaxable,
            gstBilled,
            amountReceived: rec,
            balanceOutstanding: bal,
            tdsDeducted: 0.0,
            tdsReceivable: 0.0,
            basicValueOutstanding: basicOutstanding,
            gstOutstanding,
            otherAdjustments: 0.0,
            reconciliationFlag,
          },
        },
        { merge: true }
      );
    }

    await batch.commit();
  }

  console.log(
    JSON.stringify(
      {
        taxInvoicesProcessed: docs.length,
        paymentsCreated,
        outstandingSynced,
        gstFlagged,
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
