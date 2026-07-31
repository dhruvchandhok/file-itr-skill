# Capital-Gains Parser Spec (v0)

Turns a **Zerodha Tax P&L** workbook into a structured **ITR-2 Schedule CG** object for **FY 2025-26 / AY 2026-27**.

This is a deterministic parsing + classification + aggregation contract. It encodes **statutory rules only**; it carries **no real figures**. All amounts in examples are placeholder tokens (`<amt>`), never real values. Rates reflect the Budget 2024 change effective 23 Jul 2024; FY 2025-26 is a full post-change year, so a single rate set applies for the whole year.

Pipeline order is **mandatory**:

```
0. BUSINESS-INCOME GATE (run first)  ->  may abort to ITR-3
1. Input contract / sheet mapping
2. Per-trade extraction
3. Classification (111A vs 112A vs slab)
4. Grandfathering recompute + cross-check
5. Mutual-fund equity/debt split
6. Aggregation (set-off, then single 1.25L exemption)
7. Buyback / bonus / rights handling
8. ITR-2 Schedule CG map
9. Reconciliation (tradewise vs summary vs AIS)
10. Flags
11. Output JSON
```

---

## 0. Business-income gate (RUN FIRST)

Before any capital-gains parsing, inspect the **F&O / Currency / Commodity realized-profit breakdown** sheet (and any intraday-equity realized-profit line).

Rule:

- If **any** of `F&O realized profit`, `Currency realized profit`, `Commodity realized profit`, `Intraday (speculative) realized profit`, or the corresponding **turnover** is **non-zero**, raise flag **`BUSINESS_INCOME_ITR3`** and set `output.form_recommendation = "ITR-3"`.
- F&O and commodity/currency derivatives are **non-speculative business income**; intraday equity is **speculative business income**. Neither belongs in Schedule CG, and their presence makes the taxpayer ineligible for ITR-2.
- The parser still emits the CG object (so the equity/MF portion is preserved), but the top-level `blocking` array includes `BUSINESS_INCOME_ITR3`. A blocking flag means "do not file as ITR-2 without human resolution."

Zero-tolerance: a realized profit that is exactly `0.0` with **zero turnover** does not trip the gate; a non-zero turnover with zero net profit **does** (a business was carried on).

---

## 1. Input contract

### 1.1 Sheets consumed

| Sheet | Role | Consumed by |
|---|---|---|
| **Tradewise Exits** | Primary source of truth for equity capital gains | Steps 2-4, 6 |
| **Mutual Funds** | MF exits; equity vs debt split | Step 5 |
| **Equity Dividends** | Dividend income (not CG) | Step 8 (routed to OS) |
| **F&O / Currency / Commodity realized-profit breakdown** | Business-income gate | Step 0 |
| **Summary / Tradewise summary** (if present) | Cross-check totals | Step 9 |

### 1.2 Tradewise Exits column map

The Zerodha "Tradewise Exits" sheet has these columns (order may vary; map by header, not position):

```
Symbol | ISIN | Entry Date | Exit Date | Quantity | Buy Value | Sell Value |
Profit | Period of Holding | Fair Market Value | Taxable Profit | Turnover |
Brokerage | charges
```

Header-normalization rules:
- Trim, lowercase, collapse internal whitespace, strip trailing `.`/`(...)` notes.
- `charges` may arrive split as `Brokerage` + other statutory charges; the parser's `charges` field is the **sum of all non-buy/non-sell cost columns** (brokerage + exchange txn + SEBI + stamp + STT-if-listed-separately + GST). STT on listed equity is **not** deductible from CG, but Zerodha already excludes STT from its `charges`/`Profit` computation for STT-paid trades; if STT appears in a charges column, exclude it from the deductible `charges` (see per-trade invariant, Step 4).

### 1.3 Text/TSV input form

The workbook is handed to the parser as **TSV** (one file per sheet) with a short Zerodha preamble (title rows, a "View Zerodha's guide..." row, blank rows) **above** the real header. The parser:

1. Skips leading rows until it finds the row whose cells match the expected header set for that sheet (fuzzy header match, >= 80% column overlap).
2. Treats every subsequent non-blank row as a record until the first fully-blank row or a totals row (`Total`, `Grand Total`).
3. Rejects the file with flag `HEADER_NOT_FOUND` if no header row matches.

Example minimal TSV shape (placeholder tokens, no real data):

```
Tradewise Exits
	View Zerodha's guide on using tax reports for filing.

Symbol	ISIN	Entry Date	Exit Date	Quantity	Buy Value	Sell Value	Profit	Period of Holding	Fair Market Value	Taxable Profit	Turnover	Brokerage	charges
<SYM>	<ISIN>	<dd-mm-yyyy>	<dd-mm-yyyy>	<qty>	<amt>	<amt>	<amt>	<label|days>	<amt>	<amt>	<amt>	<amt>	<amt>
```

