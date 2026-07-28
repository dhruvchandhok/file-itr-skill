# Form 26AS layout reference (structural only)

Hand-authored description of the `pdftotext -layout` render of the **Annual Tax Statement (Form 26AS)**
downloaded from the TRACES / e-filing portal, AY 2026-27.

**This file contains layout facts only: label strings, column headers, part ordering, status/remark
legends, and wrapping behaviour. It contains no PAN, name, TAN, account number, amount, or row count
from any real statement.** Fixture generators must synthesise all values; nothing here is a value.

Provenance: authored from observation of one real AY 2026-27 statement. Format is stable year to year;
key on the `PART-<n>` headers and column labels, not on absolute positions.

---

## 1. Extraction command

```
pdftotext -layout <file>.pdf out.txt
```

`-layout` is mandatory. Without it the nested deductor / transaction tables collapse and column
association is lost. The PDF is password-protected on download (PAN lowercase + DDMMYYYY birth date);
the parser consumes an already-unlocked PDF and must not attempt decryption.

## 2. Header and footer

Header band (page 1):

```
                                                     Data updated till DD-Mmm-YYYY
                                Annual Tax Statement
  Permanent Account Number (PAN)  <PAN>   Current Status of PAN  Active and Operative
  Financial Year  2025-26   Assessment Year  2026-27
  Name of Assessee   <NAME>
  Address of Assessee  <multi-line address>
```

`(All amount values are in INR)` is repeated above tabular parts. Every part carries a running
`Assessee PAN: <PAN>   Assessee Name: <NAME>   Assessment Year: 2026-27` band that interrupts
multi-row records and must be stripped before row assembly.

## 3. Part structure and ordering

Ten parts, always in this order; each is present even when empty, rendering the centred literal
`No Transactions Present` in the body, which the parser must read as "empty part", not a malformed row.

```
PART-I     Details of Tax Deducted at Source
PART-II    Details of Tax Deducted at Source for 15G / 15H
PART-III   Transactions under proviso to s.194B / first proviso to 194R(1) / proviso to 194S(1) / 194BA(2)
PART-IV    TDS u/s 194IA / 194IB / 194M / 194S (For Seller/Landlord/Contractor/Professional/VDA seller)
PART-V     Transactions under proviso to 194S(1) as per Form 26QE (For seller of virtual digital asset)
PART-VI    Details of Tax Collected at Source
PART-VII   Details of Paid Refund (source CPC TDS)
PART-VIII  TDS u/s 194IA / 194IB / 194M / 194S (For Buyer/Tenant/Payer/VDA buyer)
PART-IX    Transactions/Demand Payments under proviso to 194S(1) as per Form 26QE (For VDA buyer)
PART-X     TDS/TCS Defaults (Processing of Statements)
```

Distinction the parser must preserve: **PART-IV** is where the assessee is the payee (a landlord
receiving 194-IB TDS, a contractor receiving 194M, etc.); **PART-VIII** is where the assessee is the
payer (a tenant who deducted 194-IB, a buyer under 194-IA). They carry the same sections but opposite
roles; never merge them.

## 4. PART-I nested table shape (the primary TDS-credit source)

Two interleaved header rows per deductor. Outer (one per deductor):

```
Sr. No.   Name of Deductor   TAN of Deductor   Total Amount Paid/Credited   Total Tax Deducted #   Total TDS Deposited
```

Inner (one or more transaction rows under each deductor), header repeated per deductor block:

```
Sr. No.   Section 1   Transaction Date   Status of Booking*   Date of Booking   Remarks**   Amount Paid/Credited   Tax Deducted ##   TDS Deposited
```

- `Section 1` renders the bare section code: `192` (salary), `194` (dividend), `194K` (MF income),
  `194A` (interest), etc.
- The outer `Total Tax Deducted` is the sum of the inner `Tax Deducted` rows for that deductor.
- A deductor may appear with `Tax Deducted = 0.00` (dividend/MF below the deduction threshold); the row
  is still present. A payer who deducted **nothing** produces **no PART-I block at all**, so absence of
  an employer here is detectable only against an external salary list (Form 16 / AIS Annexure II).
- `TDS Deposited` (not `Tax Deducted`) is the amount actually available as credit.

## 5. PART-X defaults table

```
Sr. No.  Financial Year  Short Payment  Short Deduction/Collection  Interest on TDS/TCS Payments Default
         Interest on TDS/TCS Deduction/Collection Default  Late Filing Fee u/s 234E  Interest u/s 220(2)  Total Default
```

Populated only when a deductor's statement was processed with a default; normally `No Transactions
Present`. A non-empty PART-X against a deductor whose TDS the assessee is claiming is a credit-risk
signal (the deposit may be `Unmatched`).

## 6. Status of Booking legend (governs whether a credit is safe to claim)

```
U  Unmatched     Deductor has not deposited / furnished incorrect particulars. Credit reflects only on match.
M  Matched       Challan particulars matched with OLTAS.
P  Provisional   Government-deductor statements; becomes Final on PAO verification.
F  Final         Non-government deductor payment matched with the statement. This is the safe-to-claim state.
O  Overbooked    Amount over-claimed in the statement; Final credit only after correction/additional payment.
Z  Mismatch      Challan particulars not matched with OLTAS.
```

Only `F` (and `M`/`P` per their definitions) represent secured credit. A `U`, `O`, or `Z` row is a
credit the assessee should not rely on without follow-up; the parser must surface booking status per
transaction, never collapse it away.

## 7. Remarks legend

```
A Rectification of error in challan uploaded by bank      B Rectification in statement by deductor
D Rectification in Form 24G by Accounts Officer           E Rectification in challan by Assessing Officer
F Lower/No deduction certificate u/s 197                  G Reprocessing of statement
T Transporter                                             W (Part III) details as submitted by deductor
```

Remark `F` (s.197 lower/no-deduction certificate) explains a legitimately reduced or nil deduction and
must not be read as an under-deduction default.

## 8. Amount-column footnotes (do not double count)

```
#   Total Tax Deducted includes TDS, Surcharge and Education Cess
##  Tax Deducted includes TDS, Surcharge and Education Cess
+   Total Tax Collected includes TCS, Surcharge and Education Cess
*** Total TDS Deposited will NOT include amounts deposited as Fees and Interest
### "Total Amount Deposited other than TDS" includes Fees, Interest and Other
```

The TDS figures already fold in surcharge and cess; the parser must not re-gross them.

## 9. What 26AS is authoritative for, and what it is not

- **26AS is the authoritative source for TDS/TCS credit** (the note in AIS section on TDS defers to
  26AS/TRACES). Where 26AS and AIS disagree on a TDS figure, 26AS wins for the credit claimed.
- 26AS is **not** an income statement. It carries `Amount Paid/Credited` per deductor (a TDS base, not
  necessarily total income), SFT is **absent** (that lives in AIS), and capital-gains detail is absent.
- Structural absences a reconciliation must treat as expected: SFT (AIS), securities sale detail (AIS),
  foreign income, house-property income, anything with no TDS/TCS event.
