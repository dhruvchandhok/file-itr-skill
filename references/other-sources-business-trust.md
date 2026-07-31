# Other Sources: Business-Trust (REIT / InvIT) Income

Income a resident unitholder receives from a **business trust** (a listed REIT or InvIT) under
s.115UA, with tax deducted u/s **194LBA** (TDS section code **4BA1**). It is slab-taxed Income from
Other Sources in both regimes. This file is **methodology only**; every figure in the cross-referenced
fixtures is invented. Rules pinned to **AY 2026-27 / FY 2025-26**.

## The distribution has components with different tax treatment

A 194LBA distribution can carry an **interest**, **dividend**, or **rental** component (taxable now)
and a **return-of-capital** component (not income now). The broker distribution statement shows the
**full cash** paid out; Form 26AS reports only the **taxable** component.

- **Taxable component = the Form 26AS figure.** Only this enters income this year.
- **Non-taxable excess = broker gross - 26AS taxable.** This excess is **not** income this year, so
  do not offer it; offering the full broker gross over-taxes it. But the excess is not automatically
  all "return of capital": it can mix a **repayment-of-debt / amortisation** slice (which reduces the
  unit cost basis, `cost_after = cost_before - repayment_slice`, taxed later as capital gain) with an
  **exempt dividend / other exempt pass-through** slice (non-taxable but which does **not** reduce
  basis). Only the repayment slice touches cost, and s.56(2)(xii) caps that basis reduction at the
  issue price (any repayment beyond issue price is itself taxable OS). For the common single-component
  case the whole excess is repayment-of-debt and the identity
  `taxable_total + return_of_capital_total = broker_gross_total` holds; where components differ, split
  by the trust's s.115UA distribution statement. Fixture:
  `fixtures/os/case-reit-taxable-vs-return-of-capital`.

## A REIT / InvIT distribution is NOT an ordinary dividend

Brokers routinely lump REIT / InvIT distributions into a single "dividend" list beside genuine
company dividends. The business-trust rows are **s.115UA pass-through income**, not company
dividends: pull them **out** of `DividendGross` and report them as business-trust income. The broker
"dividend" list must **partition**, not duplicate: `list_total = ordinary_dividend +
business_trust_income`, each rupee counted once. Counting a distribution as both a dividend and a
business-trust pass-through double-counts it. Fixture:
`fixtures/os/case-reit-not-double-counted-as-dividend`.

**The dividend quarterly accrual excludes REIT / InvIT.** `DividendIncUs115BBDA` (the quarter-wise
dividend breakup that drives 234C) must sum to the **ordinary company `DividendGross` only**. A
s.115UA pass-through is not a dividend and never enters the dividend accrual; folding it in over-sums
`DividendGross` and mis-states the quarter-wise dividend. Fixture:
`fixtures/os/case-dividend-accrual-excludes-reit`.

## Placement and the TDS tie

- **194LBA interest goes in `ScheduleOS.IntrstFrmOthers`** (the utility-read array), never a bare
  `AnyOtherIncome` scalar, and it feeds the `InterestGross` sub-total. See
  `json-output-and-utility.md` B7 (InterestGross foots to all four sub-lines) and B8 (bare-scalar
  silent drop). Fixtures: `fixtures/os/case-business-trust-in-intrstfrmothers`,
  `fixtures/os/case-interestgross-includes-others`.
- **The 4BA1 TDS row.** Claim the 194LBA TDS with section code **4BA1** and HeadOfIncome **OS**. Its
  gross ("Amount on which tax deducted") **must tie to the business-trust income offered in OS**.
  Claiming the 4BA1 credit while offering no matching OS income is the CPC-disallowed
  credit-without-income inconsistency. Fixture: `fixtures/os/case-lba-tds-4ba1-head-os`.

## Form 26AS is authoritative over the AIS per-row sum

Where AIS reports a 194LBA distribution **per row** (each payout rounded) and the rounded rows sum
to a figure a few rupees off the **Form 26AS** aggregate, **26AS wins** for both the taxable amount
offered and the TDS credit claimed. The AIS per-row sum is a rounding artefact, not the source of
truth; CPC reconciles the credit against 26AS. This is the same 26AS-over-AIS precedence as
`ais-tis-parser.md` section 0.4. Fixture: `fixtures/os/case-26as-authoritative-over-ais-rounding`.

## Cross-references

- JSON placement validators: `json-output-and-utility.md` B7, B8.
- The dividend/interest reconciliation and the 234C accrual it feeds: `reconciliation-and-filing.md`.
- 26AS-over-AIS credit precedence: `ais-tis-parser.md` section 0.4.
- Return-of-capital basis reduction surfaces as capital gain on sale: `capital-gains.md`.
