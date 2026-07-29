# Form 26AS Parser Spec (v0)

Turns the `pdftotext -layout` render of an **Annual Tax Statement (Form 26AS)** into a structured
**TDS/TCS credit ledger** and a set of **reconciliation hooks** for an Indian resident's ITR-2 for
**FY 2025-26 / AY 2026-27**.

This file is **methodology only**. It carries statutory rules, layout facts, and field shapes. It must
never contain a real PAN, TAN, name, account number, or amount. Every example is an abstract
placeholder or a synthetic allowlisted token. Layout facts live in `form26as-layout.md`, the only
layout source; this spec never restates a value.

Convention, aligned with `ais-tis-parser.md` and `form16-parser.md`: every field that cannot be found
is `null`, never `0`. `0` means "found and it was zero" (a deductor present with `Tax Deducted =
0.00`). A booking status that is absent is `null`, never assumed `Final`.

This parser **owns** the TDS/TCS credit ledger the return claims. It is the authoritative credit
source: where a TDS figure here disagrees with `ais-tis-parser.md`, **26AS wins for the credit
claimed** (design: single source of truth for credit). It **consumes** `form16-parser.md` output and
`ais-tis-parser.md` output for reconciliation; it never re-parses a Form 16 or an AIS.

Pipeline order is **mandatory**:

```
0.  Input contract (run first)
1.  Header + part detection, page-furniture stripping
2.  PART-I nested extraction (deductor / transaction, per booking status)
3.  Booking-status credit gate (F/M/P secured; U/O/Z at-risk)
4.  Credit ledger aggregation (per section, per deductor)
5.  PART-IV vs PART-VIII role split (payee vs payer)
6.  PART-X defaults surface
7.  Cross-source reconciliation (Form 16 TDS, AIS TDS) with 26AS-authoritative precedence
8.  Flag taxonomy
9.  Output JSON schema
10. Deliberately deferred
```

**Statutory / structural core (frozen).**

- **26AS is authoritative for TDS/TCS credit.** The credit claimed in the return is the sum of
  **secured** deposits here, not the AIS figure and not the Form 16 figure. AIS and Form 16 are
  reconciliation inputs; a disagreement is resolved in 26AS's favour for the credit line.
- **Only secured booking status is safe to claim.** `F` (Final) is secured for a non-government
  deductor; `M` (Matched) and `P` (Provisional, government deductor) per their definitions. `U`
  (Unmatched), `O` (Overbooked), `Z` (Mismatch) are **at-risk**: surfaced per transaction, never
  silently summed into claimable credit.
- **TDS figures already include surcharge and cess** (the `#` / `##` footnotes). Never re-gross them.
- **A payer that deducted nothing has no PART-I block.** Absence of an employer in 26AS is not a zero
  row; it is detectable only against an external salary list. Two cases that must NOT be conflated: an
  employer in the **AIS Annexure-II** gross-salary list with **no Form 16 and no PART-I block**
  **withheld nothing** (a genuine self-assessment-tax gap, `EMPLOYER_NO_TDS_IN_26AS`), the 26AS
  analogue of the AIS zero-TDS-employer check; whereas an employer that **issued a Form 16** (which
  certifies deduction) but is **absent from PART-I** is **deducted-but-not-deposited**, a credit still
  claimable against the certificate under **Rule 37BA**. The latter is `form16-parser.md` section 5's
  `TDS_NOT_IN_26AS`, never this parser's un-withheld blocker.
- **PART-IV (assessee as payee) and PART-VIII (assessee as payer) are opposite roles** and must never
  be merged. Both carry only the challan-cum-statement series **194-IA / 194-IB / 194M / 194S**;
  **s.195 (payment to a non-resident) is NOT in either part** (it flows via Form 27Q into the
  **non-resident payee's** PART-I, never the resident payer's PART-VIII), so a tenant's s.195 TDS on
  an NRI landlord never appears in the tenant's own 26AS.
- **26AS is not an income statement.** `Amount Paid/Credited` is a TDS base, not total income; SFT and
  securities detail live in AIS, not here. Reconciliation treats those absences as expected.

---

## 0. Input contract (RUN FIRST)

| Input | Cardinality | Status | Role |
|---|---|---|---|
| **26AS** (layout text) | one | required | The statement. |
| **form16 output JSON** | one | optional | Consumed from `form16-parser.md`; TDS reconciliation (section 7). |
| **ais output JSON** | one | optional | Consumed from `ais-tis-parser.md`; TDS reconciliation + precedence (section 7). |

