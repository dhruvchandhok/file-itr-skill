# AIS / TIS Parser Spec (v0)

Turns the `pdftotext -layout` render of an **Annual Information Statement (AIS)** and its
**Taxpayer Information Summary (TIS)** into a structured reconciliation input for ITR-2, for
**FY 2025-26 / AY 2026-27**.

This file is **methodology only**. It carries statutory rules, layout facts, and field shapes. It
must never contain a real name, PAN, TAN, account number, ISIN, or amount. Every example below is
an abstract placeholder or a synthetic allowlisted token.

**v0 scope.** v0 establishes the *contract*: what is admitted as input, how the document is
modelled, how rows are assembled out of layout text, what the output object looks like, and what
the flags mean. Extraction of individual field values, the reconciliation engine, and the interest
computations are **declared here but not implemented in v0**. Section 12 lists exactly what is
deferred, so a later iteration adds behaviour without renegotiating the shape.

Convention, identical to `form16-parser.md`: every amount is a non-negative integer in rupees
(paise dropped, round half-up), except where a figure is signed by nature. Every field that cannot
be found is `null`, never `0`. `0` means "found and it was zero". AIS adds a **third** state, see
section 4: a rendered `-` means **suppressed**, which is neither `null` nor `0`.

Pipeline order is **mandatory**:

```
0.  Admissibility gate (run first)      ->  may abort before any parsing
1.  Document model and part detection
2.  Row assembly (strip furniture, join wraps)  ->  MUST precede any field extraction
3.  Per-part field extraction
4.  Three-value resolution (Reported / Processed / Accepted)
5.  Salary double-entry cross-index (Annexure II vs 192)
6.  Securities normalisation
7.  TDS credit ledger (26AS precedence)
8.  Advance-tax predicates (s.207 / s.208 / s.209 / s.234B / s.234C)
9.  Reconciliation contract
10. Flags
11. Output JSON
```

Step 2 before step 3 is load-bearing and not a style preference. A record in the securities table
routinely spans three physical lines with a page break inside it; extracting fields off physical
lines produces a plausible-looking, wrong row.

---

## 0. Admissibility gate (RUN FIRST)

### 0.1 Accepted input

The parser consumes the **layout text of an already-unlocked PDF**:

```
pdftotext -layout <file>.pdf out.txt
```

`-layout` is **mandatory**. Without it the securities table collapses and column association is
lost irrecoverably; a parser cannot detect this after the fact with confidence, so it is a
precondition, not a check.

Both AIS and TIS download password-protected. The password is the **lowercased PAN** concatenated
with the **date of birth as `DDMMYYYY`**, no separator: PAN `AAAPZ1234Q` + DOB 1990-07-15 gives
`aaapz1234q15071990` (10 + 8 = 18 chars). Two forms the portal **rejects**: PAN left UPPERCASE
(`AAAPZ1234Q15071990`) and DOB as `YYYYMMDD` (`aaapz1234q19900715`). **The parser never attempts
decryption and never accepts a password.** An encrypted PDF is a human step, out of band. Fixture:
`fixtures/recon/case-ais-tis-pdf-password`.

### 0.2 REJECT the `.json` download

The portal also offers a download named `<PAN>_<AY>_AIS_<DDMMYYYY>.json`. It is **not JSON**. It is
a 32-hex-character initialisation vector followed by a base64 ciphertext body, decryptable only by
the AIS Desktop Utility.

Detection, in order:

1. First line matches `^[0-9a-f]{32}` (case-insensitive hex, exactly 32 chars before any other
   character class).
2. The file does not parse as JSON.

Either condition alone is suggestive; **both together are conclusive**. On detection: raise
**blocking** flag `ENCRYPTED_JSON_INPUT`, abort, and instruct the human to download the PDF
instead. Do not attempt base64 decode, do not attempt decryption, do not partially parse.

A file whose first line is 32 hex chars but which *does* parse as JSON is not this format; parse it
as JSON and raise `UNEXPECTED_JSON_INPUT` (warn), since no such portal format is known to this spec.

### 0.3 Declared inputs

| Input | Status in v0 | Role |
|---|---|---|
| **AIS PDF** (layout text) | required | Primary document. Parts B1/B2/B3/B4. |
| **TIS PDF** (layout text) | optional | Summary and per-source annexure. Cross-check on AIS. |
| **Form 26AS** | **declared, unpopulated** | Authority for TDS/TCS *credit*. See section 7. |

`Form 26AS` is named in the input contract and in the output schema **now**, with `null` values and
status `UNRECONCILED`, precisely so a later 26AS parser spec slots in beside this one rather than
forcing a rewrite of the credit ledger.

```
"input_contract": {
  "ais_present":  true,
  "tis_present":  false,
  "as26_present": false,
  "documents": [ { "kind": "ais|tis|as26", "pan": "AAAPZ1234Q", "financial_year": "2025-26", "pages": 0 } ],
  "notes": []
}
```

If `ais_present` is false the parser has nothing to do: raise blocking `NO_AIS_INPUT` and abort.
If `tis_present` is false, every TIS-derived field is `null` and the TIS cross-checks in section 4.3
are **skipped, not failed**.

### 0.4 26AS precedence over AIS for TDS credit (pin this now)

**Form 26AS prevails over AIS for TDS/TCS credit.** AIS itself says so, in the boilerplate note
following Part B1 beginning `Note - If there is variation between the TDS/TCS information as
displayed in Form26AS on TRACES portal`.

The rule, binding on every later iteration:

- Where 26AS and AIS both report a TDS entry for the same TAN and period, **26AS is the credit
  figure**. The AIS figure is recorded alongside as `ais_tds` and a mismatch raises
  `TDS_26AS_AIS_DIVERGENCE` (warn); it never silently overwrites.
- Where AIS reports a TDS entry absent from 26AS, the credit is **not claimable** from AIS alone.
  Set `tds_credit_claimable = false` and raise `TDS_NOT_IN_26AS` (warn).
- Where 26AS is **not provided** (the v0 default), every credit row carries status `UNRECONCILED`,
  `as26_tds: null`, and `tds_credit_claimable: null`. **Do not set it `true` on AIS alone, and do
  not set it `false` either**: absence of 26AS is absence of evidence in both directions. This
  mirrors the hard rule in `form16-parser.md` section 5.

---

## 1. Document model and part detection

### 1.1 AIS parts

| Part | Heading | Contents |
|---|---|---|
| **B1** | tax deducted or collected at source | TDS/TCS by information code, grouped by source. Two nested tables per source. |
| **B2** | specified financial transaction (SFT) | Dividend, interest, credit-card settlement, securities sale/purchase. Inner header varies by SFT code. |
| **B3** | payment of taxes | Advance tax and self-assessment challans. |
| **B4** | demand and refund | Prior-year refunds, sub-headed `Refund`. |

Section ordering is **observed, not guaranteed**: the PDF carries no format version stamp. Key on
the part **labels**, never on page or section index. A part that does not appear is `null` (absent),
not an empty list.

### 1.2 Nested table shape (B1 and B2)

Both B1 and B2 use an identical **outer** header:

```
SR. NO.   INFORMATION CODE   INFORMATION DESCRIPTION   INFORMATION SOURCE   COUNT   AMOUNT
```

Each outer row expands into an **inner** table whose header depends on the information code:

| Code | Inner header |
|---|---|
| `TDS-192`, `TDS-194`, `TDS-Ann.II-SAL` | `SR. NO. \| QUARTER \| DATE OF PAYMENT/CREDIT \| AMOUNT PAID/CREDITED \| TDS DEDUCTED \| TDS DEPOSITED \| STATUS` |
| `TDS-194K` and other **collection** codes | `SR. NO. \| DATE OF RECEIPT/ DEBIT \| AMOUNT RECEIVED/DEBITED \| TAX COLLECTED \| TCS DEPOSITED \| STATUS` |
| `SFT-015` (dividend) | `SR. NO. \| REPORTED ON \| DIVIDEND AMOUNT \| STATUS` |
| `SFT-016(SB)` / term deposit block (interest) | `SR. NO. \| REPORTED ON \| ACCOUNT NUMBER \| ACCOUNT TYPE \| INTEREST AMOUNT \| STATUS` |
| `SFT-006` (credit card) | `SR. NO. \| REPORTED ON \| MODE OF PAYMENT \| Total payment` (exactly four columns, no `STATUS`; see 3.3) |
| `SFT-017` / `SFT-17-LES(M)` | the securities table, section 3.4 |

Parser rule: **select the inner schema by information code, not by column count.** Column counts
collide (the dividend and the collection inner tables both render narrow) and a mis-selected schema
shifts every field one column left without erroring.

`QUARTER` renders as `Q1(Apr-Jun)`, `Q2(Jul-Sep)`, `Q3(Oct-Dec)`, `Q4(Jan-Mar)`.

`INFORMATION SOURCE` renders as `<ENTITY NAME> (<TAN or PAN.CODE>)` and **wraps freely across
lines**, including across the parenthesised identifier. Join before extracting (section 2).