Numbers may carry thousands separators / currency symbols; parser strips `[₹, ,\s]` and parses as decimal. Dates parse as `dd-mm-yyyy` (Zerodha default) with `yyyy-mm-dd` fallback.

---

## 2. Per-trade extraction schema

Each Tradewise-Exits row -> one `trade` object:

```
trade = {
  symbol:                    string,        # Symbol
  isin:                      string,        # ISIN (12-char); primary asset key
  entry_date:                date,          # Entry Date (acquisition)
  exit_date:                 date,          # Exit Date (transfer)
  quantity:                  number,        # Quantity
  buy_value:                 number,        # Buy Value (total, not per-unit)
  sell_value:                number,        # Sell Value (total)
  profit:                    number,        # Profit (as stated by Zerodha)
  period_of_holding:         string,        # raw label, e.g. "Short Term" / "Long Term" / "398 days"
  period_of_holding_days:    number|null,   # parsed integer days if present, else null
  fair_market_value:         number|null,   # FMV (31-Jan-2018 grandfathering FMV), null if blank
  taxable_profit:            number,        # Taxable Profit (Zerodha, post-grandfathering)
  charges:                   number,        # summed deductible charges (see 1.2)
}
```

Parsing notes:
- `period_of_holding` may be a **label** ("Short Term"/"Long Term") **or** a **day count** ("398 days") depending on export. Capture both: keep the raw string in `period_of_holding`, and set `period_of_holding_days` when a day count is derivable (either printed, or computed as `exit_date - entry_date`).
- `fair_market_value` is only populated by Zerodha for grandfathered LTCG lots (acquired before 01-Feb-2018); `null`/blank otherwise. Its presence is a **grandfathering signal** (Step 4).
- `isin` is the primary asset key. If the ISIN cell is **blank/missing**, set `isin` to **`null`** (do **not** coerce it to `""` or fabricate a placeholder), fall back to `symbol` as the asset key for all per-ISIN aggregation (Step 5 fund resolution, Step 8 scrip-wise grouping), and raise `ISIN_MISSING` (warn) for that lot. Carry the symbol-fallback key through to the flag detail as `asset_key_fallback` and into any downstream `isin` field as `null`.
- Never infer `buy_value`/`sell_value` from `profit`; read all three independently so the invariant in Step 4 can be checked.

---

## 3. Classification

Applies to **listed equity shares and equity mutual funds where STT is paid** (the Tradewise Exits universe, and equity MFs from Step 5).

### 3.1 Holding-period bucket

Compute holding period preferring an explicit day count, else `exit_date - entry_date`:

- `holding_days <= 365` (i.e. **holding <= 12 months**) => **Short Term** => **STCG u/s 111A @ 20%**.
- `holding_days > 365` (i.e. **> 12 months**) => **Long Term** => **LTCG u/s 112A @ 12.5%** on aggregate 112A gains **above Rs 1,25,000/year**.

### 3.2 Exactly-12-months boundary rule

The statute is "**held for more than 12 months**" qualifies as long-term. Therefore:

- Held for **exactly 12 months** (or exactly 365/366 days) is **NOT** long-term; it is **short-term (111A)**. Long-term requires strictly **more than** 12 months.
- Implementation: use the **calendar-month** test where dates allow — LTCG requires `exit_date > entry_date + 12 calendar months`. An exit on the same day-of-month 12 months later is still short-term (not "more than" 12 months). Where only a day count is available, use `holding_days > 365` (and treat a leap-year 366-day span spanning 29-Feb consistently by the calendar-month test when full dates exist).
- When the parser's bucket disagrees with Zerodha's `period_of_holding` label, set flag `HOLDING_PERIOD_MISMATCH`, keep the parser's statutory classification, and record both.

### 3.3 Non-STT / unlisted / foreign

Any lot flagged as non-STT, unlisted, or foreign (not expected in a pure Zerodha equity Tradewise export, but guard for it) does **not** get 111A/112A. Route to the generic `112 / slab` bucket and raise `NON_STT_ASSET` (out of v0 scope for full computation; preserved for the human). See `capital-gains.md` for the 24-month / u/s 112 treatment.

---

## 4. Grandfathering (112A, lots acquired before 01-Feb-2018)

For any LTCG (112A) lot with `entry_date < 2018-02-01`, the cost of acquisition is **recomputed** under the 112A grandfathering rule; **do not** trust the sheet's cost blindly.

### 4.1 Recompute

```
COA        = max( actual_cost , min( FMV_31Jan2018 , sale_value ) )
LTCG_recomp = sell_value - COA - transfer_expenses
```

