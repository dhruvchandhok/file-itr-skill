# RSU Equity Parser Spec (v0)

Turns the `pdftotext -layout` render of a US employer's **Shareworks-style RSU documents** (per-vest
Release Confirmations, quarterly Statements) plus a **facts file**, the **consumed Form-16 output
JSON**, and a required **calendar-year acquisition ledger** into three period-keyed feeds for an
Indian resident's ITR-2 for **FY 2025-26 / AY 2026-27**: a salary perquisite feed, a foreign-share
capital-gains feed, and a Schedule FA feed.

This file is **methodology only**. It carries statutory rules, layout facts, and field shapes. It
must never contain a real name, PAN, TAN, account number, CUSIP, EIN, SSN, ISIN, or amount. Every
example is an abstract placeholder or a synthetic allowlisted token. Examples use an invented issuer
**Nimbus Robotics, Inc. (ticker NMBS)**; the layout reference names the real issuer, this spec does
not.

Convention, aligned with `form16-parser.md` and `ais-tis-parser.md`: every field that cannot be
found is `null`, never `0`. `0` means "found and it was zero". Documents are **all USD**; every INR
figure is **derived** and carries its own `fx` sub-object (rate, rate date, rule). A figure whose
converting rate is missing is `null`, propagated, never defaulted to `0` and never converted at an
assumed rate (design #6).

This parser **owns** its foreign-share Schedule CG rows, set-off entry, and carry-forward; it does
**not** feed `capital-gains-parser.md`, whose buckets are 111A / 112A / 50AA only and have nowhere to
land a foreign-share figure (design #1). It **consumes** `form16-parser.md` output JSON and never
re-parses a Form 16.

Pipeline order is **mandatory**:

```
0.  Input contract + fact resolution (run first)  ->  may block before any feed is emitted
1.  Release-confirm extraction (per-vest, USD)
2.  Vest perquisite (FY basis)
3.  Disposal / capital gains (FY basis)            ->  owns foreign Schedule CG rows
4.  Quarterly extraction + share-count reconciliation
5.  Period-basis model (three feeds, one period key each)
6.  Schedule FA feed (CY basis, per lot)
7.  Withholding / FTC gate
8.  Flag taxonomy
9.  Output JSON schema
10. Deliberately deferred
```

The statutory core below is independently verified against primary sources. Later iterations may add
extraction behaviour but must not weaken any rule in it.

**Statutory core (frozen).**

- **Sale cost basis is FMV-at-vest**, fixed by s.49(2AA) as the FMV taken for the perquisite. NEVER
  `$0`, never the `$0.00` Award Price / Aggregate Award Price. Per-share gain = WA sale price minus
  FMV-at-vest, times quantity sold; it **can be negative** (a real STCL on a sell-to-cover lot).
- **Perquisite = FMV-at-vest times quantity RELEASED** (released = sold + retained, not just
  retained), s.17(2)(vi), taxed as salary in the vest year, TDS u/s 192 funded by sell-to-cover.
- **Rule 3(8)(iii):** for shares not on an Indian exchange the statutory perquisite FMV is a
  merchant-banker valuation. The plan "FMV @ Vest" is treated as that **only by pinned assumption**
  (flag `FMV_SOURCE_PLAN_NOT_MERCHANT_BANKER`, info).
- **Foreign shares are unlisted for Indian tax** (listed means an Indian exchange). NOT 111A / 112A.
  STCG at slab if held `<= 24 months`; LTCG u/s 112 at 12.5% no indexation if `> 24 months`. **No
  Rs 1,25,000 exemption.** Exactly 24 months is short-term; use the calendar-month test first.
- **Rule 115, NOT Rule 115A.** A resident converts at the **SBI TT buying rate on ONE date keyed to
  the transfer**: for capital gains the last day of the month before transfer; for salary /
  perquisite the last day of the month before vest. **Rule 115A** (acquire-then-reconvert, s.48
  first proviso) is **non-residents only** and must never touch the resident RSU path.
- **The Release Confirm "Total Tax Amount Due" is Indian s.192 payroll TDS**, not creditable US tax.
  Creditable US tax is only dividend treaty withholding (Form 1042-S). Jurisdiction of withholding is
  a required evidenced fact.
- **Schedule FA runs on the CALENDAR year** (Jan-Dec 2025 for AY 2026-27) while every other feed is
  FY. It needs both Table A3 (equity, **per lot**) and Table A2 (the custodial account), and the
  calendar-year **peak** value, which no quarter-end statement supplies. Applies to **ROR only**.
  Form 67 for any FTC is filable to the end of the AY per Rule 128(9).

---

## 0. Input contract + fact resolution (RUN FIRST)

### 0.1 Declared inputs

| Input | Cardinality | Status | Role |
|---|---|---|---|
| **Release Confirmation** (layout text) | `1..K`, at least one | required | Per-vest perquisite + disposal source. Section 1. |
| **Quarterly Statement** (layout text) | `0..4` | optional | Custodial holdings, quarter-end only. Section 4. |
| **facts.yaml** | one | required | Rates, residential status, jurisdiction, per-lot peaks, provenance. Section 0.3. |
| **form16 output JSON** | one | optional | Consumed from `form16-parser.md`; never a re-parsed Form 16. Sections 2, 7. |
| **CY acquisition ledger** | one | **required** | All Jan-Dec 2025 release confirms **plus** prior-year open lots. Section 6. |

`pdftotext -layout` is mandatory for the PDFs, exactly as in `ais-tis-parser.md` section 0.1: without
it the Release Confirm's two-column `Transaction Detail` block and the quarterly holdings table
collapse and column association is lost irrecoverably. It is a precondition, not a check.

If **no** Release Confirmation is supplied, the parser has nothing to do: raise blocking
`NO_RELEASE_CONFIRM_INPUT` and abort. If the **CY acquisition ledger** is absent, raise blocking
`NO_CY_LEDGER` and abort before emitting the Schedule FA feed (design #3): without it a Jan-Mar 2025
lot sold in-year silently vanishes from Schedule FA.

### 0.2 W-8BEN is NOT an input document

The W-8BEN is **context only** (`rsu-shareworks-layout.md` section 4): it carries no income figure,
maps to no ITR line, and contains hard PII (SSN/ITIN, FTIN). It is **never** admitted as an input
document. If a fact needs to record that reduced US treaty withholding was claimed, that is a single
`facts.yaml` entry (`w8ben_on_file: true`), evidence-backed like any other, and it is **not** proof
of no US wage tax (design #4, section 7).

### 0.3 facts.yaml: three-state, with provenance

Every fact is one of **three states**, exactly as `ais-tis-parser.md` keeps `value` / `zero` /
`absent` distinct and `form16-parser.md` keeps `null` from `0`:

```
{ "value": <x|null>, "state": "present" | "unknown" | "absent",
  "provenance": "evidence" | "asserted" | "override",
  "evidence_ref": "<doc/line or statement id | null>",
  "override_reason": "<string | null>" }
```

- **present**: the taxpayer supplied a value. `provenance` says how it is stood behind.
- **unknown**: the taxpayer was asked and explicitly does not know (distinct from never-asked).
- **absent**: the fact was never provided. Absent is not `unknown` and neither is `0`.

`provenance`:
- **evidence**: backed by a named document or statement (`evidence_ref` set).
- **asserted**: an `operator_unverified` value, taken on the operator's word, no evidence.
- **override**: a `human_signed_override`, carrying an explicit `override_reason`.

### 0.4 High-impact facts: evidence-backed-or-override (design #2)

These facts gate a **statutory** decision and are **high-impact**:

```
sbi_ttbr                # the SBI TT buying rate set, keyed by date (section 0.5)
perquisite_in_form16    # Form 12BA inclusion assertion (section 2.4)
withholding_jurisdiction# india | usa | mixed, per vest (section 7)
residential_status      # ROR | RNOR | NR (sections 6, 7)
fa_peak_<lot>           # per-lot CY peak value AND peak date (section 6), one per lot
fa_initial_value_<lot>  # per-lot A3 initial value for a prior-year open lot only (section 6.2)
```

Resolution rule, binding on every dependent decision:

- A high-impact fact **unblocks its dependent decision only** when its `provenance` is `evidence` or
  `override`. An `asserted` (`operator_unverified`) value **does not unblock**: the dependent
  statutory decision **stays blocking**. Echoing the assumption into the output is not enough.
- Concretely: an **asserted `residential_status: RNOR`** must **not** silently suppress Schedule FA
  (the ROR gate stays unresolved, `SCHEDULE_FA_GATE_UNRESOLVED` blocking); an **asserted
  `withholding_jurisdiction: india`** must **not** silently suppress the FTC gate
  (`WITHHOLDING_JURISDICTION_UNVERIFIED` blocking). An asserted `sbi_ttbr` leaves every INR figure it
  feeds `null` and blocks with `SBI_TTBR_UNVERIFIED`.
- An `override` unblocks and records `override_reason` verbatim so the human decision is auditable.

A **non-high-impact** fact may be `asserted` and still used, carrying its provenance into the output.

### 0.5 The SBI TT buying rate is a keyed set, never a single number

`sbi_ttbr` is a **map from date to rate**, not one rate. Rule 115 keys different figures to different
dates (perquisite to the last day of the month before vest, capital gains to the last day of the
month before transfer), so a lone rate cannot serve the return. A required rate-date missing from the
map leaves exactly the figure it feeds `null` and raises `SBI_TTBR_MISSING` (blocking) naming the
date, and nulls **only** that figure (design #6), not the whole feed.

The document supplies **no** rate for any date (`rsu-shareworks-layout.md` section 5); the rate is
always an external fact, never inferred from the statement.

---

## 1. Release-confirm extraction (per-vest, USD)

Each Release Confirmation is **one vest event**. Split on runs of whitespace, not single spaces:
values sit far right of their labels on the same physical line, and some labels wrap with the value
on the label's first line (`rsu-shareworks-layout.md` section 2). Key on **label strings**, never on
position; the format is issuer-specific.

```
vest_event = {
  security_name:        string,        # e.g. "Nimbus Robotics, Inc." (invented)
  trading_symbol:       string,        # e.g. "NMBS" (invented)
  award_date:           date,          # grant
  award_type:           "RSU",
  award_price_usd:      number,        # $0.0000 for an RSU; NEVER a CG basis
  aggregate_award_price_usd: number,   # $0.00 for an RSU; NEVER a CG basis
  release_date:         date,          # vest; keys the salary Rule 115 date
  settlement_date:      date,          # brackets the vest
  trade_date:           date,          # sale, from the free-text sale sentence; keys the CG Rule 115 date
  fmv_at_vest_usd:      number,        # **FMV @ Vest**; the s.49(2AA) basis and the perquisite FMV
  quantity_released:    number,        # RELEASED = sold + retained
  quantity_sold:        number,        # sell-to-cover leg (the only capital-asset disposal)
  net_quantity:         number,        # retained
  wa_sale_price_usd:    number,        # *WA Sale Price for Quantity Sold
  sale_price_x_qty_sold_usd: number,   # Sale Price x Quantity Sold
  less_total_release_cost_usd: number, # parenthesised negative
  net_proceeds_usd:     number,
  total_gain_fmv_x_released_usd: number,# = Taxable Compensation = the PERQUISITE (NOT a capital gain)
  taxable_compensation_usd: number,     # equals total_gain_fmv_x_released_usd
  total_tax_amount_due_usd: number,     # ***Total Tax Amount Due: s.192 payroll TDS (section 7)
  cusip:                string,         # 9-char issuer id; retained as surrogate only, never a figure
  order_reference:      string          # surrogate only
}
```

Extraction invariants (script-checkable):

- **R.1 Quantity ledger.** `quantity_released == quantity_sold + net_quantity` within `tol`. The
  `Quantity Sold` prints parenthesised; read its magnitude. Violation raises
  `QUANTITY_LEDGER_BREAK` (blocking): every downstream perquisite and disposal figure keys off this
  split.
- **R.2 Perquisite identity.** `total_gain_fmv_x_released_usd == taxable_compensation_usd` within
  `tol` (the layout prints them equal). Violation raises `PERQUISITE_IDENTITY_BREAK` (warn).
- **R.3 Award price is never a basis.** `award_price_usd` and `aggregate_award_price_usd` are read to
  confirm they are `0` for an RSU and are **never** carried into any cost figure. A non-zero award
  price raises `AWARD_PRICE_NONZERO` (warn) for human review (it may be an ESPP or a non-RSU award).
- **R.4 Every figure is USD.** No field here is INR. Conversion is sections 2, 3, 6 only.
- **R.5 CUSIP / account / order refs are surrogates.** Retained for lot identity, never emitted as an
  amount, never fabricated into a real-looking identifier.

The dates differ by days and each keys a different figure to a different rate date (Award = grant,
Release/Settlement bracket the vest, Trade = sale). Do not collapse them.

---

## 2. Vest perquisite (FY basis)

### 2.1 Amount and quantity

Perquisite (USD) `= fmv_at_vest_usd * quantity_released`, per s.17(2)(vi). It uses **released**
quantity, not `net_quantity`: the tax on the sold-to-cover leg is part of the perquisite, funded by
that very sale. Using `net_quantity` understates salary by the sell-to-cover shares.

`total_gain_fmv_x_released_usd` on the document already equals this product (R.2); the parser
recomputes from `fmv_at_vest_usd * quantity_released` and cross-checks, never trusts the printed
figure blindly.

### 2.2 Rule 3(8)(iii) pin

The shares are not on an Indian exchange, so the **statutory** perquisite FMV is a merchant-banker
valuation, not the plan's number. This spec treats `fmv_at_vest_usd` as that valuation **only by
pinned assumption** and emits `FMV_SOURCE_PLAN_NOT_MERCHANT_BANKER` (info) on every vest, so the
substitution is visible rather than silent. It never repairs the figure.

### 2.3 Rule 115 salary date and the Rule 26 spread

- **Rule 115 conversion date** for salary/perquisite is the **last day of the month before the
  vest** (keyed off `release_date`). Convert at `sbi_ttbr[that_date]`:
  `perquisite_inr = round(perquisite_usd * rate)`, with the `fx` sub-object recording rate, rate
  date, and `rule: "115"`.
- **Rule 26 spread.** The employer withholds TDS at the **Rule 26** telegraphic-transfer rate, while
  the **assessment** uses **Rule 115**. The two rates differ, so a Form 16 reconciliation on the
  perquisite must carry a spread tolerance and record `PERQUISITE_FX_BASIS_DELTA` (warn) with the
  delta, not treat the difference as an error.
- If `sbi_ttbr` for the salary rate date is missing or only `asserted`, `perquisite_inr` is `null`
  (section 0.4/0.5) and the Form-16 reconciliation in 2.4 is **skipped, not failed**.

### 2.4 Form 16 necessary-condition reconciliation

Inclusion of the perquisite in Form 16 gross is a **fact from Form 12BA** (`perquisite_in_form16`,
high-impact, section 0.4), **not** something the aggregate can prove. The Form 16 aggregate
`perquisites_17_2` (from the consumed `form16-parser.md` output) can only **disprove** inclusion:

- Assert `sum(perquisite_inr over all FY vests) <= form16.consolidated.perquisites_17_2 + tol`.
- Violation raises `PERQUISITE_NOT_IN_FORM16` (**blocking**): the RSU perquisite cannot fit inside
  the declared 17(2) aggregate, so it was not included and salary is understated.
- Passing this inequality **does not prove inclusion** (17(2) holds other perquisites too). Inclusion
  is asserted only by the `perquisite_in_form16` fact; an unverified or absent fact leaves
  `perquisite_included = null` and raises `PERQUISITE_INCLUSION_UNVERIFIED` (warn), never `true`.
- The TDS funded by sell-to-cover flows through Form 16 gross and the Form 16 TDS total; it is
  reconciled in section 7, not double-claimed as FTC.

---

## 3. Disposal / capital gains (FY basis)

Only `quantity_sold` is a capital-asset disposal (the sell-to-cover leg). `net_quantity` is retained
and produces **no** capital gain this year; it enters only Schedule FA (section 6) and a future-year
disposal.

### 3.1 Cost basis, s.49(2AA)

`cost_basis_per_share_usd = fmv_at_vest_usd`. NEVER `0`, never `award_price_usd`. Using the `$0` award
price double-taxes the already-taxed perquisite.

```
gain_per_share_usd = wa_sale_price_usd - fmv_at_vest_usd     # may be negative
gain_usd           = gain_per_share_usd * quantity_sold      # may be negative (a real STCL)
```

A negative `gain_usd` is a genuine short-term (or long-term) capital **loss** and is carried with its
sign, never floored at `0`.

### 3.2 Holding period: 24-month calendar-month test

Foreign shares are unlisted: the boundary is **24 months**, not 12.

- Acquisition date for holding is the **vest** (`release_date`; use `settlement_date` where the plan
  settles later, recording which was used).
- `> 24 months` => **LTCG u/s 112 @ 12.5%, no indexation**.
- `<= 24 months` => **STCG at slab**.
- **Exactly 24 months is short-term.** Long term requires strictly more than 24 months. Use the
  **calendar-month test first**: LTCG requires `trade_date > acquisition_date + 24 calendar months`;
  fall back to a day count only where a full date is unavailable.
- **No 111A / 112A, no Rs 1,25,000 exemption** on either branch (design #1). A parser tempted to
  apply the 1.25L LTCG exemption here is wrong: that exemption is 112A-only and 112A is Indian listed
  equity.

### 3.3 Rule 115 CG date and the two readings (UNSETTLED, human-pinned)

- **Rule 115 CG date** is the **last day of the month before the transfer** (keyed off
  `trade_date`).
- **The INR reading is genuinely UNSETTLED law; this spec does NOT pick a winner.** Whether a
  resident's foreign-share capital gain is read component-wise or at a single transfer-month rate is
  contested. The practitioner-dominant view converts **component-wise** (the INR cost is the amount
  actually taxed as salary, s.49(2AA)); Rule 115 Explanation 2 read literally keys capital-gains
  income to **ONE date**, the last day of the month before transfer, so the **single-rate** reading has
  the plainer textual basis. This spec computes **both**, presents them as **equal-standing named
  fields**, and pins the choice to a human, exactly as the s.115BAC carry-forward and the s.195
  surcharge-band readings are pinned elsewhere. **Neither is labelled THE filed figure.**

  ```
  # component-wise: cost at the vest-month rate, consideration at the transfer-month rate
  cost_inr_component          = round(fmv_at_vest_usd  * quantity_sold * sbi_ttbr[vest_month_date])
  consideration_inr_component = round(wa_sale_price_usd * quantity_sold * sbi_ttbr[transfer_month_date])
  gain_component_wise_inr     = consideration_inr_component - cost_inr_component

  # single-rate: BOTH legs at the transfer-month rate (whole USD gain at one date)
  cost_inr_single             = round(fmv_at_vest_usd  * quantity_sold * sbi_ttbr[transfer_month_date])
  consideration_inr_single    = round(wa_sale_price_usd * quantity_sold * sbi_ttbr[transfer_month_date])
  gain_single_rate_inr        = consideration_inr_single - cost_inr_single
  ```

  Each leg carries its own `fx` sub-object (rate, rate date, `rule: "115"`).
- **The pinned interpretation object.** Every foreign CG bucket carries a `rule115_interpretation`
  presenting both readings with equal standing and their competing statutory bases:

  ```
  rule115_interpretation = {
    status: "PINNED_INTERPRETATION",
    confidence: "unsettled",
    action: "human confirmation required before filing",
    filed_figure: null,                        # neither reading is THE filed figure
    gain_component_wise_inr: <number|null>,
    gain_single_rate_inr:    <number|null>,
    delta:                   <number|null>,    # gain_single_rate_inr - gain_component_wise_inr
    component_wise_basis: "s.49(2AA): the INR cost is the amount actually taxed as salary (cost at the vest-month rate)",
    single_rate_basis:    "Rule 115 Explanation 2: capital-gains income is keyed to ONE date, the last day of the month before transfer"
  }
  ```

  The bucket's `full_value_consideration_inr` / `cost_of_acquisition_inr` are populated on the
  component-wise convention for Schedule-CG row shape only; the **filed gain is withheld**
  (`gain_inr = null`, `filed_figure = null`) whenever the two readings diverge, so nothing labels
  either reading THE primary.
- **RULE115_INTERPRETATION (warn, blocking-for-filing).** Raise it whenever the two readings differ:
  a numeric `delta` beyond `tol`, **or** one reading `null` where the other is a value (a per-reading
  nulling divergence). Severity is **warn** (it corrupts no figure) yet it is **blocking-for-filing**:
  no gain may be filed until the human confirms a reading, expressed by the pinned interpretation's
  `action` with `filed_figure: null`. **The flag is the bare string `"RULE115_INTERPRETATION"`
  appended to `flags[]`** (a string-code array parallel to `blocking[]`), **never an object**. Its
  detail (the two readings `gain_component_wise_inr` / `gain_single_rate_inr`, the `delta`, the
  competing `component_wise_basis` / `single_rate_basis`, `filed_figure: null`, `confidence:
  "unsettled"`) lives **only** in the bucket's dedicated `rule115_interpretation` object (below), never
  inside the flag entry. It populates `flags[]`, not `blocking[]`. When the two readings agree within
  `tol`, the reading is not contested, `delta` is within `tol`, the flag is **not** raised, and the
  agreed value may populate `gain_inr` (the `rule115_interpretation` object is still emitted, carrying
  the equal readings and `delta` within `tol`).
- **Rule 115A is excluded and named as excluded.** Acquire-then-reconvert under the s.48 first
  proviso is **non-residents only** and must never touch this resident path. The output records
  `rule_115a_excluded: true` with reason `"resident RSU path; Rule 115A is non-residents only"`.
- **Per-reading nulling (design #6).** A missing/`asserted` rate date nulls exactly the legs that
  depend on it, per reading, never `0`. Because the two readings key the **cost** leg to different
  dates, a missing rate can null one reading while the other survives:
  - **Component-wise** keys cost to the vest-month rate and consideration to the transfer-month rate,
    so a missing **transfer-month** rate nulls only `consideration_inr_component` and
    `gain_component_wise_inr`; the cost leg (vest-month rate, if present) still computes.
  - **Single-rate** keys BOTH legs to the transfer-month rate, so a missing **transfer-month** rate
    nulls the ENTIRE reading (`cost_inr_single`, `consideration_inr_single`, `gain_single_rate_inr`).
  The USD figures stand under both readings, and `SBI_TTBR_MISSING` (blocking) names the date and nulls
  that lot's INR only.

### 3.4 Foreign Schedule CG rows (this parser OWNS them)

Emit into **explicit foreign buckets**, never into 111A / 112A / 50AA (design #1, a check forbids
it):

```
cg_feed.stcg_foreign_slab = {          # held <= 24 months
  full_value_consideration_inr, cost_of_acquisition_inr, expenditure_inr,
  gain_inr, rate: "slab",
  fx_consideration: {...}, fx_cost: {...}, lots: [ ... ]
}
cg_feed.ltcg_112_foreign = {           # held > 24 months
  sale_consideration_inr, cost_of_acquisition_inr, expenditure_inr,
  gain_inr, rate: 0.125, indexation: false,
  fx_consideration: {...}, fx_cost: {...}, lots: [ ... ]
}
```

- Every INR figure carries its `fx` sub-object; `rate: 0.125` on the 112 bucket is the **tax rate**,
  distinct from an `fx.rate`.
- **Foreign STCL / LTCL is carried with the correct sign** for the human to merge into the overall
  intra-head set-off (STCL against STCG then LTCG; LTCL against LTCG only). This parser records its
  own foreign losses in `cg_feed.setoff_input` with sign; it does **not** net them against Indian
  111A/112A gains itself, because it does not see the Zerodha side. The merge is the human's.
- Carry-forward: unabsorbed foreign STCL/LTCL flows to `cg_feed.cfl` with sign; both carry 8
  assessment years contingent on timely filing.

---

## 4. Quarterly extraction + share-count reconciliation

Each Statement is one period. Parse the holdings table (`rsu-shareworks-layout.md` section 3):

```
quarter = {
  period_from: date, period_to: date,
  account_ref: "MSSYN######",          # surrogate, raw account number discarded, never emitted
  opening_shares: number, closing_shares: number,
  opening_share_price_usd: number, closing_share_price_usd: number,
  opening_share_value_usd: number, closing_share_value_usd: number,   # quarter-END only
  total_income_this_year_usd: number   # dividends/interest credited in CY; typically nil, NOT nil-assumed
}
```

Rules:

- **Values are quarter-END only.** `closing_share_value_usd` is the market close on the last day of
  the quarter. It is **not** the CY peak; peak is a required-but-absent fact sourced in section 6.
  Never set peak `= max(quarter-end closings)` (design #6).
- **Opening/Closing are a period pair.** The Q4 (Oct-Dec) closing is the 31-Dec value the current
  CY's Schedule FA uses; the Q1 (Jan-Mar) closing belongs to the **next** year's FA.
- **Per-quarter share-count reconciliation, never force-balanced.** For each period end, assert
  `closing_shares` is consistent with prior closing plus `net_quantity` vested minus shares
  sold/transferred in the interval. A break raises `QUARTERLY_SHARE_COUNT_MISMATCH` (warn) recording
  both counts; the parser **does not** adjust either count to make them agree.
- `total_income_this_year_usd` is read, not assumed nil; a non-zero value is foreign income feeding
  sections 6 and 7.

---

## 5. Period-basis model (three feeds, one period key each)

The three feeds run on **different periods** and must never be summed into one aggregate that spans
them:

| Feed | Period | Period key | Source |
|---|---|---|---|
| `salary_feed` | FY 2025-26 | `"fy_2025_26"` | Section 2 |
| `cg_feed` | FY 2025-26 | `"fy_2025_26"` | Section 3 |
| `schedule_fa_feed` | **CY Jan-Dec 2025** | `"cy_2025"` | Section 6 |

- Each feed object **carries its own `period` key**. A consumer that joins across feeds must key on
  it; no top-level aggregate crosses feeds.
- A vest is routed to `salary_feed` / `cg_feed` by its **FY** membership (`release_date` /
  `trade_date` in 2025-04-01 .. 2026-03-31) and to `schedule_fa_feed` by its **CY** membership
  (held at any time in Jan-Dec 2025). The same lot can appear in different feeds under different
  period logic; that is expected, not a duplication.

### 5.1 The Jan-Mar 2026 vest: future_fa_seed only (design #5)

A vest with `release_date` in **Jan-Mar 2026** falls in FY 2025-26 (so its perquisite and any in-FY
disposal are current) but in **CY 2026**, which is **not** the AY 2026-27 Schedule FA period. It goes
into a **separate** advisory object:

```
future_fa_seed = {
  not_fileable_for_ay_2026_27: true,        # hard marker
  reason: "CY 2026 asset; AY 2026-27 Schedule FA is CY 2025 (Jan-Dec 2025)",
  lots: [ ... ]
}
```

It is **never** placed under `schedule_fa_feed`. Emitting a CY-2026 lot in the filed FA schedule is a
Black Money Act misstatement risk in the wrong direction (reporting an asset in a year it is not
reportable), so the seed is quarantined with its marker.

---

## 6. Schedule FA feed (CY basis, per lot)

### 6.1 ROR gate

Only a **Resident and Ordinarily Resident** files Schedule FA (`foreign-assets-and-ftc.md`).
`residential_status` is high-impact (section 0.4):

- `ROR` (evidence or override) => Schedule FA is required and emitted.
- `RNOR` / `NR` (evidence or override) => Schedule FA is not required; emit
  `schedule_fa_feed.required = false` with the evidenced reason.
- **Asserted** `RNOR`/`NR` does **not** suppress the schedule: the gate stays unresolved,
  `schedule_fa_feed.required = null`, and `SCHEDULE_FA_GATE_UNRESOLVED` (blocking) is raised. An
  unverified non-resident claim must never silently drop a foreign-asset disclosure.

### 6.2 A3 is PER LOT (design #3)

Table A3 (foreign equity/debt interest) carries **one row per lot**, each with its **own** peak. There
is **no** single `fa_peak_equity` across all lots.

```
a3_row = {
  lot_id:              string,          # stable per-lot key (vest / acquisition)
  issuer:              string,          # invented issuer name in fixtures
  acquisition_date:    date,
  initial_value_inr:   number|null,     # sourced cost at acquisition-date rate; NEVER derived from peak/closing
  peak_value_inr:      number|null,     # from fa_peak_<lot> fact; per-lot, high-impact
  peak_date:           date|null,       # part of the same fact
  closing_value_inr:   number|null,     # 31-Dec-2025 value; null if not held at year-end
  gross_income_inr:    number|null,     # dividend/interest on this lot in CY
  gross_proceeds_inr:  number|null,     # sale proceeds where the lot was sold in-CY
  held_at_year_end:    boolean,
  fx: { peak: {...}, closing: {...}, income: {...}, proceeds: {...} }
}
```

- **Peak is a required per-lot fact.** `fa_peak_<lot>` is high-impact: evidence-backed or override to
  populate `peak_value_inr` / `peak_date`. Asserted or absent leaves both `null` and raises
  `FA_PEAK_MISSING` (blocking) for that lot only (design #6); a quarter-end statement cannot supply
  peak, so never substitute `max(quarter-end closings)`.
- **Initial value is a sourced figure, never a smuggled one.** `initial_value_inr` is the acquisition
  cost (`initial_value_usd` at the acquisition-date SBI TT rate). Its USD source depends on the lot's
  origin:
  - A **CY release-confirm lot** takes `initial_value_usd = fmv_at_vest_usd * shares`, the s.49(2AA)
    basis printed on that confirm (a document source).
  - A **prior-year open lot** (`source: prior_year_open`, `release_confirm: null`) has **no** CY
    release confirm to supply the FMV-at-vest, so its initial value is a **required per-lot fact**,
    `fa_initial_value_<lot>` (high-impact, section 0.4), sourced with provenance from the **prior
    ITR's Schedule FA A3** or the **broker acquisition record** (`initial_value_usd` or a
    pre-converted `initial_value_inr`). Evidence-backed or override populates it; asserted or absent
    leaves `initial_value_inr` `null` and raises `FACT_MISSING_FA_INITIAL_VALUE` (blocking) for that
    lot only (design #6).
  The A3 initial value is **never** back-derived from the lot's peak or closing value: a peak or a
  year-end close is a different date at a different price, and inventing a cost from either fabricates
  an unsourced Schedule FA initial-investment figure.
- **Report every lot held at ANY time in CY 2025**, even one closed before year-end (a Jan-Mar 2025
  lot sold in-year still reports, with `held_at_year_end: false` and its `gross_proceeds_inr`).

### 6.3 A2 is the custodial account

Table A2 (foreign custodial account) is **one row per account**, from the quarterly statements'
`account_ref`:

```
a2_row = {
  account_ref: "MSSYN######",           # surrogate
  institution: string,                  # the plan broker (structural), not the invented issuer
  peak_value_inr: number|null,          # account-level CY peak, its own fact
  closing_value_inr: number|null,       # 31-Dec-2025 account value
  fx: { peak: {...}, closing: {...} }
}
```

### 6.4 Cardinality checks (exact COUNT, never all(has(...)))

An empty array passes a `all(has(...))` shape check while omitting a foreign asset, which is the
disclosure this feed exists to guarantee. Assert **exact row counts** against the CY acquisition
ledger (design #3):

- `a2_rows == expected_accounts` (distinct custodial accounts in the ledger). Mismatch raises
  `FA_A2_CARDINALITY` (blocking).
- `a3_rows == expected_lots_held_anytime_in_cy` (every ledger lot open at any point in Jan-Dec 2025,
  prior-year opens included). Mismatch raises `FA_A3_CARDINALITY` (blocking).

The `expected_*` counts come from the **required** CY acquisition ledger, not from the release
confirms alone, so a prior-year open lot with no CY release confirm is still counted.

---

## 7. Withholding / FTC gate

### 7.1 The Release Confirm withholding is Indian TDS, not FTC

`total_tax_amount_due_usd` (the sell-to-cover withholding) is Indian **s.192 payroll TDS**, run
through the employer. It flows through Form 16 gross and the Form 16 TDS total. **Treating it as a
foreign tax credit double-counts the Form 16 TDS.** It is never routed to FSI/TR/Form 67.

### 7.2 Jurisdiction of withholding is a required evidenced fact

`withholding_jurisdiction` (high-impact) records where each vest's withholding went (`india` | `usa`
| `mixed`). The document does not state it (`rsu-shareworks-layout.md` section 2). Evidence or
override is required:

- Evidenced `india` => the withholding is Indian TDS (7.1); **no** FTC from it.
- Evidenced `usa` / `mixed` => the US-withheld portion may be creditable, gated by 7.4.
- **Asserted** `india` does **not** suppress the FTC gate: `WITHHOLDING_JURISDICTION_UNVERIFIED`
  (blocking) stays until the fact is evidenced or overridden. An unverified "it was all Indian TDS"
  must not silently forgo (or claim) a credit.

### 7.3 Form 16 TDS reconciliation

Reconcile the sell-to-cover TDS against the consumed Form 16 TDS total (keyed by employer TAN), with
the Rule 26 vs Rule 115 spread tolerance from section 2.3. A shortfall of the RSU withholding inside
Form 16 TDS raises `RSU_TDS_NOT_IN_FORM16` (warn); it never mutates a figure.

### 7.4 FSI / TR / Form 67 gate on a source-allocation fact (design #4)

FTC (Schedule FSI, Schedule TR, Form 67) is enabled **only** by an evidenced **source-allocation
fact**: services location, tax residency, and the statement type (e.g. Form 1042-S dividend
withholding). It is **not** gated on the W-8BEN, which is context only and not proof of no US wage
tax (section 0.2).

- **Creditable US tax is only dividend treaty withholding** evidenced by Form 1042-S. FTC is the
  **three-way minimum** of, per s.90 / Rule 128 read with the DTAA:
  1. **foreign tax paid** on the dividend (the Form 1042-S withholding, converted to INR),
  2. the **DTAA treaty-rate cap** (25% of the gross dividend for an individual on India-US
     dividends, Art. 10), and
  3. the **Indian tax on that same doubly-taxed dividend income** (Rule 128(1): the credit never
     exceeds the Indian tax attributable to the income, the proportional average-rate figure).

  `creditable_us_tax_inr = min(foreign_tax_paid_inr, dtaa_cap_inr, indian_tax_on_dividend_inr)`.
  All three limbs are live: the Indian-tax limb **binds** whenever the Indian tax on the dividend is
  below both the foreign tax and the treaty cap (a resident whose average rate on that income is
  under 25%), and the credit is then the Indian-tax figure, **never** the treaty cap. The Indian tax
  on the doubly-taxed income (`indian_tax_on_dividend_inr`) is a required figure, sourced from the
  ITR average-rate computation; it is not defaulted to the treaty cap.
- Absent the source-allocation fact, the FTC feed is `null` (not `0`) with
  `FTC_SOURCE_ALLOCATION_UNEVIDENCED` (warn); no FSI/TR row is emitted on assumption.
- **Form 67 is filable to the end of the AY** per Rule 128(9): emit `form67_due: "2027-03-31"` as an
  advisory, not a blocking pre-return gate.

---

## 8. Flag taxonomy

| Flag | Severity | Meaning |
|---|---|---|
| `NO_RELEASE_CONFIRM_INPUT` | **blocking** | No Release Confirmation supplied; nothing to parse. |
| `NO_CY_LEDGER` | **blocking** | CY acquisition ledger absent; Schedule FA cannot be guaranteed complete. |
| `QUANTITY_LEDGER_BREAK` | **blocking** | `quantity_released != quantity_sold + net_quantity`. |
| `PERQUISITE_NOT_IN_FORM16` | **blocking** | `sum(perquisite_inr) > perquisites_17_2 + tol`; RSU salary understated. |
| `SBI_TTBR_MISSING` | **blocking** | A required Rule 115 rate date is absent from `sbi_ttbr`; dependent INR nulled. |
| `SBI_TTBR_UNVERIFIED` | **blocking** | `sbi_ttbr` only asserted; INR figures stay null (design #2). |
| `SCHEDULE_FA_GATE_UNRESOLVED` | **blocking** | `residential_status` asserted/absent; ROR gate cannot be decided. |
| `WITHHOLDING_JURISDICTION_UNVERIFIED` | **blocking** | `withholding_jurisdiction` asserted/absent; FTC gate cannot be decided. |
| `FA_PEAK_MISSING` | **blocking** | A per-lot `fa_peak_<lot>` fact is asserted/absent; that lot's peak nulled. |
| `FACT_MISSING_FA_INITIAL_VALUE` | **blocking** | A prior-year open lot's `fa_initial_value_<lot>` fact is asserted/absent; that lot's initial value nulled, never derived from peak/closing. |
| `FA_A2_CARDINALITY` | **blocking** | A2 row count != expected custodial accounts. |
| `FA_A3_CARDINALITY` | **blocking** | A3 row count != expected lots held anytime in CY. |
| `RULE115_INTERPRETATION` | warn (blocking-for-filing) | Component-wise vs single-rate CG reading differ (delta beyond `tol`, or one null where the other is a value); readings pinned as `unsettled`, `filed_figure` null, human confirmation required before filing. |
| `PERQUISITE_FX_BASIS_DELTA` | warn | Rule 26 (withholding) vs Rule 115 (assessment) FX spread on the perquisite. |
| `PERQUISITE_INCLUSION_UNVERIFIED` | warn | Necessary condition passed but inclusion fact not evidenced. |
| `PERQUISITE_IDENTITY_BREAK` | warn | `total_gain_fmv_x_released != taxable_compensation` on the document. |
| `AWARD_PRICE_NONZERO` | warn | Award price not `0`; may not be a plain RSU. |
| `QUARTERLY_SHARE_COUNT_MISMATCH` | warn | Quarter-end share count inconsistent with vest/sale ledger; not force-balanced. |
| `RSU_TDS_NOT_IN_FORM16` | warn | Sell-to-cover TDS not reconciled inside Form 16 TDS total. |
| `FTC_SOURCE_ALLOCATION_UNEVIDENCED` | warn | No source-allocation fact; FTC feed left null, not claimed. |
| `FMV_SOURCE_PLAN_NOT_MERCHANT_BANKER` | info | Rule 3(8)(iii): plan FMV used as merchant-banker valuation by pinned assumption. |
| `FUTURE_FA_SEED_PRESENT` | info | A Jan-Mar 2026 vest quarantined to `future_fa_seed`, not filed. |

`blocking` flags populate `output.blocking[]`; the rest populate `output.flags[]`. **Both `flags[]`
and `blocking[]` are arrays of bare STRING codes (parallel to each other), never arrays of objects.** A
flag is the code string itself (e.g. `"RULE115_INTERPRETATION"`), tested with `(.flags | index("CODE"))
!= null`, exactly as `blocking[]` is tested with `(.blocking | index("CODE")) != null`. No flag carries
a per-entry `code`/`severity`/`detail` object; the severity lives in this taxonomy table, and any
figure-level detail (such as the Rule 115 two-reading interpretation) lives in its own dedicated output
field (the bucket's `rule115_interpretation` object), never inside the flag entry. A non-empty
`blocking` array means "do not file without human resolution".

---

## 9. Output JSON schema

```json
{
  "meta": {
    "fy": "2025-26",
    "ay": "2026-27",
    "generated_from": "rsu-shareworks",
    "consumes": "form16-parser output",
    "tolerance": 1.0,
    "rule_115a_excluded": true,
    "rule_115a_exclusion_reason": "resident RSU path; Rule 115A is non-residents only"
  },
  "blocking": [],
  "flags": [],
  "_comment_flags": "blocking[] and flags[] are BOTH arrays of bare string codes, parallel (e.g. [\"RULE115_INTERPRETATION\"]); never objects. Detail for a flag lives in its own field (e.g. cg_feed.<bucket>.rule115_interpretation), not in the flag entry.",
  "input_contract": {
    "release_confirms": 0,
    "quarterly_statements": 0,
    "form16_present": false,
    "cy_ledger_present": false,
    "w8ben_on_file": null
  },
  "facts": {
    "sbi_ttbr":                { "state": "absent", "provenance": null, "rates": {} },
    "perquisite_in_form16":    { "value": null, "state": "absent", "provenance": null, "evidence_ref": null, "override_reason": null },
    "withholding_jurisdiction":{ "value": null, "state": "absent", "provenance": null, "evidence_ref": null, "override_reason": null },
    "residential_status":      { "value": null, "state": "absent", "provenance": null, "evidence_ref": null, "override_reason": null },
    "fa_peak": [],
    "fa_initial_value": []
  },
  "vests": [
    {
      "trading_symbol": "NMBS",
      "release_date": "<yyyy-mm-dd>",
      "trade_date": "<yyyy-mm-dd>",
      "fmv_at_vest_usd": 0,
      "quantity_released": 0,
      "quantity_sold": 0,
      "net_quantity": 0,
      "award_price_usd": 0,
      "fy": "2025-26",
      "cy": "2025"
    }
  ],
  "salary_feed": {
    "period": "fy_2025_26",
    "perquisite_usd_total": 0,
    "perquisite_inr_total": null,
    "perquisite_included": null,
    "necessary_condition_ok": null,
    "per_vest": [
      { "trading_symbol": "NMBS", "perquisite_usd": 0, "perquisite_inr": null,
        "fx": { "rate": null, "rate_date": null, "rule": "115" } }
    ]
  },
  "cg_feed": {
    "period": "fy_2025_26",
    "stcg_foreign_slab": {
      "full_value_consideration_inr": null, "cost_of_acquisition_inr": null,
      "cost_of_acquisition_inr_single_rate": null,
      "expenditure_inr": null, "gain_inr": null, "rate": "slab",
      "fx_consideration": { "rate": null, "rate_date": null, "rule": "115" },
      "fx_cost": { "rate": null, "rate_date": null, "rule": "115" },
      "rule115_interpretation": {
        "status": "PINNED_INTERPRETATION", "confidence": "unsettled",
        "action": "human confirmation required before filing", "filed_figure": null,
        "gain_component_wise_inr": null, "gain_single_rate_inr": null, "delta": null,
        "component_wise_basis": "s.49(2AA): the INR cost is the amount actually taxed as salary (cost at the vest-month rate)",
        "single_rate_basis": "Rule 115 Explanation 2: capital-gains income is keyed to ONE date, the last day of the month before transfer"
      },
      "lots": []
    },
    "ltcg_112_foreign": {
      "sale_consideration_inr": null, "cost_of_acquisition_inr": null,
      "cost_of_acquisition_inr_single_rate": null,
      "expenditure_inr": null, "gain_inr": null, "rate": 0.125, "indexation": false,
      "fx_consideration": { "rate": null, "rate_date": null, "rule": "115" },
      "fx_cost": { "rate": null, "rate_date": null, "rule": "115" },
      "rule115_interpretation": {
        "status": "PINNED_INTERPRETATION", "confidence": "unsettled",
        "action": "human confirmation required before filing", "filed_figure": null,
        "gain_component_wise_inr": null, "gain_single_rate_inr": null, "delta": null,
        "component_wise_basis": "s.49(2AA): the INR cost is the amount actually taxed as salary (cost at the vest-month rate)",
        "single_rate_basis": "Rule 115 Explanation 2: capital-gains income is keyed to ONE date, the last day of the month before transfer"
      },
      "lots": []
    },
    "alternate_single_rate": { "gain_inr": null, "delta_vs_primary": null },
    "setoff_input": { "foreign_stcl_inr": null, "foreign_ltcl_inr": null },
    "cfl": { "stcl_carry_forward_inr": null, "ltcl_carry_forward_inr": null }
  },
  "schedule_fa_feed": {
    "period": "cy_2025",
    "required": null,
    "residential_status_used": null,
    "a2": [],
    "a3": [],
    "expected_accounts": 0,
    "expected_lots_held_anytime_in_cy": 0,
    "a2_rows": 0,
    "a3_rows": 0
  },
  "future_fa_seed": {
    "not_fileable_for_ay_2026_27": true,
    "reason": "CY 2026 asset; AY 2026-27 Schedule FA is CY 2025 (Jan-Dec 2025)",
    "lots": []
  },
  "ftc_gate": {
    "withholding_jurisdiction": null,
    "release_confirm_withholding_is_indian_tds": null,
    "creditable_us_tax_inr": null,
    "dtaa_dividend_cap_rate": 0.25,
    "indian_tax_on_dividend_inr": null,
    "source_allocation_evidenced": false,
    "form67_due": "2027-03-31",
    "fsi": null,
    "tr": null
  }
}
```

### 9.1 Example jq checks (run against ACTUAL parser output)

```bash
# (1) Foreign gains never land in an Indian listed-equity bucket
jq -e '(.cg_feed | has("stcg_111a") or has("ltcg_112a") or has("slab_50aa")) | not' out.json

# (2) The foreign buckets exist and 112 carries the no-indexation flag at 12.5%
jq -e '.cg_feed.ltcg_112_foreign.rate == 0.125 and .cg_feed.ltcg_112_foreign.indexation == false' out.json

# (3) Rule 115A is named as excluded on the resident path
jq -e '.meta.rule_115a_excluded == true' out.json

# (4) Perquisite uses RELEASED quantity: per-vest USD perquisite == fmv * released
jq -e '[.vests[] | .fmv_at_vest_usd * .quantity_released] as $p
       | ([.salary_feed.per_vest[].perquisite_usd]) as $q
       | ($p | length) == ($q | length)
         and ([range(0; $p|length) | ($p[.] - $q[.]) | if . < 0 then -. else . end <= 1.0] | all)' out.json

# (5) A blocking flag nulls only what it feeds: an unverified rate leaves INR null, not 0
jq -e 'if (.blocking | index("SBI_TTBR_UNVERIFIED") or index("SBI_TTBR_MISSING"))
       then .salary_feed.perquisite_inr_total == null else true end' out.json

# (6) Schedule FA cardinality is an exact count, not a shape check
jq -e '.schedule_fa_feed.a2_rows == .schedule_fa_feed.expected_accounts
       and .schedule_fa_feed.a3_rows == .schedule_fa_feed.expected_lots_held_anytime_in_cy' out.json

# (7) Asserted RNOR must NOT silently suppress Schedule FA (gate stays unresolved, blocking)
jq -e 'if (.facts.residential_status.provenance == "asserted")
       then (.schedule_fa_feed.required == null)
            and (.blocking | index("SCHEDULE_FA_GATE_UNRESOLVED")) else true end' out.json

# (8) The three feeds each carry their own period key; FA is CY, others FY
jq -e '.salary_feed.period == "fy_2025_26" and .cg_feed.period == "fy_2025_26"
       and .schedule_fa_feed.period == "cy_2025"' out.json

# (9) A Jan-Mar 2026 vest is quarantined, never in the filed FA schedule
jq -e '.future_fa_seed.not_fileable_for_ay_2026_27 == true' out.json

# (10) Cost basis is never the $0 award price: any vest with a sold leg has fmv > 0 as the basis
jq -e '[.vests[] | select(.quantity_sold > 0) | .fmv_at_vest_usd > 0] | all' out.json
```

---

## 10. Deliberately deferred

Declared here so a later iteration adds behaviour without renegotiating the shape:

1. **Value-level extraction** of every Release Confirm and Statement field from the layout text.
   v0 fixes the field shapes and invariants; the regex/column-cut rules per label arrive later.
2. **The FX rate engine.** v0 keys every INR figure to a Rule 115 rate date and an `fx` sub-object
   but does not fetch, cache, or interpolate SBI TT buying rates; `sbi_ttbr` is an input fact.
3. **Multi-year retained-lot disposals.** A `net_quantity` lot sold in a **later** FY needs the
   acquisition-date SBI rate and its own disposal; v0 carries it only into Schedule FA and the CY
   ledger, not a future CG computation.
4. **ESPP and non-RSU awards.** `AWARD_PRICE_NONZERO` flags them; the discount-as-perquisite and
   purchase-FMV basis rules are out of v0 scope.
5. **The overall capital-gains set-off merge.** v0 emits foreign STCL/LTCL with sign in
   `cg_feed.setoff_input`; merging them with the Zerodha 111A/112A side and running the full
   intra-head set-off, exemption order, and CFL is the human's step (or a later consolidator), not
   this parser's.
6. **Schedule FSI / TR line construction and Form 67 generation.** v0 gates FTC on an evidenced
   source-allocation fact and emits `form67_due`; building the country-wise FSI rows, the TR relief,
   and the Form 67 payload is deferred.
7. **Form 26AS TDS reconciliation.** v0 reconciles the sell-to-cover TDS against the consumed Form 16
   TDS total only; the 26AS credit ledger (owned by `ais-tis-parser.md` section 7 and
   `form16-parser.md` section 5) is not re-implemented here.

---

## Notes / provenance

- Rules pinned to **AY 2026-27 / FY 2025-26**. Foreign shares are unlisted for Indian tax: 24-month
  boundary, s.112 at 12.5% no indexation, no Rs 1.25L exemption. Re-verify against the Income Tax
  Department's current-year instructions before filing.
- This parser computes and reconciles; a human enters/imports figures and files. Non-disclosure of
  foreign assets carries Black Money Act penalties independent of tax due, so a CA sign-off is
  strongly advised. Not tax advice.
- Sibling references: `rsu-shareworks-layout.md` (the only layout source), `capital-gains.md` and
  `foreign-assets-and-ftc.md` (statutory prose), `capital-gains-parser.md` and `ais-tis-parser.md`
  (shape), `form16-parser.md` (consumed output).
```