`STATUS` is `Active` on live rows. Inactive and superseded rows also occur and **must be excluded**
from every total, but **retained** in the output with `status` preserved, so a human can see why a
figure differs from the on-screen portal view. Count them in `counts.inactive_rows_excluded`.

### 1.3 TIS structure

TIS page 1 is a summary table:

```
SR. NO.   INFORMATION CATEGORY   PROCESSED BY SYSTEM   ACCEPTED BY TAXPAYER/ CONFIRMED BY SOURCE
```

Both value column headers wrap across three to four physical lines; the **data rows are
single-line**. Do not apply the section-2 wrap-join heuristic to TIS summary data rows.

Information categories, in observed order (not all present for every taxpayer):

```
Salary
Dividend
Interest from savings bank
Interest from deposit
Sale of securities and units of mutual fund
Purchase of securities and units of mutual funds
Miscellaneous payment
```

Remaining TIS pages repeat each category as an `Annexure to Taxpayer Information Summary (TIS)`
block with a per-source breakdown:

```
SR. NO.   PART   INFORMATION DESCRIPTION   INFORMATION SOURCE   AMOUNT DESCRIPTION
REPORTED BY SOURCE   PROCESSED BY SYSTEM   ACCEPTED BY TAXPAYER/ CONFIRMED BY SOURCE
```

`PART` takes `Other`, `SFT`, or `TDS/ TCS`. Note the space after the slash: it wraps as `TDS/` on
one line and `TCS` on the next, so a naive equality test against `TDS/TCS` fails. Normalise by
stripping whitespace inside the token before comparison.

### 1.4 Category-to-head routing

| AIS/TIS category | ITR head | Notes |
|---|---|---|
| Salary | Salaries | Cross-index per section 5. |
| Dividend | Other Sources | Also see buyback, section 9.5. |
| Interest from savings bank | Other Sources | 80TTA/80TTB deduction is old-regime only. |
| Interest from deposit | Other Sources | |
| Sale of securities and units of mutual fund | Capital Gains | Reconciled against the broker statement, never used as the CG source of truth. |
| Purchase of securities and units of mutual funds | none | Informational. Never income. |
| Miscellaneous payment | **none** | See section 3.3. Not income. |

The routed head is emitted as `itr_head` on every B2 row and every TIS summary row, alongside
`is_income`. A category routing to **none** emits `itr_head: null` and `is_income: false`, which is
what makes "routed nowhere" assertable instead of merely absent. The two verdicts must agree between
the AIS row and its TIS category: one document is not allowed to make a payment income.

---

## 2. Row assembly (MUST precede field extraction)

### 2.1 Furniture to strip

Every page carries a header band and a footer. These interrupt multi-line records mid-record:

```
PAN   Name   Financial Year
...
Download ID : <id>          IP Address :
Generation Date : DD/MM/YYYY, HH:MM:SS                    Page N of M
```

Strip, before any row logic:

1. The `PAN / Name / Financial Year` band and the value line beneath it. **Capture the PAN and
   financial year once**, from the first occurrence, into `meta`, then discard all repeats.
2. Any line matching `Download ID` or `IP Address`.
3. Any line matching `Generation Date` or `Page \d+ of \d+`.
4. **Repeated `SR. NO.` header rows** and their wrapped continuation lines. A table header
   re-rendered after a page break is furniture, not a record boundary.
5. Fully blank lines and rule/separator lines.

Stripping is **line deletion, not line blanking**: a blanked line still terminates a wrap-join
heuristic that keys on blank lines.

### 2.2 Wrap joining

After furniture removal, join physical lines into logical records. A physical line is a
**continuation** of the preceding record when **all** of:

- it does not begin with a serial number in the leading `SR. NO.` column position, and
- it is not a recognised heading, sub-heading, or note line, and
- the record above it is still incomplete for its selected inner schema (fewer fields than the
  schema requires).

Known continuation shapes that must join correctly:

| Field | Wrap behaviour |
|---|---|
| `SECURITY NAME (SECURITY CODE)` | Long names wrap; the ISIN may land on **either** line. |
| `SECURITY CLASS` | `Listed` on the record line, `Equity Share` on the continuation. |
| `ASSET TYPE` | `Short` / `term` or `Long` / `term`. |
| `INFORMATION SOURCE` | Entity name and its parenthesised identifier wrap freely. |
| `PART` (TIS annexure) | `TDS/` then `TCS`. |

Join with a single space, then collapse runs of whitespace to one space **inside** a field only.
Column boundaries come from the `-layout` column positions of the header row, so preserve
inter-column whitespace until fields are cut.

### 2.3 Empty-section sentinel

When a part has no rows, the table body renders the literal centred string:

```
No Transactions Present
```

This is an **empty section**, not a malformed row and not a parse failure. Set that part's rows to
`[]` and `present: true`. Distinguish from a part **heading that never appears at all**, which is
`present: false` with rows `null`.

### 2.4 Assembly invariants

1. Every assembled record has a serial number, and serial numbers within one inner table are
   contiguous from 1. A gap raises `ROW_ASSEMBLY_GAP` (warn) and names the missing serial.
2. No assembled record contains a furniture token (`Download ID`, `Page N of M`, `Generation
   Date`). Violation raises `FURNITURE_IN_ROW` (**blocking**): it means step 2.1 ran incompletely
   and every downstream figure is suspect.
3. Field count of each assembled record equals its selected inner schema's column count. A shortfall
   raises `ROW_FIELD_COUNT` (warn) with the raw text retained in `raw` for human inspection.

---

## 3. Per-part field extraction

v0 defines the **shapes**. Value-level extraction rules per field arrive in a later iteration.

### 3.1 Part B1 record

```
b1_row = {
  information_code:     string,        # "TDS-192" | "TDS-194" | "TDS-194K" | "TDS-Ann.II-SAL" | ...
  information_desc:     string,
  source_name:          string,
  source_id:            string|null,   # TAN or PAN.CODE as rendered
  source_id_kind:       "tan"|"pan"|null,
  count:                int|null,
  amount:               int|null,      # outer AMOUNT column
  entries: [ {
    serial:             int,
    quarter:            "Q1"|"Q2"|"Q3"|"Q4"|null,   # null on collection-code rows
    date:               date|null,     # payment/credit, or receipt/debit for collection codes
    amount_paid:        int|null,
    tax_deducted:       int|null,      # TDS DEDUCTED, or TAX COLLECTED for collection codes
    tax_deposited:      int|null,
    status:             "Active"|string,
    is_collection:      bool           # true for TCS-shaped inner schema
  } ]
}
```

Invariants:

- **B1.1** For `Active` entries, `tax_deposited <= tax_deducted`. Violation raises
  `TDS_NOT_DEPOSITED` (warn).
- **B1.2** `sum(entries[].amount_paid where status == "Active") == amount` within tolerance
  (default `tol = 1` rupee). Violation raises `B1_OUTER_INNER_MISMATCH` (warn).
- **B1.3** `count == len(entries where status == "Active")`. Violation raises `B1_COUNT_MISMATCH`
  (warn).
- **B1.4** `source_id_kind == "tan"` implies the token matches `^[A-Z]{4}[0-9]{5}[A-Z]$`;
  `"pan"` implies `^[A-Z]{5}[0-9]{4}[A-Z]$`. Violation raises `SOURCE_ID_INVALID` (warn).

### 3.2 Part B2 record

Same outer shape as B1. The `entries` schema is selected by SFT code per section 1.2. Common fields:

```
b2_row = {
  information_code:  string,           # "SFT-015" | "SFT-016(SB)" | "SFT-006" | "SFT-17-LES(M)" | ...
  sft_family:        "dividend"|"interest"|"card_payment"|"securities"|"other",
  source_name:       string,
  source_id:         string|null,
  source_id_kind:    "tan"|"pan"|null,
  count:             int|null,
  amount:            int|null,
  entries:           [ ... ],          # schema per sft_family
  is_income:         bool,             # FALSE for card_payment; see 3.3
  itr_head:          string|null       # routed per 1.4; null when the category routes to none
}
```

Interest sub-typing: `SFT-016` renders with a suffix in the information code, `SFT-016(SB)` for
savings. Term deposits appear under a **separate block** headed `Interest from deposit`. The inner
`ACCOUNT TYPE` column carries `Saving` or `Term Deposit`. Route savings interest and deposit
interest to **separate** output buckets; the 80TTA/80TTB deduction attaches to savings interest
only, and conflating them silently inflates a deduction.

**Account numbers are never emitted.** The `ACCOUNT NUMBER` column is read only to group entries
per account and is written out as a stable per-document surrogate (`acct_1`, `acct_2`, ...) in
`account_ref`. The raw value is discarded and never enters the output object or any fixture.

### 3.3 SFT-006 is a payment, not income

`SFT-006` reports **aggregate credit-card settlement**, filed under the TIS category
`Miscellaneous payment`. It is money the taxpayer **paid**.

