# Form-16 Parser Spec (v0)

Agent-followable rules to turn `pdftotext -layout` output of one or more TRACES
Form-16 documents (Part A + Part B) into a structured, consolidated salary object
for ITR-2, for FY 2025-26 / AY 2026-27.

This file is **methodology only**. It contains statutory knowledge and field
shapes. It must never contain a real name, PAN, TAN, or amount. All examples below
are abstract placeholders.

Convention: every amount is a non-negative integer in rupees (paise dropped, round
half-up). Every field that cannot be found is `null`, never `0`. `0` means "found
and it was zero". This distinction drives the mismatch flags in §7.

---

## 1. Input contract

Input is the layout text of one or more Form-16 PDFs. Each PDF is one of three shapes:

- **Part-A-only** — TRACES header, employer TAN, employee PAN, quarterly TDS
  deposited table, receipt numbers. No salary breakup, no Chapter VI-A.
- **Part-B-only** — salary breakup (17(1)/(2)/(3)), section 10 exemptions,
  section 16 deductions, Chapter VI-A, tax computation, regime line. No quarterly
  TDS table.
- **merged** — one PDF containing both Part A and Part B (the common case).

### Detection rules (run per PDF, in order)

1. **Part A markers:** presence of `Part A`, `CERTIFICATE UNDER SECTION 203`,
   a `Quarter(s)` / `Receipt Numbers of original quarterly statements` table, or
   `Amount of tax deposited / remitted` rows keyed by `Q1..Q4`.
2. **Part B markers:** presence of `Part B (Annexure)`, `Gross Salary`,
   `Salary as per provisions contained in section 17(1)`, `Less: Allowances to the
   extent exempt under section 10`, `Deductions under section 16`, or
   `Deductions under Chapter VI-A`.
3. If both marker sets fire in the same PDF → `doc_kind = "merged"`.
   Only Part A → `"part_a_only"`. Only Part B → `"part_b_only"`.

### Pairing and multi-employer

- **One employer, split A/B:** if you receive a `part_a_only` and a `part_b_only`
  PDF, pair them **only when TAN and employee PAN match**. A paired A+B becomes a
  single logical `merged` employer record.
- **Multi-employer = list.** Each distinct TAN (see §4 keying) is one entry in the
  output `employers[]` array. Do not silently merge two different TANs even if the
  employee PAN is identical (job change / concurrent jobs). Record each such
  non-merge decision in `pairing_notes` — including when two distinct TANs share the
  same employee PAN and fully overlapping periods and are therefore kept as two
  separate concurrent `employers[]` entries rather than merged.
- A single PDF may itself contain a "previous employer" salary line reported to the
  current employer; that is **not** a separate `employers[]` entry — it is captured
  as `previous_employer_income_reported` on the current employer (see §4 double-count
  handling). Record this handling decision in `pairing_notes`: state that the
  previous/other-employer amount had no separate Form-16 supplied, so it is kept as
  genuine additional salary and is **not** a separate `employers[]` entry (no §4.6
  double-count subtraction applies).

Emit `input_contract` describing what was received:

```
"input_contract": {
  "documents": [ { "doc_kind": "merged|part_a_only|part_b_only", "tan": "...", "employee_pan": "..." } ],
  "employer_count": <int>,
  "pairing_notes": [ "..." ]
}
```

---

## 2. Per-employer extraction schema

Extract the following per employer. Values shown are placeholders only.