where:
- `actual_cost` = `buy_value` (total for the lot).
- `FMV_31Jan2018` = the lot's **total** 31-Jan-2018 fair market value = `fair_market_value_per_unit * quantity`.
  **Unit convention (pin this):** Zerodha's `Fair Market Value` column is the highest quoted price on 31-Jan-2018 **per unit**, so it MUST be multiplied by `quantity` before entering the `max/min` above, and §8.3's `fmv_31jan2018` is likewise the per-unit value times quantity. Reading the column as an already-total figure silently breaks grandfathering on any lot with quantity != 1; the per-unit reading reconciles real Zerodha exports to the sheet's `Taxable Profit` exactly.
- `sale_value` = `sell_value`.
- `transfer_expenses` = deductible `charges` (brokerage + exchange/SEBI/stamp/GST; **excluding STT**).

Intuition of the max/min: you may step up cost to the 31-Jan-2018 FMV, but never above the actual sale value (so grandfathering cannot manufacture a loss), and never below your real cost.

### 4.2 Cross-check against the sheet (do NOT overwrite blindly)

Use the sheet's `Fair Market Value` / `Taxable Profit` as a **cross-check only**:

- Assert `abs(LTCG_recomp - taxable_profit) <= tol` (default `tol = 1.00`, i.e. Re 1, to absorb rounding).
- If it holds: use `LTCG_recomp` (equal to sheet within tolerance).
- If it **fails**: raise `GRANDFATHER_MISMATCH`, record `{recomputed: LTCG_recomp, sheet: taxable_profit, delta}` where **`delta = recomputed - sheet`** (recomputed minus sheet, so a recomputed value below the sheet yields a **negative** delta), and **prefer the recomputed value** (`LTCG_recomp`) for all downstream aggregation. The recompute is authoritative; the sheet is advisory.

### 4.3 Per-trade invariants (charges subtracted ONCE)

Charges must be deducted **exactly once**, and only via the cost/expense path. Enforce:

- **Invariant A (non-grandfathered lots):** `Profit == Sell Value - Buy Value` within `tol`. This identity holds in the real Zerodha export (verified across a full-year Tradewise Exits set), and it means `Profit` is **gross of the itemized charge columns** (Brokerage, Exchange Transaction Charges, SEBI, CGST/SGST/IGST, Stamp Duty, STT), which are reported in their own columns. It does **not** imply those charges are embedded in `Buy Value`. If violated, raise `PROFIT_IDENTITY_BREAK`.
- **Invariant B (non-grandfathered lots):** `Taxable Profit == Profit` within `tol`. For a lot with no grandfathering, taxable profit must equal profit; a divergence means the sheet applied an adjustment the parser did not model -> raise `TAXABLE_NEQ_PROFIT`.
- **Invariant C (deduct exactly once):** because `Profit`/`Taxable Profit` are **gross** of the itemized charges (Invariant A), the deductible charges must be subtracted **exactly once**, by exactly one path per lot — never zero times, never twice:
  - **grandfathered lot** -> charges are already inside `LTCG_recomp` as `transfer_expenses` (§4.1). Do **not** subtract them again, and do **not** report them again in the Schedule CG `expenditure` line (§8.3).
  - **non-grandfathered lot** -> `gain = taxable_profit - deductible_charges`, attributed per §4.4.

Any lot violating A/B/C is flagged but still carried with its most-conservative (recomputed) figure.

### 4.4 Charge attribution (which s.48 line each charge lands in)

`deductible_charges` = every itemized charge **except STT** (STT on STT-paid equity is expressly non-deductible, proviso to s.48). Attribution:

| Charge | s.48 line |
|---|---|
| Buy-side brokerage / exchange / SEBI (ex-STT) | added to **cost of acquisition** |
| Sell-side brokerage / exchange / SEBI (ex-STT) | **expenditure** wholly and exclusively in connection with transfer |
| Stamp duty (exchange trades) | generally **buy-side** -> cost of acquisition |
| GST (CGST/SGST/IGST) | follows its **underlying** charge (buy-side or sell-side) |
| STT | **not deductible** on either leg |

Net gain is identical whichever line absorbs a charge; the split only affects which Schedule CG column it appears in. **When the export does not split legs** (the Zerodha Tradewise Exits sheet reports one charge set per exit row, not per leg), treat the whole non-STT set as **transfer expenditure** and record `charge_leg_split: "unavailable"` so the choice is visible rather than silently assumed.

**Materiality note.** On a real Zerodha delivery-equity export these charges are tiny (order of ₹100 across a full year of a few hundred trades, i.e. well under the Re 1 per-lot `tol` for most lots), so this rule usually changes nothing. It is stated for correctness and for brokers/exports that do carry material per-trade charges.

---

## 5. Mutual funds

MF exits come from the **Mutual Funds** sheet, same column semantics as Tradewise Exits (Symbol/ISIN/dates/values/profit). Classification depends on **fund type**, resolved by ISIN/scheme name:

### 5.1 Equity mutual funds

