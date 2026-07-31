---
name: filing-indian-itr
description: Use when filing an Indian income tax return for an individual with a non-trivial case for AY 2026-27 (FY 2025-26). Triggers include multiple Form-16s from job changes, sale of Indian or foreign shares/mutual funds, RSUs or ESPPs, foreign bank accounts or other foreign assets (Schedule FA), foreign dividends or interest, foreign tax credit (Form 67), or deciding between the old and new tax regime.
---

# Filing a Complex Indian ITR (AY 2026-27)

## Overview

Guides an individual through preparing a non-trivial Indian income-tax return end to end: consolidating income, reconciling against the tax department's own records, computing capital gains, disclosing foreign assets, claiming foreign tax credit, and choosing the regime that minimises tax.

**Core principle: every number on the return must be traced to a source document and reconciled against AIS/TIS and Form 26AS before it is entered.** The department pre-populates from AIS; a mismatch is what triggers notices.

This skill produces a computed, reconciled worksheet and the regime recommendation. **The human logs into the e-filing portal and files.** This is not tax advice and does not replace a CA sign-off, which is strongly advised for any return carrying foreign assets.

## When to Use

Use for any individual return with one or more of:
- More than one Form-16 in the year (job change, or two concurrent employers)
- Sale of listed/unlisted shares or mutual funds, F&O, or any capital asset
- RSUs / ESPPs vested or sold (usually foreign shares)
- Any foreign asset, account, or holding at any time in the period (Schedule FA)
- Foreign dividends or interest, or foreign tax paid (FTC / Form 67)
- Uncertainty about old vs new regime

Do NOT use for a single-Form-16, no-capital-gains, no-foreign-asset case: that is ITR-1 and the portal's pre-fill is enough.

## The Flow

Run these in order. Each step links to a reference file with the detail and pitfalls.

1. **Determine residential status, then the ITR form.** Residential status (ROR / RNOR / NR) decides what income is taxable and whether Schedule FA applies at all. Foreign assets or capital gains force **ITR-2** (no business income). See `references/itr-form-selection.md`.
2. **Collect and inventory documents.** See `references/document-checklist.md`. Do not start entry until AIS, TIS, 26AS, all Form-16s, and broker statements are in hand.
3. **Consolidate salary across all Form-16s.** Aggregate gross salary; apply the standard deduction and basic exemption **once, not per employer**. This is why multi-Form-16 returns almost always show tax payable at filing. See `references/reconciliation-and-filing.md`.
4. **Add regime-neutral income:** savings/FD interest, s.244A refund interest, dividends, and business-trust (REIT/InvIT, s.194LBA) distributions from AIS and bank statements. The income is common to both regimes; the deduction on it (80TTA/80TTB) is old-regime only. See `references/other-sources-business-trust.md` for REIT/InvIT treatment and `references/reconciliation-and-filing.md` for the other-sources reconciliation.
5. **Compute capital gains.** Indian listed equity (STCG 111A / LTCG 112A), foreign shares/RSUs (u/s 112, 24-month holding), grandfathering, and carry-forward of prior losses from last year's ITR. See `references/capital-gains.md`.
6. **Foreign assets, foreign income, and FTC.** Schedule FA (calendar-year basis), Schedule FSI, Schedule TR, and Form 67 (filable up to the end of the AY per Rule 128(9), for 139(1) or belated 139(4) returns, before the FTC is processed). See `references/foreign-assets-and-ftc.md`.
7. **Compute tax under BOTH regimes and compare.** Model old-regime deductions (HRA, 80C, home-loan interest, 80D) against the new regime's lower slabs, ₹75,000 standard deduction, and ₹60,000 rebate. Recommend the lower. See `references/regime-comparison.md`.
8. **Reconcile and file.** Total income and total TDS must tie out to AIS/26AS. Verify within the deadline. See `references/reconciliation-and-filing.md`.
9. **Generate and validate the upload JSON, then round-trip through the offline utility.** Build the ITR-2 return JSON from the prior-year filed return as a structural template (pruning schema-rejected legacy keys, never a non-zero one), validate it against the official AY schema (0 errors), run the utility's business-rule checks (CG accrual sums to the net BFLA bucket, every sale row's consideration itemized, foreign dividend in a field the utility reads, FA in A2/A3), then import the draft into the offline utility, let it recompute interest and the digest, Generate JSON, and upload that. See `references/json-output-and-utility.md`.

## Common Mistakes

| Mistake | Consequence |
|---|---|
| Adding standard deduction / basic exemption once per Form-16 | Understated tax, notice, interest u/s 234B/C |
| Treating FD/savings interest as regime-specific | It is common income; only the 80TTA/80TTB deduction is regime-specific |
| Filing Schedule FA on Indian financial-year basis | FA uses the relevant calendar year (Jan–Dec 2025 for AY 2026-27) |
| Omitting RSUs/ESPPs because they are "already in salary" | Vesting is salary; the holding and its sale are separate Schedule FA + Schedule CG items |
| Claiming FTC without filing Form 67 first | FTC disallowed |
| Assuming the new regime is always better | Heavy HRA + home-loan-interest + 80C often wins under old; compute both |
| Choosing regime on gross, not net-of-deduction, tax | Wrong regime |
| Foreign dividend put in a bare `AnyOtherIncome` scalar | The utility ignores it: income drops from taxable OS and total income while FSI/TR still claim FTC; CPC disallows the FTC. Add it into `DividendGross` (or `OthersIncDtls[]`) |
| Uploading a hand-built or hand-edited return JSON to the portal | Rejected by the digest hash ("Modification to ITR details outside Utility is not allowed"); it must be imported into the offline utility and re-generated |
| CG accrual quarters summed on the gross gain | The `AccruOrRecOfCG` buckets must sum to the NET BFLA bucket (after set-off and the 112A ₹1.25L exemption); a gross sum over-states accrual and mis-drives 234C |
| `ScheduleOS.InterestGross` omits `IntrstFrmOthers` | The sub-total must foot to all four interest lines (savings + term deposit + refund-interest + others); a dropped `IntrstFrmOthers` under-foots it and the utility rejects the schedule |
| Capital-loss `LossRemainSetOff` not tied to Schedule CFL | The surviving current-year STCL/LTCL in `LossRemainSetOff` must equal the CFL current-AY carry forward per rate category; a CFL row with no Schedule-CG source is self-contradictory |
| REIT/InvIT distribution counted as a company dividend | It is s.115UA business-trust pass-through, not a dividend: pull it out of `DividendGross` (and out of the dividend quarterly accrual); the broker list must partition, not duplicate |
| 194LBA business-trust interest in a bare `AnyOtherIncome` scalar | The utility ignores the scalar so the income drops from OS while the 4BA1 TDS still claims credit; put it in `IntrstFrmOthers` |

## Data-Privacy Guardrail

This repository holds **methodology only**. Actual documents and figures (PAN, salary, account numbers, broker statements) go in a local `inputs/` directory that is gitignored and MUST NEVER be committed. Before any commit, confirm the diff contains no real personal data. A private repo pushed with real figures cannot be reliably un-published.
