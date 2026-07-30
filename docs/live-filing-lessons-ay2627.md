# Live-filing lessons (AY 2026-27) — seed feedback for the self-improving loop

These are generalizable rules and defects surfaced while filing a real ITR-2 (new regime,
salary + capital gains + foreign equity). **No taxpayer data is recorded here** — only the
rules. Each item names the target reference spec and a suggested fixture so the loop can turn
it into a regression, not just a patch.

Two buckets: **DEFECTS** (mistakes made during the filing that a fixture must now prevent) and
**COVERAGE GAPS** (situations the specs do not yet handle).

## DEFECTS (add a negative/regression fixture that fails without the rule)

1. **MF-IDCW double-count.** The e-filing prefill `scheduleOS.dividendGross` already INCLUDES
   mutual-fund IDCW (the 194K income-from-units distributions). Adding the 194K amounts again
   on top double-counts other-sources income.
   - Target: `reconciliation-and-filing.md` (other-sources reconciliation).
   - Rule: prefill dividend is the complete dividend+MF figure; the 194K TDS rows map to a
     SUBSET of it, never an addition.
   - Fixture: prefill with dividendGross = D and a 194K row of amount M<D; assert reported
     dividend == D (not D+M).

2. **Omitted interest lines from prefill Other Sources.** Prefill `incomeDeductionsOthersInc`
   carries multiple lines: dividend, savings-bank interest, term-deposit interest. Pulling only
   the dividend line drops taxable interest (80TTA/80TTB barred under the new regime).
   - Target: `reconciliation-and-filing.md`.
   - Rule: sum ALL prefill other-sources lines; interest is fully taxable under the new regime.
   - Fixture: prefill with 3 OS lines; assert other-sources total == their sum.

3. **FTC declared absent from a single account.** Foreign tax credit was wrongly concluded
   "nil" after checking only the current employer's RSU account, which had no withholding. A
   DIFFERENT foreign account (prior employer) had dividends with US withholding.
   - Target: `foreign-assets-and-ftc.md`.
   - Rule: FTC is per-account; evaluate every foreign brokerage 1042-S before concluding nil.
   - Fixture: two foreign accounts, one with WHT, one without; assert FTC > 0.

4. **234C computed with wrong method.** Interest was first computed by subtracting the full
   CG/dividend relief from each installment shortfall. Correct method scales the requirement:
   `required_i = cutoff%_i x (assessed_tax - tax_on_income_arising_after_installment_i)`.
   - Target: `reconciliation-and-filing.md` (advance-tax interest).
   - Rule: relief is applied inside the cutoff%, not subtracted after it.
   - Fixture: CG arising in Q3 only; assert per-installment 234C matches method-A values.

## COVERAGE GAPS (add spec section + fixtures)

5. **Enumerate ALL foreign accounts, including prior employers.** A taxpayer may hold equity
   from several past employers across several brokerages (each its own account). The spec must
   force a sweep of every foreign account, not just the current RSU plan.
   - Target: `foreign-assets-and-ftc.md`.
   - Add: a prior-year Schedule-FA continuity check — any foreign asset in last year's FA that
     is still held must reappear; flag a foreign asset held in prior years but omitted from a
     prior-year FA (Black Money Act exposure; note the closed revise window / ITR-U route).

6. **Schedule AL is not covered.** Mandatory when total income > 50L: all assets (Indian +
   foreign) at COST as on 31-Mar, plus liabilities. Foreign shares appear in BOTH Schedule FA
   and Schedule AL (different bases: FA peak/closing value; AL cost). Carry the prior-year AL
   forward and adjust (new acquisitions, principal repaid reduces the loan liability).
   - Add: new reference `schedule-al.md` + fixtures.

7. **Schedule FA period is the CALENDAR year (Jan-Dec), income is the FINANCIAL year (Apr-Mar).**
   The two schedules use different periods for the same foreign shares. A calendar-year 1042-S
   is a fair proxy for the FY dividend (drop the pre-April quarter, add the March-of-next-year
   quarter — roughly a wash), but state the distinction.
   - Target: `foreign-assets-and-ftc.md`.

8. **234C accrual proviso from ACTUAL dates + a hard anti-misreporting guardrail.** The s.234C
   first proviso relieves shortfall on capital-gains/dividend income arising after an
   installment date, computed from the REAL quarter-wise accrual (Schedule CG requires it, AIS
   holds the dates). The spec must FORBID shifting accrual dates to a later quarter to reduce
   234C (that is misreporting the return, not a computation choice).
   - Target: `capital-gains-parser.md` + `reconciliation-and-filing.md`.
   - Fixture: gains spread across quarters; assert 234C uses the true accrual, and a "all in the
     last sub-period" variant is rejected as misreporting.

9. **LTCG grandfathering figure sourcing.** For shares acquired before 01-Feb-2018, cost =
   higher of actual cost or 31-Jan-2018 FMV (s.55(2)(ac)); use the broker tax-P&L "taxable
   profit / grandfathered" column rather than raw sale-minus-cost. Allowable transfer charges
   (STT excluded) reduce the gain.
   - Target: `capital-gains-parser.md`.

## Cross-cutting

- These map onto the existing harness invariants (`tools/harness-invariants.md`): each new
  fixture must declare its output-schema paths, avoid empty-collection vacuity, and conform to
  its class schema.
- The anti-misreporting guardrails (items 4, 8) are behavioral rules the spec states plainly;
  they are not "levers." The skill must never help omit taxable income or shift accrual dates.