| Field | Source | Notes |
|---|---|---|
| `employer_name` | Part A/B header | Deductor name. |
| `tan` | Part A | 10-char, regex in §3. Primary key. |
| `employer_pan` | Part A/B | Deductor PAN (distinct from employee PAN). |
| `period_from` / `period_to` | Part A/B | Employment period, ISO `YYYY-MM-DD`. |
| `assessment_year` | Part A/B | e.g. `2026-27`. |
| `gross_17_1` | Part B | Salary u/s 17(1). |
| `perquisites_17_2` | Part B | Perquisites u/s 17(2) (Form 12BA). |
| `profits_in_lieu_17_3` | Part B | Profits in lieu of salary u/s 17(3). |
| `gross_total` | Part B | "Gross Salary" total = 17(1)+17(2)+17(3). |
| `previous_employer_income_reported` | Part B | Salary from former employer reported to this one (`Reported total amount of salary received from other employer(s)`). If the Part B declares this line, record its amount, using `0` when the amount is zero/blank (found and zero); use `null` only when the line is absent. When present and greater than zero, raise `PREV_EMPLOYER_INCOME_REPORTED` (§7) on this employer's `flags`. |
| `section10_exemptions` | Part B | Itemized, see below. |
| `standard_deduction_16ia` | Part B | u/s 16(ia). |
| `professional_tax_16iii` | Part B | u/s 16(iii) (a.k.a. tax on employment). |
| `income_chargeable_salaries` | Part B | "Income chargeable under the head Salaries". |
| `chapter_via` | Part B | Deductions the employer allowed, see below. |
| `regime` | Part B | `"old"` \| `"new"`, with `regime_confidence`. |
| `tds_total` | Part A | Total tax deducted + deposited. |
| `tds_quarters` | Part A | Per-quarter list, see below. |
| `s89_relief` | Part B | Relief u/s 89 (`Less: Relief under section 89 (attach details)`). If the line is present, record its amount, using `0` when the amount is zero/blank (found and zero). Use `null` only when the line is absent. |

**`section10_exemptions`** (each is `null` if not present):

```
{
  "hra_10_13A": <int|null>,
  "lta_10_5": <int|null>,
  "gratuity_10_10": <int|null>,
  "leave_encashment_10_10AA": <int|null>,
  "other_10": [ { "label": "<verbatim>", "section": "10(...)", "amount": <int> } ],
  "total": <int|null>
}
```

`other_10` is a catch-all **only** for section-10 exemptions that have no dedicated
field above. Never copy `hra_10_13A`, `lta_10_5`, `gratuity_10_10`, or
`leave_encashment_10_10AA` into it. If there are no such extra exemptions, leave it `[]`.

**`chapter_via`** (only what the employer actually allowed on Form 16; the ITR may
add more later):

```
{
  "s80c": <int|null>,
  "s80ccd_1b": <int|null>,
  "s80ccd_2": <int|null>,
  "s80d": <int|null>,
  "others": [ { "section": "80TTA|80G|...", "label": "<verbatim>", "amount": <int> } ],
  "total_deductible": <int|null>
}
```

Under the **new regime** the employer allows no Chapter VI-A deduction except
`s80ccd_2`; record each disallowed section (`s80c`, `s80ccd_1b`, `s80d`) as `0`
(found and disallowed), never `null`. Under **any regime**, a section whose line is
present with a zero/blank amount is recorded as `0` (found and zero), never `null`;
use `null` only when the section is absent entirely.

**`tds_quarters`**:

```
[ { "quarter": "Q1|Q2|Q3|Q4", "receipt_number": "<string|null>", "amount_deducted": <int>, "amount_deposited": <int> } ]
```

Emit one entry **only** for each quarter that actually appears in the Part A deposit
table. Do not pad absent quarters with zero-amount rows; a mid-year joiner with only
Q3 and Q4 deposits yields exactly two entries.

### Regime detection heuristics

Score signals; `regime` = higher score, `regime_confidence` in `{high, medium, low}`.

- **Explicit line** — the regime opt-out checkbox. Two phrasings occur and both are
  the same strongest signal: `Whether opting out of new tax regime u/s 115BAC(6)`
  (older format) and `Whether opting out of taxation u/s 115BAC(1A)?` (AY 2024-25+
  format, where the new regime under 115BAC(1A) is the statutory default). For
  **either** phrasing, read the checkbox answer, not the section number: `Yes` =
  opted **out** of the new default regime → **old**; `No`/absent-but-defaulted →
  **new**. The `115BAC(1A)` text inside this opt-out question does **not** by itself
  mean new. Only a *charging or computation* reference to 115BAC(1A) that is not the
  opt-out question (e.g. `Tax on total income u/s 115BAC(1A)`, or an
  income-computed-under-115BAC(1A) line) signals **new** on its own; treat it as the
  explicit-line signal only when no opt-out checkbox is present.
- **Standard deduction amount** — `75000` → strong "new"; `50000` → strong "old".
- **Section 10 HRA/LTA present with non-zero exemption** → old (these are barred in new).
- **Chapter VI-A with 80C/80D/80TTA allowed** → old (barred in new).
- **Only 80CCD(2) present under Chapter VI-A** → consistent with new.