`pdftotext -layout` is mandatory (`form26as-layout.md` section 1); without it the nested deductor
tables collapse. It is a precondition, not a check. If no 26AS is supplied, raise blocking
`NO_26AS_INPUT` and abort.

---

## 1. Header and part detection

Strip the repeated page furniture (`Assessee PAN / Name / Assessment Year` band, `Data updated till`,
`(All amount values are in INR)`) before row assembly (`form26as-layout.md` section 2). Detect each
`PART-<n>` header; a part whose body is the literal `No Transactions Present` is an **empty part**
(`present: false`), distinct from a malformed or missing part.

---

## 2. PART-I nested extraction

Each deductor block yields one `deductor` object with nested `transactions` (`form26as-layout.md`
section 4):

```
deductor = {
  name:                 string,        # Name of Deductor
  tan:                  string,        # TAN of Deductor; the join key for reconciliation
  total_amount_credited:number,        # Total Amount Paid/Credited (a TDS base, NOT total income)
  total_tax_deducted:   number,        # includes surcharge + cess (# footnote); never re-grossed
  total_tds_deposited:  number,        # the claimable figure before the booking-status gate
  transactions: [ {
    section:            string,        # "192" | "194" | "194K" | "194A" ...
    transaction_date:   date,
    booking_status:     "F"|"M"|"P"|"U"|"O"|"Z"|null,   # null, never assumed "F"
    date_of_booking:    date|null,
    remarks:            string|null,   # legend code A/B/D/E/F/G/T/W or null
    amount_credited:    number,
    tax_deducted:       number,        # includes surcharge + cess (## footnote)
    tds_deposited:      number
  } ]
}
```

Invariants (script-checkable):

- **P1.1 Deductor total identity.** `total_tds_deposited == sum(transactions[].tds_deposited)` within
  `tol`. Violation raises `DEDUCTOR_TOTAL_MISMATCH` (warn).
- **P1.2 Zero is not absence.** A transaction with `tax_deducted == 0` is retained (a below-threshold
  dividend/MF credit), not dropped; `0` and `null` stay distinct.
- **P1.3 Booking status is read, never defaulted.** A missing status is `null` and routes to the
  at-risk bucket (section 3), never assumed secured.

---

## 3. Booking-status credit gate

Partition every transaction's `tds_deposited` by booking status:

- **secured** = status in `{F, M, P}` (per the `form26as-layout.md` section 6 definitions).
- **at_risk** = status in `{U, O, Z}` or `null`.

`claimable_tds = sum(tds_deposited where secured)`. `at_risk_tds = sum(tds_deposited where at_risk)`.
Any non-empty at-risk set raises `TDS_CREDIT_AT_RISK` (warn) naming the deductors, so the human does
not claim an unmatched deposit. A remark of `F` (s.197 certificate) on a nil/low deduction is **not** a
default and is excluded from any under-deduction signal.

---

## 4. Credit ledger aggregation

```
credit_ledger = {
  by_section:  { "192": {secured, at_risk}, "194": {...}, "194K": {...}, ... },
  by_deductor: [ { tan|pan, name, secured, at_risk } ],   # PART-I/VI carry tan; PART-IV (194-IB/IA/M) carry pan (no TAN)
  claimable_tds_total: number,        # sum of secured across all sections
  at_risk_tds_total:   number,
  tcs_total:           number|null    # PART-VI, null if that part is empty
}
```

Salary TDS (section 192) is separated from non-salary (194/194A/194K) because the return keys them to
different schedules; the parser does not merge them into one total.

---

## 5. PART-IV vs PART-VIII role split

- **PART-IV** (assessee as payee/landlord/contractor): TDS **credited to** the assessee under
  194-IA/IB/M/S. Feeds the credit ledger.
- **PART-VIII** (assessee as payer/tenant/buyer): TDS the assessee **deducted and deposited** under the
  challan-cum-statement series **194-IA / 194-IB / 194M / 194S** only. This is a **compliance** record,
  not a credit; it reconciles the assessee's own 26QB/26QC obligations. A tenant who deducted 194-IB on
  a **resident** landlord (Form 26QC) appears here; its **absence** where such an obligation exists is a
  compliance gap (surfaced, not a credit).