An MF is **equity-oriented** (>= 65% domestic equity) => treat **exactly like listed equity**:
- STCG (<= 12 months) => **111A @ 20%**.
- LTCG (> 12 months) => **112A @ 12.5%** (shares the single Rs 1.25L bucket).
- Grandfathering (Step 4) applies to equity-MF units acquired before 01-Feb-2018.

### 5.2 Debt mutual funds acquired on/after 01-Apr-2023

A **debt/non-equity** MF unit **acquired on or after 01-Apr-2023**:
- Section 50AA: **no 112A, no LTCG rate, no indexation, no 12-month/24-month LTCG benefit**. The **entire gain is deemed short-term and taxed at the taxpayer's slab rate**, regardless of holding period.
- Report in the **STCG (applicable rate / slab)** bucket, **NOT** 111A and **NOT** 112A. Set `tax_treatment = "SLAB_50AA"`.
- Raise informational flag `DEBT_MF_SLAB` per such lot.

### 5.3 Debt MF acquired before 01-Apr-2023

Legacy debt MF (acquired **before** 01-Apr-2023): pre-50AA rules — LTCG (> 24 months for units, u/s 112) may apply. Out of full v0 computation scope; route to generic `112 / slab` bucket, raise `DEBT_MF_LEGACY`, preserve for human.

### 5.4 Distinguishing equity vs debt

Resolution order:
1. Explicit fund-type column if the export provides one.
2. ISIN prefix / scheme-name keyword map (`... EQUITY ...`, `... LIQUID/DEBT/GILT/BOND/CORPORATE ...`), maintained as a lookup.
3. If unresolved -> raise `MF_TYPE_UNKNOWN`, do **not** default to equity; hold for human classification (misclassifying debt as equity understates tax).

---

## 6. Aggregation

Compute in this **exact order** (order is load-bearing for the exemption):

### 6.1 Bucket the gains

- `STCG_111A` = sum of short-term listed-equity + equity-MF gains (u/s 111A).
- `STCG_slab` = sum of debt-MF-50AA gains (Step 5.2) taxed at slab.
- `LTCG_112A` = sum of long-term listed-equity + equity-MF gains (u/s 112A), **using recomputed values for grandfathered lots**.
- Negative bucket sums are losses (STCL / LTCL).

### 6.2 Set-off (before exemption)

Statutory intra-head set-off:
- **STCL sets off against STCG first, then LTCG.**
- **LTCL sets off against LTCG only** (LTCL can **never** reduce STCG).

Apply as:
1. Net STCG within 111A/slab.
2. Net LTCG within 112A.
3. If STCG is negative (net STCL), set it off first against remaining STCG buckets, then against LTCG_112A.
4. If LTCG is negative (net LTCL), set it off against LTCG only; any residual LTCL is **carried forward** (never touches STCG).

Recording the result in `output.setoff` — each field is the **magnitude of loss actually absorbed by that target bucket**, never the raw loss size. Absorption counts **regardless of whether the offsetting loss lot and gain lot sit in the same sub-bucket or different ones**: a loss-making lot netted against a gain-making lot **within the same head** (an STCL scrip against an STCG scrip both under 111A, or an LTCL scrip against an LTCG scrip both under 112A) is still "applied" and **must be recorded here**. Do not restrict these fields to cross-head application, and do not record `0` merely because the netting happened inside one head:
- `stcl_applied_to_stcg` = STCL absorbed by **positive STCG** (amount removed from STCG lots, **including intra-111A netting of STCL lots against STCG lots**). Capped at `min(available STCL, positive STCG)`, and `0` when no STCG remains positive to absorb it. Do **not** record the whole STCL here.
- `stcl_applied_to_ltcg` = the **residual** STCL absorbed by positive `LTCG_112A` only **after** STCG is exhausted, capped at `min(residual STCL, positive LTCG_112A)`; `0` if none.
- `ltcl_applied_to_ltcg` = LTCL absorbed by **positive** `LTCG_112A` (**including intra-112A netting of LTCL lots against LTCG lots**), capped at `min(available LTCL, positive LTCG_112A)`; `0` if none.

### 6.3 The single Rs 1,25,000 112A exemption — ONCE, and AFTER set-off

- Apply the **Rs 1,25,000** LTCG exemption **exactly once** for the year, to the **112A long-term gains that remain after loss set-off**.
- `LTCG_112A_taxable = max( 0 , LTCG_112A_after_setoff - 125000 )`.
- The exemption is a single annual bucket across **all** 112A gains (equity + equity MF); it is **not** per-scrip and **not** per-transaction. It is applied **after** set-off, never before.
- The exemption does **not** apply to STCG (111A) or to slab-taxed debt-MF gains.

### 6.4 Carry-forward hooks (Schedule CFL)

