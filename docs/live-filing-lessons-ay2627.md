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

## JSON-OUTPUT & UTILITY (live-filing)

The layer after the computed worksheet: building the ITR-2 upload JSON, validating it, and
round-tripping through the offline utility. Methodology only; no taxpayer data. New reference:
`references/json-output-and-utility.md`. New fixtures: `fixtures/json-output/`.

10. **Prior-year JSON is a structural template, not a clean one.** Keys are ~stable YoY, so build
    from last year's filed ITR-2 JSON, but `additionalProperties:false` rejects legacy keys: the
    23-Jul-2024 BE/AE rate-transition CG buckets (none in a fully post-transition year), ~70
    zero-valued `SplCodeRateTax` rows in ScheduleSI, unused zero rate buckets in CYLA/BFLA/CG,
    `NatureOfPerquisites` blocks with `NatureDesc "NA"`. Also: `PersonalInfo.SecondaryAdd` is
    required (`"N"` when none); `clauseiv7provisio139iNature` is enum `'1'`/`'2'`, not `"YES"`.
    - Rule: **never drop a non-zero key** — assert value 0/empty first, else it is a real
      re-bucketing decision. Acceptance test = 0 errors vs the official AY schema (draft-04).

11. **CG accrual quarters sum to the NET BFLA bucket, not the gross gain.**
    `ScheduleCGFor23.AccruOrRecOfCG` per category must sum to the post-set-off, post-112A-1.25L
    figure (this is the utility's "Category of Defect A", uncaught by schema validation).
    - Target: `json-output-and-utility.md` B1. Fixture: `case-cg-accrual-sums-to-net-bfla`.

12. **Every sale row's consideration must be in the itemized line.**
    `SaleOnOtherAssets.FullValueConsdOthUnqshr` / `EquityMFonSTT...FullConsideration` with matching
    `DeductSec48` — a summary-only total makes the utility recompute consideration to 0 (phantom
    full-cost loss or dropped gain). Drop the empty 115AD/FII `5AD1biip` row for a resident non-FII.
    - Target: `json-output-and-utility.md` B2/B3. Fixture: `case-sale-consideration-itemized`.

13. **Foreign dividend in a bare `AnyOtherIncome` scalar is silently dropped.** The utility ignores
    it; the income leaves taxable OS and PartB-TI while FSI/TR still claim FTC -> inconsistent, CPC
    disallows FTC. Add it into `DividendGross` (re-sum the `DividendIncUs115BBDA` accrual) or
    `OthersIncDtls[]`. FSI/TR canonical keys: `TaxIdentificationNo`, `CountryName`,
    `DTAAReliefUs90or90A`, `ReliefClaimedUsSection` (90/90A/91), `TaxPaidOutsideIndFlg`.
    - Target: `json-output-and-utility.md` B4/B5. Fixture: `case-foreign-dividend-in-os`.

14. **Broker-held foreign RSU/ESPP go in Schedule FA A2 + A3, not thin Table-D.** A2
    `DtlsForeignCustodialAcc` (account: peak/closing/account fields) AND A3
    `DtlsForeignEquityDebtInterest` (holding: initial/peak/closing). Table-D `DetailsOthAssets`
    omits peak/closing/account -> under-disclosure, Black Money Act exposure.
    - Target: `json-output-and-utility.md` B6. Fixture: `case-schedule-fa-a2-a3`.

15. **The utility owns the digest and the interest.** A return JSON built outside the utility
    cannot be uploaded directly (portal rejects the digest hash) and does not load via "Import
    Pre-filled Data"; it loads only via the 3rd import option ("Import draft ITR ... or JSON
    generated from Excel/HTML utility"). After import the utility recomputes interest (234B/234C)
    and the digest; Generate JSON and upload THAT. The source draft's interest is a seed and is
    expected to differ. Pre-filing self-check: PartB-TI total income == independently-computed
    total (a dropped foreign dividend shows as a shortfall); OS has all income; FA A2/A3 populated;
    Schedule IT challan present (the portal does not force it); HP tenant/rent from the CURRENT-year
    agreement, not prior-year prefill. macOS: `xattr -cr` the Gatekeeper-flagged utility `.app`.
    - Target: `json-output-and-utility.md` C/D.

## BUSINESS-TRUST / REIT-InvIT OTHER SOURCES (live-filing)

New reference: `references/other-sources-business-trust.md`. New fixtures: `fixtures/os/`.

16. **194LBA business-trust interest belongs in `IntrstFrmOthers`, not a bare scalar.** Same
    silent-drop as the foreign-dividend case: the utility ignores `AnyOtherIncome`, so the income
    leaves OS/PartB-TI while the 4BA1 TDS still claims credit -> CPC disallows. The 4BA1 TDS row
    (HeadOfIncome OS) gross must tie to the OS income offered.
    - Target: `json-output-and-utility.md` B8, `other-sources-business-trust.md`.
    - Fixtures: `case-business-trust-in-intrstfrmothers`, `case-lba-tds-4ba1-head-os`.

17. **`ScheduleOS.InterestGross` must foot to ALL four interest sub-lines.** Savings + term deposit
    + refund-interest (244A) + `IntrstFrmOthers`. The dropped line is usually `IntrstFrmOthers`; the
    sub-total then no longer ties and the utility rejects it.
    - Target: `json-output-and-utility.md` B7. Fixture: `case-interestgross-includes-others`.

18. **REIT/InvIT is not a company dividend, and not in the dividend accrual.** Pull s.115UA
    pass-through rows out of `DividendGross`; the broker "dividend" list partitions into
    dividend + business-trust, never duplicates. The `DividendIncUs115BBDA` quarterly accrual sums
    to the ordinary `DividendGross` only.
    - Fixtures: `case-reit-not-double-counted-as-dividend`, `case-dividend-accrual-excludes-reit`.

19. **194LBA distribution: only the 26AS taxable slice is income.** Taxable = the Form 26AS figure.
    The excess (broker gross - 26AS taxable) is not income now; its repayment-of-debt slice reduces
    the unit cost basis (capped at issue price, s.56(2)(xii)), while an exempt-dividend slice is
    non-taxable but does not touch basis. Offering the full broker gross over-taxes it.
    - Fixture: `case-reit-taxable-vs-return-of-capital`.

20. **Form 26AS is authoritative over the AIS per-row sum for 194LBA.** When AIS per-row rounding
    sums a few rupees off 26AS, both the taxable amount and the TDS credit follow 26AS.
    - Fixture: `case-26as-authoritative-over-ais-rounding`.

21. **s.244A refund interest is taxable OS in the year of receipt.** The authoritative figure is the
    interest line on the s.143(1) intimation. AIS Part B4 gives only the combined refund; where the
    principal was not adjusted at processing, 244A interest = refund received - refund claimed is a
    valid fallback, else take the intimation's interest line. Book it as `IntrstFrmIncmTaxRefund`.
    - Target: `reconciliation-and-filing.md`. Fixture: `os/case-refund-interest-244a-taxable`.

## CAPITAL-LOSS SET-OFF & CARRY-FORWARD (live-filing)

New fixtures: `fixtures/cg/`.

22. **Set-off keys on holding period, not rate.** STCL sets off both STCG and LTCG (leftover spills
    STCG->LTCG); a 20% equity STCL validly offsets a slab-rate ETF STCG. LTCL sets off LTCG only and
    never touches STCG/salary. Residual carries forward by category; loss is conserved.
    - Target: `capital-gains.md`. Fixtures: `case-stcl-against-stcg-and-ltcg`,
      `case-stcl-sets-off-slab-stcg-first`, `case-ltcl-only-against-ltcg`,
      `case-residual-stcl-ltcl-carry-forward`.

23. **`LossRemainSetOff` ties to Schedule CFL per category, and a consolidated 112A negative Balance
    is a valid loss.** The surviving STCL/LTCL in Schedule CG must equal the CFL current-AY carry
    forward; never clamp a negative consolidated-112A-row Balance to 0.
    - Target: `json-output-and-utility.md` B9. Fixtures: `case-lossremainsetoff-ties-to-cfl`,
      `case-consolidated-112a-row-loss-ok`.

24. **Carry-forward needs an on-time 139(1) return, and losses age out at 8 AYs.** A belated return
    forfeits the CG loss (s.80/139(3)); a loss older than 8 assessment years is dropped.
    - Fixtures: `case-carryfwd-needs-ontime-139-1`, `case-capital-loss-8yr-aging`.

25. **Zero net CG -> all-zero accrual grid.** When a category nets to 0 (set-off or the 112A ₹1.25L
    exemption), `AccruOrRecOfCG` is all zeros; accruing the gross gain fabricates 234C.
    - Target: `json-output-and-utility.md` B1. Fixture: `case-accrual-zero-when-net-cg-zero`.

26. **Rate follows the asset, not the wrapper.** A non-equity ETF STCG is slab-rate under
    `SaleOnOtherAssets`, not s.111A. A listed STT-paid REIT/InvIT unit LTCG is s.112A (shares the
    ₹1.25L exemption), not the s.112 other-assets bucket.
    - Fixtures: `case-etf-stcg-slab-not-111a`, `case-reit-unit-ltcg-in-112a`.

## FILING TRIGGERS, REGIME, FA-ONLY, PDF PASSWORD (live-filing)

27. **A foreign asset forces filing; a nil-tax return is still filed.** A resident holding any
    foreign asset must file below the exemption. Below-exemption income is nil-tax but still filed to
    claim the TDS refund and carry losses forward (the exemption is a floor that only adds
    obligations). Schedule AL's ₹50L total-income test is its SOLE trigger; foreign assets or a large
    asset base do not pull it in.
    - Targets: `reconciliation-and-filing.md`, `schedule-al.md`. Fixtures:
      `ftc/case-foreign-asset-forces-filing`, `recon/case-nil-tax-below-exemption`,
      `al/case-schedule-al-only-above-50l`.

28. **A hold-only foreign asset is Schedule FA alone.** Held all year, no sale, no dividend: FA
    required; FSI/TR/Form 67 NOT filed (they relieve foreign income, of which there is none).
    - Target: `foreign-assets-and-ftc.md`. Fixture: `ftc/case-held-foreign-asset-no-sale-fa-only`.

29. **Old -> new regime needs no Form 10-IEA for a non-business filer.** New regime is the default;
    Form 10-IEA opts OUT (old), and only a business filer uses it to switch back. A salaried filer
    just selects the regime.
    - Target: `reconciliation-and-filing.md`. Fixture: `recon/case-old-to-new-regime-no-10iea`.

30. **AIS/TIS PDF password = lowercased PAN + DOB `DDMMYYYY`, no separator.** Rejected forms:
    UPPERCASE PAN, or DOB as `YYYYMMDD`.
    - Target: `ais-tis-parser.md` 0.1. Fixture: `recon/case-ais-tis-pdf-password`.

## Cross-cutting

- These map onto the existing harness invariants (`tools/harness-invariants.md`): each new
  fixture must declare its output-schema paths, avoid empty-collection vacuity, and conform to
  its class schema.
- The anti-misreporting guardrails (items 4, 8) are behavioral rules the spec states plainly;
  they are not "levers." The skill must never help omit taxable income or shift accrual dates.