`regime_confidence`:
- `high` — explicit 115BAC line present, or standard-deduction amount and
  deduction-set both agree.
- `medium` — one strong signal, no contradiction.
- `low` — signals conflict or only weak inference. Flag `REGIME_AMBIGUOUS` (§7).

---

## 3. Per-document invariants (script-checkable)

Run per employer record. Each is a boolean the loop can assert. Tolerance for
rounding is `±1` rupee unless stated.

1. **Gross composition:** `gross_total == gross_17_1 + perquisites_17_2 + profits_in_lieu_17_3`
   (treat missing components as 0 for this sum only; if all three are null, skip).
2. **Chargeable income:**
   `income_chargeable_salaries == gross_total + coalesce(previous_employer_income_reported,0) − section10_exemptions.total − (standard_deduction_16ia + professional_tax_16iii)`.
3. **TDS quarter sum:** `sum(tds_quarters[].amount_deposited) == tds_total`.
   Also assert `amount_deposited <= amount_deducted` is false only if flagged
   (deposited should equal deducted; inequality → `TDS_NOT_DEPOSITED`, §7).
4. **TAN regex:** `^[A-Z]{4}[0-9]{5}[A-Z]$` (e.g. `MUMD12345E`).
5. **PAN regex** (employee and employer): `^[A-Z]{5}[0-9]{4}[A-Z]$` (e.g. `ABCDE1234F`).
   4th char of a valid employer PAN is `C/F/H/A/B/L/J/G/T`; employee (individual) is `P`.
6. **Period within FY:** `2025-04-01 <= period_from <= period_to <= 2026-03-31`.
   A period straddling FY boundaries → `PERIOD_OUT_OF_FY` (§7); do not clamp silently.
7. **AY consistency:** `assessment_year == "2026-27"` for FY 2025-26.

Any failed invariant is surfaced as a flag (§7), never auto-corrected.

---

## 4. Consolidation across N Form-16s

Goal: one household `consolidated` salary object for ITR-2. Rules:

1. **Sum by component** across employers: `gross_17_1`, `perquisites_17_2`,
   `profits_in_lieu_17_3`, and each `section10_*` line are summed.

2. **Standard deduction once.** 16(ia) is a per-taxpayer deduction, not per-employer.
   Take it **once** at the regime cap (`50000` old / `75000` new), not the sum of
   each Form 16's copy. If any employer's 16(ia) exceeds the cap, use the cap.
   Drop the duplicate 16(ia) lines and record in `dropped_standard_deductions` the
   total rupee **amount** dropped (= summed 16(ia) across employers minus the single
   capped `standard_deduction_16ia` retained), not a count of dropped lines.

3. **Professional tax capped 2500 aggregate.** 16(iii) is state-levied; the sum
   across employers is capped at `2500` for the year. `min(sum(16iii), 2500)`.

4. **Basic exemption applied once** at slab computation time (not per employer);
   the parser must not bake a basic-exemption subtraction into any employer record.

5. **Chapter VI-A dedup to statutory caps.** Sum each section across employers, then
   clamp to the FY 2025-26 statutory ceiling:
   - `s80c` → `150000`
   - `s80ccd_1b` → `50000`
   - `s80ccd_2` → employer NPS: not a fixed rupee cap; limited to 10% of salary
     (14% for the new regime / government employers). Do **not** hard-clamp to a
     rupee figure; carry the raw value and flag if it exceeds 14% of `gross_17_1`.
   - `s80d`, `others[]` → carry sum; final clamps happen at ITR compute. `s80ccd_1b`
     is an additional deduction **over and above** the `s80c` 80CCE ceiling: it is
     never combined with, reduced by, or zeroed out by `s80c` usage. Clamp it to its
     own `50000` ceiling independently, even when `s80c` has already reached `150000`.
     This independence is only from `s80c`; it does **not** exempt `s80ccd_1b` from the
     new-regime rule below, under which `s80ccd_1b` is still disallowed and set to `0`.
   Under the **new regime**, only `s80ccd_2` survives; set every other section
   (`s80c`, `s80ccd_1b`, `s80d`, `others`) to `0` (disallowed, not `null`). Raise
   `CH6A_DROPPED_NEW_REGIME` **only when at least one of those sections carried a
   non-zero deduction that this rule actually dropped**; if every other section was
   already zero/absent (genuine zeros), there is nothing to drop, so do not raise it.