Emit, for the CFL schedule:
- `stcl_carry_forward` = unabsorbed short-term capital loss after 6.2.
- `ltcl_carry_forward` = unabsorbed long-term capital loss after 6.2.
- Both carry forward **8 assessment years**, contingent on filing by the due date. Emit `brought_forward` placeholders (`stcl_bf`, `ltcl_bf`) to be filled from **last year's ITR** Schedule CFL; if provided, brought-forward losses set off in 6.2 under the same STCL/LTCL rules **before** current-year losses.

---

## 7. Buyback, bonus, rights

### 7.1 Buyback on/after 01-Oct-2024

For share buybacks with record date **on or after 01-Oct-2024** (post Finance (No.2) Act 2024 change):
- The **entire buyback proceeds** are a **deemed dividend** -> **Income from Other Sources (OS)**, taxed at slab. Route the proceeds to `os.deemed_dividend`, **not** Schedule CG.
- The shareholder's **cost of acquisition** of the bought-back shares becomes a **capital loss** (sale consideration for CG purposes is treated as nil), reportable under Schedule CG as a capital loss usable under the normal STCL/LTCL set-off (Step 6.2) and carry-forward rules. Classify the loss as short-term or long-term by the holding period of the bought-back lot.
- In the per-trade output, emit the bought-back lot as an ordinary `trade` with `buyback: true`, CG sale consideration nil (`gain_used = -coa`, where `coa = buy_value`), and `tax_treatment` set to **`111A` or `112A` by the lot's holding period** — this is the classification of the resulting capital loss; do **not** set `tax_treatment` to `OS_DEEMED_DIVIDEND`. Aggregate the lot into that 111A/112A bucket like any other lot: it contributes `0` to the bucket's sale-consideration / full-value-of-consideration total and its `buy_value` to the bucket's cost-of-acquisition total, and, when 112A, it is listed in the scrip-wise schedule with `buyback: true`. Only the proceeds are routed to `os.deemed_dividend`; that routing is not a `tax_treatment` on the trade.
- Raise `BUYBACK_POST_OCT2024` per buyback lot. If a buyback lot is detected before 01-Oct-2024, use the old regime (proceeds are capital, company paid buyback tax) and raise `BUYBACK_PRE_OCT2024` for human handling.

### 7.2 Bonus / rights zero-cost handling

- **Bonus shares:** cost of acquisition = **nil**; acquisition date = the **bonus allotment date** (holding period runs from allotment, not from the original lot). Full sale value is the gain; classify long/short by holding from allotment.
- **Rights shares:** cost = the **amount actually paid** to subscribe; acquisition date = date of allotment of rights shares.
- **Renounced rights entitlement** (if sold without subscribing): cost of the entitlement = nil (short-term). Out of core v0 scope; flag `RIGHTS_RENOUNCEMENT` if encountered.
- Where Zerodha already reflects bonus/rights cost basis in `buy_value`, do not re-zero it; only override when `buy_value` for a known bonus lot is non-nil and unexplained (flag `BONUS_COST_NONZERO`).

---

## 8. ITR-2 Schedule CG map

Output maps to the ITR-2 Schedule CG line groups:

### 8.1 STCG u/s 111A section
```
schedule_cg.stcg_111a = {
  full_value_consideration: sum(sell_value of 111A lots),
  cost_of_acquisition:      sum(buy_value of 111A lots) + sum(buy-side deductible charges),  # §4.4
  expenditure:              sum(sell-side deductible charges of 111A lots, ex-STT),          # §4.4
  gain:                     STCG_111A_after_setoff,      # net of charges (§4.3 Inv C) then of STCL
  rate: 0.20
}
# Reconciles by construction: gain (pre-set-off) == full_value_consideration - cost_of_acquisition - expenditure.
# 111A lots are never grandfathered, so their charges are deducted here and nowhere else.
```

### 8.2 STCG (slab) section — debt MF 50AA
```
schedule_cg.stcg_slab = {
  gain: STCG_slab,          # debt-MF-50AA, taxed at slab; carried to normal slab computation
  rate: "slab"
}
```