Rule: **`is_income = false`, and it never enters any income total.** A parser that sums SFT rows
into income inflates total income by the taxpayer's annual card spend. It is retained in the output
(the department may query the source of funds) under `informational.card_payments`, never under
`income`. Emitting it raises `SFT006_CARD_PAYMENT_EXCLUDED` (info), naming the excluded amount:
an amount silently dropped from income and an amount wrongly added to it look identical in the
output unless the exclusion is stated. The flag is advisory and never blocks.

The inner entry emitted per 1.2, exactly these four keys:

```
sft006_entry = { serial: int, reported_on: date, total_payment: int, status: "Active"|string }
```

`MODE OF PAYMENT` is read to satisfy the 2.4 invariant 3 column count and then discarded; it has no
bearing on any figure. The rendered table carries **no `STATUS` column**, so no status is reported
for these rows. `status` is emitted as `"Active"` to keep the entry shape uniform across SFT
families. That is a schema default, not a value read off the document, so no SFT-006 row may be
excluded from a total on the strength of it.

Any future SFT family whose `is_income` cannot be determined defaults to **`false` with flag
`SFT_FAMILY_UNKNOWN`** (warn). Defaulting an unknown to income is the more damaging error only in
one direction; defaulting it out of income with a loud flag keeps the human in the loop without
silently overstating income.

### 3.4 The securities table

The widest table in the document. Header, wrapping across two physical lines:

```
SR. NO. | DATE OF SALE/ TRANSFER | SECURITY NAME (SECURITY CODE) | SECURITY CLASS | DEBIT TYPE |
CREDIT TYPE | ASSET TYPE | QUANTITY | SALE PRICE PER UNIT | SALES CONSIDERATION |
COST OF ACQUISITION | UNIT FMV | FAIR MARKET VALUE | INDEXED COST OF ACQUISITION | STATUS
```

```
sec_row = {
  serial:              int,
  sale_date:           date,
  security_name:       string,
  isin:                string|null,        # extracted from the parenthesised SECURITY CODE
  security_class:      string,             # e.g. "Listed Equity Share"
  debit_type:          "Market"|"Off"|string,
  credit_type:         "Market"|"Off"|string,
  asset_type:          "Short term"|"Long term"|string,
  quantity:            number,
  sale_price_per_unit: number|null,
  sale_consideration:  number|null,
  cost_of_acquisition: number|null,        # depository basis; frequently 0, see below
  unit_fmv:            number|null,        # 31-Jan-2018 quoted price PER UNIT
  fair_market_value:   number|null,        # unit_fmv * quantity
  indexed_coa:         number|null,        # 0 throughout for post-2023 disposals
  status:              "Active"|string
}
```

Extraction rules that a later iteration must not weaken:

1. **`UNIT FMV` and `FAIR MARKET VALUE` are populated on EVERY row.** Including short-term rows.
   Including lots acquired long after 2018. The value is the scrip's 31-Jan-2018 quoted price and
   carries **no information about the acquisition date**. See section 6.2: it is **not** a
   grandfathering signal. This is the single most dangerous column in the document, because in the
   Zerodha export the analogous column *is* a grandfathering signal (`capital-gains-parser.md`
   section 2), and the habit transfers wrongly.
2. **`COST OF ACQUISITION` of `0` does not mean zero cost.** It is the depository's own basis and is
   routinely `0` for shares transferred in from another demat, IPO allotments, and post-corporate-
   action holdings. Never treat AIS `0` cost as a real basis; the broker statement is the cost
   authority. Raise `AIS_ZERO_COST` (info) per such row.
3. **`INDEXED COST OF ACQUISITION` is `0` throughout** for post-2023 disposals (indexation
   withdrawn). A `0` here is expected and raises nothing.
4. **A `Market`/`Market` row and a `Market`/`Off` row for the same disposal are a split delivery,
   not a duplicate.** **Sum the quantities; do not deduplicate.** This is the inverse of the
   deduplication rule in section 4 and the two must not be confused: three-value deduplication acts
   on *reporting* duplicates, split delivery is two genuine legs of one disposal.
5. Some security names carry a trailing `#` before `EQUITY SHARES`. Strip it for matching; retain it
   in `security_name` verbatim.
6. **A scrip's ISIN can change mid-year** after a corporate action, so the same holding may appear
   under two ISINs across AIS and the broker statement. ISIN is therefore **not** a safe join key on
   its own. See section 9.2.
7. `security_name` wraps and the ISIN may land on either physical line. Section 2.2 handles this;
   extracting the ISIN before joining silently yields `null` on every long-named scrip.

### 3.5 Part B3 record (payment of taxes)

```
SR. NO. | FINANCIAL YEAR | MAJOR HEAD | MINOR HEAD | TAX (A) | SURCHARGE (B) | EDUCATION CESS (C) |
OTHERS (D) | TOTAL (A+B+C+D) | BSR CODE | DATE OF DEPOSIT | CHALLAN SERIAL NUMBER |
CHALLAN IDENTIFICATION NUMBER
```

```
b3_row = {
  serial: int, financial_year: string, major_head: string, minor_head: string,
  tax: int|null, surcharge: int|null, cess: int|null, others: int|null, total: int|null,
  date_of_deposit: date|null,
  challan_ref: string|null,          # per-document surrogate, see below
  payment_kind: "advance_tax"|"self_assessment"|"other"|null
}
```

- **B3.1** `total == tax + surcharge + cess + others` within `tol`. Violation raises
  `CHALLAN_COMPONENT_MISMATCH` (warn).
- `payment_kind` derives from `MINOR HEAD`. It is the sole source of the advance-tax instalment
  figures consumed by section 8; **self-assessment tax is not advance tax** and must never be
  counted toward the s.234B 90% test.
- **BSR code, challan serial, and challan identification number are never emitted.** They identify
  a bank account holder's payment trail. Emit a per-document surrogate (`chln_1`, `chln_2`, ...) in
  `challan_ref` and discard the raw values.
- Empty renders as `No Transactions Present` (section 2.3). An absent B3 does **not** mean no
  advance tax was paid; it means AIS shows none. Set `b3.present` accordingly and let section 8
  treat it as evidence, not proof.

### 3.6 Part B4 record (demand and refund)

Sub-headed `Refund`:

```
SR. NO. | FINANCIAL YEAR | MODE | NATURE OF REFUND | REFUND AMOUNT | DATE OF PAYMENT
```

```
b4_row = {
  serial: int, financial_year: string, mode: string, nature: string,
  refund_amount: int|null, date_of_payment: date|null,
  interest_244a: null                # NOT separately reported, see below
}
```

Two rules:

1. **`FINANCIAL YEAR` here is a PRIOR year.** It is the year the refund relates to, not FY 2025-26.
   Never fold a B4 row into the current year on the strength of its presence in this AIS.
2. **A refund is not income. Interest on it u/s 244A is.** The table does **not** separate the two:
   `REFUND AMOUNT` is the combined figure. The parser therefore **cannot** derive taxable 244A
   interest from AIS alone. Set `interest_244a: null` (unknown, not zero), and raise
   `REFUND_244A_UNSPLIT` (warn) when any B4 row is present, so the human obtains the split from the
   intimation u/s 143(1) for that prior year.

---

## 4. Three-value resolution: Reported / Processed / Accepted

### 4.1 Semantics

| Column | Meaning |
|---|---|
| **Reported by Source** | Raw, as filed by the reporting entity. May double-count. |
| **Processed by System** | Post-deduplication by the department's system. |
| **Accepted by Taxpayer / Confirmed by Source** | Post-feedback. What the department currently holds. |

### 4.2 The `-` is suppression, not zero

Where a value has been deduplicated away, **`Processed by System` renders a bare `-`, not `0`**.

Three distinct states, and the parser must keep all three apart:

| Render | Field value | Meaning |
|---|---|---|
| a number | that number | Found, and it is that amount. |
| `0` | `0` | Found, and it is genuinely zero. |
| `-` | `"SUPPRESSED"` | Deduplicated away. The amount exists elsewhere under another entry. |
| column absent | `null` | Not found. |

Encode as `{ "value": int|null, "state": "value"|"zero"|"suppressed"|"absent" }`. A bare integer
field cannot carry this and must not be used for these three columns.

**Suppressed is not zero.** Summing a suppressed entry as `0` is arithmetically the same only by
accident: the moment a downstream step counts *entries* rather than *amounts* (a source count, a
"which employer reported this" set difference, a per-scrip match) the distinction changes the
answer.

### 4.3 Which value to use

Resolution order for any figure carried into the return:

1. `Accepted by Taxpayer / Confirmed by Source` when it is in state `value` or `zero`.
2. Else `Processed by System` when in state `value` or `zero`.
3. Else, when `Processed by System` is in state `suppressed` **and the amount is accounted for
   elsewhere**, the row resolves to **nothing**: it carries no amount and enters no total. Section
   4.2 defines `-` as "the amount exists elsewhere under another entry", so where that holds,
   falling through to `Reported by Source` resurrects the very figure the deduplication removed and
   double-counts it. The amount is accounted for elsewhere when **another row in the same category
   resolves, under steps 1 or 2, to this row's `Reported by Source` figure within `tol`**.