6. **Subtract previous-employer double counts.** If employer B's Part B included a
   `previous_employer_income_reported` that corresponds to employer A already present
   as its own `employers[]` entry (match by amount ± tolerance and by A's period
   preceding B's), that income is counted twice. Subtract it once:
   `consolidated.gross adjustments -= previous_employer_income_reported`, and record
   the adjustment in `consolidation.double_count_adjustments`. If no matching A entry
   exists, keep the reported previous income (it is genuine additional salary).
   Regardless of the double-count outcome, record the aggregate reported previous-employer
   income in `consolidated.previous_employer_income_reported` (sum across employers,
   coalesce `null`→0).

7. **Aggregate TDS keyed by TAN.** Group all `tds_quarters` by `tan`. Within a TAN,
   Part A and Part B copies describe the same deduction — **merge, do not add**.
   Across different TANs, **sum**. Output `tds_by_tan[]` and `tds_total_all`.

8. **Concurrent vs sequential detection.** Compare `[period_from, period_to]` across
   employers:
   - **Overlapping** ranges → `concurrent`. Both salaries are real and additive;
     neither is the other's "previous employer". Beware two full standard deductions
     / two basic exemptions the employers each granted — §4.2/§4.4 already collapse
     these. Flag `CONCURRENT_EMPLOYMENT` so the human confirms.
   - **Non-overlapping** (A ends before B starts) → `sequential`. B likely reports A
     as previous employer; apply §4.6 double-count subtraction.
   Record `employment_pattern` per pair.

9. **Section 89 relief summed.** `consolidated.s89_relief = sum(employers[].s89_relief)`
   (coalesce `null`→0). This feeds Part B-TTI (§6).

---

## 5. 26AS / AIS reconciliation

For each Form-16 employer, reconcile its `tds_by_tan` against Form 26AS (and AIS
salary/TDS). Statuses:

- `MATCHED` — TAN present in 26AS and TDS amount agrees within tolerance.
- `AMOUNT_MISMATCH` — TAN present, amounts differ beyond tolerance. Report both.
- `MISSING_IN_26AS` — Form-16 employer/TAN not found in 26AS at all.
- `MISSING_FORM16` — 26AS shows a salary-TDS deductor (section 192) with no
  corresponding Form 16 supplied. Income for it is unknown; flag for the human.

Hard rules:

- **Never claim TDS is absent from 26AS on the strength of a Form 16 alone.** 26AS
  is the authority for what was deposited; a Form 16 asserts what the employer says
  it deducted. If 26AS was not provided, set every status to `UNRECONCILED`, not
  `MISSING_IN_26AS`, and set `note` to record it, e.g.
  `"26AS/AIS not provided in this fixture; TDS left unreconciled per spec section 5."`
- **A Form-16 employer missing from 26AS is flagged, but its income is still
  declared** in Schedule S. Non-appearance in 26AS blocks the TDS *credit*, not the
  income *disclosure*. Set `tds_credit_claimable = false` for that TAN and raise
  `TDS_NOT_IN_26AS`.

```
"reconciliation": [
  { "tan": "...", "status": "MATCHED|AMOUNT_MISMATCH|MISSING_IN_26AS|MISSING_FORM16|UNRECONCILED",
    "form16_tds": <int|null>, "as26_tds": <int|null>, "tds_credit_claimable": <bool>, "note": "..." }
]
```

---

## 6. ITR-2 field map

Where each consolidated value lands in ITR-2:

| Consolidated field | ITR-2 destination |
|---|---|
| `gross_17_1` (sum) **+ standalone `previous_employer_income_reported`** | Schedule S → Salary u/s 17(1) |
| `perquisites_17_2` (sum) | Schedule S → Perquisites u/s 17(2) |
| `profits_in_lieu_17_3` (sum) | Schedule S → Profits in lieu u/s 17(3) |
| `section10_exemptions.*` | Schedule S → Allowances exempt u/s 10 (itemized by sub-section) |
| `standard_deduction_16ia` (once) | Schedule S → Deduction u/s 16(ia) |
| `professional_tax_16iii` (capped) | Schedule S → Deduction u/s 16(iii) |
| `income_chargeable_salaries` (recomputed) | Schedule S → Income chargeable under Salaries → flows to Part B-TI |
| `chapter_via.*` | Schedule VI-A (80C/80CCD(1B)/80CCD(2)/80D/others) |
| `tds_by_tan[]` | Schedule TDS-1 (Details of TDS from salary), one row per TAN |
| `s89_relief` | Part B-TTI relief u/s 89; requires **Form 10E** filed before return |

Notes:
- Schedule S income must be recomputed from consolidated components, not copied from
  any single Form 16's `income_chargeable_salaries`.
- **Standalone previous-employer salary folds into `salary_17_1`.** Any
  `previous_employer_income_reported` that was **not** subtracted as a §4.6
  double-count (i.e. it is genuine additional salary with no matching `employers[]`
  entry) is added into `schedule_s.salary_17_1` on top of `consolidated.gross_17_1`,
  so the Schedule S components reconcile to `income_chargeable_salaries`
  (`salary_17_1 = consolidated.gross_17_1 + standalone previous_employer_income_reported`).
- TDS-1 rows are keyed by TAN; the credit claimed per row is gated by §5
  (`tds_credit_claimable`).
- If `s89_relief` is non-null **and greater than zero**, set `s89_form10e_required = true`
  (do not add it to `todos`) — the return e-verify will reject the 89 claim otherwise.
  A zero `s89_relief` (found and zero, no relief actually claimed) leaves
  `s89_form10e_required = false`.

---

## 7. Mismatch-flag taxonomy

Surface these to the human; none are auto-fixed.

| Flag | Meaning |
|---|---|
| `GROSS_COMPONENT_MISMATCH` | §3.1 failed: 17(1)+(2)+(3) ≠ gross_total. |
| `CHARGEABLE_INCOME_MISMATCH` | §3.2 failed. |
| `TDS_QUARTER_SUM_MISMATCH` | §3.3 failed. |
| `TDS_NOT_DEPOSITED` | Quarter shows deducted > deposited. |
| `TAN_INVALID` / `PAN_INVALID` | Regex §3.4/3.5 failed. |
| `PERIOD_OUT_OF_FY` | §3.6 failed. |
| `AY_MISMATCH` | §3.7 failed. |
| `REGIME_AMBIGUOUS` | §2 regime_confidence = low. |
| `CH6A_OVER_CAP` | A Chapter VI-A section exceeded its statutory cap before clamp. |
| `CH6A_DROPPED_NEW_REGIME` | A non-zero Chapter VI-A deduction was dropped because regime = new. Not raised when the dropped sections were already genuine zeros. |
| `S80CCD2_OVER_LIMIT` | Employer NPS exceeds 10%/14% of salary. |
| `CONCURRENT_EMPLOYMENT` | Overlapping employment periods detected. |
| `PREV_EMPLOYER_INCOME_REPORTED` | A Form-16 declared salary received from a previous/other employer (`previous_employer_income_reported` present); surfaced on that employer's `flags` and at top-level `flags`. |
| `PREV_EMPLOYER_DOUBLE_COUNT` | §4.6 adjustment applied; human should confirm identity match. |
| `TDS_NOT_IN_26AS` | Form-16 TAN absent from 26AS; credit withheld, income kept. |
| `AMOUNT_MISMATCH_26AS` | §5 amount mismatch. |
| `MISSING_FORM16` | 26AS deductor with no Form 16 supplied. |
| `MULTIPLE_STD_DEDUCTIONS_SEEN` | >1 employer granted 16(ia); collapsed to one. |
| `PT_CAP_APPLIED` | Aggregate 16(iii) exceeded 2500 and was capped. |

---

## 8. Output JSON schema

Exact shape so checks are `jq`-runnable. Placeholders only.

```json
{
  "meta": {
    "assessment_year": "2026-27",
    "financial_year": "2025-26",
    "parser_spec_version": "v0",
    "regime": "old|new",
    "regime_confidence": "high|medium|low"
  },
  "input_contract": {
    "documents": [
      { "doc_kind": "merged|part_a_only|part_b_only", "tan": "MUMD12345E", "employee_pan": "ABCDE1234F" }
    ],
    "employer_count": 0,
    "pairing_notes": []
  },
  "employers": [
    {
      "employer_name": "<string>",
      "tan": "MUMD12345E",
      "employer_pan": "AAACX1234F",
      "employee_pan": "ABCDE1234F",
      "period_from": "2025-04-01",
      "period_to": "2026-03-31",
      "assessment_year": "2026-27",
      "doc_kind": "merged",
      "regime": "old|new",
      "regime_confidence": "high|medium|low",
      "gross_17_1": null,
      "perquisites_17_2": null,
      "profits_in_lieu_17_3": null,
      "gross_total": null,
      "previous_employer_income_reported": null,
      "section10_exemptions": {
        "hra_10_13A": null,
        "lta_10_5": null,
        "gratuity_10_10": null,
        "leave_encashment_10_10AA": null,
        "other_10": [],
        "total": null
      },
      "standard_deduction_16ia": null,
      "professional_tax_16iii": null,
      "income_chargeable_salaries": null,
      "chapter_via": {
        "s80c": null,
        "s80ccd_1b": null,
        "s80ccd_2": null,
        "s80d": null,
        "others": [],
        "total_deductible": null
      },
      "tds_total": null,
      "tds_quarters": [
        { "quarter": "Q1", "receipt_number": null, "amount_deducted": 0, "amount_deposited": 0 }
      ],
      "s89_relief": null,
      "invariants": {
        "gross_composition_ok": true,
        "chargeable_income_ok": true,
        "tds_quarter_sum_ok": true,
        "tan_valid": true,
        "pan_valid": true,
        "period_in_fy": true,
        "ay_ok": true
      },
      "flags": []
    }
  ],
  "consolidated": {
    "gross_17_1": 0,
    "perquisites_17_2": 0,
    "profits_in_lieu_17_3": 0,
    "gross_salary_total": 0,
    "section10_exemptions": {
      "hra_10_13A": 0,
      "lta_10_5": 0,
      "gratuity_10_10": 0,
      "leave_encashment_10_10AA": 0,
      "other_10": [],
      "total": 0
    },
    "standard_deduction_16ia": 0,
    "professional_tax_16iii": 0,
    "income_chargeable_salaries": 0,
    "chapter_via": {
      "s80c": 0,
      "s80ccd_1b": 0,
      "s80ccd_2": 0,
      "s80d": 0,
      "others": [],
      "total_deductible": 0
    },
    "previous_employer_income_reported": 0,
    "s89_relief": 0,
    "double_count_adjustments": [
      { "tan": "MUMD12345E", "amount": 0, "reason": "previous_employer_income_reported" }
    ],
    "dropped_standard_deductions": 0,
    "employment_pattern": "single|sequential|concurrent|mixed"
  },
  "tds": {
    "tds_by_tan": [
      { "tan": "MUMD12345E", "form16_tds": 0, "tds_credit_claimable": true }
    ],
    "tds_total_all": 0
  },
  "reconciliation": [
    {
      "tan": "MUMD12345E",
      "status": "MATCHED|AMOUNT_MISMATCH|MISSING_IN_26AS|MISSING_FORM16|UNRECONCILED",
      "form16_tds": null,
      "as26_tds": null,
      "tds_credit_claimable": true,
      "note": ""
    }
  ],
  "itr2_map": {
    "schedule_s": {
      "salary_17_1": 0,
      "perquisites_17_2": 0,
      "profits_in_lieu_17_3": 0,
      "section10_exemptions_total": 0,
      "standard_deduction_16ia": 0,
      "professional_tax_16iii": 0,
      "income_chargeable_salaries": 0
    },
    "schedule_tds1": [
      { "tan": "MUMD12345E", "deductor_name": "<string>", "tds": 0, "tds_credit_claimable": true }
    ],
    "schedule_via": {
      "s80c": 0,
      "s80ccd_1b": 0,
      "s80ccd_2": 0,
      "s80d": 0,
      "others": [],
      "total_deductible": 0
    },
    "s89_form10e_required": false
  },
  "flags": [],
  "todos": []
}
```

### jq sanity checks (examples)

```
# every employer's gross composition holds
jq -e '[.employers[] | (.gross_total == ((.gross_17_1//0)+(.perquisites_17_2//0)+(.profits_in_lieu_17_3//0)))] | all' out.json

# TDS by-TAN total equals declared total
jq -e '([.tds.tds_by_tan[].form16_tds] | add) == .tds.tds_total_all' out.json

# professional tax capped
jq -e '.consolidated.professional_tax_16iii <= 2500' out.json

# standard deduction taken once at regime cap
jq -e '.consolidated.standard_deduction_16ia == (if .meta.regime=="new" then 75000 else 50000 end)' out.json
```