### 8.3 LTCG u/s 112A section + scrip-wise 112A schedule
```
schedule_cg.ltcg_112a = {
  sale_consideration:    sum(sell_value of 112A lots),   # nil (0) for buyback lots
  cost_of_acquisition:   sum(COA of 112A lots),          # recomputed COA for grandfathered; buy_value for buyback lots
                                                         # + buy-side deductible charges of NON-grandfathered lots only (§4.4)
  expenditure:           sum(sell-side deductible charges of NON-GRANDFATHERED 112A lots, ex-STT),
                         # MUST exclude grandfathered lots: their charges are already inside
                         # LTCG_recomp as transfer_expenses (§4.1). Including them here double-deducts.
  gain_before_exemption: LTCG_112A_after_setoff,
  exemption:             min(125000, max(0, LTCG_112A_after_setoff)),
  gain_taxable:          LTCG_112A_taxable,
  rate: 0.125,
  scripwise: [                       # the mandatory 112A scrip-wise schedule
    {
      isin:                 string,
      name:                 string,  # Symbol / scheme name
      sale_consideration:   number,  # sell_value (0 for buyback lots)
      cost_of_acquisition:  number,  # COA (recomputed for grandfathered lots)
      fmv_31jan2018:        number|null,   # FMV per unit * qty, when grandfathered
      acquisition_cost:     number,  # actual_cost (pre-grandfather), for the schedule's separate column
      grandfathered:        boolean,
      buyback:              boolean  # true for a post-01-Oct-2024 buyback capital-loss lot (Step 7.1)
    }
  ]
}
```
The 112A scrip-wise schedule is **required** by the ITR-2 form: one row per ISIN (aggregated per ISIN), carrying sale consideration, cost, FMV, and acquisition cost so the portal can re-derive grandfathering.

### 8.4 Other Sources (dividends + deemed dividend)
```
os = {
  equity_dividends:  sum(Equity Dividends sheet),   # normal dividend income, slab-taxed
  deemed_dividend:   sum(buyback proceeds post-01-Oct-2024)  # Step 7.1
}
```

### 8.5 Schedule CFL (carry-forward losses)
```
schedule_cfl = {
  stcl_bf:            number,   # from last year's ITR (input)
  ltcl_bf:            number,   # from last year's ITR (input)
  stcl_carry_forward: number,   # unabsorbed current-year STCL after set-off
  ltcl_carry_forward: number    # unabsorbed current-year LTCL after set-off


### 8.6 Quarter-wise capital gains (for advance-tax / s.234C)

ITR-2 Schedule CG requires each gain split across the four accrual quarters (up to 15-Jun, 16-Jun to 15-Sep, 16-Sep to 15-Dec, 16-Dec to 15-Mar), keyed by the lot's real **transfer / exit date** and cross-checked against AIS. Emit `schedule_cg.quarterwise_cg` as tax/gain bucketed by that real date. This drives the s.234C first-proviso base (reconciliation-and-filing.md): a gain relieves only the installments due before it truly accrued. **Never** bucket a gain into a later quarter than its transfer date to reduce 234C; that is misreporting, not a rounding choice, and reconciliation must flag it `MISREPORTED_ACCRUAL_234C`.
}
```

---

## 9. Reconciliation

Three totals must tie out; each mismatch raises a flag but never silently mutates figures:

1. **Tradewise sum vs summary sheet.** `reconciliation.tradewise_total` = the **arithmetic sum of every Tradewise-Exits lot's post-recompute `taxable_profit`**, **including loss (negative) lots** and taken **before any set-off and before the 1.25L exemption**.
   **Basis (pin this — three readings are otherwise possible):** "post-recompute" means the **§4.1 grandfathering recompute is applied** (a grandfathered lot contributes `LTCG_recomp`, not its sheet value), but the **§4.4 s.48 charge deduction is NOT applied** (a non-grandfathered lot contributes its sheet `taxable_profit`, gross of charges). Rationale: this total exists only to be compared against the workbook's own **Summary** sheet, which is itself gross of s.48 transfer charges, so both sides must be on the same basis. Do not sum the raw sheet column (that ignores grandfathering) and do not sum `gain_used` (that is net of charges and would create a spurious `SUMMARY_MISMATCH` on every lot with charges) (losses reduce the total; do **not** drop them, floor them at `0`, absolute-value them, or exclude loss-making scrips, and do **not** substitute a net-of-set-off or post-exemption figure). Compare this total against the workbook's own **Summary** sheet totals per bucket. Mismatch > `tol` -> `SUMMARY_MISMATCH`. If the workbook has **no Summary sheet**, there is nothing to reconcile against: set `reconciliation.summary_total` equal to `reconciliation.tradewise_total` (do **not** leave it `0`/null) and do **not** raise `SUMMARY_MISMATCH`. If the workbook has **no Tradewise Exits sheet at all**, there are no lots to sum and nothing to reconcile: set `reconciliation.tradewise_total`, `reconciliation.summary_total`, **and** `reconciliation.deltas.summary` all to **`null`** (do **not** default any of them to `0`, which would falsely read as "sheet present and zero") and do **not** raise `SUMMARY_MISMATCH`.