4. Else `Reported by Source`. A `-` whose amount **no** surviving row carries is not a deduplication
   of anything: dropping it would silently delete a genuinely reported figure, which is the
   symmetric error to double-counting one.
5. If the chosen value came from step 2 or 4, raise `AIS_VALUE_NOT_ACCEPTED` (info) recording which
   column was used. Step 3 raises nothing, because no value was carried.

Steps 3 and 4 are the two halves of one test, and both directions cost money: step 3 alone
double-counts every deduplicated filing, step 4 alone deletes every unmatched `-`. Resolve steps 1
and 2 across the whole category **before** evaluating step 3, since step 3 asks what the other rows
of the category resolved to.

Each resolved row records its own outcome, so a consumer never re-derives it: the resolved amount,
which column it came from, and whether it contributes to its category total. A row that resolved to
nothing under step 3 carries no amount and does **not** contribute; it must not be resolved as `0`
either, since `0` would enter the total as a summand and assert an amount the document does not
carry. **Only** contributing rows enter a category total, and that exclusion is what keeps invariant
T.1 of section 4.5 true.

Never sum across the three columns. Never average them. Where `Reported` and `Processed` disagree
by more than `tol`, that is the **expected** signature of deduplication, not an error; record
`dedup_delta` and raise nothing.

### 4.4 Dividend double-reporting

**Dividend appears under both `SFT-015` and `TDS-194` for the same company**, sometimes with
different amounts: the SFT figure and the TDS-base figure need not agree. The `Processed by System`
column resolves which one survives deduplication; the other renders `-`.

Rule: take the surviving entry, per section 4.3. Do **not** add SFT-015 and TDS-194 dividend for the
same source. Where **both** survive with values (no `-` on either), raise
`DIVIDEND_DOUBLE_SURVIVING` (warn) and carry the larger, so the human resolves it rather than the
parser silently halving or doubling dividend income.

### 4.5 TIS cross-check (skipped when TIS absent)

When TIS is present, per category:

- **T.1** TIS summary `PROCESSED BY SYSTEM` for a category equals the sum of that category's TIS
  annexure `PROCESSED BY SYSTEM` rows, within `tol`. Violation raises `TIS_INTERNAL_MISMATCH` (warn).
- **T.2** Every TIS annexure row maps to an AIS B1/B2 row on `(information_code, source_id)`, and
  every AIS B1/B2 row maps to at least one TIS annexure row. The mapping is **many-to-one, not
  one-to-one**: AIS folds a source's filings into a single outer row with its own inner entries,
  while TIS lists one annexure row per reported filing, so a source that filed the same figure twice
  shows two TIS rows against one AIS row and carries `-` in `Processed` on the deduplicated one.
  Match on **key presence, never on row counts**; equal cardinality is not required and its absence
  is not a finding. A TIS row whose key has no AIS row raises `TIS_ROW_NOT_IN_AIS` (warn); an AIS row
  whose key has no TIS row raises `AIS_ROW_NOT_IN_TIS` (warn). Neither mutates a figure. The TIS
  annexure carries no information-code column, so derive the code from the annexure `PART` and
  `INFORMATION DESCRIPTION` within the category before keying.

When TIS is absent, all of section 4.5 is **skipped**, `tis_crosscheck.status = "SKIPPED_NO_TIS"`,
and none of these flags may be raised.

---

## 5. Salary double-entry cross-index

### 5.1 The structure

Salary appears **twice**, under different information codes, in different parts of the document,
keyed by the same employer name and TAN:

| Code | Description | Carries |
|---|---|---|
| `TDS-Ann.II-SAL` | Salary (TDS Annexure II) | **Gross salary** reported by the employer. |
| `TDS-192` | Salary received (Section 192) | Quarterly rows carrying **actual tax deducted**. |

Build two maps keyed by TAN:

```
annexure_ii = { tan : gross_salary }                  # from TDS-Ann.II-SAL rows
tds192      = { tan : resolve_deduction(entries) }    # from TDS-192 rows
```

`resolve_deduction` reads `TDS DEDUCTED` over the **`Active`** entries of that block only (`Inactive`
entries are excluded from totals, section 6.1 rule 1) and returns a section 4.2 state pair:

| Active entries of the block | Resolved value | State |
|---|---|---|
| no block at all, or no Active entry | `null` | `absent` |
| every Active `TDS DEDUCTED` renders `-` | `null` | `suppressed` |
| at least one resolves, and the sum is `> 0` | the sum | `value` |
| at least one resolves, and the sum is `0` | `0` | `zero` |

Two rules bind every step downstream, and section 5.2 in particular:

1. **Only state `value` with a positive sum is evidence of withholding.** Emit
   `withholding_evidenced` per TAN and key downstream logic on that boolean, never on an amount that
   might be `null`.
2. **Key presence is not evidence of withholding.** A TAN appearing in `tds192` proves only that a
   block was filed; it says nothing about whether any tax was deducted. Never compute over
   `tds192.keys`, and never treat membership as a proxy for a resolved positive amount.

### 5.2 The zero-TDS employer

An employer present in **Annexure II** for whom **no positive TDS-192 deduction resolves** paid that
salary **without withholding**. There is **no explicit marker** for this. Detection runs per TAN over
the resolved state of section 5.1, never over key membership:

```
zero_tds_employers = [ tan in annexure_ii where withholding_evidenced(tan) == false ]
```

It arises three ways, all equally zero-TDS. `detection` records which:

| Resolved state (5.1) | `detection` | `tds_deducted` |
|---|---|---|
| `absent` | `no_tds192_block` | `null` |
| `zero` | `tds192_block_present_resolved_zero` | `0` |
| `suppressed` | `tds192_block_present_no_resolved_amount` | `null` |

A set difference `annexure_ii.keys - tds192.keys` finds only the first of those three and silently
clears the other two, which are the harder and more common cases. It is forbidden by 5.1 rule 2.

This is the highest-value parse target in the document, because it is the case that produces a large
unexpected tax payable at filing and it is invisible on casual reading of the portal.

**What to emit, and what NOT to emit.** For each such employer emit:

```
{ "tan": "MUMX12345Z", "employer_name": "<string>",
  "salary_without_withholding": <int>,      # the Annexure II gross for this TAN
  "tds_deducted_state": "absent|zero|suppressed",
  "tds_deducted": null,                     # 0 only in state `zero`; otherwise null
  "detection": "no_tds192_block" }
```

`tds_deducted` obeys section 4.2 exactly: a resolved `0` is `0`, an absent or suppressed figure is
`null`. Writing `0` for a block that was never filed, or for a `-`, asserts an amount the document
does not carry, and is the same suppressed-is-not-zero error section 4.2 forbids.

Also emit, alongside `salary_by_tan[]`:

```
"zero_tds_employer_count":         <int>,
"salary_without_withholding_total": <int>,   # sum of salary_without_withholding
"withholding_resolved_zero_total":  <int>,   # states `absent` + `zero`
"withholding_unresolved_total":     <int>    # state `suppressed`
```

The two sub-totals **partition** the total. `absent` sits with `zero` because a block that was never
filed evidences that nothing was withheld, whereas a `-` leaves the amount unknown; the split tells
the human which figures are settled and which need the Form 16. Each `salary_by_tan[]` entry carries
`withholding_evidenced`, its `tds192_deducted_state`, and `salary_without_withholding` (`0` where
withholding is evidenced).

Raise **blocking** flag `SALARY_WITHOUT_TDS`.

**Do not assert a rupee "unpaid tax" figure here.** This parser knows the salary that went
unwithheld; it does **not** know the taxpayer's marginal rate, regime, other income, deductions,
surcharge, or cess, and therefore cannot know the tax exposure. Emitting a rupee exposure from this
step would be a fabricated number wearing a precise-looking format. The **tax computation step**
consumes `salary_without_withholding` and computes exposure; this step reports the input and blocks.

### 5.3 The reverse case

A TAN present in `TDS-192` with **no** Annexure II entry means tax was deducted against salary whose
gross AIS does not show. Raise `TDS192_WITHOUT_ANNEXURE2` (warn): the TDS credit is real and
claimable (subject to section 7), but the corresponding income must be sourced from the Form 16.

### 5.4 Cross-reference to Form 16

`form16-parser.md` section 5 keys reconciliation by TAN. This spec emits `salary_by_tan[]` with the
same TAN key deliberately, so the two objects join without a mapping layer. Where a Form-16 employer
TAN has no AIS Annexure II entry, that is `form16-parser.md`'s `MISSING_IN_26AS` territory, not this
spec's; **do not raise a flag here for a document this parser was not given.**

---

## 6. Securities normalisation

### 6.1 What this step does in v0

Normalises `sec_row` records into a comparable shape. It does **not** compute capital gains.
`capital-gains-parser.md` owns capital-gains computation, from the **broker statement**, which is the
source of truth. AIS securities data is a **reconciliation counterparty only** (section 9).

Normalisation:

1. Exclude non-`Active` rows from totals, retain them with `status`.
2. Sum split-delivery legs per section 3.4 rule 4.
3. Strip the trailing `#` for matching; retain verbatim in `security_name`.
4. Aggregate per `(isin_or_name, sale_date)` into the day-level shape consumed by section 9.2 and
   by section 6.3. A day group carries **at least** these fields; a consuming step may add to it:

```
day_group = {
  isin:                    string|null,   # null where the row carried no SECURITY CODE
  security_name:           string,
  sale_date:               date,
  quantity:                number,
  sale_consideration:      number,
  ais_cost_of_acquisition: number|null,   # summed over the group's Active legs
  legs:                    int            # split-delivery legs summed into this group, section 3.4 rule 4
}
```

### 6.2 s.112A grandfathering: what AIS can and cannot tell you

**Grandfathering under s.112A requires ALL of the following. Every one of them.**

1. The asset **is a 112A asset**: an STT-paid listed equity share, an equity-oriented mutual fund
   unit, or a unit of a business trust.
2. The gain **is long term** (held more than 12 months; see `capital-gains-parser.md` section 3.2 for
   the exactly-12-months boundary).
3. The asset was **acquired before 2018-02-01**.
4. The **STT condition** is met: STT paid on acquisition where the statute requires it (subject to
   the notified exceptions) **and** STT paid on transfer.

**The presence of an FMV-looking column on an AIS row proves NONE of these four.** `UNIT FMV` and
`FAIR MARKET VALUE` are populated on every row in the securities table, short-term and long-term
alike, regardless of acquisition date (section 3.4 rule 1). AIS carries **no acquisition date at
all**, so predicate 3 is **unknowable from AIS**. Predicate 4 is likewise not stated.

Therefore, in v0 and every later iteration:

- The parser **must not set a grandfathering flag from AIS data**, and must not populate any
  `grandfathered` field from AIS.
- `securities.grandfathering_determinable = false` is emitted unconditionally, with reason
  `"AIS carries no acquisition date and no STT attestation"`.
- Grandfathering is determined **only** by `capital-gains-parser.md` section 4, from the broker
  statement's entry date, and cross-checked there.
- If a later iteration is tempted to infer grandfathering from a populated FMV column, this section
  is the reason it must not.

### 6.3 Cost-basis divergence: the phantom gain

Refusing the AIS `COST OF ACQUISITION` of `0` as a basis (section 3.4 rule 2) is only half the job.
The figure a reader takes off such a row is a gain computed against that `0`, overstated by the
whole of the real cost. That overstatement is **per scrip** and must be emitted as its own quantity.
`reconciliation.securities.delta_consideration` cannot carry it: consideration is the figure AIS and
the broker agree on, and the divergence is entirely in the cost column.

Emit `securities.cost_basis`, one `per_isin` entry per distinct scrip appearing in the Active day
groups of 6.1 rule 4, with the broker statement as the cost authority (9.1):

```
"cost_basis": {
  "authority": "broker_statement",
  "ais_cost_usable_as_basis": false,
  "fmv_substitution_permitted": false,
  "fmv_substitution_reason": string,
  "zero_cost_rows_active": int,          # Active sec_rows whose cost_of_acquisition == 0
  "zero_cost_isins": [ string ],
  "per_isin": [ { "isin": string, "sale_consideration": int,
                  "ais_cost": int|null, "broker_cost": int|null,
                  "ais_implied_gain": int|null, "true_gain": int|null,
                  "phantom_gain_delta": int|null,
                  "acquisition_route": string|null } ],   # from the broker statement, else null
  "phantom_gain_delta_total": int|null
}
```

Definitions, binding on every later iteration:

```
ais_implied_gain          = sale_consideration - ais_cost
true_gain                 = sale_consideration - broker_cost
phantom_gain_delta        = broker_cost - ais_cost
phantom_gain_delta_total  = sum of phantom_gain_delta over per_isin
```

1. `phantom_gain_delta` is `broker_cost - ais_cost` on **every** scrip, not only the zero-cost ones.
   An agreeing cost yields `0`; an AIS cost *above* the broker's yields a negative delta, which is
   an understatement and equally worth seeing. Emitting the delta only where AIS reads `0` hides
   that direction entirely.
2. Amounts are the **day-group** figures, so split-delivery legs are summed before the comparison
   (3.4 rule 4) and never compared leg by leg.
3. Non-`Active` rows contribute to nothing here, per 6.1 rule 1, including to
   `zero_cost_rows_active`.
4. **`fmv_substitution_permitted` is `false` unconditionally.** Substituting `FAIR MARKET VALUE`
   for the missing cost is the tempting repair and it is wrong: s.55(2)(ac) substitution needs a
   pre-01-02-2018 acquisition of a 112A asset, which section 6.2 establishes is unknowable from AIS.
   The FMV column is populated on every row regardless of acquisition date.
5. Where no broker statement was supplied, `broker_cost`, `true_gain`, `phantom_gain_delta` and
   `phantom_gain_delta_total` are `null`, never `0`: the divergence is then unmeasured, not absent.

This block reports; it never repairs. The broker statement remains the basis carried into the
return (9.1), and `securities.rows[].cost_of_acquisition` keeps the AIS figure verbatim.

---

## 7. TDS credit ledger

One row per `(tan, information_code)` observed in B1 **that claims a deduction**, plus (later) one per
26AS entry. `TDS-Ann.II-SAL` rows report gross salary, not a credit, and never produce a ledger row.
An employer therefore has no ledger row when it filed no TDS-192 block: that **absence is not
evidence of zero withholding**, and section 5.2 owns the zero-TDS determination. Never derive it
from this ledger.

```
"tds_ledger": [
  { "tan": "MUMX12345Z",
    "source_name":           "<string>",
    "information_code":      "TDS-192",
    "ais_tds":               0,
    "as26_tds":              null,
    "credit_amount":         null,
    "tds_credit_claimable":  null,
    "status": "MATCHED|AMOUNT_MISMATCH|MISSING_IN_26AS|MISSING_IN_AIS|UNRECONCILED",
    "note": "" }
]
```

Precedence, restating section 0.4 as the operative rule of this step:

1. `as26_tds` present and agrees with `ais_tds` within `tol` -> `credit_amount = as26_tds`,
   `status = MATCHED`, `tds_credit_claimable = true`.
2. `as26_tds` present and disagrees -> `credit_amount = as26_tds` (**26AS wins**),
   `status = AMOUNT_MISMATCH`, `tds_credit_claimable = true`, raise
   `TDS_26AS_AIS_DIVERGENCE` (warn).
3. `as26_tds` absent but AIS has the row, **and 26AS was provided** -> `credit_amount = null`,
   `status = MISSING_IN_26AS`, `tds_credit_claimable = false`, raise `TDS_NOT_IN_26AS` (warn).
4. 26AS row present with no AIS counterpart -> `status = MISSING_IN_AIS`,
   `credit_amount = as26_tds`, `tds_credit_claimable = true`. AIS silence does not forfeit a credit
   that 26AS evidences.
5. **26AS not provided at all** (v0 default) -> `credit_amount = null`, `status = UNRECONCILED`,
   `tds_credit_claimable = null`, `note` records that 26AS was not supplied. Do not set claimable
   `true` or `false`.

`tds_ledger_total_ais` sums `ais_tds` over `Active` rows. There is no `tds_ledger_total_credit` in
v0, because with 26AS unpopulated every `credit_amount` is `null` and a total would fabricate one.

---

## 8. Advance-tax predicates (s.207 / s.208 / s.209 / s.234B / s.234C)

v0 **emits the predicates and inputs**. It does **not** compute interest. The statutory rules are
pinned here because the fixtures in later iterations use them as ground truth, and because each has
a widely-repeated wrong version.

### 8.1 s.207 senior-citizen exemption needs THREE predicates

A taxpayer is exempt from paying advance tax only when **all three** hold:

1. **Resident** in India for the relevant previous year, **and**
2. aged **60 years or more at any time during the financial year**, **and**
3. has **no income chargeable under the head "Profits and gains of business or profession"**.

Age alone is not the test. A resident 62-year-old with business or professional income **is** liable
to advance tax. A 62-year-old non-resident **is** liable. Emit:

```
"s207_exemption": {
  "is_resident":                null,   # from residential-status step
  "age_60_plus_during_fy":      null,
  "no_business_profession_income": null,
  "exempt":                     null    # true only when all three are true
}
```

`exempt` is `null` while **any** predicate is `null`. Never default a missing predicate to `true`,
and never derive `exempt` from age alone. AIS supplies none of the three; they arrive from the
residential-status step and the ITR form gate.

### 8.2 s.209: three separate TDS quantities

In computing advance-tax liability, tax is reduced by TDS/TCS **deductible or collectible** during
the year. But the proviso: where the **payer has paid or credited the income without deducting**
tax, the assessee **may not** reduce that TDS in computing advance tax.

These are three different things and must be three different fields:

```
"s209_tds": {
  "tds_required":                null,   # what SHOULD have been deducted on the income
  "tds_actually_deducted":       null,   # what WAS deducted (AIS B1 / 26AS)
  "payer_paid_without_deduction": null   # income paid or credited with NO deduction
}
```

The s.209 reduction is **not** `tds_required`. It is `tds_required` **minus** the portion falling
under `payer_paid_without_deduction`. The zero-TDS employer of section 5.2 is exactly this case: the
employer paid salary and deducted nothing, so that salary's notional TDS **cannot** be netted off in
computing advance tax, and the taxpayer owed advance tax on it.

Populate the three from the steps that own them, and leave the one this parser cannot know as `null`:

```
tds_actually_deducted        = tds_ledger_total_ais                      # section 7, resolved only
payer_paid_without_deduction = salary.salary_without_withholding_total   # section 5.2
tds_required                 = null    # needs a rate and a regime; this parser has neither
```

Collapsing these three into one field is the error that makes a zero-TDS-employer return look
compliant on paper while accruing s.234B and s.234C interest in reality.

### 8.3 s.208 liability gate, then s.234B: assessed tax is ALREADY NET of TDS/TCS

s.234B does not bite on its own. It bites only on an assessee **liable to pay advance tax under
s.208**, and s.208 makes advance tax payable only where the tax payable for the year is **Rs 10,000
or more**. Below that figure there is no advance-tax liability and so no s.234B interest, however
little advance tax was paid. A rule that tests only the 90% shortfall charges interest on a taxpayer
who never owed advance tax at all.

**Assessed tax = tax on total income minus TDS/TCS (and reliefs and credits).** Given liability
under s.208, s.234B interest is attracted when **advance tax paid** is **less than 90% of that
already-net assessed tax**.

State it precisely:

```
assessed_tax        = tax_on_total_income - tds_tcs - reliefs_and_credits
s208_liable         = assessed_tax >= 10000                 # the s.208 gate, Rs 10,000
s234b_threshold     = 0.90 * assessed_tax
s234b_attracted     = s208_liable and (advance_tax_paid < s234b_threshold)
```

Each of these is `null` while any input on its right-hand side is `null`. In particular `attracted`
is **never** `false` merely because the threshold is unknown: a known `advance_tax_paid` compared
against a `null` `threshold_90pc` yields `null`, not "no interest". This parser does not own
`tax_on_total_income`, so from AIS alone `assessed_tax`, `s208_liable`, `threshold_90pc` and
`attracted` all stay `null` and only `advance_tax_paid` is populated.

**TDS does not "count toward the 90%".** It has already been removed from the figure the 90% is a
percentage of. Adding TDS to the numerator double-counts it and will report "no interest" on a
return that owes it. The comparison is: **advance tax paid**, against **90% of the net figure**.
Self-assessment tax paid after year end is **not** advance tax and does not enter the numerator.

```
"s234b": {
  "tax_on_total_income": null, "tds_tcs": null, "reliefs_and_credits": null,
  "assessed_tax": null,               # net of tds_tcs, by definition
  "s208_liable": null,                # assessed tax >= Rs 10,000; gates `attracted`
  "advance_tax_paid": null,           # B3 advance-tax challans only, NOT self-assessment
  "threshold_90pc": null,
  "attracted": null
}
```

Interest mechanics, for the step that does compute them: s.234B runs at **1% for every month or
part of a month**, from **1 April of the assessment year** to the date of determination of total
income under s.143(1) or of regular assessment, on the assessed tax or on the shortfall where some
advance tax was paid. Part of a month counts as a whole month, so overrunning by one day costs a
full 1%. v0 emits the inputs above and computes none of this.

### 8.4 s.234C: capital-gains relief is CONDITIONAL, not automatic

s.234C charges interest on shortfall in each advance-tax instalment. For income under capital gains
(and likewise for casual/lottery income, dividend, and first-time business or professional income),
the shortfall attributable to that income is **not** charged **only if** the taxpayer pays the
**whole of the tax** on that amount:

- in the **remaining instalment(s)** of advance tax falling due after the income arose, **or**
- where **no instalment remains**, **by 31 March** of the financial year.

**The relief is conditional on that payment actually having been made.** It is not an automatic
carve-out for capital gains. A taxpayer who realises a large gain in Q3 and pays nothing until
filing gets **no** s.234C relief on it.

```
"s234c_cg_relief": [
  { "income_kind": "capital_gains|casual|dividend|first_time_business",
    "arose_on":                    null,
    "remaining_instalments":       null,   # instalment due dates after arose_on
    "whole_tax_paid_in_remaining": null,   # the CONDITION
    "paid_by_31_march":            null,   # applies when no instalment remains
    "relief_available":            null }  # null until the condition is evidenced
]
```

`relief_available` is `null`, never `true`, while the payment condition is unevidenced. Section 3.5
`payment_kind` and the B3 `date_of_deposit` are the evidence; where B3 is absent the condition is
unevidenced and `relief_available` stays `null` with flag `S234C_RELIEF_UNEVIDENCED` (warn).

---

## 9. Reconciliation contract

Declared in v0; the engine is deferred (section 12). The **rules** below are binding on the later
implementation.

### 9.1 Direction of authority

| Figure | Authority | AIS role |
|---|---|---|
| Capital gains, cost basis, holding period | **Broker statement** | counterparty |
| TDS/TCS credit | **Form 26AS** | counterparty, loses (section 0.4) |
| Salary gross | **Form 16** | counterparty |
| Dividend, interest | AIS, absent a better document | primary |

Reconciliation is **advisory**: it produces flags and deltas. It never silently mutates a figure.

### 9.2 Aggregate per (scrip, day) BEFORE matching

**AIS aggregates where brokers itemize.** A single AIS securities row routinely corresponds to
several broker trades on the same scrip on the same day. Matching broker rows to AIS rows one-to-one
therefore fails structurally, not occasionally.

Mandatory order:

1. **Aggregate the broker rows** into day-level groups keyed by `(scrip, sale_date)`, summing
   quantity and consideration. Each side keys on its own `scrip` token: its ISIN where the row
   carries one, else its normalised name. The two sides may therefore key the same holding
   differently, **because a corporate action can change the ISIN mid-year** (section 3.4 rule 6);
   that divergence is resolved at match time by pass 2 below, never by rewriting a key.
2. **Aggregate the AIS rows** the same way, after the split-delivery summation of section 3.4 rule 4.
3. **Only then** match group to group.

Matching then runs in **two passes**. Pass 2 is not optional: scrip identity is not stable across
the two sides, so a single same-key pass drops exactly the rows section 3.4 rule 6 warns about.

**Pass 1, identical key.** Match a broker group to the AIS group carrying the identical
`(scrip, sale_date)` key. Where more than one group shares a key, disambiguate on the primary alias
key `(quantity, sale_consideration)` with tolerance (`quantity` exact, `sale_consideration` within
`tol_consideration`, default 1 rupee).

**Pass 2, across differing scrip tokens.** Groups left unmatched by pass 1 are **not yet
residuals**. Re-match those leftovers on `(sale_date, quantity, sale_consideration)`, **dropping the
scrip token from the key entirely**, with the same tolerance. Differing ISINs never bar a match: a
corporate action that renumbers a security does not create a transaction, so the alias key and the
tiebreak below must be reachable across scrip identities, which is the only place they do any work.
Normalised-name equality **confirms** such a match where available; it is not required for one.

**Tiebreak, both passes.** Bare equality on the alias pair collides: two lots with the same quantity
and near-identical consideration are common intraday. Break ties by **sale-date proximity** on the
underlying rows, nearest first; where proximity also ties, mark the group `ambiguous` and raise
`RECON_AMBIGUOUS_MATCH` (warn) rather than picking arbitrarily.

Only groups still unmatched after pass 2 become residuals, see 9.3 and 9.4.

### 9.3 Expected absences are NOT residuals

AIS is structurally silent on several income kinds. A reconciliation that reports these as
unexplained residuals will produce a false alarm on every return that has them.

Treat as **EXPECTED**, never as an unexplained residual, never as a flag:

- **Foreign income**: foreign assets, foreign dividends, foreign bank interest, foreign tax paid.
- **Rental income** and all house-property figures.
- **Mutual-fund redemptions.** Only MF dividend/IDCW appears in AIS, under `SFT-015` / `TDS-194K`.
  `SFT-018` is the **purchase** of mutual-fund units, an outflow reported under "Purchase of
  securities and units of mutual funds"; it is never income and never evidence about a redemption.
  An MF redemption in the broker statement with no AIS counterpart is **normal**.
- Anything from a broker **not reporting through CDSL/NSDL SFT**.

Emit these under `reconciliation.expected_absences[]` with a `reason`, and **exclude them from
`reconciliation.residuals[]` entirely**. The residual list must mean "genuinely unexplained".

### 9.4 Residual handling

A residual is a group still unmatched after **both** passes of 9.2, or a matched group whose figures
disagree. Every residual **must** carry a `kind` drawn from this closed vocabulary and an explicit
`material` boolean. An unclassified residual is not a valid output.

