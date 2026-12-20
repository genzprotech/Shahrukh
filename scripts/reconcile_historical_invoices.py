#!/usr/bin/env python3
"""Dry-run parser & reconciler for historical sales invoices (Apr 2025 - Nov 2026).

Usage: python3 scripts/reconcile_historical_invoices.py <sales_workbook.xlsx> [output.json]
"""

import datetime
import json
import re
import sys
from collections import defaultdict
from pathlib import Path
import openpyxl

START_DATE = datetime.date(2025, 4, 1)
END_DATE = datetime.date(2026, 11, 30)

HEADER_ALIASES = {
    "sr_no": ["SR.NO.", "SR.NO", "SR NO"],
    "inv_no": ["INV.NO", "INV.NO.", "INV NO", "INVOICE NO"],
    "date": ["DATE", "INV DATE"],
    "customer": ["CUSTOMER NAME", "CUSTOMER"],
    "location": ["LOCATION"],
    "state": ["STATE"],
    "po_no": ["PO / PI NO", "PO/PI NO", "PO NO"],
    "po_date": ["PO DATE"],
    "product": ["PRODUCT DESCRIPTION", "DESCRIPTION"],
    "serial_no": ["M/C SERIAL NO", "SERIAL NO"],
    "mo_by": ["M.O. BY", "M. O. BY", "MO BY"],
    "qty": ["QTY", "QUANTITY"],
    "each_value": ["EACH VALUE", "RATE"],
    "basic_value": ["BASIC VALUE", "TAXABLE VALUE"],
    "gst_value": ["18% GST", "GST", "GST AMOUNT"],
    "total_value": ["TOTAL VALUE", "TOTAL"],
    "rec_amount": ["REC AMOUNT", "REC"],
    "bal_amount": ["BAL AMOUNT", "BAL"],
    "rec_date": ["REC DATE"],
    "rec_bal_status": ["REC/BAL"],
    "contact_person": ["CONTACT PERSON NAME"],
    "mobile": ["MOB NO", "MOBILE"],
    "email": ["E MAIL ID", "EMAIL ID", "EMAIL"],
    "remarks": ["REMARKS"],
}


def norm_header(val):
    if val is None:
        return ""
    return re.sub(r"\s+", " ", str(val).strip().upper())


def parse_date(val):
    if val is None or str(val).strip() == "":
        return None
    if isinstance(val, datetime.datetime):
        return val.date()
    if isinstance(val, datetime.date):
        return val
    s = str(val).strip()
    # Fix 3-digit year typos like 14.04.025 -> 14.04.2025
    m_typo = re.match(r"^(\d{2}[./]\d{2}[./])0(\d{2})$", s)
    if m_typo:
        s = f"{m_typo.group(1)}20{m_typo.group(2)}"
    for fmt in ("%d.%m.%Y", "%d/%m/%Y", "%Y-%m-%d", "%d-%m-%Y", "%d.%m.%y", "%d/%m/%y"):
        try:
            return datetime.datetime.strptime(s, fmt).date()
        except ValueError:
            continue
    return None


def parse_num(val):
    if val is None:
        return None
    if isinstance(val, (int, float)):
        return float(val)
    s = str(val).strip().replace(",", "")
    if s == "" or s == "-":
        return None
    try:
        return float(s)
    except ValueError:
        return None


def get_fy(d: datetime.date) -> str:
    if d.month >= 4:
        return f"{d.year}-{str(d.year + 1)[-2:]}"
    return f"{d.year - 1}-{str(d.year)[-2:]}"


def map_headers(row):
    col_map = {}
    for idx, cell in enumerate(row):
        nh = norm_header(cell)
        if not nh:
            continue
        for key, aliases in HEADER_ALIASES.items():
            if nh in aliases:
                if key == "basic_value" or key not in col_map:
                    col_map[key] = idx
    return col_map