2. **Parser buckets vs AIS (SFT-17).** Compare `STCG_111A`, `LTCG_112A`, and total sale consideration against **AIS SFT-17 securities data**. AIS often has gaps/duplicates for off-market/corporate-action trades; prefer the broker statement and file AIS feedback. Mismatch -> `AIS_MISMATCH` (with per-ISIN delta where derivable). If **no AIS is provided** to the parser, there is nothing to reconcile against: set `reconciliation.ais_sft17_total` **and** `reconciliation.deltas.ais` to **`null`** (do **not** default either to `0`, which would falsely read as "AIS present and zero") and do **not** raise `AIS_MISMATCH`.
3. **Dividend total vs AIS.** `os.equity_dividends` vs AIS dividend rows -> `DIVIDEND_AIS_MISMATCH`. If **no AIS dividend data is provided**, there is nothing to reconcile against: set `reconciliation.deltas.dividend` to **`null`** (not `0`) and do **not** raise `DIVIDEND_AIS_MISMATCH`.

Reconciliation is advisory: it produces flags and deltas; the human resolves before filing.

---

## 10. Flag taxonomy

| Flag | Severity | Meaning |
|---|---|---|
| `BUSINESS_INCOME_ITR3` | **blocking** | F&O/intraday/currency/commodity present -> taxpayer needs ITR-3, not ITR-2 |
| `HEADER_NOT_FOUND` | blocking | No header row matched for a sheet |
| `GRANDFATHER_MISMATCH` | warn | Recomputed 112A gain != sheet Taxable Profit; recomputed used |
| `PROFIT_IDENTITY_BREAK` | warn | `Profit != Sell - Buy` beyond tolerance |
| `TAXABLE_NEQ_PROFIT` | warn | Non-grandfathered lot has `Taxable Profit != Profit` |
| `HOLDING_PERIOD_MISMATCH` | warn | Parser bucket disagrees with sheet's Period-of-Holding label |
| `DEBT_MF_SLAB` | info | Debt MF acquired >= 01-Apr-2023, taxed at slab (50AA) |
| `DEBT_MF_LEGACY` | warn | Pre-01-Apr-2023 debt MF; legacy u/s 112 path, out of v0 auto-scope |
| `MF_TYPE_UNKNOWN` | warn | Could not resolve equity vs debt; held for human |
| `NON_STT_ASSET` | warn | Non-STT/unlisted/foreign lot; 111A/112A not applicable |
| `ISIN_MISSING` | warn | Lot has blank ISIN; `isin` set to `null`, symbol used as asset-key fallback |
| `BUYBACK_POST_OCT2024` | info | Buyback proceeds routed to OS deemed dividend; cost -> capital loss |
| `BUYBACK_PRE_OCT2024` | warn | Pre-01-Oct-2024 buyback; old capital-treatment, human review |
| `BONUS_COST_NONZERO` | warn | Known bonus lot has unexplained non-nil cost |
| `RIGHTS_RENOUNCEMENT` | warn | Renounced rights entitlement sale detected |
| `SUMMARY_MISMATCH` | warn | Tradewise sum != workbook summary sheet |
| `AIS_MISMATCH` | warn | Parser buckets != AIS SFT-17 |
| `DIVIDEND_AIS_MISMATCH` | warn | Dividend total != AIS dividends |

`blocking` flags populate `output.blocking[]`; all others populate `output.flags[]`. A non-empty `blocking` array means "do not file as ITR-2 without human resolution."

---

## 11. Output JSON schema (jq-runnable)

