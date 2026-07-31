# Schedule AL (Assets and Liabilities)

Schedule AL reports the taxpayer's assets and liabilities at the END of the financial year. It is a
disclosure schedule, not a tax computation: nothing here changes the tax payable, but an omission or a
wrong basis is a filing defect that invites scrutiny. This file is **methodology only**; every example
is an abstract placeholder or a synthetic allowlisted token, never a real PAN, name, amount, or date.

Rules pinned to **AY 2026-27 / FY 2025-26**. Re-verify against current instructions before filing.

## Who must file

Schedule AL is **mandatory when total income exceeds ₹50,00,000 (₹50L)** for the year. Read the gate
off the computed **total income**, not gross salary and not taxable income after Chapter VI-A only:
the ₹50L test is on the total income figure that feeds the slab computation. Just over the threshold
triggers it; at or below, the schedule is omitted. See `itr-form-selection.md`.

The gate is independent of regime and of whether ITR-2 is otherwise required.

**The ₹50L total-income test is the SOLE trigger.** Nothing else pulls Schedule AL in: holding
foreign assets (Schedule FA filed), or owning assets worth more than ₹50L, does **not** trigger AL
on its own. At or below ₹50L total income the schedule is **omitted entirely** and its movable /
immovable / liability blocks are absent, however large the asset base. Adding a second, non-income
trigger is a filing error. Fixture: `fixtures/al/case-schedule-al-only-above-50l`.

## What is reported, and on what basis

Report **all** assets, Indian and foreign, plus the liabilities related to them:

- **Immovable** property (land, buildings), at **cost**.
- **Movable** assets: jewellery/bullion, vehicles, financial assets (bank balances, shares and
  securities including **foreign shares**), and cash in hand, at **cost**.
- **Liabilities** in relation to those assets (e.g. a housing loan against a flat), at the
  **outstanding balance** as on the year-end.

**The basis is COST, not market value.** Every asset is carried at its acquisition cost, so an asset
that has appreciated is still reported at what was paid for it, never at its current value.

**As-on date: 31 March of the financial year** (31 March 2026 for AY 2026-27), the financial-year end.

## Foreign shares appear in BOTH Schedule FA and Schedule AL, on DIFFERENT bases

This is the classic trap. The same foreign RSU/ESPP/stock lot is disclosed twice, and the two
schedules do not agree, by design:

| | Schedule FA | Schedule AL |
|---|---|---|
| Value basis | initial value, **peak** value, **closing** value | **acquisition cost** only |
| Period / as-on | calendar year ending **31 Dec 2025** | financial year ending **31 Mar 2026** |
| Who must report | ROR only | anyone with total income > ₹50L |

An appreciated foreign lot therefore carries a large peak/closing value in Schedule FA and a smaller
acquisition-cost figure in Schedule AL. **Do not copy the Schedule FA closing/peak value into
Schedule AL.** Reusing the FA value overstates the AL asset and is the most common Schedule AL error
for holders of foreign equity. The AL figure for the lot is its **cost** (the same `initial_value_inr`
/ acquisition cost that `foreign-assets-and-ftc.md` and the prior-ITR FA baseline carry).

## Carry the prior-year AL forward, then adjust

Schedule AL is a rolling balance sheet. Start from **last year's filed Schedule AL** (the prior-ITR
parser emits it as `al_baseline`, see `prior-itr-parser.md` section 7) and apply this year's changes:

1. **Assets already held** carry at the **same cost** as last year (cost does not change with market
   value; it changes only on part-disposal or improvement).
2. **New acquisitions this year** are **added at cost**: the price paid, not the year-end value.
3. **Assets sold/disposed this year** drop out.
4. **Liabilities** roll from the prior-year closing balance and are **reduced by the principal repaid**
   during the year:

       closing_liability = opening_liability - principal_repaid_during_year

   Only the **principal** component of EMIs reduces the loan; the interest component does not (interest
   is an expense, already dealt with in house-property/other-sources, not a balance-sheet movement).
   A fresh drawdown during the year increases the liability by the amount borrowed. Leaving the
   liability at its opening balance because "it is still the same loan" overstates the closing
   liability and breaks the reconciliation.

## Cross-references

- Prior-year Schedule AL baseline: `prior-itr-parser.md` section 7 (`al_baseline`).
- Foreign shares' cost basis and the FA/CG treatment of the same lot: `foreign-assets-and-ftc.md`.
- The ₹50L gate and the ITR-2 schedule map: `itr-form-selection.md`.
- Pre-filing checklist: `reconciliation-and-filing.md`.
