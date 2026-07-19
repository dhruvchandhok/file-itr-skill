# AIS / TIS layout reference (structural only)

Hand-authored description of the `pdftotext -layout` render of an Annual Information Statement (AIS) and
Taxpayer Information Summary (TIS) downloaded from incometax.gov.in, AY 2026-27.

**This file contains layout facts only: label strings, column headers, section ordering, and wrapping
behaviour. It contains no amounts, names, PANs, account numbers, or row counts from any real document.**
Fixture generators must synthesise all values; nothing here is a value.

Provenance: authored from observation of one real AY 2026-27 statement. Format is stable year to year but
carries no version stamp in the PDF, so treat section ordering as observed-not-guaranteed and key on labels.

---

## 1. Extraction command

```
pdftotext -layout <file>.pdf out.txt
```

`-layout` is mandatory. Without it the securities table collapses and column association is lost. Both AIS
and TIS are password-protected on download (PAN lowercase + DDMMYYYY birth date); the parser consumes an
already-unlocked PDF and must not attempt decryption.

## 2. The JSON download is not an alternative

The portal also offers a `.json` download named `<PAN>_<AY>_AIS_<DDMMYYYY>.json`. It is **not** JSON. It is
a 32-hex-character IV followed by a base64 ciphertext body, decryptable only by the AIS Desktop Utility.
Detection: file begins with `^[0-9a-f]{32}` and does not parse as JSON. Parsers must detect and reject it
rather than attempting to read it.

## 3. TIS structure

Page 1 is a summary table. Header row:

```
SR. NO.   INFORMATION CATEGORY   PROCESSED BY SYSTEM   ACCEPTED BY TAXPAYER/ CONFIRMED BY SOURCE
```

Both value columns wrap across 3-4 physical lines in the header; the data rows are single-line.
Information categories observed, in this order (not all present for every taxpayer):

```
Salary
Dividend
Interest from savings bank
Interest from deposit
Sale of securities and units of mutual fund
Purchase of securities and units of mutual funds
Miscellaneous payment
```

Remaining pages repeat each category as an "Annexure to Taxpayer Information Summary (TIS)" block, with a
per-source breakdown carrying this header:

```
SR. NO.   PART   INFORMATION DESCRIPTION   INFORMATION SOURCE   AMOUNT DESCRIPTION   REPORTED BY SOURCE   PROCESSED BY SYSTEM   ACCEPTED BY TAXPAYER/ CONFIRMED BY SOURCE
```

`PART` takes values `Other`, `SFT`, `TDS/ TCS` (note the space after the slash; it wraps as `TDS/` then `TCS`).
`INFORMATION SOURCE` is `<ENTITY NAME> (<TAN or PAN.CODE>)` and wraps freely across lines.

**Three-value semantics.** `Reported by Source` is raw. `Processed by System` is post-deduplication.
`Accepted by Taxpayer / Confirmed by Source` is post-feedback. Where a value has been deduplicated away,
`Processed by System` renders as a bare `-`, not `0`. The parser must treat `-` as "suppressed", distinct
from zero.

## 4. AIS structure

Header block on every page:

```
PAN   Name   Financial Year
```

Footer on every page:

```
Download ID : <id>          IP Address :
Generation Date : DD/MM/YYYY, HH:MM:SS                    Page N of M
```

Page-break furniture (`Download ID`, `Generation Date`, the `PAN / Name / Financial Year` band, and repeated
`SR. NO.` header rows) interrupts multi-line records and must be stripped before row assembly.

### Part B1 - tax deducted or collected at source

Grouped under sub-headings `Salary`, `Dividend`, and similar. Two nested tables per source.

Outer:
```
SR. NO.   INFORMATION CODE   INFORMATION DESCRIPTION   INFORMATION SOURCE   COUNT   AMOUNT
```
Inner:
```
SR. NO.   QUARTER   DATE OF PAYMENT/CREDIT   AMOUNT PAID/CREDITED   TDS DEDUCTED   TDS DEPOSITED   STATUS
```

For 194K and other collection codes the inner header instead reads
`DATE OF RECEIPT/ DEBIT | AMOUNT RECEIVED/DEBITED | TAX COLLECTED | TCS DEPOSITED | STATUS`.

`INFORMATION CODE` values observed: `TDS-192`, `TDS-194`, `TDS-194K`, `TDS-Ann.II-SAL`.
`QUARTER` renders as `Q1(Apr-Jun)`, `Q2(Jul-Sep)`, `Q3(Oct-Dec)`, `Q4(Jan-Mar)`.
`STATUS` is `Active` on live rows; inactive/superseded rows also occur and must be excluded.

A boilerplate note follows the section, beginning `Note - If there is variation between the TDS/TCS
information as displayed in Form26AS on TRACES portal`. It states 26AS prevails over AIS for TDS.

### The salary double-entry (structural, and the highest-value parse target)

Salary appears **twice** under different information codes:

- `TDS-Ann.II-SAL` / "Salary (TDS Annexure II)" - gross salary reported by the employer
- `TDS-192` / "Salary received (Section 192)" - quarterly rows carrying actual tax deducted

