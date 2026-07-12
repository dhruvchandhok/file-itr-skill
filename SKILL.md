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
4. **Add regime-neutral income:** savings/FD interest, other income from AIS and bank statements. The income is common to both regimes; the deduction on it (80TTA/80TTB) is old-regime only.
5. **Compute capital gains.** Indian listed equity (STCG 111A / LTCG 112A), foreign shares/RSUs (u/s 112, 24-month holding), grandfathering, and carry-forward of prior losses from last year's ITR. See `references/capital-gains.md`.
6. **Foreign assets, foreign income, and FTC.** Schedule FA (calendar-year basis), Schedule FSI, Schedule TR, and Form 67 filed before the return. See `references/foreign-assets-and-ftc.md`.
7. **Compute tax under BOTH regimes and compare.** Model old-regime deductions (HRA, 80C, home-loan interest, 80D) against the new regime's lower slabs, ₹75,000 standard deduction, and ₹60,000 rebate. Recommend the lower. See `references/regime-comparison.md`.
8. **Reconcile and file.** Total income and total TDS must tie out to AIS/26AS. Verify within the deadline. See `references/reconciliation-and-filing.md`.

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

## Data-Privacy Guardrail

This repository holds **methodology only**. Actual documents and figures (PAN, salary, account numbers, broker statements) go in a local `inputs/` directory that is gitignored and MUST NEVER be committed. Before any commit, confirm the diff contains no real personal data. A private repo pushed with real figures cannot be reliably un-published.