- **s.195 (rent/other payment to a non-resident) does NOT appear in PART-VIII.** It is reported on Form
  27Q and surfaces in the **non-resident landlord's** PART-I, not the resident tenant's 26AS. So a
  tenant paying an **NRI** landlord will find **no** row here for that deduction, and its 27Q obligation
  is owned by `rent-tds-hra-parser.md`, not reconciled against PART-VIII.

Never sum PART-IV and PART-VIII into one figure.

---

## 6. PART-X defaults

Surface any PART-X default row per TAN (`SHORT_PAYMENT` / `SHORT_DEDUCTION` / `LATE_FEE_234E` /
`INTEREST_220_2`). A default against a deductor whose credit the assessee is claiming raises
`DEDUCTOR_DEFAULT_PRESENT` (warn): the deposit may not be secured despite an `F`-looking summary.

---

## 7. Cross-source reconciliation (26AS authoritative)

Reconcile the credit ledger against the consumed Form 16 and AIS outputs, keyed by **TAN**:

- **Form 16 TDS.** `sum(secured 192 tds by employer TAN)` reconciles against the Form 16 TDS total per
  employer. A 26AS figure **below** Form 16 raises `TDS_26AS_BELOW_FORM16` (warn): the employer
  certificate claims more than TRACES secured.
- **AIS TDS.** Reconcile against `ais` output TDS per deductor. Where they differ, **26AS is
  authoritative**: emit `precedence: "26as"` and the delta; never adopt the AIS figure for the claim.
  Raise `AIS_26AS_TDS_DELTA` (warn) with the per-deductor delta.
- **Zero-withholding employer.** An employer present in the **AIS Annexure-II** gross-salary list with
  **no Form 16 and no** PART-I block withheld nothing: raise `EMPLOYER_NO_TDS_IN_26AS`
  (blocking-for-advice) carrying the un-withheld gross, the 26AS analogue of the AIS zero-TDS-employer
  flag. It drives self-assessment tax; the parser does not compute the tax figure (that is the tax
  step). **Do not raise it for a Form-16 employer absent from PART-I:** a Form 16 certifies deduction,
  so that is deducted-but-not-deposited (credit claimable under Rule 37BA), owned by
  `form16-parser.md` section 5's `TDS_NOT_IN_26AS`, not this blocker.

Reconciliation treats SFT, securities, foreign, and house-property absences as **expected** (26AS
carries none of them), never as unexplained residuals.

---

## 8. Flag taxonomy

| Flag | Severity | Meaning |
|---|---|---|
| `NO_26AS_INPUT` | blocking | No statement supplied. |
| `EMPLOYER_NO_TDS_IN_26AS` | blocking-for-advice | Salary employer absent from PART-I; withheld nothing; self-assessment gap. |
| `TDS_CREDIT_AT_RISK` | warn | One or more deposits are U/O/Z or unbooked; not secured credit. |
| `DEDUCTOR_DEFAULT_PRESENT` | warn | PART-X default against a claimed deductor. |
| `AIS_26AS_TDS_DELTA` | warn | AIS and 26AS TDS differ; 26AS authoritative, delta recorded. |
| `TDS_26AS_BELOW_FORM16` | warn | 26AS secured TDS below the Form 16 certificate for an employer. |
| `DEDUCTOR_TOTAL_MISMATCH` | warn | Deductor summary total != sum of its transactions. |

`blocking` flags populate `output.blocking[]`; the rest populate `output.flags[]`. Both are arrays of
bare string codes, parallel, never objects (aligned with `ais-tis-parser.md`). A non-empty `blocking`
array means "do not file without human resolution".

---

## 9. Output JSON schema