| `kind` | Raised when | `material` |
|---|---|---|
| `missing_from_ais` | Broker group from an SFT-reporting broker with no AIS counterpart | **true** |
| `not_in_broker` | AIS group with no broker counterpart | **true** |
| `ais_cost_zero` | Matched group whose AIS `cost_of_acquisition` is `0` (section 3.4 rule 2); the rupee divergence is carried per scrip in `securities.cost_basis` (section 6.3), not here | false |
| `cost_basis_differs` | Matched group where the two cost bases differ beyond `tol_consideration` | false |
| `term_split_differs` | Matched group where AIS and broker disagree on short vs long term | false |

Only `missing_from_ais` and `not_in_broker` are **material**: each asserts either unreported income
or an AIS misreport, and must be resolved before filing. Raise `RECON_RESIDUAL_MATERIAL` (warn) once
per material residual. The other three annotate a group that **did** match; the broker stays the
authority (9.1), so they never change a figure and never block.

A broker group with no AIS counterpart is `missing_from_ais` only when the broker reports through
CDSL/NSDL SFT. Where it does not, it is an expected absence under 9.3 and never reaches this table.
`broker_only_groups` counts unexplained broker groups only; the structural silences are counted
separately under `broker_only_expected_absence_groups` so the two can never be conflated.

Expected absences are emitted **one entry per `kind`**, `amount` summing that kind's silenced values,
so a taxpayer with two foreign items carries one `foreign_income` entry, not two.
An expected absence carries `amount`, the silenced value, for every `kind`. Where the absence is a
securities day-group it also carries `scrip`, `sale_date` and `sale_consideration`, the last
restating `amount` under the securities name; rental and foreign-income absences carry `amount`
alone, having no scrip.

```
"reconciliation": {
  "advisory_only": true,
  "securities": { "matched_groups": null, "ais_only_groups": null, "broker_only_groups": null,
                  "broker_only_expected_absence_groups": null,
                  "ambiguous_groups": null, "delta_consideration": null },
  "expected_absences": [ { "kind": "foreign_income|rental|mf_redemption|non_sft_broker|buyback",
                           "material": false, "amount": null, "reason": "",
                           "scrip": "", "sale_date": "", "sale_consideration": null } ],
  "expected_absence_count": null,
  "expected_absence_consideration": null,
  "residuals": [ { "kind": "missing_from_ais|not_in_broker|ais_cost_zero|cost_basis_differs|term_split_differs",
                   "material": null, "scrip": "", "sale_date": "", "quantity": null,
                   "sale_consideration": null, "reason": "" } ],
  "residual_kinds_material": ["missing_from_ais", "not_in_broker"],
  "material_residual_count": null,
  "material_residual_consideration": null,
  "as26": { "status": "UNRECONCILED", "note": "26AS not supplied" }
}
```

Every count is `null` in v0 (engine deferred), not `0`, per the null-vs-zero rule.

### 9.5 Buyback: do not double-count

Post-01-Oct-2024 buyback proceeds **appear in AIS securities data** but are **taxed as dividend**
(deemed dividend, Income from Other Sources) under the Finance (No.2) Act 2024 change.

`capital-gains-parser.md` **section 7 already handles buyback**: it routes the proceeds to
`os.deemed_dividend` and turns the cost of acquisition into a capital loss.

**Detection is counterparty-side only.** AIS carries **no buyback marker**: a tender renders as an
ordinary securities row, typically `Market`/`Off` and `Long term`, which is indistinguishable from
an off-market transfer. An AIS row is therefore identified as a buyback **only** when the
counterparty statement marks a buyback tender whose day-group matches it under 9.2. Absent that
evidence no row may be marked, and `buyback.detected_from` records the side that evidenced it.

Rule for this parser: **do not add AIS buyback proceeds to dividend income.** When an AIS securities
row is identified as a buyback, mark it `buyback_suspected: true`, exclude it from AIS dividend
totals **and** from AIS securities sale-consideration totals used for CG reconciliation, and raise
`BUYBACK_IN_AIS` (info) pointing at `capital-gains-parser.md` section 7 as the owner. The proceeds
enter the return exactly once, from the broker side. Report both totals so the exclusion is
auditable: `securities.ais_consideration_all_rows` before it and
`securities.ais_consideration_for_cg_recon` after it, differing by exactly the buyback proceeds.

**Exclude both sides or neither.** Dropping only the AIS side strands its broker tender, which 9.2
then leaves unmatched and 9.4 would classify `missing_from_ais` and material: the double-count comes
back as a false alarm. The matched broker buyback group is therefore an **expected absence** of kind
`buyback` under 9.3, carrying the tender consideration as `amount`, excluded from
`reconciliation.residuals[]`, and counted under `broker_only_expected_absence_groups`, never under
`broker_only_groups`.

---

## 10. Flag taxonomy

**Blocking** flags populate `output.blocking[]`. A non-empty `blocking` array means **do not file
without human resolution**. All others populate `output.flags[]` and are advisory.

| Flag | Severity | Meaning |
|---|---|---|
| `ENCRYPTED_JSON_INPUT` | **blocking** | The `.json` download was supplied. Not JSON, not parseable. Abort (section 0.2). |
| `NO_AIS_INPUT` | **blocking** | No AIS supplied; nothing to parse. |
| `FURNITURE_IN_ROW` | **blocking** | Page furniture landed inside an assembled record; every downstream figure suspect (section 2.4). |
| `SALARY_WITHOUT_TDS` | **blocking** | Employer in Annexure II with no resolved positive TDS-192 deduction; salary paid without withholding (section 5.2). |
| `UNEXPECTED_JSON_INPUT` | warn | Input parsed as JSON but is not a known portal format. |
| `ROW_ASSEMBLY_GAP` | warn | Non-contiguous serial numbers within an inner table. |
| `ROW_FIELD_COUNT` | warn | Assembled record has fewer fields than its inner schema. |
| `B1_OUTER_INNER_MISMATCH` | warn | B1 outer `AMOUNT` != sum of Active inner rows. |
| `B1_COUNT_MISMATCH` | warn | B1 outer `COUNT` != number of Active inner rows. |
| `SOURCE_ID_INVALID` | warn | Source TAN/PAN failed its regex. |
| `TDS_NOT_DEPOSITED` | warn | An Active entry shows deducted greater than deposited. |
| `SFT_FAMILY_UNKNOWN` | warn | Unrecognised SFT code; defaulted to non-income (section 3.3). |
| `AIS_ZERO_COST` | info | Securities row carries `COST OF ACQUISITION` of 0; not a real basis. |
| `CHALLAN_COMPONENT_MISMATCH` | warn | B3 total != tax + surcharge + cess + others. |
| `REFUND_244A_UNSPLIT` | warn | B4 refund present; taxable 244A interest not separable from AIS. |
| `AIS_VALUE_NOT_ACCEPTED` | info | Figure taken from Processed or Reported because Accepted was unavailable. |
| `DIVIDEND_DOUBLE_SURVIVING` | warn | Same source survives under both SFT-015 and TDS-194; larger carried. |
| `TIS_INTERNAL_MISMATCH` | warn | TIS summary != sum of TIS annexure rows. |
| `TIS_ROW_NOT_IN_AIS` | warn | TIS annexure row with no AIS counterpart. |
| `AIS_ROW_NOT_IN_TIS` | warn | AIS row with no TIS annexure counterpart. |
| `TDS192_WITHOUT_ANNEXURE2` | warn | TDS deducted under 192 with no Annexure II gross (section 5.3). |
| `TDS_26AS_AIS_DIVERGENCE` | warn | 26AS and AIS TDS differ; 26AS used. |
| `TDS_NOT_IN_26AS` | warn | AIS TDS row absent from a supplied 26AS; credit withheld. |
| `S234C_RELIEF_UNEVIDENCED` | warn | s.234C capital-gains relief condition not evidenced; relief left `null`. |
| `RECON_AMBIGUOUS_MATCH` | warn | Broker/AIS day-group match ambiguous after tiebreak (section 9.2). |
| `RECON_RESIDUAL_MATERIAL` | warn | Residual classified `missing_from_ais` or `not_in_broker`; resolve before filing (section 9.4). |
| `BUYBACK_IN_AIS` | info | Buyback proceeds present in AIS; owned by `capital-gains-parser.md` section 7, not double-counted. |
| `SFT006_CARD_PAYMENT_EXCLUDED` | info | SFT-006 credit-card settlement present; retained in `informational.card_payments` and excluded from every income total (section 3.3). |

Severity `info` items are recorded in `flags[]` with `"severity": "info"`; they never block and never
require resolution.

---

## 11. Output JSON schema (stub, jq-runnable)

v0 emits this shape with the top-level sections **named but mostly empty**. Placeholders only; no
real values. `null` throughout means "not yet extracted in v0", which is the same `null` that later
means "not found", by design: a consumer that handles `null` correctly needs no change when v0
becomes v1.