These are separate blocks, in different parts of the document, keyed by the same employer name and TAN.
An employer present in Annexure II with **no** corresponding `TDS-192` block deducted no tax. There is no
explicit marker for this; it is detectable only by set difference between the two employer lists.

### Part B2 - specified financial transaction (SFT)

Outer header identical to B1. Inner header varies by SFT code:

```
SFT-015 (dividend)        SR. NO. | REPORTED ON | DIVIDEND AMOUNT | STATUS
SFT-016 (interest)        SR. NO. | REPORTED ON | ACCOUNT NUMBER | ACCOUNT TYPE | INTEREST AMOUNT | STATUS
SFT-006 (credit card)     SR. NO. | REPORTED ON | ... | Total payment
SFT-017 / SFT-17-LES(M)   the securities table, see below
```

`SFT-016` renders with a suffix in the information code: `SFT-016(SB)` for savings, and a separate block
headed `Interest from deposit` for term deposits. `ACCOUNT TYPE` is `Saving` or `Term Deposit`.

**SFT-006 is a payment, not income.** It reports aggregate credit-card settlement under
"Miscellaneous payment". A parser that sums SFT rows into income will wrongly inflate total income by it.

**Dividend appears under both SFT-015 and TDS-194 for the same company**, sometimes with different amounts
(the SFT figure and the TDS-base figure need not agree). The `Processed by System` column resolves which one
survives deduplication; the other renders `-`.

### The securities table (SFT-17-LES(M))

The widest table in the document. Header, wrapping across two physical lines:

```
SR. NO. | DATE OF SALE/ TRANSFER | SECURITY NAME (SECURITY CODE) | SECURITY CLASS | DEBIT TYPE |
CREDIT TYPE | ASSET TYPE | QUANTITY | SALE PRICE PER UNIT | SALES CONSIDERATION |
COST OF ACQUISITION | UNIT FMV | FAIR MARKET VALUE | INDEXED COST OF ACQUISITION | STATUS
```

Row characteristics that a fixture must reproduce:

- `SECURITY NAME` embeds the ISIN in parentheses and **wraps onto the following line** for long names. The
  ISIN may land on either line. Row assembly must join before field extraction.
- `SECURITY CLASS` is `Listed Equity Share` and itself wraps (`Listed` on the row line, `Equity Share` on the
  continuation).
- `ASSET TYPE` is `Short term` or `Long term`, also wrapping (`Short` / `term`).
- `DEBIT TYPE` and `CREDIT TYPE` are each `Market` or `Off`. A single disposal can appear as two rows, one
  `Market/Market` and one `Market/Off`, which is a split delivery and **not** a duplicate. Quantity must be
  summed, not deduplicated.
- **`UNIT FMV` and `FAIR MARKET VALUE` are populated on EVERY row**, including short-term rows and lots
  acquired long after 2018. The value is the scrip's 31-Jan-2018 quoted price and carries no information
  about the acquisition date. It is not a grandfathering signal. `UNIT FMV` is per unit;
  `FAIR MARKET VALUE` is that times quantity.
- `COST OF ACQUISITION` is the depository's own basis and is frequently `0` - for shares transferred in from
  another demat, IPO allotments, and post-corporate-action holdings. Zero here does not mean zero cost.
- `INDEXED COST OF ACQUISITION` is `0` throughout for post-2023 disposals (indexation withdrawn).
- Some security names carry a trailing `#` before `EQUITY SHARES`.
- A scrip's ISIN can change mid-year following a corporate action, so the same holding may appear under two
  ISINs across AIS and a broker statement.

### Part B3 - payment of taxes

Header:
```
SR. NO. | FINANCIAL YEAR | MAJOR HEAD | MINOR HEAD | TAX (A) | SURCHARGE (B) | EDUCATION CESS (C) |
OTHERS (D) | TOTAL (A+B+C+D) | BSR CODE | DATE OF DEPOSIT | CHALLAN SERIAL NUMBER |
CHALLAN IDENTIFICATION NUMBER
```

When empty the table body renders the literal centred string `No Transactions Present`, which the parser must
recognise as "empty section", not as a malformed row.

### Part B4 - demand and refund

Sub-headed `Refund`:
```
SR. NO. | FINANCIAL YEAR | MODE | NATURE OF REFUND | REFUND AMOUNT | DATE OF PAYMENT
```
`FINANCIAL YEAR` here refers to a **prior** year. A refund is not income, but interest on it u/s 244A is,
and the two are not separated in this table.

## 5. What AIS does not contain

Structural absences a reconciliation spec must treat as expected, never as unexplained:

- foreign assets, foreign dividends, foreign bank interest, foreign tax paid
- rental income and house-property figures
- mutual-fund **redemptions** (only MF dividend/IDCW appears, under SFT-015 / TDS-194K; SFT-018 is
  the purchase of MF units, an outflow, and says nothing about a redemption)
- anything from a broker not reporting through CDSL/NSDL SFT
