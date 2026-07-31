# Consolidation, Reconciliation, and Filing

## Consolidating multiple Form-16s

Each employer computes TDS as if it were your only employer, so each independently gives the basic exemption and standard deduction, and may each grant 80C. The result is chronic **under-deduction** and tax payable at filing.

Do this:
1. **Sum gross salary** (Part B) across all Form-16s into a single salary figure.
2. Apply the **standard deduction once** (₹75,000 new / ₹50,000 old), not per employer.
3. Apply the **basic exemption once** (it is inherent in the single slab computation).
4. Claim each **80C/80D** item once, capped at the single statutory limit, even if two employers each considered it.
5. **Sum TDS** across all employers (cross-check each TAN against Form 26AS).
6. Recompute total tax on aggregate income; the shortfall vs total TDS is payable as self-assessment tax, plus interest u/s 234B/234C if applicable.

## Reconciliation before filing

Two totals must tie out, or expect a notice:
- **Total income** entered ≈ AIS/TIS totals (salary, interest, dividends, capital gains, foreign income). Investigate every material gap; file AIS feedback to correct wrong AIS entries rather than silently overriding.
- **Total TDS/TCS/advance tax** = Form 26AS. Never claim TDS not appearing in 26AS.

Checklist:
- [ ] Salary total = sum of all Form-16 Part B = AIS salary
- [ ] Interest (savings + FD) from all banks captured; 80TTA/80TTB applied only if old regime
- [ ] Dividend from prefill `scheduleOS.dividendGross` is the COMPLETE dividend figure and already includes mutual-fund IDCW; the s.194K income-from-units rows are a SUBSET of it (each row's income ≤ `dividendGross`) and are never added on top. Report other-sources dividend = prefill `dividendGross`, not `dividendGross` + the 194K amounts.
- [ ] Capital gains reconciled to broker/MF statements; brought-forward losses entered (Schedule CFL)
- [ ] Foreign income in Schedule FSI; Schedule FA complete on calendar-year basis
- [ ] If total income > ₹50L, Schedule AL complete: all assets at cost as on 31-Mar, foreign shares at cost (not the FA value), liabilities reduced by principal repaid (`schedule-al.md`)
- [ ] Form 67 filed by the end of the AY (Rule 128(9), for 139(1) or belated 139(4) returns), before the FTC is processed; FTC in Schedule TR
- [ ] Both regimes computed; lower one selected
- [ ] Total tax − TDS = self-assessment tax paid (challan entered); 234B/C interest included

## s.234C interest: scale the requirement, do not subtract the relief

234C is charged per installment on the shortfall against a REQUIRED cumulative figure. The capital-gains / dividend / casual-income first proviso is applied INSIDE the cutoff percentage, never subtracted from the shortfall afterwards:

    required_i = cutoff%_i x (assessed_tax - tax_on_income_arising_after_installment_i)

where assessed_tax = tax on total income minus TDS/TCS (and reliefs), cutoff%_i is 15 / 45 / 75 / 100 for the four installments (due 15 Jun, 15 Sep, 15 Dec, 15 Mar), and tax_on_income_arising_after_installment_i is the tax on any capital-gains / dividend / casual income that arose AFTER that installment's due date. Such income drops out of the base of the earlier installments and re-enters from the installment on or after which it arose. Then:

    shortfall_i = max(required_i - advance_tax_paid_cumulative_i, 0)
    interest_i  = 0.01 x months_i x shortfall_i,  months = 3 for installments 1-3, 1 for installment 4

Do NOT compute required_i on the full assessed_tax and then subtract the whole CG/dividend tax from each installment's shortfall. That removes 100% of the CG tax from a 15%/45% requirement, over-relieves the early installments, and understates the interest (a Q3 gain worth 60000 of tax on a 100000 assessed tax yields 2970 under the scaled method, but only 450 under the subtract-the-relief error). The pre-arising relief is available ONLY if the whole tax on that income is actually paid in the installments falling due after it arose, or by 31 March; otherwise the income is treated as arising from installment 1.


### Accrual dates for the 234C proviso come from the return, and may not be shifted

The `tax_on_income_arising_after_installment_i` in the proviso is driven by the REAL accrual date of each capital-gains / dividend / casual-income item, taken from the return's own quarter-wise breakup (ITR-2 Schedule CG requires capital gains split by the accrual quarters ending 15-Jun / 15-Sep / 15-Dec / 15-Mar) cross-checked against the AIS / broker transaction dates. An item drops out of an installment's base ONLY for installments whose due date falls BEFORE the item actually accrued; an item that truly arose in Q1 stays in every installment's base.

Moving an accrual date to a LATER quarter than the item's real date, so that a gain that truly arose in Q1/Q2/Q3 is claimed to have arisen in the last sub-period and is thereby relieved from the earlier installments, is not a computation choice; it is misreporting the return. Detect it: if for any installment the `tax_arising_after_i` used in the base exceeds the tax that genuinely arose after that installment per Schedule CG / AIS, raise a BLOCKING flag `MISREPORTED_ACCRUAL_234C` and do NOT accept the shifted figure. The 234C that is filed must be recomputed from the real accrual dates. The honest figure is higher than the shifted one; that difference is interest lawfully due, not a saving.


### Prefill Other Sources is a list, not a single number

The e-filing prefill Other Sources block (`incomeDeductionsOthersInc`) carries several lines, typically: dividend, savings-bank interest, and term-deposit (and other) interest. Sum EVERY line into the Other Sources total. The dividend line alone is not the total; pulling only the dividend line silently drops taxable interest. Under the new regime 80TTA/80TTB is unavailable, so all interest is fully taxable and no interest line may be dropped, capped, or netted down.

## Interest on an income-tax refund (s.244A) is taxable

A refund itself is not income; the **interest on it u/s 244A is** Other Sources income, taxable in
the **year of receipt**. AIS Part B4 reports only the **combined** figure (`REFUND AMOUNT` = principal
+ 244A interest) and never splits it (`ais-tis-parser.md` section 3.6, `REFUND_244A_UNSPLIT`).

The **authoritative** 244A figure is the interest line itemised on the **s.143(1) intimation** for the
year the refund was issued; take it from there when available. Only where no intimation is on hand,
fall back to the estimate:

    interest_244a ~= refund_received (AIS Part B4) - refund_claimed (prior-year ITR)

This fallback is exact **only when the refund principal was not adjusted** at processing. If s.143(1)
changed the refund principal (disallowance, extra credit), `received - claimed` mixes the principal
delta with the interest and is wrong; use the intimation's interest line instead. Book the interest
into `ScheduleOS.IntrstFrmIncmTaxRefund`, inside the `InterestGross` sub-total
(`json-output-and-utility.md` B7). Omitting it under-states OS income and total income. Fixture:
`fixtures/os/case-refund-interest-244a-taxable`.

## When a return must still be filed

The basic-exemption test is a **floor that only adds filing obligations, never removes one**:

- **Foreign asset held by a resident (ROR) forces filing**, even when total income is below the
  basic exemption. The trigger is the foreign-asset holding, not the income threshold. Fixture:
  `fixtures/ftc/case-foreign-asset-forces-filing`.
- **Nil-tax / refund / loss return.** When total income is **below the basic exemption**, slab tax
  accrues only on the slice **above** the exemption, which is `0`, so tax on total income is nil and
  the whole TDS is refundable. Still file: to claim the TDS refund **and** to carry losses forward
  (an on-time return is required for the CG-loss carry-forward, `capital-gains.md`). A nil-tax
  outcome does **not** extinguish the carry-forward. Fixture: `fixtures/recon/case-nil-tax-below-exemption`.

## Old regime to new regime needs no Form 10-IEA (non-business filer)

The **new regime u/s 115BAC(1A) is the DEFAULT** from AY 2024-25. **Form 10-IEA** is the mechanism to
**opt OUT** of the default (choose old), and for a **business/profession filer only** to switch back.
A salaried / non-business individual moving **into** the default new regime just selects it in the
ITR and files **no Form 10-IEA**. Identity:

    form_10iea_required = has_business_or_professional_income AND target_regime == "old"

Demanding Form 10-IEA to move a salaried filer old to new is wrong and must not block the switch.
Fixture: `fixtures/recon/case-old-to-new-regime-no-10iea`.

## Filing and verification

- File before the **due date** for the year (confirm on the portal; extensions occur). Filing by the due date is required to carry forward capital losses.
- **E-verify within 30 days** of filing (Aadhaar OTP / net-banking), or the return is treated as not filed.
- Keep the computed worksheet, all source documents, and the foreign-tax proofs for at least the assessment window.

## What this skill does not do

It does not log into the e-filing portal, download AIS on your behalf, or submit the return. It computes and reconciles; the human enters/imports the figures and files. For a foreign-asset return, have a CA review before submission.