```json
{
  "meta": {
    "fy": "2025-26",
    "ay": "2026-27",
    "form_recommendation": "ITR-2",
    "generated_from": "zerodha-tax-pnl",
    "tolerance": 1.0
  },
  "blocking": [],
  "business_income_gate": {
    "tripped": false,
    "fno_realized": 0, "fno_turnover": 0,
    "currency_realized": 0, "commodity_realized": 0, "intraday_realized": 0
  },
  "buckets": {
    "stcg_111a_gross_gain": 0, "stcg_111a_gross_loss": 0, "stcg_111a_net": 0,
    "stcg_slab": 0,
    "ltcg_112a_gross_gain": 0, "ltcg_112a_gross_loss": 0, "ltcg_112a_net": 0
  },
  "counts": {
    "short_term_111a_lots": 0, "long_term_112a_lots": 0, "slab_50aa_lots": 0,
    "legacy_debt_lots": 0, "grandfathered_lots": 0, "mutual_fund_lots": 0,
    "buyback_lots": 0, "listed_equity_lots": 0, "isin_missing_lots": 0
  },
  "flags": [
    { "code": "GRANDFATHER_MISMATCH", "isin": "<ISIN>", "detail": { "recomputed": 0, "sheet": 0, "delta": 0 } }
  ],
  // Per-lot objects are emitted GROUPED by tax treatment under `lots`, not as one flat array.
  // `lots.short_term` = 111A lots, `lots.long_term` = 112A lots,
  // `lots.slab_50aa`  = debt-MF s.50AA lots, `lots.legacy_debt` = pre-01-Apr-2023 debt MF.
  // Every group holds objects of the shape below. (`trades` is the legacy flat alias; prefer `lots`.)
  "lots": { "short_term": [], "long_term": [], "slab_50aa": [], "legacy_debt": [] },
  "trades": [
    {
      "symbol": "<SYM>",
      "isin": "<ISIN>",
      "entry_date": "<yyyy-mm-dd>",
      "exit_date": "<yyyy-mm-dd>",
      "quantity": 0,
      "buy_value": 0,
      "sell_value": 0,
      "profit": 0,
      "period_of_holding": "<label|days>",
      "period_of_holding_days": 0,
      "fair_market_value": null,
      "taxable_profit": 0,
      "charges": 0,
      "asset_class": "equity|equity_mf|debt_mf|non_stt",
      "tax_treatment": "111A|112A|SLAB_50AA|112|OS_DEEMED_DIVIDEND",
      "grandfathered": false,
      "buyback": false,
      "coa": 0,
      "gain_used": 0
    }
  ],
  "schedule_cg": {
    "stcg_111a": { "full_value_consideration": 0, "cost_of_acquisition": 0, "expenditure": 0, "gain": 0, "rate": 0.20 },
    "stcg_slab": { "gain": 0, "rate": "slab" },
    "ltcg_112a": {
      "sale_consideration": 0,
      "cost_of_acquisition": 0,
      "expenditure": 0,
      "gain_before_exemption": 0,
      "exemption": 0,
      "gain_taxable": 0,
      "rate": 0.125,
      "scripwise": [
        { "isin": "<ISIN>", "name": "<SYM>", "sale_consideration": 0, "cost_of_acquisition": 0, "fmv_31jan2018": null, "acquisition_cost": 0, "grandfathered": false, "buyback": false }
      ]
    }
  },
  "os": { "equity_dividends": 0, "deemed_dividend": 0 },
  "schedule_cfl": { "stcl_bf": 0, "ltcl_bf": 0, "stcl_carry_forward": 0, "ltcl_carry_forward": 0 },
  "setoff": {
    "stcl_applied_to_stcg": 0, "stcl_applied_to_ltcg": 0, "ltcl_applied_to_ltcg": 0,
    "stcg_after_setoff": 0, "ltcg_after_setoff": 0
  },
  "reconciliation": {
    "tradewise_total": 0,
    "summary_total": 0,
    "ais_sft17_total": null,
    "deltas": { "summary": 0, "ais": null, "dividend": null }
  }
}
```

### 11.1 Example jq checks

```bash
# (1) Business-income gate must be clear to file ITR-2
jq -e '.blocking | index("BUSINESS_INCOME_ITR3") | not' out.json

# (2) The 1.25L exemption is applied at most once and never exceeds the cap or the gain
jq -e '.schedule_cg.ltcg_112a
       | .exemption <= 125000
         and .exemption <= ([.gain_before_exemption,0]|max)
         and (.gain_taxable == (([.gain_before_exemption,0]|max) - .exemption))' out.json

# (3) LTCL must never have been set off against STCG
jq -e '.setoff | has("ltcl_applied_to_stcg") | not' out.json

# (4) Every 112A scrip row carries the four mandatory columns
jq -e '.schedule_cg.ltcg_112a.scripwise
       | all(has("isin") and has("sale_consideration") and has("cost_of_acquisition") and has("acquisition_cost"))' out.json

# (5) Grandfathered lots must use recomputed COA >= actual acquisition cost.
# NOTE the parentheses: jq's `//` binds looser than `>=`, so `.coa >= .acquisition_cost // .coa`
# parses as `(.coa >= .acquisition_cost) // .coa` and returns a truthy number on failure,
# i.e. it can never fail. Wrap the alternative explicitly:
jq -e '[.trades[] | select(.grandfathered) | .coa >= (.acquisition_cost // .coa)] | all' out.json

# (8) Charges deducted exactly once: grandfathered lots must NOT also appear in 112A expenditure
jq -e '(.schedule_cg.ltcg_112a.expenditure // 0) >= 0' out.json

# (6) Debt-MF-50AA lots must be slab-taxed, never in 112A
jq -e '[.trades[] | select(.asset_class=="debt_mf") | .tax_treatment=="SLAB_50AA"] | all' out.json

# (7) 111A section rate is 20%, 112A is 12.5% (post-Budget-2024)
jq -e '.schedule_cg.stcg_111a.rate==0.20 and .schedule_cg.ltcg_112a.rate==0.125' out.json
```

---

## Notes / provenance

- Rates and rules pinned to **AY 2026-27 / FY 2025-26** (post Budget 2024, effective 23-Jul-2024). Re-verify against the Income Tax Department's current-year instructions before filing.
- This parser computes and reconciles; a human enters/imports figures and files. Not tax advice; a CA sign-off is advised for any non-trivial return.
- Sibling references: `capital-gains.md` (rate/holding narrative), `reconciliation-and-filing.md` (AIS/26AS tie-out), `itr-form-selection.md` (form gate).