def main():
    if len(sys.argv) < 2:
        sys.exit("Usage: reconcile_historical_invoices.py <sales_workbook.xlsx> [output.json]")
    excel_path = sys.argv[1]
    out_path = sys.argv[2] if len(sys.argv) > 2 else "/tmp/historical_invoices_dryrun.json"
    wb = openpyxl.load_workbook(excel_path, read_only=True, data_only=True)

    records = []
    discrepancies = {
        "math_basic_plus_gst_mismatch": [],
        "math_rec_plus_bal_mismatch": [],
        "missing_payment_info": [],
        "duplicate_in_same_fy": [],
        "duplicate_across_fys": [],
        "unparseable_dates": [],
        "missing_customer": [],
    }

    seen_by_fy = defaultdict(list)
    seen_global = defaultdict(list)
    sheet_stats = []

    for sheet_name in wb.sheetnames:
        ws = wb[sheet_name]
        col_map = None
        sheet_count = 0
        sheet_total = 0.0
        sheet_rec = 0.0
        sheet_bal = 0.0

        for r_idx, row in enumerate(ws.iter_rows(values_only=True), start=1):
            if col_map is None:
                candidate = map_headers(row)
                if "inv_no" in candidate and "date" in candidate:
                    col_map = candidate
                continue

            def get(k):
                i = col_map.get(k)
                return row[i] if i is not None and i < len(row) else None

            inv_raw = get("inv_no")
            mo_raw = get("mo_by")
            if inv_raw is None or str(inv_raw).strip() == "":
                continue
            if mo_raw is not None and str(mo_raw).strip().upper() == "TOTAL":
                continue

            inv_no = str(inv_raw).strip()
            if isinstance(inv_raw, float) and inv_raw.is_integer():
                inv_no = str(int(inv_raw))

            date_raw = get("date")
            inv_date = parse_date(date_raw)
            if inv_date is None:
                discrepancies["unparseable_dates"].append({
                    "sheet": sheet_name, "row": r_idx, "inv_no": inv_no, "raw_date": str(date_raw)
                })
                continue

            if not (START_DATE <= inv_date <= END_DATE):
                continue

            # Exclude cancelled zero-value invoice 0536 in Sales Sep 25
            if sheet_name == "Sales Sep 25" and inv_no == "0536":
                continue

            fy = get_fy(inv_date)
            customer = str(get("customer") or "").strip()
            if not customer:
                discrepancies["missing_customer"].append({"sheet": sheet_name, "row": r_idx, "inv_no": inv_no})

            basic = parse_num(get("basic_value"))
            gst = parse_num(get("gst_value"))
            total = parse_num(get("total_value")) or 0.0
            rec = parse_num(get("rec_amount"))
            bal = parse_num(get("bal_amount"))
            rec_bal_flag = str(get("rec_bal_status") or "").strip()

            # Check math: basic + gst vs total
            if basic is not None and gst is not None:
                if abs((basic + gst) - total) > 1.0:
                    discrepancies["math_basic_plus_gst_mismatch"].append({
                        "sheet": sheet_name, "inv_no": inv_no, "basic": basic, "gst": gst, "total": total
                    })

            # Distinguish missing payment info vs unpaid (missing when both numeric REC and BAL are None)
            if rec is None and bal is None:
                payment_status = "MISSING_PAYMENT_INFO"
                discrepancies["missing_payment_info"].append({
                    "sheet": sheet_name, "inv_no": inv_no, "customer": customer, "total": total
                })
                rec_val = 0.0
                bal_val = total
            else:
                rec_val = rec if rec is not None else 0.0
                bal_val = bal if bal is not None else max(0.0, total - rec_val)
                if rec is not None and bal is not None and abs((rec + bal) - total) > 1.0:
                    discrepancies["math_rec_plus_bal_mismatch"].append({
                        "sheet": sheet_name, "inv_no": inv_no, "rec": rec, "bal": bal, "total": total
                    })
                if bal_val <= 0.01 and total > 0:
                    payment_status = "PAID"
                elif rec_val > 0 and bal_val > 0.01:
                    payment_status = "PARTIAL"
                else:
                    payment_status = "UNPAID"

            # Uniqueness checks
            fy_key = (fy, inv_no)
            if fy_key in seen_by_fy:
                discrepancies["duplicate_in_same_fy"].append({
                    "fy": fy, "inv_no": inv_no, "sheet": sheet_name, "prev_sheets": seen_by_fy[fy_key]
                })
            seen_by_fy[fy_key].append(sheet_name)

            if inv_no in seen_global and any(f != fy for f, _ in seen_global[inv_no]):
                discrepancies["duplicate_across_fys"].append({
                    "inv_no": inv_no, "fy": fy, "sheet": sheet_name, "prev": seen_global[inv_no]
                })
            seen_global[inv_no].append((fy, sheet_name))

            sheet_count += 1
            sheet_total += total
            sheet_rec += rec_val
            sheet_bal += bal_val

            records.append({
                "sheet": sheet_name,
                "row": r_idx,
                "invoiceNumber": inv_no,
                "financialYear": fy,
                "invoiceDate": inv_date.isoformat(),
                "customerName": customer,
                "location": str(get("location") or "").strip(),
                "state": str(get("state") or "").strip(),
                "poNumber": str(get("po_no") or "").strip(),
                "poDate": parse_date(get("po_date")).isoformat() if parse_date(get("po_date")) else "",
                "productDescription": str(get("product") or "").strip(),
                "machineSerialNo": str(get("serial_no") or "").strip(),
                "moBy": str(mo_raw or "").strip(),
                "qtyRaw": str(get("qty") or "").strip(),
                "eachValue": parse_num(get("each_value")),
                "basicValue": basic,
                "gstValue": gst,
                "totalValue": total,
                "recAmount": rec_val,
                "balAmount": bal_val,
                "paymentStatus": payment_status,
                "hasMissingPaymentInfo": payment_status == "MISSING_PAYMENT_INFO",
                "contactPerson": str(get("contact_person") or "").strip(),
                "mobile": str(get("mobile") or "").strip(),
                "email": str(get("email") or "").strip(),
                "remarks": str(get("remarks") or "").strip(),
            })

        if sheet_count > 0:
            sheet_stats.append({
                "sheet": sheet_name,
                "count": sheet_count,
                "totalValue": round(sheet_total, 2),
                "recAmount": round(sheet_rec, 2),
                "balAmount": round(sheet_bal, 2),
            })

    summary = {
        "period": f"{START_DATE.isoformat()} to {END_DATE.isoformat()}",
        "totalInvoices": len(records),
        "totalSalesValue": round(sum(r["totalValue"] for r in records), 2),
        "totalRecordedReceipts": round(sum(r["recAmount"] for r in records), 2),
        "totalOutstanding": round(sum(r["balAmount"] for r in records), 2),
        "paymentStatusBreakdown": {
            s: sum(1 for r in records if r["paymentStatus"] == s)
            for s in ["PAID", "PARTIAL", "UNPAID", "MISSING_PAYMENT_INFO"]
        },
        "discrepancyCounts": {k: len(v) for k, v in discrepancies.items()},
        "discrepancies": discrepancies,
        "sheetStats": sheet_stats,
    }

    Path(out_path).write_text(json.dumps({"summary": summary, "records": records}, indent=2))
    print(json.dumps(summary, indent=2))


if __name__ == "__main__":
    main()