```json
{
  "meta": { "fy": "2025-26", "ay": "2026-27", "generated_from": "form26as",
            "consumes": ["form16-parser output", "ais-tis-parser output"],
            "authoritative_for": "tds_tcs_credit", "tolerance": 1.0 },
  "blocking": [],
  "flags": [],
  "parts_present": { "I": false, "IV": false, "VI": false, "VIII": false, "X": false },
  "deductors": [],
  "_deductor_shape": "section 2: {name, tan, total_amount_credited, total_tax_deducted, total_tds_deposited, transactions:[{section, transaction_date, booking_status, date_of_booking, remarks, amount_credited, tax_deducted, tds_deposited}]}",
  "credit_ledger": {
    "by_section": {},
    "by_deductor": [],
    "_by_deductor_shape": "{tan|pan, name, secured, at_risk}; PART-I/VI credits carry a `tan`, PART-IV credits (194-IB/IA/M) carry a `pan` instead (those deductors have no TAN); the reconciliation join in section 7 keys on whichever identifier is present",
    "claimable_tds_total": null,
    "at_risk_tds_total": null,
    "tcs_total": null
  },
  "payer_compliance": { "part_viii_present": false, "rows": [] },
  "_payer_compliance_row_shape": "section 5: {section, role, counterparty_name, counterparty_pan, transaction_date, transaction_amount, booking_status, tds_deposited}",
  "defaults": [],
  "_defaults_shape": "section 6: {tan, short_payment, short_deduction, late_fee_234e, interest_220_2, total_default, claimed_deductor}",
  "reconciliation": {
    "form16": { "present": false, "deltas": [] },
    "_form16_delta_shape": "{tan, secured_192, form16_tds, delta, below_form16}",
    "ais": { "present": false, "precedence": "26as", "deltas": [] },
    "_ais_delta_shape": "{deductor_id, as26_tds, ais_tds, delta}",
    "zero_withholding_employers": [],
    "_zero_withholding_shape": "{tan, salary_gross, source: \"ais_annexure_ii\", detection: \"no_part1_block\"}"
  }
}
```

### 9.1 Example jq checks (run against ACTUAL parser output)

```bash
# (1) Claimable credit is secured-only: at-risk deposits are excluded from the claimable total
jq -e '.credit_ledger.at_risk_tds_total >= 0 and .credit_ledger.claimable_tds_total != null
       or (.blocking | index("NO_26AS_INPUT")) != null' out.json

# (2) A U/O/Z transaction never lands in claimable credit (flag raised instead)
jq -e 'if [.deductors[].transactions[] | select(.booking_status=="U" or .booking_status=="O" or .booking_status=="Z" or .booking_status==null)] | length > 0
       then (.flags | index("TDS_CREDIT_AT_RISK")) != null else true end' out.json

# (3) 26AS is authoritative on an AIS delta: precedence names 26as, AIS figure not adopted
jq -e '.reconciliation.ais.precedence == "26as"' out.json

# (4) A salary employer absent from PART-I raises the zero-withholding blocker
jq -e 'if (.reconciliation.zero_withholding_employers | length) > 0
       then (.blocking | index("EMPLOYER_NO_TDS_IN_26AS")) != null else true end' out.json

# (5) PART-IV and PART-VIII are not merged: payer compliance is separate from the credit ledger
jq -e 'has("payer_compliance") and (.credit_ledger | has("payer_compliance") | not)' out.json
```

---

## 10. Deliberately deferred

1. **Value-level extraction** of every deductor/transaction field from the layout text; v0 fixes the
   field shapes, nesting, and invariants, the per-label column-cut rules arrive later.
2. **The full self-assessment-tax computation** from the zero-withholding gap; v0 surfaces the gap and
   the un-withheld gross, the tax/234B step is owned by the tax computation, not this parser.
3. **26QC (194-IB) obligation matching** on the PART-VIII side against the rent/TDS spec; v0 surfaces
   the compliance rows, the obligation reconciliation is owned by `rent-tds-hra-parser.md`. The s.195 /
   27Q obligation is **not** matchable here (27Q surfaces in the non-resident payee's PART-I, not the
   payer's PART-VIII), so it stays entirely with `rent-tds-hra-parser.md`.
4. **TCS detail (PART-VI)** beyond a total; the per-collector breakdown is deferred.
5. **Multi-year / correction-statement** handling (a revised 26AS supersedes); v0 parses one statement.

---

## Notes / provenance

- Rules pinned to **AY 2026-27 / FY 2025-26**. Re-verify against the current TRACES statement format
  and the Income Tax Department's instructions before filing.
- This parser computes and reconciles; a human imports the credit and files. 26AS is authoritative for
  TDS/TCS credit; a claim on an unsecured deposit will be disallowed in processing.
- Sibling references: `form26as-layout.md` (the only layout source), `ais-tis-parser.md` (SFT/income
  side and the TDS-precedence counterpart), `form16-parser.md` (consumed salary/TDS output),
  `reconciliation-and-filing.md` (the tie-out step).