```json
{
  "meta": {
    "assessment_year": "2026-27",
    "financial_year": "2025-26",
    "parser_spec_version": "v0",
    "generated_from": "ais-tis-pdftotext-layout",
    "pan": "AAAPZ1234Q",
    "tolerance": 1
  },
  "blocking": [],
  "input_contract": {
    "ais_present": true,
    "tis_present": false,
    "as26_present": false,
    "documents": [
      { "kind": "ais", "pan": "AAAPZ1234Q", "financial_year": "2025-26", "pages": 0 }
    ],
    "notes": []
  },
  "parts": {
    "b1": { "present": null, "rows": [] },
    "b2": { "present": null, "rows": [] },
    "b3": { "present": null, "rows": [] },
    "b4": { "present": null, "rows": [] }
  },
  "tis": {
    "present": false,
    "summary": [],
    "annexure": [],
    "crosscheck": { "status": "SKIPPED_NO_TIS", "notes": [] }
  },
  "salary": {
    "salary_by_tan": [
      { "tan": "MUMX12345Z", "employer_name": "<string>",
        "annexure2_gross": null,
        "tds192_block_present": null, "tds192_active_entries": null,
        "tds192_deducted_state": null, "tds192_deducted": null,
        "withholding_evidenced": null,
        "salary_without_withholding": null }
    ],
    "zero_tds_employers": [],
    "zero_tds_employer_count": null,
    "salary_without_withholding_total": null,
    "withholding_resolved_zero_total": null,
    "withholding_unresolved_total": null,
    "tds192_without_annexure2": []
  },
  "income": {
    "dividend": null,
    "interest_savings": null,
    "interest_deposit": null,
    "other": null
  },
  "income_totals": {
    "other_sources_total": null,
    "income_grand_total_excl_cg": null
  },
  "informational": {
    "card_payments": null,
    "securities_purchases": null
  },
  "securities": {
    "rows": [],
    "day_groups": [],
    "grandfathering_determinable": false,
    "grandfathering_reason": "AIS carries no acquisition date and no STT attestation",
    "ais_consideration_all_rows": null,
    "ais_consideration_for_cg_recon": null,
    "cost_basis": {
      "authority": "broker_statement",
      "ais_cost_usable_as_basis": false,
      "fmv_substitution_permitted": false,
      "fmv_substitution_reason": "",
      "zero_cost_rows_active": null,
      "zero_cost_isins": [],
      "per_isin": [],
      "phantom_gain_delta_total": null
    }
  },
  "buyback": {
    "rows": null,
    "proceeds": null,
    "added_to_ais_dividend_total": false,
    "included_in_cg_recon_consideration": false,
    "owner_spec": "capital-gains-parser.md section 7",
    "detected_from": null
  },
  "tds_ledger": [],
  "tds_ledger_total_ais": null,
  "taxes_paid": {
    "advance_tax": [],
    "self_assessment": [],
    "advance_tax_total": null
  },
  "refunds": [],
  "advance_tax_predicates": {
    "s207_exemption": {
      "is_resident": null,
      "age_60_plus_during_fy": null,
      "no_business_profession_income": null,
      "exempt": null
    },
    "s209_tds": {
      "tds_required": null,
      "tds_actually_deducted": null,
      "payer_paid_without_deduction": null
    },
    "s234b": {
      "tax_on_total_income": null,
      "tds_tcs": null,
      "reliefs_and_credits": null,
      "assessed_tax": null,
      "s208_liable": null,
      "advance_tax_paid": null,
      "threshold_90pc": null,
      "attracted": null
    },
    "s234c_cg_relief": []
  },
  "reconciliation": {
    "advisory_only": true,
    "securities": {
      "matched_groups": null,
      "ais_only_groups": null,
      "broker_only_groups": null,
      "broker_only_expected_absence_groups": null,
      "ambiguous_groups": null,
      "delta_consideration": null
    },
    "matched": [],
    "expected_absences": [],
    "expected_absence_count": null,
    "expected_absence_consideration": null,
    "residuals": [],
    "residual_kinds_material": ["missing_from_ais", "not_in_broker"],
    "material_residual_count": null,
    "material_residual_consideration": null,
    "as26": { "status": "UNRECONCILED", "note": "26AS not supplied" }
  },
  "counts": {
    "b1_rows": null, "b2_rows": null, "b3_rows": null, "b4_rows": null,
    "securities_rows": null, "inactive_rows_excluded": null,
    "suppressed_values": null
  },
  "flags": [],
  "todos": []
}
```

`income_totals` is the only place income is summed, so "never enters any income total" (3.3) has a
single testable referent:

```
other_sources_total        = sum of income.dividend, income.interest_savings,
                             income.interest_deposit, income.other, skipping nulls
income_grand_total_excl_cg = sum of salary.salary_by_tan[].annexure2_gross + other_sources_total
```

Only rows with `is_income == true` may reach either figure. A row whose `itr_head` is `null` reaches
neither, and `informational` is not an addend of anything.

### 11.1 Example jq checks

```bash
# (1) The encrypted .json download must never have been parsed
jq -e '(.blocking | index("ENCRYPTED_JSON_INPUT")) == null or (.parts.b1.rows | length) == 0' out.json

# (2) 26AS not supplied means every credit row is UNRECONCILED with a null claimability
jq -e 'if .input_contract.as26_present then true else
       ([.tds_ledger[] | .status=="UNRECONCILED" and .tds_credit_claimable==null] | all) end' out.json

# (3) Grandfathering is never asserted from AIS
jq -e '.securities.grandfathering_determinable == false' out.json

# (4) A zero-TDS employer reports salary, never a rupee unpaid-tax figure
jq -e '[.salary.zero_tds_employers[]
        | has("salary_without_withholding") and (has("unpaid_tax")|not)] | all' out.json

# (5) s.207 exemption is null unless all three predicates are true
jq -e '.advance_tax_predicates.s207_exemption
       | (.exempt == null)
         or (.exempt == (.is_resident and .age_60_plus_during_fy and .no_business_profession_income))' out.json

# (6) s.234B threshold is 90% of the net assessed tax, not of the gross
jq -e '.advance_tax_predicates.s234b
       | (.assessed_tax == null)
         or (.assessed_tax == (.tax_on_total_income - .tds_tcs - .reliefs_and_credits))' out.json

# (7) s.209 keeps the three TDS quantities separate
jq -e '.advance_tax_predicates.s209_tds
       | has("tds_required") and has("tds_actually_deducted") and has("payer_paid_without_deduction")' out.json

# (8) Expected absences never appear in residuals
jq -e '[.reconciliation.expected_absences[].kind] as $e
       | [.reconciliation.residuals[]? | .kind | IN($e[]) | not] | all' out.json

# (9) Credit-card settlement is never income: the retained card figure appears nowhere under
# income or income_totals, and the exclusion is stated rather than silent.
jq -e '.informational.card_payments as $c
       | ($c == null)
         or (([paths(numbers) as $p | select($p[0] == "income" or $p[0] == "income_totals")
               | getpath($p)] | map(select(. == $c)) | length) == 0
             and ([.flags[] | select(.code == "SFT006_CARD_PAYMENT_EXCLUDED")] | length) >= 1)' out.json
```

---

## 12. Deliberately deferred (not in v0)

Named here so a later iteration adds behaviour without renegotiating shape.

| Deferred | Section it will land in | Why not v0 |
|---|---|---|
| Field-level value extraction rules per column | 3 | v0 fixes the record shapes and the assembly order first; value rules are meaningless before row assembly is pinned. |
| The reconciliation engine (matching, tolerances, residual classification) | 9 | v0 fixes the aggregation order and the alias/tiebreak rule, which is the part that is expensive to change later. |
| Form 26AS parsing | 0.3, 7 | Declared as an input with AIS-loses precedence so the ledger does not need rewriting. |
| Interest computation for s.234B and s.234C | 8 | v0 emits predicates and inputs. Computation needs the tax step's total-income figure, which this parser does not own. |
| Tax exposure for the zero-TDS employer | 5.2 | Requires regime, slab, other income, surcharge and cess. Asserting a rupee figure here would fabricate one. |
| `SFT-018` mutual-fund purchase handling | 3.2, 9.3 | Informational outflow only; the row schema arrives with value extraction. |
| Fixtures | n/a | No fixtures in v0, by instruction. |

---

## Notes / provenance

- Layout facts are taken from `references/ais-layout.md`, a structural description authored from one
  real AY 2026-27 statement. The format carries **no version stamp**, so section ordering is
  observed-not-guaranteed and every rule here keys on labels.
- Statutory rules are pinned to **AY 2026-27 / FY 2025-26**. Re-verify against the Income Tax
  Department's current-year instructions before filing.
- This parser reconciles; a human enters figures and files. Not tax advice; CA sign-off is advised.
- Sibling references: `capital-gains-parser.md` (owns capital gains and buyback),
  `form16-parser.md` (owns salary, shares the TAN key), `reconciliation-and-filing.md` (AIS/26AS
  tie-out narrative), `itr-form-selection.md` (residential status, feeds section 8.1).
